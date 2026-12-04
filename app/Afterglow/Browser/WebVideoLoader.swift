import AVFoundation
import Foundation

/// Streams a web page's video to AVPlayer piece by piece, each piece fetched with the page as
/// referrer, its cookies and its user agent: the video servers of sites like TikTok refuse a
/// request without them ("You do not have permission"), and downloading the whole file first
/// took up to 17 s before the picture showed (phone round 10, 2026-12-04).
///
/// AVPlayer is given the video's address under a private scheme, so it asks this delegate
/// (AVAssetResourceLoaderDelegate, public AVFoundation API) for every byte range it needs.
final class WebVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "afterglow-video"
    /// The largest piece fetched for one request; AVPlayer asks again for the rest.
    private static let pieceBytes: Int64 = 1 << 20

    private static let queueName = "afterglow.web-video"
    let queue = DispatchQueue(label: WebVideoLoader.queueName)
    private let realURL: URL
    private let headers: [String: String]
    private let session: URLSession
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    init(realURL: URL, headers: [String: String]) {
        self.realURL = realURL
        self.headers = headers
        session = URLSession(configuration: .ephemeral)
        super.init()
    }

    deinit { session.invalidateAndCancel() }

    /// The address to hand AVURLAsset: the real one under the private scheme.
    var assetURL: URL? {
        var parts = URLComponents(url: realURL, resolvingAgainstBaseURL: false)
        parts?.scheme = Self.scheme
        return parts?.url
    }

    /// Carries a loading request into URLSession's completion (only touched on `queue`).
    private final class Pending: @unchecked Sendable {
        let request: AVAssetResourceLoadingRequest
        init(_ request: AVAssetResourceLoadingRequest) { self.request = request }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        var request = URLRequest(url: realURL)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let data = loadingRequest.dataRequest {
            let start = data.currentOffset != 0 ? data.currentOffset : data.requestedOffset
            let wanted = data.requestsAllDataToEndOfResource ? Self.pieceBytes : Int64(data.requestedLength) - (start - data.requestedOffset)
            let length = max(1, min(wanted, Self.pieceBytes))
            request.setValue("bytes=\(start)-\(start + length - 1)", forHTTPHeaderField: "Range")
        }
        let pending = Pending(loadingRequest)
        let key = ObjectIdentifier(loadingRequest)
        let task = session.dataTask(with: request) { [weak self] body, response, error in
            self?.queue.async {
                guard let self else { return }
                self.tasks[key] = nil
                let loading = pending.request
                guard !loading.isCancelled else { return }
                if let error {
                    loading.finishLoading(with: error)
                    return
                }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                guard status == 200 || status == 206 else {
                    log("[WebXR] The video's server answered \(status)")
                    loading.finishLoading(with: NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile))
                    return
                }
                if let info = loading.contentInformationRequest {
                    info.contentType = AVFileType.mp4.rawValue
                    info.isByteRangeAccessSupported = status == 206
                    // "Content-Range: bytes 0-1023/123456": the total after the slash.
                    if let range = http?.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last.flatMap({ Int64($0) }) {
                        info.contentLength = total
                    } else if let length = http?.expectedContentLength, length > 0 {
                        info.contentLength = length
                    }
                }
                if let body, let data = loading.dataRequest { data.respond(with: body) }
                loading.finishLoading()
            }
        }
        tasks[key] = task
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        tasks[key]?.cancel()
        tasks[key] = nil
    }
}
