import Foundation
import Security
import UIKit
import SwiftUI

/// Fill these in.
enum LicenseConfig {
    static let accountID = "fca3ffee-30e8-4c8b-9d4e-c26dc67248ed"
    /// Where the "Get Pro" button sends people (your Cloudflare Pages site).
    static let buyURL = "https://YOUR-SITE.pages.dev/#pricing"

    static let freeSeconds: TimeInterval = 30 * 60        // free time per window
    static let windowSeconds: TimeInterval = 24 * 3600    // window length
    static let offlineGrace: TimeInterval = 7 * 24 * 3600 // Pro keeps working offline this long
}

// MARK: - Keychain (survives deleting and reinstalling the app)

enum Vault {
    private static let service = "dev.gloc.app.license"

    static func read(_ account: String) -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func write(_ account: String, _ data: Data?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let data else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Stored values

private struct StoredLicense: Codable {
    var key: String
    var licenseID: String
    var lastValidated: Date
    var expiry: Date?
}

private struct FreeUsage: Codable {
    var windowStart: Date?
    var used: Double = 0
    var lastSeen: Date = .distantPast
}

private enum LicenseError: Error {
    case unavailable            // network down or Keygen busy: soft failure
    case rejected(String)       // Keygen said no: hard failure
}

private struct Check {
    var valid: Bool
    var code: String
    var licenseID: String?
    var expiry: Date?
}

// MARK: - Manager

@MainActor
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    @Published private(set) var isPro = false
    @Published private(set) var busy = false
    @Published var message: String?
    @Published private(set) var freeRemaining: TimeInterval = LicenseConfig.freeSeconds
    @Published private(set) var resetAt: Date?
    @Published private(set) var expiry: Date?

    private var stored: StoredLicense?
    private var usage = FreeUsage()
    private var lastRefresh = Date.distantPast
    private var ticks = 0
    private var timer: Timer?

    private let fingerprint: String

    private init() {
        // One device id, kept in the Keychain so a reinstall keeps the same id.
        if let d = Vault.read("fingerprint"), let s = String(data: d, encoding: .utf8) {
            fingerprint = s
        } else {
            let s = UUID().uuidString
            Vault.write("fingerprint", Data(s.utf8))
            fingerprint = s
        }
        if let d = Vault.read("license"), let l = try? JSONDecoder().decode(StoredLicense.self, from: d) {
            stored = l
            expiry = l.expiry
            isPro = Self.withinGrace(l)
        }
        if let d = Vault.read("usage"), let u = try? JSONDecoder().decode(FreeUsage.self, from: d) {
            usage = u
        }
        updateFree()

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.secondTick() }
        }
        Task { await refresh() }
    }

    // MARK: Free time

    var canUseLocation: Bool { isPro || freeRemaining > 0 }

    var limitMessage: String {
        guard let r = resetAt else { return "Free time is used up." }
        let left = max(0, r.timeIntervalSinceNow)
        let h = Int(left) / 3600, m = (Int(left) / 60) % 60
        return "Free time is used up. More free time in \(h)h \(m)m, or get Pro."
    }

    /// Called by the location engine while a location is live and the user is not Pro.
    /// Returns false once the free time has run out.
    func consume(_ seconds: TimeInterval) -> Bool {
        guard !isPro else { return true }
        let now = effectiveNow()
        rollWindow(now)
        if usage.windowStart == nil { usage.windowStart = now }
        usage.used += max(0, seconds)
        updateFree()
        ticks += 1
        if ticks % 20 == 0 { saveUsage() }
        return freeRemaining > 0
    }

    func flush() { saveUsage() }

    /// Never lets the clock go backwards, so setting the phone's date back does not reset the timer.
    private func effectiveNow() -> Date {
        let now = max(Date(), usage.lastSeen)
        usage.lastSeen = now
        return now
    }

    private func rollWindow(_ now: Date) {
        if let s = usage.windowStart, now.timeIntervalSince(s) >= LicenseConfig.windowSeconds {
            usage.windowStart = nil
            usage.used = 0
            saveUsage()
        }
    }

    private func updateFree() {
        freeRemaining = max(0, LicenseConfig.freeSeconds - usage.used)
        resetAt = usage.windowStart.map { $0.addingTimeInterval(LicenseConfig.windowSeconds) }
    }

    private func saveUsage() {
        Vault.write("usage", try? JSONEncoder().encode(usage))
    }

    private func secondTick() {
        rollWindow(effectiveNow())
        updateFree()
        if stored != nil, Date().timeIntervalSince(lastRefresh) > 3600 {
            Task { await refresh() }
        }
    }

    // MARK: Activate / refresh / deactivate

    func activate(key raw: String) async {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let r = try await validateActivating(key)
            guard r.valid, let id = r.licenseID else {
                throw LicenseError.rejected(Self.explain(r.code))
            }
            save(StoredLicense(key: key, licenseID: id, lastValidated: Date(), expiry: r.expiry))
        } catch LicenseError.rejected(let m) {
            message = m
        } catch {
            message = "Could not reach the license server. Check your internet and try again."
        }
    }

    func refresh() async {
        guard let s = stored else { return }
        lastRefresh = Date()
        do {
            let r = try await validateActivating(s.key)
            if r.valid {
                save(StoredLicense(key: s.key, licenseID: r.licenseID ?? s.licenseID,
                                   lastValidated: Date(), expiry: r.expiry))
                message = nil
            } else {
                isPro = false
                message = Self.explain(r.code)
            }
        } catch LicenseError.rejected(let m) {
            isPro = false
            message = m
        } catch {
            isPro = Self.withinGrace(s) // offline: keep working for a while
        }
    }

    /// Frees this phone's seat so the key can be used on another phone.
    func deactivate() async {
        guard let s = stored else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let (status, _) = try await call("DELETE", "/machines/\(fingerprint)", license: s.key)
            if status == 204 || status == 404 {
                stored = nil
                Vault.write("license", nil)
                isPro = false
                expiry = nil
            } else {
                message = "Could not free this device (error \(status))."
            }
        } catch {
            message = "Could not reach the license server. Check your internet and try again."
        }
    }

    // MARK: Keygen calls

    /// Validates the key for this device. If the device is not registered yet, registers it and validates again.
    private func validateActivating(_ key: String) async throws -> Check {
        var r = try await validate(key)
        if ["NO_MACHINE", "NO_MACHINES", "FINGERPRINT_SCOPE_MISMATCH"].contains(r.code), let id = r.licenseID {
            try await createMachine(key: key, licenseID: id)
            r = try await validate(key)
        }
        return r
    }

    private func validate(_ key: String) async throws -> Check {
        let body: [String: Any] = ["meta": ["key": key, "scope": ["fingerprint": fingerprint]]]
        let (status, data) = try await call("POST", "/licenses/actions/validate-key", body: body)
        if status >= 500 || status == 429 || status == 402 || status == 0 { throw LicenseError.unavailable }
        if status == 401 || status == 403 {
            throw LicenseError.rejected("The license server refused this request. Check the Keygen policy: authentication strategy must be License or Mixed.")
        }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let meta = obj?["meta"] as? [String: Any] else {
            throw LicenseError.rejected("Key not found. Check that you copied all of it.")
        }
        let d = obj?["data"] as? [String: Any]
        let attrs = d?["attributes"] as? [String: Any]
        return Check(valid: meta["valid"] as? Bool ?? false,
                     code: meta["code"] as? String ?? "UNKNOWN",
                     licenseID: d?["id"] as? String,
                     expiry: (attrs?["expiry"] as? String).flatMap(Self.parseDate))
    }

    private func createMachine(key: String, licenseID: String) async throws {
        let body: [String: Any] = ["data": [
            "type": "machines",
            "attributes": ["fingerprint": fingerprint, "platform": "iOS", "name": UIDevice.current.name],
            "relationships": ["license": ["data": ["type": "licenses", "id": licenseID]]],
        ]]
        let (status, data) = try await call("POST", "/machines", license: key, body: body)
        if status == 201 { return }
        if status >= 500 || status == 429 || status == 402 || status == 0 { throw LicenseError.unavailable }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let err = (obj?["errors"] as? [[String: Any]])?.first
        let code = (err?["code"] as? String) ?? ""
        let detail = (err?["detail"] as? String) ?? "Could not register this device."
        if code.contains("LIMIT") || detail.lowercased().contains("machine count") {
            throw LicenseError.rejected("This key is already used on another phone. Open a ticket in our Discord to move it.")
        }
        throw LicenseError.rejected(detail)
    }

    private func call(_ method: String, _ path: String, license: String? = nil,
                      body: [String: Any]? = nil) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: "https://api.keygen.sh/v1/accounts/\(LicenseConfig.accountID)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        req.setValue("1.8", forHTTPHeaderField: "Keygen-Version")
        if let license { req.setValue("License \(license)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: Helpers

    private func save(_ l: StoredLicense) {
        stored = l
        expiry = l.expiry
        isPro = true
        Vault.write("license", try? JSONEncoder().encode(l))
    }

    private static func withinGrace(_ l: StoredLicense) -> Bool {
        if let e = l.expiry, e < Date() { return false }
        return Date().timeIntervalSince(l.lastValidated) < LicenseConfig.offlineGrace
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func explain(_ code: String) -> String {
        switch code {
        case "EXPIRED": return "This license has expired. Renew your subscription to keep using Pro."
        case "SUSPENDED": return "This license has been suspended. Open a ticket in our Discord."
        case "NOT_FOUND": return "Key not found. Check that you copied all of it."
        case "BANNED": return "This license has been disabled."
        default: return "This license is not valid (\(code))."
        }
    }
}
