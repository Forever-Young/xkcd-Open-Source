import SwiftUI

@main
struct XKCDReaderApp: App {
    @UIApplicationDelegateAdaptor(ComicNotificationDelegate.self) private var notificationsDelegate
    @StateObject private var library = ComicLibrary()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ComicLibraryView()
                .environmentObject(library)
                .task {
                    async let refresh: Void = library.refreshOnForeground()
                    await ComicNotifications.shared.reconcilePermission()
                    await refresh
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            async let refresh: Void = library.refreshOnForeground()
                            await ComicNotifications.shared.reconcilePermission()
                            await refresh
                        }
                    }
                }
        }
    }
}


struct Comic: Codable, Identifiable, Hashable {
    let num: Int
    let title: String
    let safe_title: String
    let alt: String
    let img: String
    let day: String
    let month: String
    let year: String
    var id: Int { num }
    var imageURL: URL? {
        guard let url = URL(string: img), url.scheme == "https", url.host == "imgs.xkcd.com",
              !url.hasDirectoryPath else { return nil }
        return url
    }
    var pageURL: URL { URL(string: "https://xkcd.com/\(num)/")! }
    var date: String {
        var components = DateComponents()
        components.year = Int(year)
        components.month = Int(month)
        components.day = Int(day)
        components.calendar = Calendar(identifier: .gregorian)
        guard let value = components.date else { return "\(day) \(month) \(year)" }
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: value).uppercased()
    }
}

enum ComicAPI {
    struct Throttled: Error { let until: Date }

    static func fetch(_ number: Int? = nil) async throws -> Comic {
        let address = number.map { "https://xkcd.com/\($0)/info.0.json" } ?? "https://xkcd.com/info.0.json"
        var request = URLRequest(url: URL(string: address)!)
        request.cachePolicy = .useProtocolCachePolicy
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse,
           [429, 503].contains(http.statusCode),
           let retry = http.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = TimeInterval(retry), seconds.isFinite, seconds > 0 {
                throw Throttled(until: Date(timeIntervalSinceNow: seconds))
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let until = formatter.date(from: retry) { throw Throttled(until: until) }
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Comic.self, from: data)
    }
}

@MainActor
final class ComicLibrary: ObservableObject {
    @Published private(set) var comics: [Int: Comic] = [:]
    @Published private(set) var latestNumber = 0
    @Published private(set) var isLoading = false
    @Published private(set) var isDownloadingArchive = false
    @Published var errorMessage: String?
    @Published var favorites: Set<Int> {
        didSet { updateReadingState { $0.favorites.update(from: oldValue, to: favorites) } }
    }
    @Published var read: Set<Int> {
        didSet { updateReadingState { $0.read.update(from: oldValue, to: read) } }
    }
    @Published var bookmark: Int? {
        didSet {
            guard bookmark != oldValue else { return }
            updateReadingState { $0.bookmark.update(to: bookmark) }
        }
    }

    private static let readingStateKey = "readingState.v1"
    private let cloud = NSUbiquitousKeyValueStore.default
    private var readingState: ReadingState
    private var applyingReadingState = false
    private var cloudObserver: NSObjectProtocol?

    private let defaults = UserDefaults.standard
    private let fileURL: URL
    private var activeFetch = false
    private var hostedArchive: HostedComicArchive?
    private var pageRequests: [String: Task<[Comic], Error>] = [:]
    private let manifestKey = "publicArchiveManifest"
    private let latestCheckKey = "publicHostedLatestCheck"
    private let directAttemptKey = "publicDirectAttempt"
    private let directRetryKey = "publicDirectRetryAfter"
    private let foregroundRefreshInterval: TimeInterval = 60 * 60

