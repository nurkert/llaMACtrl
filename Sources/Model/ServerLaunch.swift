//
//  ServerLaunch.swift
//  How llama-server is started: by the app as a child process, or by launchd as a daemon.
//
//  The daemon runs as the user, never as root. It starts ~/llm-local/server.sh,
//  which the app rewrites before every start, so changing the port or the binary
//  needs no admin password: only installing and removing the daemon does.
//  launchd keeps the server alive while ~/llm-local/server.enabled exists; the
//  app switches the server on and off by creating and deleting that file.
//

import Foundation

nonisolated enum ServerCommand {
    /// The arguments the router starts with, the same for both ways of running it.
    static func arguments(host: String, port: Int, keepsLog: Bool = ServerCommand.keepsLog,
                          keepsContexts: Bool = Contexts.isOn) -> [String] {
        ["--models-preset", Paths.presets.path, "--models-max", "1",
         "--host", host, "--port", String(port),
         "--api-key-file", Paths.keys.path,
         // Counters for the dashboard; they live in the server's memory only.
         "--metrics"] + (keepsLog ? [] : ["--log-disable"])
            // The router hands this on to every model it starts.
            + (keepsContexts ? ["--slot-save-path", Paths.contexts.path] : [])
    }

    static let keepsLogKey = "keepsServerLog"
    /// Off unless the user asks for it: the engine then writes nothing about requests anywhere.
    static var keepsLog: Bool { UserDefaults.standard.bool(forKey: keepsLogKey) }

    /// The script launchd runs. It records its pid (exec keeps it) and appends to the log (or discards the output),
    /// so the app finds and watches the daemon's server the same way as its own.
    static func script(binary: URL, arguments: [String], keepsLog: Bool = ServerCommand.keepsLog) -> String {
        """
        #!/bin/sh
        # Written by Llama Control before every start; changes made here are overwritten.
        exec >>\(keepsLog ? Shell.quote(Paths.log.path) : "/dev/null") 2>&1
        echo "$$" >\(Shell.quote(Paths.pid.path))
        exec \(([binary.path] + arguments).map(Shell.quote).joined(separator: " "))

        """
    }
}

nonisolated enum Shell {
    /// Single quotes keep every character literal; an embedded quote is closed, escaped and reopened.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}

/// A launchd daemon of this app: its label, its plist, and the admin commands that put it in place.
nonisolated struct LaunchDaemon: Equatable, Sendable {
    let label: String
    let properties: [String: PropertyValue]

    var plistURL: URL { URL(filePath: "/Library/LaunchDaemons/\(label).plist") }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    func plist() throws -> Data {
        var dictionary = properties.mapValues(\.object)
        dictionary["Label"] = label
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }

    /// Copies a prepared plist into place, owned by root, and loads it. An older copy is unloaded first.
    /// The plist travels inside the command itself. A file staged in a folder the user can write to
    /// could be swapped by any of the user's processes while the password dialog is open, and root
    /// would install whatever was there.
    func installCommand() throws -> String {
        let encoded = try plist().base64EncodedString()
        let target = Shell.quote(plistURL.path)
        return "/bin/launchctl bootout system/\(label) 2>/dev/null; "
            + "umask 022 && /bin/echo \(Shell.quote(encoded)) | /usr/bin/base64 -D -o \(target) && "
            + "/usr/sbin/chown root:wheel \(target) && /bin/chmod 644 \(target) && "
            + "/bin/launchctl bootstrap system \(target)"
    }

    var removeCommand: String {
        "/bin/launchctl bootout system/\(label) 2>/dev/null; /bin/rm -f \(Shell.quote(plistURL.path))"
    }
}

/// The plist values this app writes; plain enough to compare in tests.
nonisolated enum PropertyValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case array([PropertyValue])
    case dictionary([String: PropertyValue])

    var object: Any {
        switch self {
        case .string(let value): value
        case .int(let value): value
        case .bool(let value): value
        case .array(let values): values.map(\.object)
        case .dictionary(let values): values.mapValues(\.object)
        }
    }
}

nonisolated extension LaunchDaemon {
    static let serverLabel = "com.github.nurkert.llama-control.server"
    static let gpuLimitLabel = "com.github.nurkert.llama-control.gpu-limit"

    /// The server daemon. Interactive keeps macOS from treating it as background work
    /// and parking it on the efficiency cores.
    static func server(user: String = NSUserName()) -> LaunchDaemon {
        LaunchDaemon(label: serverLabel, properties: [
            "UserName": .string(user),
            "ProgramArguments": .array([.string("/bin/sh"), .string(Paths.serviceScript.path)]),
            "KeepAlive": .dictionary(["PathState": .dictionary([Paths.serviceFlag.path: .bool(true)])]),
            "ThrottleInterval": .int(10),
            "ProcessType": .string("Interactive"),
            "WorkingDirectory": .string(Paths.root.path),
            "EnvironmentVariables": .dictionary([
                "HOME": .string(Paths.home.path),
                "PATH": .string("/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"),
            ]),
        ])
    }

    /// Sets the GPU memory limit at every boot; the sysctl itself does not survive a restart.
    static func gpuLimit(megabytes: Int) -> LaunchDaemon {
        LaunchDaemon(label: gpuLimitLabel, properties: [
            "ProgramArguments": .array([.string("/usr/sbin/sysctl"), .string("iogpu.wired_limit_mb=\(megabytes)")]),
            "RunAtLoad": .bool(true),
        ])
    }
}

/// The one-time system changes for a Mac that serves models around the clock.
nonisolated enum ServerSetup {
    /// No system sleep, disks stay up, restart after a power failure, wake for network access.
    /// The display may still sleep: nobody looks at it.
    static let powerCommand = "/usr/bin/pmset -a sleep 0 disksleep 0 autorestart 1 womp 1"

    /// Every step must succeed: joined with ";" a failed step would hide behind the last one's success.
    static func command(gpuLimit megabytes: Int) throws -> String {
        try [
            "/usr/sbin/sysctl iogpu.wired_limit_mb=\(megabytes)",
            "{ \(LaunchDaemon.gpuLimit(megabytes: megabytes).installCommand()); }",
            powerCommand,
        ].joined(separator: " && ")
    }

    /// Back to the macOS default for the GPU limit. Power settings stay as they are.
    static var resetGPULimitCommand: String {
        LaunchDaemon.gpuLimit(megabytes: 0).removeCommand + "; /usr/sbin/sysctl iogpu.wired_limit_mb=0"
    }

    /// What is left for the GPU when macOS keeps about 5 GB for itself; never below its own default of three quarters.
    static func recommendedGPULimit(totalMemory: Int64) -> Int {
        let total = Int(totalMemory / 1_048_576)
        let limit = (total - 5 * 1024) / 512 * 512
        return max(limit, total * 3 / 4)
    }
}
