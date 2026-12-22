import SwiftUI

private let ink = Color.black
private let paperBlue = Color(red: 0.61, green: 0.69, blue: 0.82)

/// One request to show a comic. A new identity resets the screen even for the same number.
private struct ComicRoute: Hashable {
    let number: Int
    private let id = UUID()

    init(_ number: Int) { self.number = number }
}

struct ComicLibraryView: View {
    @ObservedObject private var notifications = ComicNotifications.shared
    @EnvironmentObject private var library: ComicLibrary
    @State private var search = ""
    @State private var searchVisible = false
    @State private var filter: Filter = .all
    @State private var selected: ComicRoute?
    @State private var showSettings = false
    @State private var showNotificationOnboarding = false
    @State private var showJump = false
    @State private var showReadRange = false
    @State private var jumpText = ""
    @State private var visibleLimit = 120

    private enum Filter: String, CaseIterable { case all = "All comics", unread = "Unread", favorites = "Favorites" }

    private var displayed: [Comic] {
        library.sortedComics.filter { comic in
            (filter == .all || (filter == .unread && !library.read.contains(comic.num)) || (filter == .favorites && library.favorites.contains(comic.num))) &&
            (search.isEmpty || String(comic.num).contains(search) || comic.title.localizedCaseInsensitiveContains(search) || comic.alt.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { withAnimation { searchVisible.toggle() }; if !searchVisible { search = "" } } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 25, weight: .light)).frame(width: 44, height: 52)
                    }
                    Spacer(minLength: 0)
                    Text("xkcd: open source")
                        .font(.custom("xkcd-Regular", size: 24))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Divider()
                        Button("Random comic") { selected = library.randomNumber().map(ComicRoute.init) }
                            .disabled(library.latestNumber == 0)
                        Button("Jump to number") { showJump = true }
                        if let bookmark = library.bookmark { Button("Go to marked comic (#" + String(bookmark) + ")") { selected = ComicRoute(bookmark) } }
                        Button("Mark all comics as read") { library.markAllAsRead() }
                        Button("Change read status…") { showReadRange = true }
                        if library.canDownloadArchive {
                            Button("Download all comic metadata") { Task { await library.downloadArchive() } }
                                .disabled(library.isLoading)
                        }
                        Button("About") { showSettings = true }
                    } label: {
                        Image(systemName: "line.3.horizontal").font(.system(size: 25, weight: .medium)).frame(width: 44, height: 52)
                    }
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 8)
                .background(.white)
                if searchVisible {
                    TextField("Search title, alt text, or number", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .foregroundStyle(.black)
                        .tint(.black)
                        .colorScheme(.light)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                        .background(.white)
                }
                ScrollView {
                    VStack(spacing: 10) {
                        if let error = library.errorMessage {
                            Text(error).font(.footnote).foregroundStyle(.red).padding(8)
                        }
                        if library.isDownloadingArchive {
                            ProgressView("Downloading comic metadata…").padding(8)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 2), spacing: 9) {
                            ForEach(Array(displayed.prefix(visibleLimit))) { comic in
                                ComicTile(comic: comic, read: library.read.contains(comic.num), favorite: library.favorites.contains(comic.num),
                                          onOpen: { selected = ComicRoute(comic.num) }, onToggleRead: { library.toggleRead(comic.num) })
                            }
                        }
                        if displayed.count > visibleLimit {
                            Button("Show more loaded comics") { visibleLimit += 60 }
                                .frame(maxWidth: .infinity).padding(14)
                                .background(.white, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if filter == .all && search.isEmpty && library.hasMissingComics && !displayed.isEmpty {
                            Button { visibleLimit += 30; Task { await library.loadOlder() } } label: {
                                HStack { if library.isLoading { ProgressView() }; Text(library.isLoading ? "Loading…" : "Load older comics") }
                                    .frame(maxWidth: .infinity).padding(14).background(.white, in: RoundedRectangle(cornerRadius: 9))
                            }.disabled(library.isLoading)
                        }
                        if displayed.isEmpty && library.isLoading { ProgressView("Loading comics…").padding(40) }
                        if displayed.isEmpty && !library.isLoading { Text("No comics found").foregroundStyle(.secondary).padding(40) }
                    }.padding(8)
                }
                .background(paperBlue)
                .refreshable { await library.refresh() }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $selected) { route in ComicDetailView(number: route.number).id(route) }
            .onChange(of: notifications.openedComic, initial: true) { _, number in
                guard let number else { return }
                showSettings = false
                showReadRange = false
                selected = ComicRoute(number)
                notifications.openedComic = nil
            }
            .task(id: library.comics.isEmpty) {
                guard !library.comics.isEmpty else { return }
                if await notifications.shouldOfferOnboarding() {
                    showNotificationOnboarding = true
                }
            }
            .alert("Get new comic alerts?", isPresented: $showNotificationOnboarding) {
                Button("Enable alerts") { Task { await notifications.setEnabled(true) } }
                Button("Not now", role: .cancel) {}
            } message: {
                Text("Get an alert when a new xkcd comic is published. You can change this in About.")
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showReadRange) { ReadRangeView() }
            .alert("Jump to comic", isPresented: $showJump) {
                TextField("Number", text: $jumpText).keyboardType(.numberPad)
                Button("Open") { if let number = Int(jumpText), number > 0, number <= library.latestNumber { selected = ComicRoute(number) }; jumpText = "" }
                Button("Cancel", role: .cancel) { jumpText = "" }
            } message: { Text("Enter a number from 1 to " + String(library.latestNumber) + ".") }
        }
        .tint(ink)
        .preferredColorScheme(.light)
    }
}

