import UIKit
import SwiftUI

enum ReportPDF {
    /// Простой одностраничный PDF: заголовок + тело (как Android вложение к черновику).
    static func make(subject: String, body: String, filePrefix: String = "petrovich") -> URL? {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            (subject as NSString).draw(at: CGPoint(x: 36, y: 36), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 16),
            ])
            let rect = CGRect(x: 36, y: 70, width: page.width - 72, height: page.height - 106)
            (body as NSString).draw(in: rect, withAttributes: [
                .font: UIFont.systemFont(ofSize: 12),
            ])
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(filePrefix)-\(UUID().uuidString).pdf")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
