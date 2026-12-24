import AppKit

let arguments = CommandLine.arguments
if arguments.contains("--selftest") {
    exit(runSelfTest() ? 0 : 1)
} else if let i = arguments.firstIndex(of: "--image") {
    describeImages(arguments.dropFirst(i + 1))
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
