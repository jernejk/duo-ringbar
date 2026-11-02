import AppKit

let options = LaunchOptions(arguments: CommandLine.arguments)

if options.bankedCheck {
    Task { @MainActor in
        await BankedCheck.run(options)
        exit(0)
    }
    dispatchMain()
}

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
