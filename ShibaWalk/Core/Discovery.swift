import CoreLocation
import Foundation

struct PublicWalkSummary: Decodable, Identifiable {
    let id: UUID
    let authorId: UUID
    let description: String
    let distanceMeters: Double
    let latitude: Double
    let longitude: Double
    let metersAway: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var title: String { RoutePublication.title(for: description) }
}

struct PublicWalkDetail: Decodable, Identifiable {
    let id: UUID
    let authorId: UUID
    let description: String
    let distanceMeters: Double
    let status: PublicationStatus
    let segments: [[[Double]]]
    let photos: [Data]

    var title: String { RoutePublication.title(for: description) }
    var mapSegments: [[CLLocationCoordinate2D]] {
        segments.map { line in
            line.compactMap { point in
                guard point.count == 2 else { return nil }
                return .init(latitude: point[0], longitude: point[1])
            }
        }
    }
}

struct FavoriteRoute: Codable, Equatable, Identifiable {
    let id: UUID
    let authorId: UUID
    let title: String
    let distanceMeters: Double
}

enum PublicationStatus: String, Decodable {
    case pending, published, rejected

    var label: String {
        switch self {
        case .pending: AppLanguage.text("Czeka na moderację")
        case .published: AppLanguage.text("Opublikowano")
        case .rejected: AppLanguage.text("Trasa odrzucona")
        }
    }
}

struct OwnedPublication: Decodable, Identifiable {
    let id: UUID
    let status: PublicationStatus
}

struct ManagedPublication: Decodable, Identifiable {
    let id: UUID
    let localWalk: UUID
    let description: String
    let status: PublicationStatus
}

struct ReviewPublication: Decodable, Identifiable {
    let id: UUID
    let description: String
    let status: PublicationStatus
    let reports: Int
}

enum RoutePublication {
    static func title(for description: String) -> String {
        description.split(whereSeparator: \.isNewline).first.map { String($0.prefix(65)) }
            ?? AppLanguage.text("Trasa spaceru")
    }

    static func geometry(from walk: Walk) -> [[[Double]]] {
        let segments = walk.routeSegments.filter { $0.count >= 2 }.prefix(1_000)
        let interior = segments.reduce(0) { $0 + $1.count - 2 }
        let limit = 4_000 - 2 * segments.count
        return segments.map { segment in
            let count = interior > limit ? 2 + (segment.count - 2) * limit / interior : segment.count
            return (0..<count).map { offset in
                let coordinate = segment[offset * (segment.count - 1) / (count - 1)].coordinate
                return [coordinate.latitude, coordinate.longitude]
            }
        }
    }
}

struct DogPark: Decodable, Identifiable {
    struct Photo: Decodable, Identifiable {
        let id: String
        let fileName: String
        let source: URL
        let credit: String
        let license: URL
        let licenseName: String
    }

    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let locality: String
    let descriptionPL: String
    let descriptionEN: String
    let source: URL
    let official: URL?
    let photos: [Photo]

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var description: String { AppLanguage.isPolish ? descriptionPL : descriptionEN }

    static let directory: [DogPark] = {
        guard let url = Bundle.main.url(forResource: "dog-parks-poland", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([DogPark].self, from: data)) ?? []
    }()
}

struct Veterinarian: Decodable, Identifiable {
    let id: String
    let name: String
    let locality: String
    let address: String
    let phone: String
    let website: URL
    let source: URL?
    var displayAddress: String { address.isEmpty ? locality : address + ", " + locality }
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var phoneURL: URL? { URL(string: "tel:" + phone) }

    static let directory: [Self] = {
        guard let url = Bundle.main.url(forResource: "veterinarians", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()
}
