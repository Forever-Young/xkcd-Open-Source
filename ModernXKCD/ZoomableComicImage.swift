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

/// Loads one comic image, with progress and a retry when it fails.
struct ComicImage: View {
    let url: URL
    let onShow: () -> Void

    private struct Request: Hashable {
        let url: URL
        let attempt: Int
    }

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image {
                ZoomableComicImage(image: image)
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load the image", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try again") { attempt += 1 }
                }
            } else {
                ProgressView("Loading image…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // SwiftUI cancels the download when the reader leaves or moves to another comic.
        .task(id: Request(url: url, attempt: attempt)) {
            image = nil
            failed = false
            let loaded = try? await UIImage(data: ComicImageLoader.data(from: url))
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
            if loaded != nil { onShow() }
        }
    }
}

struct ZoomableComicImage: UIViewRepresentable {
    let image: UIImage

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
        guard view.imageView.image !== image else { return }
        view.resetLayout()
        view.imageView.image = image
        view.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ComicScrollView)?.imageView
        }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ComicScrollView)?.centerImage()
        }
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
        // Keep ordinary pages intact. Long strips start at the first panel, never enlarged past full size.
        let stripScale = min(paddedWidthScale, 1)
        let tall = image.size.height >= 2 * image.size.width && image.size.height * stripScale > bounds.height
        let relativeZoom = firstLayout ? 1 : oldScale / readingScale
        readingScale = tall ? stripScale : fit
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
