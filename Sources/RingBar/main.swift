import AppKit

// Resolve before starting AppKit or concurrent work. Foundation home URLs can be
// redirected by the process environment; account-scoped reads must use the OS record.
guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir,
      let path = String(validatingCString: directory), path.hasPrefix("/"), path != "/" else {
    FileHandle.standardError.write(Data("RingBar could not resolve the current account’s home directory.\n".utf8))
    exit(EXIT_FAILURE)
}
let options = LaunchOptions(arguments: CommandLine.arguments, home: URL(fileURLWithPath: path, isDirectory: true))

if options.usageSync.isCommand {
    Task { @MainActor in exit(await UsageCommand.run(options)) }
    dispatchMain()
}

if options.historyStats || options.scanHistoryOnce {
    Task { @MainActor in
        exit(await HistoryStats.run(options))
    }
    dispatchMain()
}

if options.bankedCheck {
    Task { @MainActor in
        exit(await BankedCheck.run(options))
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
