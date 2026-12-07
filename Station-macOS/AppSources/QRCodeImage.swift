import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// QR code images, made with CoreImage's built-in generator.
enum QRCodeImage {
    /// A QR code of `text`, `scale` pixels per module, with medium error correction (about 15 % of
    /// the code can be damaged). Nil if CoreImage can't make one (text too long).
    static func make(_ text: String, scale: CGFloat = 10) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else {
            return nil
        }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

/// A QR code on screen, sharp at any size (no smoothing between modules).
struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = QRCodeImage.make(text) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .accessibilityLabel("QR code")
        } else {
            Text("This QR code could not be drawn.")
                .foregroundStyle(.red)
        }
    }
}
