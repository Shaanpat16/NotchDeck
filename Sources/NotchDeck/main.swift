import AppKit

// NotchDeck runs as a background agent: no Dock icon, no main window.
// Everything lives in the panel that floats under the notch, plus a
// menu bar item for control.
let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()
