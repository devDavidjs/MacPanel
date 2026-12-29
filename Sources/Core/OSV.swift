import Foundation

enum PackageRisk: Int, Sendable, Comparable, CaseIterable {
    case unknown, low, moderate, high, critical, malicious
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct Advisory: Sendable, Identifiable {
    let id: String
    let summary: String
    let risk: PackageRisk
    let fixedIn: String?
    var url: URL? { URL(string: "https://osv.dev/vulnerability/\(id)") }
}

struct PackageFinding: Sendable, Identifiable {
    var id: PackageRef { ref }
    let ref: PackageRef
    let advisories: [Advisory]
    let locations: [String]
    var risk: PackageRisk { advisories.map(\.risk).max() ?? .unknown }
}

/// Client de la base publique OSV.dev. Seuls le nom et la version des paquets sont envoyés.
struct OSVClient: Sendable {
    struct Failure: LocalizedError { let errorDescription: String? }

    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await session.data(for: $0) }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private static let base = URL(string: "https://api.osv.dev/v1/")!
    static let batchSize = 1000

    func check(
        _ inventory: PackageInventory, excluding privatePrefixes: [String] = [], progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> [PackageFinding] {
        let refs = inventory.locations.keys.filter { ref in !privatePrefixes.contains { ref.name.hasPrefix($0) } }
        var ids: [PackageRef: Set<String>] = [:]
        var pending = refs.map { (ref: $0, token: String?.none) }
        let total = max(pending.count, 1)
        var done = 0

        while !pending.isEmpty {
            try Task.checkCancellation()
            let batch = Array(pending.prefix(Self.batchSize))
            pending.removeFirst(batch.count)
            let results = try await query(batch)
            guard results.count == batch.count else { throw Failure(errorDescription: tr("Réponse incomplète d'OSV.dev")) }
            for (entry, result) in zip(batch, results) {
                for vuln in result.vulns ?? [] { ids[entry.ref, default: []].insert(vuln.id) }
                if let token = result.next_page_token, !token.isEmpty { pending.append((entry.ref, token)) }
            }
            done += batch.count
            progress(min(0.6, 0.6 * Double(done) / Double(total)))
        }

        let unique = Array(Set(ids.values.joined()))
        var details: [String: Record] = [:]
        var loaded = 0
        for await (id, record) in concurrentStream(unique, limit: 10, { id in (id, try? await self.record(id)) }) {
            details[id] = record
            loaded += 1
            progress(0.6 + 0.4 * Double(loaded) / Double(max(unique.count, 1)))
        }
        try Task.checkCancellation()

        return ids.map { ref, vulnerabilities in
            // Une fiche illisible reste signalée, avec une gravité inconnue.
            let advisories = vulnerabilities.map { Self.advisory($0, details[$0], for: ref) }.sorted { $0.risk > $1.risk }
            return PackageFinding(ref: ref, advisories: advisories, locations: inventory.locations[ref] ?? [])
        }.sorted { ($0.risk, $1.ref.name) > ($1.risk, $0.ref.name) }
    }

    // MARK: Requêtes

    private struct QueryResult: Decodable {
        struct Vuln: Decodable { let id: String }
        let vulns: [Vuln]?
        let next_page_token: String?
    }

    private func query(_ batch: [(ref: PackageRef, token: String?)]) async throws -> [QueryResult] {
        struct Response: Decodable { let results: [QueryResult] }
        let queries = batch.map { entry -> [String: Any] in
            var query: [String: Any] = ["package": ["name": entry.ref.name, "ecosystem": entry.ref.ecosystem.rawValue], "version": entry.ref.version]
            if let token = entry.token { query["page_token"] = token }
            return query
        }
        var request = URLRequest(url: Self.base.appending(path: "querybatch"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["queries": queries])
        return try JSONDecoder().decode(Response.self, from: try await send(request)).results
    }

    struct Record: Decodable, Sendable {
        struct Specific: Decodable, Sendable { let severity: String?; let cwe_ids: [String]? }
        struct Affected: Decodable, Sendable {
            struct Package: Decodable, Sendable { let name: String; let ecosystem: String }
            struct Range: Decodable, Sendable {
                struct Event: Decodable, Sendable { let introduced: String?; let fixed: String? }
                let type: String
                let events: [Event]?
            }
            let package: Package?
            let ranges: [Range]?
        }
        let summary: String?
        let details: String?
        let database_specific: Specific?
        let affected: [Affected]?
    }

    private func record(_ id: String) async throws -> Record {
        try JSONDecoder().decode(Record.self, from: try await send(URLRequest(url: Self.base.appending(path: "vulns/\(id)"))))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var last: Error = Failure(errorDescription: tr("OSV.dev ne répond pas"))
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .seconds(attempt)) }
            do {
                let (data, response) = try await fetch(request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 { return data }
                last = Failure(errorDescription: tr("OSV.dev a répondu avec l'erreur \(status)"))
                if (400..<500).contains(status), status != 429 { break }
            } catch is CancellationError { throw CancellationError() } catch { last = error }
        }
        throw last
    }

    static func advisory(_ id: String, _ record: Record?, for ref: PackageRef) -> Advisory {
        // CWE-506 : « code malveillant embarqué ».
        let isMalware = id.hasPrefix("MAL-") || record?.database_specific?.cwe_ids?.contains("CWE-506") == true
        let risk: PackageRisk
        switch record?.database_specific?.severity?.uppercased() {
        case _ where isMalware: risk = .malicious
        case "CRITICAL": risk = .critical
        case "HIGH": risk = .high
        case "MODERATE", "MEDIUM": risk = .moderate
        case "LOW": risk = .low
        default: risk = .unknown
        }
        var fixes: [String] = []
        for affected in record?.affected ?? [] {
            guard let package = affected.package, package.ecosystem == ref.ecosystem.rawValue,
                  package.name.lowercased() == ref.name.lowercased() else { continue }
            for range in affected.ranges ?? [] where range.type != "GIT" {
                fixes += (range.events ?? []).compactMap(\.fixed)
            }
        }
        fixes = fixes.filter { $0.compare(ref.version, options: .numeric) == .orderedDescending }
        fixes.sort { $0.compare($1, options: .numeric) == .orderedAscending }
        let text = record?.summary ?? record?.details.map { String($0.prefix(140)) } ?? tr("Détails indisponibles")
        return Advisory(id: id, summary: text, risk: risk, fixedIn: isMalware ? nil : fixes.first)
    }
}
