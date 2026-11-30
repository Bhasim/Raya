import Foundation

/// The current weather from Open-Meteo (open-meteo.com): free for non-commercial use with no key,
/// data under CC BY 4.0, place names from GeoNames. Only the city name and its coordinates are
/// sent; nothing about the user. Checked against the live API on 2026-11-30.
struct RayaWeather: Sendable {
    struct Report: Equatable, Sendable {
        var place: String
        var celsius: Double
        var code: Int
    }

    enum Failure: Error, Equatable { case unknownPlace, offline, failed }

    var timeout: TimeInterval = 10

    func current(city: String, language: RayaLanguage) async throws -> Report {
        var geo = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        geo.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "1"),
                          URLQueryItem(name: "language", value: language.code)]
        let place = try Self.parsePlace(try await fetch(geo.url!))
        var forecast = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        forecast.queryItems = [URLQueryItem(name: "latitude", value: String(place.latitude)),
                               URLQueryItem(name: "longitude", value: String(place.longitude)),
                               URLQueryItem(name: "current", value: "temperature_2m,weather_code")]
        let (celsius, code) = try Self.parseCurrent(try await fetch(forecast.url!))
        return Report(place: place.name, celsius: celsius, code: code)
    }

    private func fetch(_ url: URL) async throws -> Data {
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: timeout))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.failed }
            return data
        } catch let error as URLError {
            throw [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost].contains(error.code) ? Failure.offline : Failure.failed
        }
    }

    static func parsePlace(_ data: Data) throws -> (name: String, latitude: Double, longitude: Double) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.failed }
        // No match comes back without a "results" key at all.
        guard let first = (root["results"] as? [[String: Any]])?.first,
              let lat = first["latitude"] as? Double, let lon = first["longitude"] as? Double else { throw Failure.unknownPlace }
        return ((first["name"] as? String) ?? "", lat, lon)
    }

    static func parseCurrent(_ data: Data) throws -> (Double, Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = root["current"] as? [String: Any],
              let t = (current["temperature_2m"] as? NSNumber)?.doubleValue,
              let code = (current["weather_code"] as? NSNumber)?.intValue else { throw Failure.failed }
        return (t, code)
    }

    /// The WMO weather code in words (Open-Meteo's table).
    static func describe(_ code: Int, _ l: RayaLanguage) -> String {
        let group: Int
        switch code {
        case 0: group = 0
        case 1, 2: group = 1
        case 3: group = 2
        case 45, 48: group = 3
        case 51...57: group = 4
        case 61...67, 80...82: group = 5
        case 71...77, 85, 86: group = 6
        case 95...99: group = 7
        default: group = 2
        }
        let words: [RayaLanguage: [String]] = [
            .arabic: ["صافٍ", "غائم جزئياً", "غائم", "ضباب", "رذاذ", "مطر", "ثلج", "عاصفة رعدية"],
            .german: ["klar", "teils bewölkt", "bewölkt", "Nebel", "Nieselregen", "Regen", "Schnee", "Gewitter"],
            .english: ["clear", "partly cloudy", "cloudy", "fog", "drizzle", "rain", "snow", "thunderstorms"],
        ]
        return words[l]![group]
    }

    static func sentence(_ r: Report, _ l: RayaLanguage) -> String {
        let degrees = Int(r.celsius.rounded())
        switch l {
        case .arabic: return "في \(r.place) الآن \(degrees) درجة، \(describe(r.code, l))"
        case .german: return "In \(r.place) sind es jetzt \(degrees) Grad, \(describe(r.code, l))"
        case .english: return "It's \(degrees) degrees in \(r.place) now, \(describe(r.code, l))"
        }
    }
}
