import CoreGraphics
import Foundation

typealias Request = DesktopFitRequest<Int>

let stock = Viewport(width: 345, height: 504, scale: nil)
var fork = stock
fork.fitDesktop = true
fork.scale = 1.5
var off = stock
off.fitDesktop = false

precondition(Request.update(nil, from: 1, viewport: stock, pairedHostOptIn: false) == nil)
precondition(Request.update(nil, from: 1, viewport: off, pairedHostOptIn: true) == nil)
let stockOwner = Request.update(nil, from: 1, viewport: stock, pairedHostOptIn: true)
precondition(stockOwner?.size == CGSize(width: 345, height: 504))
let owner = Request.update(nil, from: 1, viewport: fork, pairedHostOptIn: false)
precondition(owner == Request(owner: 1, size: CGSize(width: 230, height: 336)))
precondition(Request.update(owner, from: 2, viewport: off, pairedHostOptIn: false) == owner)
precondition(Request.update(owner, from: 2, viewport: stock, pairedHostOptIn: true) == owner)
precondition(Request.update(owner, from: 2, viewport: fork, pairedHostOptIn: false) == owner)
let rotated = Viewport(width: 504, height: 345, scale: 1.5, fitDesktop: true)
precondition(Request.update(owner, from: 1, viewport: rotated, pairedHostOptIn: false)?.size == CGSize(width: 336, height: 230))
precondition(Request.update(owner, from: 1, viewport: off, pairedHostOptIn: true) == nil)
print("Passed desktop-fit ownership, host opt-in, panel rotation and text-scale checks.")

let reason = "Using the existing display. The window could not be moved."
precondition(DesktopFitStatus(requested: false, desktopSelected: true, confirmed: true, note: reason) == .off)
precondition(DesktopFitStatus(requested: true, desktopSelected: true, confirmed: nil, note: nil) == .requested)
precondition(DesktopFitStatus(requested: true, desktopSelected: true, confirmed: false, note: nil) == .requested)
precondition(DesktopFitStatus(requested: true, desktopSelected: false, confirmed: true, note: nil) == .requested)
precondition(DesktopFitStatus(requested: true, desktopSelected: true, confirmed: true, note: nil) == .active)
precondition(DesktopFitStatus(requested: true, desktopSelected: true, confirmed: false, note: reason) == .fallback(reason))
print("Passed client fit status for ordinary, pending, confirmed, fallback, old-host and window streams.")

@MainActor
func verifyResizeDuringPreparation() async {
    let debounce = DesktopFitDebounce()
    await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
        // The long wait must be replaced before it enters preparation.
        debounce.schedule(after: .seconds(60)) { preconditionFailure("Superseded layout started") }
        debounce.schedule(after: .zero) {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                // The phone rotates while the first fit is awaiting WindowServer.
                debounce.schedule(after: .zero) {
                    resume.resume()
                }
            }
            precondition(!Task.isCancelled, "Replacing the debounce cancelled a live capture switch")
            finished.resume()
        }
    }
}
await verifyResizeDuringPreparation()

let sessionID = UUID()
let firstRequest = Request(owner: 1, size: CGSize(width: 935, height: 567))
let nextRequest = Request(owner: 1, size: CGSize(width: 385, height: 240))
let firstFit = DesktopFitPreparation(id: sessionID, request: firstRequest)
let nextFit = DesktopFitPreparation(id: sessionID, request: nextRequest)
let retry = DesktopFitPreparation(id: sessionID, request: firstRequest)
precondition(firstFit.failureAction(current: firstFit, requested: nextRequest) == .restore)
precondition(firstFit.failureAction(current: nextFit, requested: nextRequest) == .ignore)
precondition(firstFit.failureAction(current: retry, requested: firstRequest) == .ignore)
precondition(firstFit.failureAction(current: nil, requested: nil) == .ignore)
precondition(nextFit.failureAction(current: nextFit, requested: nextRequest) == .report)
print("Passed in-flight resize, stale failure, replacement ownership and current failure checks.")

precondition(nextFit.logicalSize(for: 1, requested: nextRequest) == nil)
nextFit.confirmCapture(size: CGSize(width: 960, height: 598))
let actualSize = DesktopFitLogicalSize(width: 960, height: 598)
precondition(nextFit.logicalSize(for: 1, requested: nextRequest) == actualSize)
precondition(nextFit.logicalSize(for: 2, requested: nextRequest) == nil)
precondition(nextFit.logicalSize(for: 1, requested: firstRequest) == nil)
precondition(nextFit.logicalSize(for: 1, requested: nil) == nil)
precondition(retry.logicalSize(for: 1, requested: firstRequest) == nil)
nextFit.confirmCapture(size: nil)
precondition(nextFit.logicalSize(for: 1, requested: nextRequest) == nil)
nextFit.confirmCapture(size: CGSize(width: 0, height: 598))
precondition(nextFit.logicalSize(for: 1, requested: nextRequest) == nil)

let oldSettings = Data(#"{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":1,"prioritizeSpeed":false,"virtualDisplay":false},"persistent":false,"virtualDisplayAvailable":true,"softwareEncoder":false,"desktopFitActive":true}"#.utf8)
var settings = try JSONDecoder().decode(HostSettingsState.self, from: oldSettings)
precondition(settings.desktopFitActive == true && settings.desktopFitLogicalSize == nil)
settings.desktopFitLogicalSize = actualSize
let fittedSettings = try JSONEncoder().encode(settings)
let decodedSettings = try JSONDecoder().decode(HostSettingsState.self, from: fittedSettings)
precondition(decodedSettings == settings)
print("Passed logical display size checks for capture, fallback, spectator, stale request, release and older host payloads.")

let macA = Data(repeating: 1, count: 32), macB = Data(repeating: 2, count: 32)
let resume = DesktopFitResume(requested: true, lostConnection: true, pairedMacKey: macA)
precondition(resume?.applies(automatic: true, pairedMacKey: macA) == true)
precondition(resume?.applies(automatic: false, pairedMacKey: macA) == false) // explicit new session
precondition(resume?.applies(automatic: true, pairedMacKey: macB) == false) // another Mac or a replaced key
precondition(resume?.applies(automatic: true, pairedMacKey: nil) == false) // pairing removed or unverified
precondition(DesktopFitResume(requested: false, lostConnection: true, pairedMacKey: macA) == nil)
precondition(DesktopFitResume(requested: true, lostConnection: false, pairedMacKey: macA) == nil)
precondition(DesktopFitResume(requested: true, lostConnection: true, pairedMacKey: nil) == nil)
print("Passed automatic desktop-fit resume and explicit-session, changed-key and removal resets.")
