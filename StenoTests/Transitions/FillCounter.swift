import AppKit

/// Counts how many shapes a view fills when it is painted, by painting it into a PDF and reading that.
@MainActor
enum FillCounter {
    static func fills(in view: NSView) throws -> Int {
        let data = NSMutableData()
        var page = CGRect(origin: .zero, size: view.bounds.size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw NoPDF() }
        context.beginPDFPage(nil)
        // A view paints itself, or a layer of its own does it.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let ofViews = view.subviews.compactMap(\.layer)
        for layer in view.layer?.sublayers ?? [] where !ofViews.contains(where: { $0 === layer }) { layer.draw(in: context) }
        context.endPDFPage()
        context.closePDF()
        guard let provider = CGDataProvider(data: data), let page = CGPDFDocument(provider)?.page(at: 1),
              let table = CGPDFOperatorTableCreate() else { throw NoPDF() }
        for name in ["f", "f*", "F", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, name) { _, count in count?.assumingMemoryBound(to: Int.self).pointee += 1 }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        var count = 0
        let isRead = withUnsafeMutablePointer(to: &count) { pointer in
            let scanner = CGPDFScannerCreate(stream, table, pointer)
            defer { CGPDFScannerRelease(scanner) }
            return CGPDFScannerScan(scanner)
        }
        guard isRead else { throw NoPDF() }
        return count
    }

    struct NoPDF: Error {}
}