    init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("comics.json")
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([Comic].self, from: $0) } ?? []
        comics = Dictionary(uniqueKeysWithValues: saved.map { ($0.num, $0) })
        latestNumber = defaults.integer(forKey: "latestNumber")
        if let data = defaults.data(forKey: manifestKey) {
            hostedArchive = try? HostedComicArchive.decode(data)
        }
        let savedState = ReadingState.decode(defaults.data(forKey: Self.readingStateKey))
            ?? ReadingState(
                read: .init(numbers: defaults.array(forKey: "read") as? [Int] ?? []),
                favorites: .init(numbers: defaults.array(forKey: "favorites") as? [Int] ?? []),
                bookmark: .init(number: defaults.object(forKey: "bookmark") as? Int, changedAt: .distantPast)
            )
        readingState = savedState
        favorites = savedState.favorites.numbers
        read = savedState.read.numbers
        bookmark = savedState.bookmark.number
        cloudObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                switch reason {
                case NSUbiquitousKeyValueStoreAccountChange:
                    self?.mergeReadingState(accountChanged: true)
                case NSUbiquitousKeyValueStoreServerChange, NSUbiquitousKeyValueStoreInitialSyncChange:
                    self?.mergeReadingState()
                default:
                    break
                }
            }
        }
        cloud.synchronize()
        mergeReadingState()
    }

    isolated deinit {
        if let cloudObserver { NotificationCenter.default.removeObserver(cloudObserver) }
    }

    var sortedComics: [Comic] { comics.values.sorted { $0.num > $1.num } }

    func refreshOnForeground() async {
        await refreshPublic(automatic: true)
    }

    func refresh(background: Bool = false) async {
        await refreshPublic(automatic: false)
    }

    private func refreshPublic(automatic: Bool) async {
        guard !activeFetch else { return }
        let now = Date().timeIntervalSince1970
        let elapsed = now - defaults.double(forKey: latestCheckKey)
        if automatic, hostedArchive != nil, (0..<foregroundRefreshInterval).contains(elapsed) { return }
        activeFetch = true
        isLoading = true
        errorMessage = nil
        defer { activeFetch = false; isLoading = false }

        guard HostedComicArchive.isConfigured else {
            if !(await checkDirectLatest(automatic: automatic, now: now)), comics.isEmpty {
                errorMessage = "Couldn’t load comics. Pull down to try again."
            }
            return
        }

        do {
            let (archive, data) = try await HostedComicArchive.fetchManifest(revalidate: !automatic)
            storeManifest(archive, data)
            defaults.set(now, forKey: latestCheckKey)
        } catch {
            guard !Task.isCancelled else { return }
            if await checkDirectLatest(automatic: automatic, now: now) {
                errorMessage = "Archive unavailable. Latest comic checked directly."
            } else if !Task.isCancelled {
                errorMessage = comics.isEmpty ? "Couldn’t load comics. Pull down to try again." : "Archive unavailable. Saved comics are still available."
            }
        }
    }

    private func checkDirectLatest(automatic: Bool, now: TimeInterval) async -> Bool {
        let elapsed = now - defaults.double(forKey: directAttemptKey)
        let jitter = defaults.double(forKey: "publicDirectJitter")
        let interval = automatic ? 24 * foregroundRefreshInterval + jitter : foregroundRefreshInterval
        guard now >= defaults.double(forKey: directRetryKey),
              !(0..<interval).contains(elapsed) else { return false }
        defaults.set(now, forKey: directAttemptKey)
        defaults.set(Double.random(in: 1...3600), forKey: "publicDirectJitter")
        do {
            storeLatest(try await ComicAPI.fetch())
            return true
        } catch let throttled as ComicAPI.Throttled {
            defaults.set(throttled.until.timeIntervalSince1970, forKey: directRetryKey)
        } catch {}
        return false
    }

    private func storeLatest(_ comic: Comic) {
        comics[comic.num] = comic
        latestNumber = max(latestNumber, comic.num)
        defaults.set(latestNumber, forKey: "latestNumber")
        saveComics()
    }

    func loadOlder() async {
        guard !activeFetch, let next = nextMissingNumber else { return }
        activeFetch = true
        isLoading = true
        errorMessage = nil
        defer { activeFetch = false; isLoading = false }
        if await comic(number: next) == nil {
            errorMessage = "Couldn’t load older comics. Try again."
        }
    }

    var canDownloadArchive: Bool {
        HostedComicArchive.isConfigured && hasMissingComics
    }

    func downloadArchive() async {
        guard canDownloadArchive, !activeFetch else { return }
        activeFetch = true
        isLoading = true
        isDownloadingArchive = true
        errorMessage = nil
        defer {
            activeFetch = false
            isLoading = false
            isDownloadingArchive = false
        }

        do {
            let (archive, data) = try await HostedComicArchive.fetchManifest(revalidate: true)
            guard let downloads = archive.downloads else {
                errorMessage = "The archive download isn’t available yet."
                return
            }
            storeManifest(archive, data)

            for page in downloads {
                let range = page.first...page.last
                guard range.contains(where: { !archive.missing.contains($0) && comics[$0] == nil }) else { continue }
                let downloaded = try await archive.fetchDownload(page)
                var merged = comics
                for comic in downloaded { merged[comic.num] = comic }
                comics = merged
                saveComics()
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = "Couldn’t finish downloading the archive. Saved comics are still available."
            }
        }
    }

    var hasMissingComics: Bool { nextMissingNumber != nil }

    private var nextMissingNumber: Int? {
        guard HostedComicArchive.isConfigured, let archive = hostedArchive else { return nil }
        return stride(from: archive.latest.num, through: archive.earliest, by: -1)
            .first { !archive.missing.contains($0) && comics[$0] == nil }
    }

    func isMissing(_ number: Int) -> Bool {
        number == 404 || hostedArchive?.missing.contains(number) == true
    }

    /// The nearest comic in the given direction, skipping numbers that were never published.
    func neighbor(of number: Int, step: Int) -> Int? {
        var next = number + step
        while next >= 1, next <= latestNumber {
            if !isMissing(next) { return next }
            next += step
        }
        return nil
    }

    func randomNumber() -> Int? {
        guard latestNumber > 0 else { return nil }
        return (1...latestNumber).filter { !isMissing($0) }.randomElement()
    }

    private func storeManifest(_ archive: HostedComicArchive, _ data: Data) {
        hostedArchive = archive
        defaults.set(data, forKey: manifestKey)
        storeLatest(archive.latest)
    }

    func comic(number: Int) async -> Comic? {
        if let cached = comics[number] { return cached }
        // An alert can announce a comic that is newer than the saved manifest.
        if HostedComicArchive.isConfigured, number > (hostedArchive?.latest.num ?? 0),
           let (archive, data) = try? await HostedComicArchive.fetchManifest(revalidate: true) {
            storeManifest(archive, data)
            if let cached = comics[number] { return cached }
        }
        guard HostedComicArchive.isConfigured, let archive = hostedArchive,
              !archive.missing.contains(number),
              let page = archive.pages.first(where: { ($0.first...$0.last).contains(number) })
        else { return nil }
        if let inFlight = pageRequests[page.path] {
            return try? await inFlight.value.first { $0.num == number }
        }
        let request = Task {
            do {
                return try await archive.fetchPage(containing: number)
            } catch let error as URLError where error.code == .fileDoesNotExist {
                let (replacement, data) = try await HostedComicArchive.fetchManifest(revalidate: true)
                storeManifest(replacement, data)
                return try await replacement.fetchPage(containing: number)
            }
        }
        pageRequests[page.path] = request
        defer { pageRequests[page.path] = nil }
        do {
            for comic in try await request.value { comics[comic.num] = comic }
            saveComics()
            return comics[number]
        } catch { return nil }
    }


    func toggleFavorite(_ number: Int) {
        if favorites.contains(number) { favorites.remove(number) } else { favorites.insert(number) }
    }

    func toggleRead(_ number: Int) {
        if read.contains(number) { read.remove(number) } else { read.insert(number) }
    }

    func setReadStatus(_ isRead: Bool, from first: Int, through last: Int) {
        guard first >= 1, last <= latestNumber, first <= last else { return }
        if isRead { read.formUnion(first...last) }
        else { read.subtract(first...last) }
    }

    func markAllAsRead() {
        guard latestNumber > 0 else { return }
        read.formUnion(1...latestNumber)
    }


    private func saveComics() {
        if let data = try? JSONEncoder().encode(Array(comics.values)) { try? data.write(to: fileURL, options: .atomic) }
    }

    private func updateReadingState(_ update: (inout ReadingState) -> Void) {
        guard !applyingReadingState else { return }
        var updated = readingState
        update(&updated)
        guard updated != readingState else { return }
        readingState = updated
        mergeReadingState()
    }

    private func mergeReadingState(accountChanged: Bool = false) {
        let remoteData = cloud.data(forKey: Self.readingStateKey)
        let remote = ReadingState.decode(remoteData)
        if accountChanged {
            // Keep this device's state when the new account has none, or none this build can read.
            if let remote { readingState = remote }
        } else if let remote {
            readingState.merge(remote)
        }

        applyingReadingState = true
        let syncedRead = readingState.read.numbers
        let syncedFavorites = readingState.favorites.numbers
        if read != syncedRead { read = syncedRead }
        if favorites != syncedFavorites { favorites = syncedFavorites }
        if bookmark != readingState.bookmark.number { bookmark = readingState.bookmark.number }
        applyingReadingState = false

        guard let data = try? PropertyListEncoder().encode(readingState) else { return }
        defaults.set(data, forKey: Self.readingStateKey)
        defaults.set(Array(read), forKey: "read")
        defaults.set(Array(favorites), forKey: "favorites")
        defaults.set(bookmark, forKey: "bookmark")
        if !accountChanged, readingState != (remote ?? ReadingState()), remoteData == nil || remote != nil {
            cloud.set(data, forKey: Self.readingStateKey)
        }
    }
}

