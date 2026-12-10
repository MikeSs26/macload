import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
if !arguments.isEmpty {
    exit(runCLI(arguments))
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MenuBarController()
controller.start()
app.run()
