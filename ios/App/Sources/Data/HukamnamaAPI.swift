import Foundation

// THE ONLY FILE IN THE APP THAT ASKS A SERVER FOR DATA (ios/tests gate `test_no_network_code` allows
// this file and no other). It reaches the Hukamnama service, and only while the reader has turned
// the feature on or opens its card/sheet:
//   PUT    /v1/devices/<token>         {env, mode, schedule?, scripture_sha256, replaces?}
//   DELETE /v1/devices/<token>
//   GET    /v1/hukamnama/today · /v1/hukamnama/<yyyy-MM-dd> · /v1/hukamnama?limit=1
//   GET    /v1/hukamnama/index      (the dates that were published, for the calendar)
// The recording itself is streamed by HukamnamaAudioPlayer.swift, only after the reader taps Play.
// No account, no cookies, no cache, no identifiers beyond the APNs token in the path.

/// The HTTP client for `HukamnamaServing` (the protocol and its fake live in HukamnamaPush.swift).
struct HukamnamaHTTPService: HukamnamaServing {
    let base: URL

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, method: String, body: Data? = nil, query: [URLQueryItem] = []) -> URLRequest {
        var url = base.appendingPathComponent(path)
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // a query is never put in the path: appendingPathComponent would escape its "?"
            c.queryItems = query
            url = c.url ?? url
        }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func send(_ r: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await Self.session.data(for: r)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw HukamnamaServiceError.offline
        }
    }

    func register(token: String, body: HukamnamaDeviceBody) async throws -> HukamnamaDeviceStatus? {
        guard HukamnamaDeviceBody.isValidToken(token) else { throw HukamnamaServiceError.malformed }
        let data = try HukamnamaDeviceBody.encoder.encode(body)
        let (answer, status) = try await send(request("v1/devices/\(token)", method: "PUT", body: data))
        guard (200..<300).contains(status) else { throw HukamnamaServiceError.rejected(status) }
        // today's delivery for this device, when the server says (an older one: just {"ok":true})
        return HukamnamaDeviceStatus.decode(answer)
    }

    func unregister(token: String) async throws {
        guard HukamnamaDeviceBody.isValidToken(token) else { return }
        let (_, status) = try await send(request("v1/devices/\(token)", method: "DELETE"))
        // 404: the row is already gone — exactly what a delete wants
        guard (200..<300).contains(status) || status == 404 else { throw HukamnamaServiceError.rejected(status) }
    }

    func fetch(date: String?) async throws -> HukamnamaEntry? {
        if let date, !AmritsarDate.isValidKey(date) { throw HukamnamaServiceError.malformed }
        let (data, status) = try await send(request("v1/hukamnama/\(date ?? "today")", method: "GET"))
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw HukamnamaServiceError.rejected(status) }
        return try Self.decodeDay(data)
    }

    func fetchLatestPublished() async throws -> HukamnamaEntry? {
        let (data, status) = try await send(request("v1/hukamnama", method: "GET",
                                                    query: [URLQueryItem(name: "limit", value: "1")]))
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw HukamnamaServiceError.rejected(status) }
        return try Self.decodeLatestPublished(data)
    }

    func fetchRecording(date: String) async throws -> HukamnamaRecording? {
        guard AmritsarDate.isValidKey(date) else { throw HukamnamaServiceError.malformed }
        let (data, status) = try await send(request("v1/hukamnama/\(date)", method: "GET"))
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw HukamnamaServiceError.rejected(status) }
        return HukamnamaRecording.decode(data, date: date, base: base)
    }

    func fetchIndex() async throws -> [HukamnamaIndexDay] {
        let (data, status) = try await send(request("v1/hukamnama/index", method: "GET"))
        guard (200..<300).contains(status) else { throw HukamnamaServiceError.rejected(status) }
        return try Self.decodeIndex(data)
    }

    // The decoders, shared with `FakeHukamnamaService` so a scripted body takes the same path.

    /// One day's record (`/today` or a date). A body that doesn't decode is `malformed`.
    static func decodeDay(_ data: Data) throws -> HukamnamaEntry {
        guard let entry = try? HukamnamaStore.decoder.decode(HukamnamaEntry.self, from: data),
              AmritsarDate.isValidKey(entry.amritsarDate) else { throw HukamnamaServiceError.malformed }
        return entry
    }

    /// `{"items": [...]}`, newest first: the first item that is a real, published day. An item
    /// that doesn't decode is skipped, never fatal; a body without `items` is `malformed`.
    static func decodeLatestPublished(_ data: Data) throws -> HukamnamaEntry? {
        struct Item: Decodable {
            let entry: HukamnamaEntry?
            init(from decoder: Decoder) throws { entry = try? HukamnamaEntry(from: decoder) }
        }
        struct List: Decodable { let items: [Item] }
        guard let list = try? HukamnamaStore.decoder.decode(List.self, from: data) else {
            throw HukamnamaServiceError.malformed
        }
        return list.items.lazy.compactMap(\.entry)
            .first { $0.status == .published && AmritsarDate.isValidKey($0.amritsarDate) }
    }

    /// The most days the calendar will ever read (over 13 years); a longer list is cut, newest kept.
    static let maxIndexDays = 5_000

    /// `{"days": [...]}`: the published dates. A day without a real date is skipped, a bad hash is
    /// dropped, a repeated date is taken once; a body without `days` is `malformed`.
    static func decodeIndex(_ data: Data) throws -> [HukamnamaIndexDay] {
        struct Day: Decodable {
            let day: HukamnamaIndexDay?
            enum Keys: String, CodingKey { case date = "amritsar_date", hash = "range_sha256" }
            init(from decoder: Decoder) throws {
                guard let c = try? decoder.container(keyedBy: Keys.self),
                      let date = try? c.decode(String.self, forKey: .date),
                      AmritsarDate.isValidKey(date) else { day = nil; return }
                let hash = (try? c.decode(String.self, forKey: .hash)).flatMap { HukamnamaEntry.isHex64($0) ? $0 : nil }
                day = HukamnamaIndexDay(date: date, rangeSHA256: hash)
            }
        }
        struct Index: Decodable { let days: [Day] }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else { throw HukamnamaServiceError.malformed }
        var seen = Set<String>()
        return Array(index.days.compactMap(\.day).filter { seen.insert($0.date).inserted }
            .sorted { $0.date > $1.date }.prefix(maxIndexDays))
    }
}
