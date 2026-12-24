import AppKit
import ServiceManagement

let arguments = CommandLine.arguments
if arguments.contains("--selftest") {
    exit(runSelfTest() ? 0 : 1)
} else if let i = arguments.firstIndex(of: "--image") {
    describeImages(arguments.dropFirst(i + 1))
} else if arguments.contains("--journal") {
    print(JournalReport(Journal.read()).text)
} else if arguments.contains("--autostart") {
    // То же, что «Запускать при входе в систему» в меню.
    do { try SMAppService.mainApp.register() } catch { print("Не получилось:", error.localizedDescription) }
    let on = SMAppService.mainApp.status == .enabled
    print(on ? "Автозапуск включён" : "Автозапуск не включён, статус \(SMAppService.mainApp.status.rawValue)")
    exit(on ? 0 : 1)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
