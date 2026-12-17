import SwiftUI
import VisionKit

/// Live camera scanning with VisionKit. Barcodes (UPC/EAN and GS1 DataMatrix) or label text.
/// Everything is processed on the device; only the extracted code or drug name is looked up.
struct ScannerView: View {
    enum Mode { case barcode, text }
    let mode: Mode
    let onBarcode: (String) -> Void
    let onText: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var collected = ""
    @State private var manual = ""

    private var supported: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if supported {
                    DataScannerRepresentable(mode: mode, onBarcode: { code in
                        Haptics.success()
                        onBarcode(code)
                        dismiss()
                    }, onText: { text in collected = text })
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    .overlay(alignment: .bottom) {
                        Text(mode == .barcode ? "Point at the barcode on the box or bottle" : "Hold steady over the pharmacy label")
                            .font(.wb(.subheadline, .semibold))
                            .padding(10)
                            .glassBackground(cornerRadius: 14)
                            .padding(12)
                    }
                    if mode == .text {
                        Button("Use this text") { onText(collected); dismiss() }
                            .buttonStyle(ChunkyButtonStyle.primary)
                            .disabled(collected.isEmpty)
                    }
                } else {
                    StatusBanner(kind: .info, text: "The camera scanner isn't available on this device. You can type the code or text instead.")
                    BorderedField(title: mode == .barcode ? "Barcode or NDC number" : "Label text", text: $manual,
                                  prompt: mode == .barcode ? "e.g. 0093-7180-56" : "Paste or type the label",
                                  keyboard: mode == .barcode ? .numbersAndPunctuation : .default, axis: mode == .barcode ? .horizontal : .vertical)
                    Button("Continue") {
                        if mode == .barcode { onBarcode(manual) } else { onText(manual) }
                        dismiss()
                    }
                    .buttonStyle(ChunkyButtonStyle.primary)
                    .disabled(manual.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                }
            }
            .padding(16)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(mode == .barcode ? "Scan barcode" : "Scan label")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    /// Extracts a GTIN from a GS1 DataMatrix payload, or returns digits as-is.
    static func normalizeBarcode(_ payload: String) -> String {
        let cleaned = payload.replacingOccurrences(of: "]d2", with: "").replacingOccurrences(of: "\u{1D}", with: "|")
        if cleaned.hasPrefix("01"), cleaned.count >= 16 {
            let gtin = cleaned.dropFirst(2).prefix(14)
            if gtin.allSatisfy(\.isNumber) { return String(gtin) }
        }
        return cleaned.filter { $0.isNumber || $0 == "-" }
    }
}

private struct DataScannerRepresentable: UIViewControllerRepresentable {
    let mode: ScannerView.Mode
    let onBarcode: (String) -> Void
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let types: Set<DataScannerViewController.RecognizedDataType> = mode == .barcode
            ? [.barcode(symbologies: [.upce, .ean13, .ean8, .code128, .dataMatrix, .itf14])]
            : [.text()]
        let vc = DataScannerViewController(recognizedDataTypes: types, qualityLevel: .accurate,
                                           recognizesMultipleItems: mode == .text, isHighFrameRateTrackingEnabled: false,
                                           isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: DataScannerRepresentable
        private var done = false
        init(parent: DataScannerRepresentable) { self.parent = parent }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            handle(allItems)
        }

        func dataScanner(_ scanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            handle(allItems)
        }

        private func handle(_ items: [RecognizedItem]) {
            switch parent.mode {
            case .barcode:
                guard !done else { return }
                for item in items {
                    if case .barcode(let code) = item, let value = code.payloadStringValue, !value.isEmpty {
                        done = true
                        parent.onBarcode(ScannerView.normalizeBarcode(value))
                        return
                    }
                }
            case .text:
                let text = items.compactMap { item -> String? in
                    if case .text(let t) = item { return t.transcript }
                    return nil
                }.joined(separator: "\n")
                parent.onText(text)
            }
        }
    }
}
