import SwiftUI
import UniformTypeIdentifiers
import QRRoundsCore

/// The checkpoint codes as a PDF to print: one A4 page per checkpoint, with its name, its ID and its
/// QR code. SwiftUI draws each page (ImageRenderer) into a PDF context (Core Graphics).
///
/// Print it from Preview. Every code in it is signed by the station; regenerating a checkpoint makes
/// its printed page useless, so print again after a regeneration.
@MainActor
enum CheckpointsPDF {
    /// A4, in points.
    static let pageSize = CGSize(width: 595, height: 842)

    struct Page {
        let checkpoint: Checkpoint
        let code: String
    }

    static func make(pages: [Page], stationFingerprint: String) -> Data? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            return nil
        }
        for page in pages {
            let view = CheckpointPageView(page: page, stationFingerprint: stationFingerprint)
                .frame(width: pageSize.width, height: pageSize.height)
            let renderer = ImageRenderer(content: view)
            context.beginPDFPage(nil)
            renderer.render { _, draw in
                draw(context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

/// One printed page.
private struct CheckpointPageView: View {
    let page: CheckpointsPDF.Page
    let stationFingerprint: String

    var body: some View {
        VStack(spacing: 24) {
            Text(page.checkpoint.name)
                .font(.system(size: 34, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Checkpoint \(page.checkpoint.id)")
                .font(.system(size: 18))
            QRCodeView(text: page.code)
                .frame(width: 380, height: 380)
            if let zone = page.checkpoint.zone {
                Text("Zone: \(Int(zone.radiusMeters)) m around the checkpoint (the phone's GPS is checked).")
                    .font(.system(size: 12))
            }
            Spacer()
            Text("QR Rounds. Station key fingerprint: \(stationFingerprint)")
                .font(.system(size: 10, design: .monospaced))
            Text("Scan with the QR Rounds Guard app only. A new code makes this page useless.")
                .font(.system(size: 10))
        }
        .padding(48)
        .foregroundStyle(.black)
        .background(.white)
    }
}

/// A file to save with SwiftUI's file exporter.
struct ExportedFile: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf, .json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