struct ComicPreview: View {
    let image: Image

    var body: some View {
        PreviewLayout {
            image.resizable().scaledToFit()
            Label("Continues", systemImage: "arrow.down")
                .font(.caption2.weight(.medium))
                .padding(5)
                .background(.white, in: Capsule())
                .accessibilityHidden(true)
        }
        .clipped()
        .padding(9)
    }

    private struct PreviewLayout: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
            return CGSize(width: size.width, height: min(size.height, 1.5 * size.width))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let widthOnly = ProposedViewSize(width: bounds.width, height: nil)
            subviews[0].place(at: bounds.origin, proposal: widthOnly)
            let cropped = subviews[0].sizeThatFits(widthOnly).height > bounds.height + 0.5
            // Keep the indicator outside the clip when the whole comic fits.
            subviews[1].place(at: CGPoint(x: bounds.minX, y: cropped ? bounds.maxY : bounds.minY),
                              anchor: .bottomLeading, proposal: .unspecified)
        }
    }
}

private struct ComicTile: View {
    let comic: Comic
    let read: Bool
    let favorite: Bool
    let onOpen: () -> Void
    let onToggleRead: () -> Void
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: onOpen) {
                ZStack {
                    Color.white
                    ComicThumbnail(url: comic.imageURL)
                }
                .frame(maxWidth: .infinity, minHeight: 125, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Comic \(comic.num), \(comic.title)\(read ? ", read" : "")")
            if read { Color.white.opacity(0.38).allowsHitTesting(false) }
            Button(action: onToggleRead) {
                Text(String(comic.num))
                    .font(.custom("xkcd-Regular", size: 10))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(read ? Color.gray : paperBlue, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark comic \(comic.num) as \(read ? "unread" : "read")")
            .padding(4)
            if favorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.red)
                    .allowsHitTesting(false)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 125)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.black, lineWidth: 1.2).allowsHitTesting(false))
    }
}

struct ComicDetailView: View {
    @EnvironmentObject private var library: ComicLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var number: Int
    @State private var comic: Comic?
    @State private var showAlt = false
    @State private var isFetching = false

