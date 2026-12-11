import CryptoKit
import Foundation

struct HostedComicArchive: Decodable, Sendable {
    struct Page: Decodable, Sendable {
        let first: Int
        let last: Int
        let path: String
    }

    let schema_version: Int
    let earliest: Int
    let latest: Comic
    let missing: Set<Int>
    let pages: [Page]
    let downloads: [Page]?

    private struct Configuration: Decodable {
        let archiveOrigin: String
        let historicalArchiveOrigin: String?
    }

    private static let configuration: Configuration? = {
        guard let file = Bundle.main.url(forResource: "ReaderConfiguration", withExtension: "plist"),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? PropertyListDecoder().decode(Configuration.self, from: data)
    }()

    static var isConfigured: Bool { origin != nil }
    private static var origin: URL? { validatedOrigin(configuration?.archiveOrigin) }

    private static func validatedOrigin(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path) else { return nil }
        return url
    }

    static func decode(_ data: Data) throws -> Self {
        let archive = try JSONDecoder().decode(Self.self, from: data)
        guard archive.schema_version == 1, archive.earliest == 1,
              (1...100_000).contains(archive.latest.num),
              archive.missing.allSatisfy({ (1...archive.latest.num).contains($0) }),
              !archive.missing.contains(archive.latest.num) else {
            throw URLError(.cannotDecodeContentData)
        }
        var expected = archive.earliest
        for page in archive.pages {
            guard page.first == expected, page.last >= page.first, page.last <= archive.latest.num,
                  page.last - page.first < 100,
                  page.path.wholeMatch(of: #/\/v1\/pages\/[0-9]+-[a-f0-9]{64}\.json/#) != nil else {
                throw URLError(.cannotDecodeContentData)
            }
            expected = page.last + 1
        }
        guard expected == archive.latest.num + 1 else { throw URLError(.cannotDecodeContentData) }
        if let downloads = archive.downloads {
            var next = archive.earliest
            var kinds = Set<String>()
            for page in downloads {
                let historical = page.path.hasPrefix("/v1/downloads/historical-")
                guard page.first == next, page.last >= page.first, page.last <= archive.latest.num,
                      page.path.wholeMatch(of: #/\/v1\/downloads\/(historical|recent)-[a-f0-9]{64}\.json/#) != nil,
                      kinds.insert(historical ? "historical" : "recent").inserted,
                      !historical || page.first == archive.earliest else {
                    throw URLError(.cannotDecodeContentData)
                }
                next = page.last + 1
            }
            guard next == archive.latest.num + 1 else { throw URLError(.cannotDecodeContentData) }
        }
        return archive
    }

    static func fetchManifest(revalidate: Bool) async throws -> (Self, Data) {
        let data = try await fetch("/v1/manifest.json", revalidate: revalidate)
        return (try decode(data), data)
    }

    func fetchPage(containing number: Int) async throws -> [Comic] {
        guard let page = pages.first(where: { ($0.first...$0.last).contains(number) }) else {
            throw URLError(.fileDoesNotExist)
        }
        return try decodeRecords(try await Self.fetch(page.path), in: page)
    }

    func fetchDownload(_ page: Page) async throws -> [Comic] {
        if page.path.hasPrefix("/v1/downloads/historical-"),
           let mirror = Self.validatedOrigin(Self.configuration?.historicalArchiveOrigin) {
            do {
                return try decodeRecords(try await Self.fetch(page.path, origin: mirror), in: page)
            } catch {
                try Task.checkCancellation()
            }
        }
        return try decodeRecords(try await Self.fetch(page.path), in: page)
    }

    private func decodeRecords(_ data: Data, in page: Page) throws -> [Comic] {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard page.path.hasSuffix("-\(hash).json") else { throw URLError(.cannotDecodeContentData) }
        struct Response: Decodable {
            let first: Int
            let last: Int
            let comics: [Comic]
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        let expected = Set(page.first...page.last).subtracting(missing)
        guard response.first == page.first, response.last == page.last,
              response.comics.count == expected.count,
              Set(response.comics.map(\.num)) == expected else {
            throw URLError(.cannotDecodeContentData)
        }
        return response.comics
    }

    private static func fetch(_ path: String, revalidate: Bool = false, origin override: URL? = nil) async throws -> Data {
        guard let origin = override ?? origin, let url = URL(string: path, relativeTo: origin)?.absoluteURL else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if revalidate { request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { throw URLError(.fileDoesNotExist) }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
