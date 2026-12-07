import SwiftUI

struct LicenseView: View {
    @EnvironmentObject var license: LicenseManager
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var confirmMove = false

    var body: some View {
        NavigationStack {
            Form {
                if license.isPro { proSections } else { freeSections }
                if let m = license.message {
                    Section { Text(m).foregroundStyle(.red).font(.footnote) }
                }
            }
            .confirmationDialog("Remove the license from this phone?", isPresented: $confirmMove, titleVisibility: .visible) {
                Button("Remove license", role: .destructive) { Task { await license.deactivate() } }
                Button("Cancel", role: .cancel) {}
            }
            .navigationTitle("Gloc Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { Task { await license.refresh() } }
    }

    @ViewBuilder private var freeSections: some View {
        Section {
            Text("Free: 30 minutes of live location every 24 hours.")
            Text(license.freeRemaining > 0
                 ? "Free time left: \(Geo.format(license.freeRemaining))"
                 : license.limitMessage)
                .foregroundStyle(.secondary)
        }
        Section("License key") {
            TextField("Paste your key", text: $key)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
            Button {
                Task { await license.activate(key: key) }
            } label: {
                HStack {
                    Text("Activate")
                    if license.busy { Spacer(); ProgressView() }
                }
            }
            .disabled(license.busy || key.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Section {
            if let url = URL(string: LicenseConfig.buyURL) {
                Link("Get Pro for $3 a month", destination: url)
            }
        } footer: {
            Text("Pro removes the time limit. One key works on one phone.")
        }
    }

    @ViewBuilder private var proSections: some View {
        Section {
            Label("Gloc Pro is active", systemImage: "checkmark.seal.fill")
            if let e = license.expiry {
                Text("Valid until \(e.formatted(date: .abbreviated, time: .omitted)). Renews with your subscription.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section {
            Button("Move license to another phone", role: .destructive) { confirmMove = true }
                .disabled(license.busy)
        } footer: {
            Text("This frees the key on this phone so you can use it on a new one.")
        }
    }
}
