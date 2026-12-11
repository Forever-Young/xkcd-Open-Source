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
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity).padding(9)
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
        view.minimumZoomScale = 1
        view.maximumZoomScale = 8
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
        view.zoomScale = 1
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
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        if zoomScale == minimumZoomScale {
            let scale = min((bounds.width - 24) / image.size.width,
                            (bounds.height - 24) / image.size.height, 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            if imageView.bounds.size != size {
                imageView.frame = CGRect(origin: .zero, size: size)
                contentSize = size
            }
        }
        centerImage()
    }

    func centerImage() {
        imageView.center = CGPoint(x: max(contentSize.width, bounds.width) / 2,
                                   y: max(contentSize.height, bounds.height) / 2)
    }
}
