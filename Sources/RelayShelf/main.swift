import AppKit

let application = NSApplication.shared
let arguments = CommandLine.arguments
let environment = ProcessInfo.processInfo.environment
let testOutputFromArguments: String? = {
    guard let testIndex = arguments.firstIndex(of: "--ui-self-test") else { return nil }
    return arguments.indices.contains(testIndex + 1)
        ? arguments[testIndex + 1]
        : FileManager.default.temporaryDirectory.appendingPathComponent("relayshelf-ui-self-test").path
}()
if let outputPath = environment["RELAYSHELF_UI_SELF_TEST_OUTPUT"] ?? testOutputFromArguments {
    let delegate = UISelfTestDelegate(outputDirectory: URL(fileURLWithPath: outputPath, isDirectory: true))
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        application.run()
    }
} else {
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        application.run()
    }
}
