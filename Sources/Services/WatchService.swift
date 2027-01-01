//
//  WatchService.swift
//  Sets the watch service up as a login service, without admin rights.
//
//  The service is the command line tool running `watch`. It is copied out of the app so that it
//  stays where it is when the app moves or updates.
//

import Foundation

nonisolated enum WatchService {
    static let label = LoginAgent.prefix + "watch"
    static var plistURL: URL { Paths.loginAgents.appending(path: "\(label).plist") }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Scripts that used to keep a model in memory and to tell pi about the models; the watch service does both now.
    static let replaced = [LoginAgent.prefix + "keep-warm", LoginAgent.prefix + "pi-sync"]
    /// Whether one of them is still set up. While it is, it has the say over what it used to do.
    static func isReplacedAgentInstalled(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: Paths.loginAgents.appending(path: "\(LoginAgent.prefix)\(name).plist").path)
    }

    /// The tool inside the app, or the one a test names.
    static var bundledTool: URL? {
        if let path = ProcessInfo.processInfo.environment["LLAMA_CONTROL_TOOL"] { return URL(filePath: path) }
        return Bundle.main.url(forResource: "llamactl", withExtension: nil)
    }

    static func plist(tool: URL = Paths.tool, root: URL = Paths.root) throws -> Data {
        let properties: [String: Any] = [
            "Label": label,
            "ProgramArguments": [tool.path, "watch"],
            "KeepAlive": true,
            "RunAtLoad": true,
            "ThrottleInterval": 10,
            "ProcessType": "Background",
            "WorkingDirectory": root.path,
            "EnvironmentVariables": ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"],
            "StandardOutPath": "/dev/null",
            "StandardErrorPath": "/dev/null",
        ]
        return try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
    }

    static func install() throws {
        guard let source = bundledTool, FileManager.default.isExecutableFile(atPath: source.path) else {
            throw AppError.server("Dieser App fehlt das Programm llamactl. Mit Tools/build-app.sh gebaut liegt es bei.")
        }
        let files = FileManager.default
        try files.createDirectory(at: Paths.tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Copied beside the old one and swapped in: a running forwarder keeps its own copy open.
        let fresh = Paths.tool.deletingLastPathComponent().appending(path: ".llamactl.new")
        try? files.removeItem(at: fresh)
        try files.copyItem(at: source, to: fresh)
        _ = try files.replaceItemAt(Paths.tool, withItemAt: fresh)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Paths.tool.path)

        try files.createDirectory(at: Paths.loginAgents, withIntermediateDirectories: true)
        launchctl("bootout", "\(domain)/\(label)")
        try plist().write(to: plistURL, options: .atomic)
        replaced.forEach(retire)
        let result = launchctl("bootstrap", domain, plistURL.path)
        guard result.status == 0 else {
            throw AppError.server("launchd hat den Wachdienst nicht angenommen: \(result.output)")
        }
    }

    static func remove() {
        launchctl("bootout", "\(domain)/\(label)")
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// Stops an older login service and moves its file out of launchd's sight, into the history folder.
    private static func retire(_ old: String) {
        let plist = Paths.loginAgents.appending(path: "\(old).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }
        launchctl("bootout", "\(domain)/\(old)")
        try? FileManager.default.createDirectory(at: Paths.history, withIntermediateDirectories: true)
        let kept = Paths.history.appending(path: "\(old).plist")
        try? FileManager.default.removeItem(at: kept)
        try? FileManager.default.moveItem(at: plist, to: kept)
    }

    private static var domain: String { "gui/\(getuid())" }

    @discardableResult
    private static func launchctl(_ arguments: String...) -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (-1, "launchctl ließ sich nicht starten") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
