import CoreImage.CIFilterBuiltins
import SwiftUI

/// First launch: where Churn is, then a code to approve from a phone.
struct ConnectView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(alignment: .center, spacing: 120) {
            VStack(alignment: .leading, spacing: 32) {
                Text("Churn").font(.system(size: 96, weight: .bold))
                switch model.phase {
                case let .pairing(code, approveURL):
                    PairingPanel(code: code, approveURL: approveURL)
                default:
                    Text("Enter the address you use for Churn in a browser.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    TextField("churn.example.ts.net", text: $model.address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { model.connect() }
                    Button("Continue") { model.connect() }
                        .disabled(model.address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let message = model.message {
                    Text(message).foregroundStyle(.red).font(.callout)
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            if case .pairing = model.phase, let qr = model.pairingQR {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 420, height: 420)
                    .padding(24)
                    .background(.white, in: .rect(cornerRadius: 24))
                    .accessibilityLabel("QR code that opens the approval page")
            }
        }
        .padding(.horizontal, 80)
        .padding(.vertical, 60)
    }
}

/// The code to approve, while the app waits for approval.
struct PairingPanel: View {
    @Environment(AppModel.self) private var model
    let code: String
    let approveURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            Text("Scan the code with your phone, or open Churn and approve this code:")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(code)
                .font(.system(size: 120, weight: .bold, design: .monospaced))
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            if let approveURL {
                Text(approveURL.absoluteString).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                ProgressView()
                Text("Waiting for approval…").foregroundStyle(.secondary)
            }
            Button("Cancel") { model.cancelPairing() }
        }
    }
}

enum QRCode {
    /// One context for the app: making a CIContext is expensive.
    private static let context = CIContext()

    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
