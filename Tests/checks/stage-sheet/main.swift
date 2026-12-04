import Foundation

var checks = 0
func expect(_ actual: @autoclosure () -> Bool, _ message: String) {
    guard actual() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
    checks += 1
}

typealias Window = StageSheetCapture.Window
let display = CGRect(x: -800, y: 0, width: 800, height: 830)
let parent = Window(id: 1, pid: 99, frame: CGRect(x: -652, y: 30, width: 366, height: 337))
let base = CGRect(x: 148, y: 30, width: 366, height: 336)
let frame = CGRect(x: -800, y: 68, width: 663, height: 261)
let sheet = Window(id: 2, pid: parent.pid, frame: frame)
let otherApp = Window(id: 3, pid: 100, frame: frame)
let sibling = Window(id: 4, pid: parent.pid, frame: frame.offsetBy(dx: 10, dy: 10))
let tied = Window(id: 5, pid: parent.pid, frame: frame)

func find(_ bounds: CGRect, _ windows: [Window]) -> Window? {
    StageSheetCapture.attachedWindow(to: parent, sheetFrame: bounds, on: display, among: windows)
}
expect(find(frame, [otherApp, sibling, sheet, parent]) == sheet, "real Page Setup AX and WindowServer bounds agree")
expect(find(frame, [otherApp, sibling, parent]) == nil, "another app and an unrelated window of the same app are ignored")
expect(find(frame, [sheet, tied, parent]) == nil, "ambiguous same-app rows are ignored")
expect(find(parent.frame, [parent]) == nil, "the parent cannot become its own sheet")
let outside = frame.offsetBy(dx: -2, dy: 0)
expect(find(outside, [Window(id: 6, pid: parent.pid, frame: outside)]) == nil, "a clipped or off-display sheet is ignored")

let standard = StageSheetCapture.crop(window: base, sheet: sheet, display: display, scale: 1)
expect(standard == CGRect(x: 0, y: 68, width: 664, height: 262), "Standard captures the entire Page Setup sheet")
let retina = StageSheetCapture.crop(window: base, sheet: sheet, display: display, scale: 2)
expect(retina == CGRect(x: 0, y: 68, width: 663, height: 261), "Retina captures the entire sheet at 1326 × 522 pixels")
let globalCrop = standard.offsetBy(dx: display.minX, dy: display.minY)
let point = CGPoint(x: -155, y: 312)
let x = Double((point.x - globalCrop.minX) / globalCrop.width)
let y = Double((point.y - globalCrop.minY) / globalCrop.height)
expect(!parent.frame.contains(point) && InputLanding.point(x: x, y: y, in: globalCrop, displayScale: 2) == point,
       "touch in the newly visible part of the sheet lands at the same global point")
expect(StageSheetCapture.crop(window: base, sheet: nil, display: display, scale: 1) == base, "dismissal restores the exact original crop")

let within = Window(id: 7, pid: parent.pid, frame: CGRect(x: -600, y: 68, width: 200, height: 260))
expect(StageSheetCapture.crop(window: base, sheet: within, display: display, scale: 1) == base, "an already visible sheet keeps the base crop")
let atRightEdge = Window(id: 8, pid: parent.pid, frame: CGRect(x: -663, y: 569, width: 663, height: 261))
let edgeCrop = StageSheetCapture.crop(window: base, sheet: atRightEdge, display: display, scale: 1)
expect(edgeCrop == CGRect(x: 136, y: 568, width: 664, height: 262), "padding at the display edge grows inward and keeps the sheet visible")

let inPlace = CGRect(x: 160, y: 112, width: 656, height: 422)
let pageSetup = CGRect(x: 157, y: 192, width: 663, height: 261)
let cancel = CGRect(x: 661, y: 408, width: 68, height: 26)
let ok = CGRect(x: 739, y: 408, width: 68, height: 26)
expect(!inPlace.contains(pageSetup) && inPlace.contains(cancel) && inPlace.contains(ok)
       && StageSheetCapture.fitsInPlace(pageSetup, in: inPlace),
       "real in-place Page Setup has a 3-point left and 4-point right border overhang, with Cancel and OK inside the capture")
expect(StageSheetCapture.fitsInPlace(pageSetup.insetBy(dx: 4, dy: 0), in: inPlace), "a fully contained in-place sheet is visible")
expect(!StageSheetCapture.fitsInPlace(pageSetup.offsetBy(dx: 1, dy: 0), in: inPlace), "a right overhang beyond four points is refused")
expect(!StageSheetCapture.fitsInPlace(pageSetup.offsetBy(dx: -2, dy: 0), in: inPlace), "a left overhang beyond four points is refused")
expect(!StageSheetCapture.fitsInPlace(pageSetup.offsetBy(dx: 0, dy: 82), in: inPlace), "the horizontal allowance does not admit a clipped bottom edge")
expect(!StageSheetCapture.fitsInPlace(CGRect(x: 157, y: 192, width: 2, height: 40), in: inPlace), "a sheet must overlap the physical capture")
expect(!StageSheetCapture.fitsInPlace(.infinite, in: inPlace) && !StageSheetCapture.fitsInPlace(.zero, in: inPlace), "invalid sheet frames are refused")

print("Stage sheet capture: \(checks) checks passed.")
