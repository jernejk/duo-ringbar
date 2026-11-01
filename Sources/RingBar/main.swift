import AppKit

let options = LaunchOptions(arguments: CommandLine.arguments)

if options.dump {
    Task { @MainActor in
        await Dump.run(options)
        exit(0)
    }
    dispatchMain()
}

let app = NSApplication.shared
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
