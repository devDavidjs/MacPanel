import Foundation

struct AppRelease: Codable, Equatable, Sendable {
    let version: String
    let download: URL
}

/// Lit la dernière version publiée sur GitHub. Rien n'est envoyé sur l'utilisateur ni sur son Mac.
struct UpdateClient: Sendable {
    struct Failure: LocalizedError { let errorDescription: String? }

    static let repository = "devDavidjs/MacPanel"

    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession(configuration: .ephemeral).data(for: $0) }

    /// `nil` si aucune version n'est encore publiée.
    func latest() async throws -> AppRelease? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetch(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw Failure(errorDescription: tr("GitHub a répondu avec l'erreur \(status)")) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> AppRelease {
        struct Record: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: String }
            let tag_name: String
            let assets: [Asset]
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        let version = record.tag_name.hasPrefix("v") ? String(record.tag_name.dropFirst()) : record.tag_name
        // On n'ouvre que des fichiers publiés dans le dépôt de MacPanel.
        guard version.wholeMatch(of: /\d+(?:\.\d+)*/) != nil,
              let link = record.assets.first(where: { $0.name.hasSuffix(".dmg") })?.browser_download_url,
              link.hasPrefix("https://github.com/\(repository)/releases/download/"), let url = URL(string: link) else {
            throw Failure(errorDescription: tr("La dernière version publiée est illisible"))
        }
        return AppRelease(version: version, download: url)
    }

    /// « 1.10 » est plus récent que « 1.9 », et « 1.0.0 » équivaut à « 1.0 ».
    static func isNewer(_ version: String, than current: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }, b = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}
