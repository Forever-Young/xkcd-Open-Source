import SwiftUI
import UIKit

enum ComicImageLoader {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            directory: nil
        )
        return URLSession(configuration: configuration)
    }()

    static func data(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

struct ComicThumbnail: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ComicPreview(image: Image(uiImage: image))
            } else if url == nil || failed {
                Image(systemName: "photo").frame(maxWidth: .infinity).frame(height: 150)
            } else {
                ProgressView().frame(maxWidth: .infinity).frame(height: 150)
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            guard let url else { return }
            do {
                let data = try await ComicImageLoader.data(from: url)
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct ZoomableComicImage: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ComicScrollView {
        let view = ComicScrollView()
        view.delegate = context.coordinator
        view.contentInsetAdjustmentBehavior = .never
        view.bouncesZoom = true
        view.backgroundColor = .white
        view.addSubview(view.imageView)
        return view
    }

    func updateUIView(_ view: ComicScrollView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        context.coordinator.task?.cancel()
        view.imageView.image = nil
        view.resetLayout()
        context.coordinator.task = Task { @MainActor [weak view] in
            do {
                let data = try await ComicImageLoader.data(from: url)
                guard !Task.isCancelled, let image = UIImage(data: data),
                      context.coordinator.loadedURL == url else { return }
                view?.imageView.image = image
                view?.setNeedsLayout()
            } catch { }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var loadedURL: URL?
        var task: Task<Void, Never>?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ComicScrollView)?.imageView
        }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ComicScrollView)?.centerImage()
        }
        deinit { task?.cancel() }
    }
}

final class ComicScrollView: UIScrollView {
    let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false

        let reset = UITapGestureRecognizer(target: self, action: #selector(resetReadingView))
        reset.numberOfTapsRequired = 2
        addGestureRecognizer(reset)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var viewport = CGSize.zero
    private var readingScale: CGFloat = 1

    private let margin: CGFloat = 12

    @objc func resetReadingView() {
        guard imageView.image != nil, viewport != .zero else { return }
        zoomScale = readingScale
        centerImage()
        contentOffset = CGPoint(x: 0, y: -contentInset.top)
    }

    func resetLayout() {
        contentInset = .zero
        viewport = .zero
        minimumZoomScale = 0.001
        maximumZoomScale = 8
        zoomScale = 1
        contentOffset = .zero
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image, bounds.width > 2 * margin, bounds.height > 2 * margin else { return }
        guard viewport != bounds.size else {
            centerImage()
            return
        }

        let firstLayout = viewport == .zero
        let oldScale = zoomScale
        let overview = !firstLayout && abs(oldScale - minimumZoomScale) < 0.0001
        let focus = imageView.convert(CGPoint(x: contentOffset.x + viewport.width / 2,
                                              y: contentOffset.y + viewport.height / 2), from: self)
        viewport = bounds.size
        if firstLayout {
            imageView.frame = CGRect(origin: .zero, size: image.size)
            contentSize = image.size
        }

        let widthScale = bounds.width / image.size.width
        let paddedWidthScale = (bounds.width - 2 * margin) / image.size.width
        let fit = min(paddedWidthScale, (bounds.height - 2 * margin) / image.size.height, 1)
        // Keep ordinary pages intact. Long strips start at the first panel.
        let tall = image.size.height >= 2 * image.size.width && image.size.height * paddedWidthScale > bounds.height
        let relativeZoom = firstLayout ? 1 : oldScale / readingScale
        readingScale = tall ? paddedWidthScale : fit
        contentInset = tall ? UIEdgeInsets(top: margin, left: 0, bottom: margin, right: 0) : .zero
        maximumZoomScale = 8 * widthScale
        minimumZoomScale = fit
        if firstLayout {
            resetReadingView()
            return
        }
        zoomScale = overview ? fit : min(maximumZoomScale, max(fit, readingScale * relativeZoom))
        centerImage()

        let point = imageView.convert(focus, to: self)
        contentOffset = CGPoint(
            x: max(0, min(point.x - bounds.width / 2, contentSize.width - bounds.width)),
            y: max(-contentInset.top, min(point.y - bounds.height / 2,
                                          contentSize.height - bounds.height + contentInset.bottom))
        )
    }

    func centerImage() {
        imageView.center = CGPoint(x: max(contentSize.width, bounds.width) / 2,
                                   y: max(contentSize.height, bounds.height) / 2)
    }
}
