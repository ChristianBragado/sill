import Foundation

/// Geometry for an Accessibility sheet attached to a streamed window.
enum StageSheetCapture {
    struct Window: Equatable {
        let id: UInt32
        let pid: Int32
        let frame: CGRect
    }

    /// TextEdit's Page Setup sheet can extend a few points beyond the sides of its parent while
    /// the in-place capture still shows the controls. Allow the measured horizontal allowance
    /// without treating a substantially wider or vertically clipped sheet as in frame.
    static func fitsInPlace(_ sheet: CGRect, in capture: CGRect) -> Bool {
        let horizontalAllowance: CGFloat = 4
        return valid(sheet) && valid(capture) && capture.intersects(sheet)
            && capture.insetBy(dx: -horizontalAllowance, dy: 0).contains(sheet)
    }

    static func attachedWindow(to parent: Window, sheetFrame: CGRect, on display: CGRect, among windows: [Window]) -> Window? {
        guard valid(sheetFrame), valid(parent.frame), valid(display), parent.frame.intersects(sheetFrame),
              display.contains(sheetFrame), display.contains(CGPoint(x: parent.frame.midX, y: parent.frame.midY)) else { return nil }
        let matches = windows.filter {
            $0.id != parent.id && $0.pid == parent.pid && valid($0.frame) && display.contains($0.frame)
                && abs($0.frame.minX - sheetFrame.minX) <= 2 && abs($0.frame.minY - sheetFrame.minY) <= 2
                && abs($0.frame.maxX - sheetFrame.maxX) <= 2 && abs($0.frame.maxY - sheetFrame.maxY) <= 2
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func crop(window: CGRect, sheet: Window?, display: CGRect, scale: CGFloat) -> CGRect {
        guard let sheet, valid(sheet.frame), valid(display), display.contains(sheet.frame), scale.isFinite, scale > 0 else { return window }
        let local = sheet.frame.offsetBy(dx: -display.minX, dy: -display.minY)
        guard !window.contains(local),
              let horizontal = pixelSpan(start: local.minX * scale, end: local.maxX * scale, limit: display.width * scale),
              let vertical = pixelSpan(start: local.minY * scale, end: local.maxY * scale, limit: display.height * scale) else { return window }
        return CGRect(x: horizontal.start / scale, y: vertical.start / scale,
                      width: horizontal.length / scale, height: vertical.length / scale)
    }

    /// Cover the complete modal and keep both encoded dimensions even. At an outer edge, grow
    /// toward the inside of the display, so the chosen crop always describes real pixels.
    private static func pixelSpan(start: CGFloat, end: CGFloat, limit: CGFloat) -> (start: CGFloat, length: CGFloat)? {
        let first = start.rounded(.down), end = end.rounded(.up), limit = limit.rounded(.down)
        guard first >= 0, end <= limit else { return nil }
        let length = end - first
        if length.truncatingRemainder(dividingBy: 2) == 0 { return (first, length) }
        if end < limit { return (first, length + 1) }
        if first > 0 { return (first - 1, length + 1) }
        return nil
    }

    private static func valid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
            && !rect.isEmpty && !rect.isNull
    }
}