private struct ReadingState: Codable, Equatable {
    struct Membership: Codable, Equatable {
        // Positive timestamps add a comic. Negative timestamps preserve explicit removals.
        private var changes: [Int: Double]

        init(numbers: [Int] = []) {
            changes = numbers.reduce(into: [:]) { $0[$1] = 1 }
        }

        var numbers: Set<Int> {
            Set(changes.compactMap { $0.value > 0 ? $0.key : nil })
        }

        mutating func update(from previous: Set<Int>, to current: Set<Int>) {
            let now = Date().timeIntervalSince1970
            for number in previous.symmetricDifference(current) {
                let timestamp = max(now, abs(changes[number] ?? 0).nextUp)
                changes[number] = current.contains(number) ? timestamp : -timestamp
            }
        }

        mutating func merge(_ remote: Self) {
            changes.merge(remote.changes) { local, remote in
                if abs(local) == abs(remote) { return min(local, remote) }
                return abs(local) > abs(remote) ? local : remote
            }
        }
    }

    struct Bookmark: Codable, Equatable {
        var number: Int?
        var changedAt: Date = .distantPast

        mutating func update(to number: Int?) {
            // Stay ahead of a synced change made on a device with a faster clock.
            let next = Date(timeIntervalSinceReferenceDate: changedAt.timeIntervalSinceReferenceDate.nextUp)
            self = Self(number: number, changedAt: max(Date(), next))
        }
    }

    var read = Membership()
    var favorites = Membership()
    var bookmark = Bookmark()

    mutating func merge(_ remote: Self) {
        read.merge(remote.read)
        favorites.merge(remote.favorites)
        // Break ties deterministically, including bookmarks migrated from older builds.
        if remote.bookmark.changedAt > bookmark.changedAt ||
            (remote.bookmark.changedAt == bookmark.changedAt && (remote.bookmark.number ?? 0) > (bookmark.number ?? 0)) {
            bookmark = remote.bookmark
        }
    }

    static func decode(_ data: Data?) -> Self? {
        guard let data else { return nil }
        return try? PropertyListDecoder().decode(Self.self, from: data)
    }
}
