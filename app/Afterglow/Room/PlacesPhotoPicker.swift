import PhotosUI
import UIKit

/// The system photo picker for Places (this fork): the user chooses their own pictures, up to 20
/// at a time, and they are copied into the app. The picker runs out of process, so it needs no
/// photo-library permission and sees only what the user taps.
@MainActor
final class PlacesPhotoPicker: NSObject, PHPickerViewControllerDelegate {
    static let shared = PlacesPhotoPicker()
    private var completion: (([URL]) -> Void)?

    func present(from presenter: UIViewController, completion: @escaping ([URL]) -> Void) {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 20
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        self.completion = completion
        (presenter.presentedViewController ?? presenter).present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in picker.dismiss(animated: true) }
        guard !results.isEmpty else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("places-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var copies: [URL] = []
        for (i, result) in results.enumerated() {
            group.enter()
            result.itemProvider.loadFileRepresentation(forTypeIdentifier: "public.image") { url, _ in
                defer { group.leave() }
                guard let url else { return }
                let copy = temp.appendingPathComponent("\(i)-" + url.lastPathComponent)
                if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
                    lock.lock(); copies.append(copy); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let urls = copies.sorted { $0.lastPathComponent < $1.lastPathComponent }
            Task { @MainActor in
                self.completion?(urls)
                self.completion = nil
                try? FileManager.default.removeItem(at: temp)
            }
        }
    }
}
