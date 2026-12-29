import SwiftUI
import VisionKit

/// Return one QR payload to the pairing service. Never follow a URL.
struct CodeScanner: UIViewControllerRepresentable {
    let complete: (String?) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(complete: complete) }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.invalidate()
    }

    final class Controller: UIViewController, DataScannerViewControllerDelegate {
        private let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
            isGuidanceEnabled: false, isHighlightingEnabled: true
        )
        private var complete: ((String?) -> Void)?

        init(complete: @escaping (String?) -> Void) {
            self.complete = complete
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            scanner.delegate = self
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard complete != nil else { return }
            do { try scanner.startScanning() } catch { finish(nil) }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            scanner.stopScanning()
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard UIApplication.shared.applicationState == .active, allItems.count == 1,
                  case .barcode(let barcode) = allItems.first, let code = barcode.payloadStringValue else { return }
            finish(code)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard case .barcode(let code) = item else { return }
            finish(code.payloadStringValue ?? "")
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }

        private func finish(_ value: String?) {
            let callback = complete
            invalidate()
            callback?(value)
        }

        func invalidate() {
            complete = nil
            scanner.delegate = nil
            scanner.stopScanning()
        }
    }
}
