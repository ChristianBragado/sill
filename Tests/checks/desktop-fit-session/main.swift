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
