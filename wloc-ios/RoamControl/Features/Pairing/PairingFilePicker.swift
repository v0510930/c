import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIDocumentPickerViewController(asCopy: true) 的 SwiftUI 包装。
/// asCopy=true 让 iOS 把文件复制进沙箱后再返回 URL，
/// 不需要手动管理 security-scoped resource 的生命周期。
struct PairingFilePicker: UIViewControllerRepresentable {
    let allowedTypes: [UTType]
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(
            forOpeningContentTypes: allowedTypes,
            asCopy: true
        )
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_: UIDocumentPickerViewController, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            urls.first.map(onPick)
        }
    }
}
