#if DEBUG
import SwiftUI
import TernKit

/// Debug-only demo setup used to take App Store screenshots (see tools/screenshots).
/// Never compiled into Release builds. Driven by the launch environment:
///
/// - `TERN_DEMO`: which screen to show: sidebar, terminal, split, keys, settings, editor, hostkey,
///   or `video` for the App Store preview (a typed session, then a second session split beside it),
///   or `import` for the host editor's Import Key sheet with a passphrase-protected key,
///   or `verbose` / `verbose-editor` / `verbose-fail` for a verbose-logged connection to Rebex's public test server
///   (`TERN_DEMO_REBEX_HOSTKEY` pre-trusts its host key line), `files` for the SFTP browser
///   on that server, or `host-advanced` for the host editor's keep-alive, jump host and forwards
/// - `TERN_DEMO_IMPORT`: path to a passphrase-protected key shown in the `import` sheet
/// - `TERN_DEMO_KEY`: path to an OpenSSH private key accepted by the demo server
/// - `TERN_DEMO_HOSTKEY`: the demo server's host key line, pre-trusted (except for `hostkey`)
/// - `TERN_DEMO_USER`, `TERN_DEMO_PORT`: login for the demo server (localhost)
/// - `TERN_DEMO_THEME`: optional theme id
@MainActor
enum DemoMode {
    static let env = ProcessInfo.processInfo.environment
    static var screen: String? { env["TERN_DEMO"] }
    /// Key used for demo connections, so the demo doesn't depend on the simulator keychain.
    static private(set) var keyPair: SSHKeyPair?

    private static let buildID = UUID(uuidString: "7E4A1C00-0000-4000-8000-000000000001")!
    private static let reviewID = UUID(uuidString: "7E4A1C00-0000-4000-8000-000000000002")!
    private static let piID = UUID(uuidString: "7E4A1C00-0000-4000-8000-000000000003")!

    static func seed(_ model: AppModel) {
        guard let screen else { return }
        let port = Int(env["TERN_DEMO_PORT"] ?? "") ?? 2222
        let user = env["TERN_DEMO_USER"] ?? "steve"
        if let path = env["TERN_DEMO_KEY"], let pem = try? String(contentsOfFile: path, encoding: .utf8) {
            keyPair = try? OpenSSHKeyFormat.parse(pem)
        }
        if let theme = env["TERN_DEMO_THEME"] { model.themeID = theme }

        if model.keys.isEmpty {
            if var k = keyPair {
                k.comment = "steve@macbook"
                model.addKey(k, name: "MacBook Ed25519")
            }
            if let k = try? SSHKeyPair.generate(.ecdsaP256, comment: "steve@ipad") {
                model.addKey(k, name: "iPad ECDSA P-256")
            }
            model.errorMessage = nil // a simulator keychain hiccup shouldn't spoil the shot
        }
        let keyID = model.keys.first?.id

        let now = Date()
        model.hosts.value = [
            HostProfile(id: buildID, name: "Build server", hostname: "localhost", port: port, username: user,
                        authMethod: .key, keyID: keyID, startupCommand: screen == "video" ? "demo-video" : "demo-welcome",
                        lastConnected: now),
            HostProfile(id: reviewID, name: "Code review", hostname: "localhost", port: port, username: user,
                        authMethod: .key, keyID: keyID, startupCommand: "demo-editor", themeID: nil,
                        lastConnected: now.addingTimeInterval(-60)),
            HostProfile(id: piID, name: "Raspberry Pi", hostname: "pi.local", username: "pi",
                        authMethod: .key, keyID: keyID, startupCommand: "tmux new -A -s main"),
            HostProfile(name: "Home NAS", hostname: "nas.home.arpa", port: 2222, username: "admin", authMethod: .password),
            HostProfile(name: "Tile server", hostname: "tiles.example.org", username: "steve", authMethod: .key, keyID: keyID),
            HostProfile(name: "Router", hostname: "192.168.1.1", username: "root", authMethod: .password),
        ]

        // Rebex's public SSH test server (demo / password, published by Rebex).
        let rebex = HostProfile(name: "Rebex test server", hostname: "test.rebex.net", username: "demo",
                                authMethod: .password, verboseLog: true)
        if screen.hasPrefix("verbose") || (screen.hasPrefix("files") && env["TERN_DEMO_REBEX_HOSTKEY"] != nil) {
            model.hosts.value.insert(rebex, at: 0)
            PasswordVault.set("password", for: rebex.id)
        }

        if screen == "hostkey" {
            model.knownHosts.value.forget(host: "localhost", port: port)
        } else if let line = env["TERN_DEMO_HOSTKEY"] {
            model.knownHosts.value.trust(host: "localhost", port: port, keyLine: line, replacingExisting: true)
        }

        let hosts = model.hosts.value
        switch screen {
        case "terminal", "hostkey":
            model.open(hosts[0])
        case "split":
            model.open(hosts[1])
            model.open(hosts[0])
            model.manualSplit = true
        case "sidebar":
            model.open(hosts[0])
            model.open(hosts[1])
            model.activeSessionID = nil
        case "video":
            model.open(hosts[0])
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) {
                model.manualSplit = true
                model.open(hosts[1], inPane: 1)
            }
        case "editor", "import":
            model.editingHost = hosts[2]
        case "verbose":
            if let line = env["TERN_DEMO_REBEX_HOSTKEY"] {
                model.knownHosts.value.trust(host: rebex.hostname, port: rebex.port, keyLine: line, replacingExisting: true)
            }
            model.open(rebex)
        case "verbose-editor":
            model.editingHost = rebex
        case "files", "files-open":
            // The local demo server when the screenshot script runs one, else Rebex's.
            if let line = env["TERN_DEMO_REBEX_HOSTKEY"] {
                model.knownHosts.value.trust(host: rebex.hostname, port: rebex.port, keyLine: line, replacingExisting: true)
                var quiet = rebex
                quiet.verboseLog = nil
                model.hosts.value[0] = quiet
                model.open(quiet)
            } else {
                model.open(hosts.first { $0.id == buildID } ?? hosts[0])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                if let session = model.activeSession { model.browseFiles(in: session) }
            }
        case "files-host":
            // Files straight from the host list, with no terminal session.
            model.browseFiles(on: hosts.first { $0.id == buildID } ?? hosts[0])
        case "host-advanced":
            var host = hosts[1]
            host.keepAliveSeconds = 60
            host.jumpHostID = hosts[2].id
            host.forwards = [PortForward(localPort: 8080, remotePort: 80),
                             PortForward(localPort: 15432, remoteHost: "db.internal", remotePort: 5432),
                             PortForward(localPort: 6379, remotePort: 6379)]
            model.editingHost = host
        case "verbose-fail":
            model.open(HostProfile(name: "Old router", hostname: "localhost", port: 1, username: "admin",
                                   authMethod: .password, verboseLog: true))
        default:
            break // keys / settings are presented by RootView
        }
        if (env["TERN_DEMO_KEYBOARD"] ?? "").isEmpty {
            let delays = screen == "video" ? [1.0, 2.0, 3.0, 5.0, 7.0, 14.3, 15.0, 16.0, 18.0, 22.2, 23.0] : [3.0, 5.0, 7.0]
            for delay in delays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        scene.windows.forEach { $0.endEditing(true) }
                    }
                }
            }
        }
    }

    static func present(showKeys: inout Bool, showSettings: inout Bool) {
        switch screen {
        case "keys": showKeys = true
        case "settings", "about", "acknowledgements": showSettings = true
        default: break
        }
    }
}
#endif
