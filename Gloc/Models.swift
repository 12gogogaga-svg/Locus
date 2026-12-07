import Foundation
import CoreLocation

struct Coord: Codable, Hashable {
    var lat: Double
    var lon: Double

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(_ c: CLLocationCoordinate2D) {
        self.lat = c.latitude
        self.lon = c.longitude
    }

    var cl: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var label: String {
        String(format: "%.5f, %.5f", lat, lon)
    }
}

struct SavedRoute: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var points: [Coord]
}

struct ScheduledMove: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var name: String
    var target: Coord
}

enum Pace: String, CaseIterable, Identifiable {
    case walk = "Walk"
    case run = "Run"
    case bike = "Bike"
    case drive = "Drive"

    var id: String { rawValue }

    /// Metres per second.
    var speed: Double {
        switch self {
        case .walk: return 1.4
        case .run: return 3.0
        case .bike: return 6.0
        case .drive: return 14.0
        }
    }
}

enum Geo {
    static func distance(_ a: Coord, _ b: Coord) -> Double {
        CLLocation(latitude: a.lat, longitude: a.lon)
            .distance(from: CLLocation(latitude: b.lat, longitude: b.lon))
    }

    /// Move a coordinate by east/north metres.
    static func offset(_ c: Coord, east: Double, north: Double) -> Coord {
        let dLat = north / 111_320.0
        let dLon = east / (111_320.0 * max(0.01, cos(c.lat * .pi / 180)))
        return Coord(lat: max(-85, min(85, c.lat + dLat)), lon: c.lon + dLon)
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}
