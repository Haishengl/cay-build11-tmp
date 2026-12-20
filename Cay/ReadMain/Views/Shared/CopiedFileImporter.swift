import SwiftUI
import UniformTypeIdentifiers

/// Feather's picker flow: UIKit supplies a sandbox copy and the delegate forwards it immediately.
struct CopiedFilePicker: UIViewControllerRepresentable {
    var allowedContentTypes: [UTType]
    var allowsMultipleSelection: Bool = false
    var onDocumentsPicked: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDocumentsPicked: onDocumentsPicked)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = makeDocumentPicker()
        picker.delegate = context.coordinator
        return picker
    }

    func makeDocumentPicker() -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onDocumentsPicked: ([URL]) -> Void

        init(onDocumentsPicked: @escaping ([URL]) -> Void) {
            self.onDocumentsPicked = onDocumentsPicked
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDocumentsPicked(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDocumentsPicked([])
        }
    }
}

extension View {
    /// Deferred consumers retain the sandbox copy supplied by UIKit; no second copy is made.
    func copiedFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        allowsMultipleSelection: Bool,
        onSelection: @escaping (Result<[CopiedImportFile], Error>) -> Void
    ) -> some View {
        copiedFileImporter(
            isPresented: isPresented,
            allowedContentTypes: allowedContentTypes,
            allowsMultipleSelection: allowsMultipleSelection,
            onCompletion: { result in
                onSelection(result.map { $0.map { CopiedImportFile(pickerCopy: $0) } })
            }
        )
    }

    /// Read the UIKit copy directly inside the document picker delegate, as Feather does.
    func copiedFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        allowsMultipleSelection: Bool,
        onCompletion: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            CopiedFilePicker(
                allowedContentTypes: allowedContentTypes,
                allowsMultipleSelection: allowsMultipleSelection,
                onDocumentsPicked: { urls in
                    guard !urls.isEmpty else { return }
                    onCompletion(.success(urls))
                }
            )
            .ignoresSafeArea()
        }
    }

    func copiedFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        onCompletion: @escaping (Result<URL, Error>) -> Void
    ) -> some View {
        copiedFileImporter(
            isPresented: isPresented,
            allowedContentTypes: allowedContentTypes,
            allowsMultipleSelection: false,
            onCompletion: { result in
                onCompletion(result.flatMap { urls in
                    guard let url = urls.first else { return .failure(CocoaError(.fileReadUnknown)) }
                    return .success(url)
                })
            }
        )
    }
}