    init(number: Int) { _number = State(initialValue: number) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 26, weight: .light))
                        .frame(width: 56, height: 56)
                }
                Spacer(minLength: 0)
                Text((comic?.title ?? "#" + String(number)).uppercased())
                    .font(.custom("xkcd-Regular", size: 22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                if let comic {
                    ShareLink(item: comic.pageURL) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 25, weight: .light))
                            .frame(width: 56, height: 56)
                    }
                } else {
                    Color.clear.frame(width: 56, height: 56)
                }
            }
            .foregroundStyle(.black)
            .background(.white)
            Divider()

            ZStack {
                VStack(spacing: 0) {
                    Group {
                        if let comic {
                            if let url = comic.imageURL {
                                ComicImage(url: url) { library.read.insert(comic.num) }
                            } else {
                                Link("Open comic on xkcd.com", destination: comic.pageURL)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else if isFetching {
                            ProgressView("Loading comic #" + String(number))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ContentUnavailableView {
                                if library.isMissing(number) {
                                    Label("Comic #" + String(number) + " doesn’t exist", systemImage: "questionmark.square.dashed")
                                } else {
                                    Label("Comic unavailable", systemImage: "wifi.exclamationmark")
                                }
                            } actions: {
                                Link("Open on xkcd.com", destination: URL(string: "https://xkcd.com/\(number)/")!)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    controls
                }

                if showAlt, let comic {
                    Color.black.opacity(0.72)
                        .onTapGesture { showAlt = false }
                    VStack(spacing: 0) {
                        HStack(alignment: .top) {
                            Text("#" + String(comic.num) + "\n" + comic.date)
                                .font(.custom("xkcd-Regular", size: 19))
                                .foregroundStyle(.white)
                            Spacer()
                            Link(destination: URL(string: "https://www.explainxkcd.com/wiki/index.php/" + String(comic.num))!) {
                                Text("EXPLAIN")
                                    .font(.custom("xkcd-Regular", size: 17))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                    .background(paperBlue, in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white, lineWidth: 1))
                            }
                        }
                        Spacer()
                        Text(comic.alt.isEmpty ? "No alt text" : comic.alt)
                            .font(.custom("xkcd-Regular", size: 21))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(20)
                            .frame(maxWidth: .infinity)
                            .background(paperBlue, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white, lineWidth: 1.5))
                            .onTapGesture { showAlt = false }
                        Spacer()
                    }
                    .padding(16)
                }
            }
        }
        .background(.white)
        .foregroundStyle(.black)
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.light)
        .task(id: number) {
            let requested = number
            isFetching = true
            let loaded = await library.comic(number: requested)
            // A slow load must not replace the comic the reader has moved on to.
            guard !Task.isCancelled, requested == number else { return }
            comic = loaded
            // Comics with an image are marked read once it appears.
            if let loaded, loaded.imageURL == nil { library.read.insert(requested) }
            isFetching = false
        }
    }

    private var controls: some View {
        let previous = library.neighbor(of: number, step: -1)
        let next = library.neighbor(of: number, step: 1)
        return HStack(spacing: 0) {
            Button { show(previous) } label: { Image("prev").resizable().scaledToFit().frame(width: 30, height: 30) }
                .disabled(previous == nil).opacity(previous == nil ? 0.35 : 1)
            Spacer(minLength: 0)
            Button { library.bookmark = number } label: {
                Image(library.bookmark == number ? "bookmark" : "bookmark_off")
                    .resizable().scaledToFit().frame(width: 38, height: 38)
            }
            Spacer(minLength: 0)
            Button { library.toggleFavorite(number) } label: {
                Image(library.favorites.contains(number) ? "favorite" : "favorite_off")
                    .resizable().scaledToFit().frame(width: 38, height: 38)
            }
            Spacer(minLength: 0)
            Button { show(library.randomNumber()) } label: { Image("r4").resizable().scaledToFit().frame(width: 36, height: 36) }
            Spacer(minLength: 0)
            Button { showAlt.toggle() } label: { Text("ALT").font(.custom("xkcd-Regular", size: 21)) }
            Spacer(minLength: 0)
            Button { show(next) } label: { Image("next").resizable().scaledToFit().frame(width: 30, height: 30) }
                .disabled(next == nil).opacity(next == nil ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .frame(height: 70)
        .padding(.horizontal, 20)
        .background(.white)
    }

    private func show(_ target: Int?) {
        guard let target, target != number else { return }
        showAlt = false
        comic = nil
        number = target
    }
}

private struct ReadRangeView: View {
    @EnvironmentObject private var library: ComicLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var markRead = true
    @State private var fromText = "1"
    @State private var toText = ""

    private var range: (Int, Int)? {
        guard let first = Int(fromText), let last = Int(toText),
              first >= 1, first <= last, last <= library.latestNumber else { return nil }
        return (first, last)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Set comics to", selection: $markRead) {
                        Text("Read").tag(true)
                        Text("Unread").tag(false)
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Read status") }
                Section {
                    TextField("From", text: $fromText).keyboardType(.numberPad)
                    TextField("Through", text: $toText).keyboardType(.numberPad)
                } header: { Text("Comic numbers") } footer: {
                    Text("Available range: 1–\(library.latestNumber). Comic #404 does not exist.")
                }
                Section {
                    Button("Apply") {
                        guard let (first, last) = range else { return }
                        library.setReadStatus(markRead, from: first, through: last)
                        dismiss()
                    }
                    .disabled(range == nil)
                }
            }
            .navigationTitle("Change read status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .onAppear { if toText.isEmpty { toText = String(library.latestNumber) } }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.light)
    }
}

private struct SettingsView: View {
    @ObservedObject private var notifications = ComicNotifications.shared
    @EnvironmentObject private var library: ComicLibrary
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if notifications.isConfigured {
                    Section("New comics") {
                        Toggle("New comic alerts", isOn: Binding(
                            get: { notifications.enabled },
                            set: { enabled in Task { await notifications.setEnabled(enabled) } }
                        ))
                        if !notifications.status.isEmpty { Text(notifications.status).font(.footnote) }
                    }
                }
                Section("About") {
                    Link("xkcd.com", destination: URL(string: "https://xkcd.com")!)
                    Link("Comic license", destination: URL(string: "https://xkcd.com/license.html")!)
                    Link("Original reader by Michael Amaral", destination: URL(string: "https://github.com/mamaral/xkcd-Open-Source")!)
                    if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"),
                       let notice = try? String(contentsOf: url, encoding: .utf8) {
                        NavigationLink("Reader license") {
                            ScrollView { Text(notice).padding() }.navigationTitle("Reader license")
                        }
                    }
                    Text("Comics by Randall Munroe.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Settings").toolbar { Button("Done") { dismiss() } }
        }
    }
}
