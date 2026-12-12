import AppKit
import PlinthCEF
import PlinthModel

/// Keeps each page's native videos (NativeVideoLayer) in step with what the page script reports, and shows
/// them only while their page is on screen.
@MainActor
final class NativeVideoController {
    private var layers: [PageID: [Int: NativeVideoLayer]] = [:]
    private var frames: [PageID: [Int: NativeVideoFrame]] = [:]
    private var resumes: [PageID: [Int: NativeVideoResume]] = [:]
    private var shownCount = 0
    /// The page's browser, if it has one.
    var browser: (PageID) -> PCEFBrowser? = { _ in nil }
    /// The page is showing in a window right now.
    var isPageShown: (PageID) -> Bool = { _ in false }

    func handle(_ message: NativeVideoMessage, page: PageID) {
        switch message {
        case .reset:
            remove(page)
        case .gone(let id):
            layers[page]?.removeValue(forKey: id)?.close()
            frames[page]?.removeValue(forKey: id)
            resumes[page]?.removeValue(forKey: id)
        case .video(let frame):
            if let existing = layers[page]?[frame.id], existing.url != frame.url {
                existing.close()
                layers[page]?[frame.id] = nil
            }
            frames[page, default: [:]][frame.id] = frame
            place(frame, page: page)
            trim()
        }
    }

    /// Re-places every video, after pages were shown, hidden or moved.
    func refreshAll() {
        for (page, byID) in frames {
            for frame in byID.values { place(frame, page: page) }
        }
        trim()
    }

    var debugState: String {
        layers.values.flatMap(\.values).map(\.debugState).joined(separator: " | ")
    }

    func remove(_ page: PageID) {
        layers.removeValue(forKey: page)?.values.forEach { $0.close() }
        frames.removeValue(forKey: page)
        resumes.removeValue(forKey: page)
    }

    private func make(_ frame: NativeVideoFrame, page: PageID) -> NativeVideoLayer {
        let layer = NativeVideoLayer(frame: frame, resume: resumes[page]?.removeValue(forKey: frame.id))
        layer.onScroll = { [weak self] point, dx, dy in
            self?.browser(page)?.sendScroll(at: point, deltaX: dx, deltaY: dy)
        }
        shownCount += 1
        layer.lastShown = shownCount
        layers[page, default: [:]][frame.id] = layer
        return layer
    }

    private func place(_ frame: NativeVideoFrame, page: PageID) {
        var layer = layers[page]?[frame.id]
        // A player is made only for a video on screen or about to be: it starts loading at once.
        if layer == nil, isPageShown(page), !frame.hidden, !frame.away, frame.isNear { layer = make(frame, page: page) }
        guard let layer else { return }
        guard let host = browser(page)?.hostWindow else { layer.hide(); return }
        layer.update(frame, host: host, pageVisible: isPageShown(page))
        if layer.isShown {
            shownCount += 1
            layer.lastShown = shownCount
        }
    }

    private func trim() {
        let idle = layers.flatMap { page, byID in
            byID.filter(\.value.isIdle).map { (key: (page: page, id: $0.key), lastShown: $0.value.lastShown) }
        }
        for (page, id) in NativeVideoBudget.release(idle) {
            guard let layer = layers[page]?.removeValue(forKey: id) else { continue }
            resumes[page, default: [:]][id] = layer.resume
            layer.close()
        }
    }
}
