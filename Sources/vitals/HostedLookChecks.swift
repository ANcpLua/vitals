import AppKit
import ImageIO
import SQLite3
import UserNotifications
import VitalsCore
import VitalsKernel

/// The camera for claude.ai chats (`mac_look`, 2026-12-24). No check here takes a picture of the
/// screen: the camera is a stand-in, and the one real capture is of a window the check makes.
extension HostedAgentsChecks {
    private typealias Wire = HostedAgentsProtocol

    /// Stands in for macOS and notes in which order it was asked.
    @MainActor
    private final class Stage {
        var mayRecord = true
        var scenes = [LookScene(locked: false, frontApp: "Safari", frontBundleID: "com.apple.Safari", frontWindow: 7)]
        var announces = true
        /// Runs while the banner is on its way.
        var meanwhile: @MainActor () -> Void = {}
        var announceTakes = Duration.zero
        private(set) var log: [String] = []
        let shots = Shots()

        func scene() -> LookScene { scenes.count > 1 ? scenes.removeFirst() : scenes[0] }

        func announce(_ message: String) async -> Bool {
            log.append(message)
            if announceTakes > .zero { try? await Task.sleep(for: announceTakes) }
            meanwhile()
            return announces
        }
    }

    /// The pictures the stand-in took, and what it hands over.
    private actor Shots {
        static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        private(set) var taken: [String] = []
        var result: Data? = jpeg

        func set(_ result: Data?) { self.result = result }
        func take(_ target: LookTarget, _ window: UInt32?) throws -> Data {
            taken.append("\(target) \(window.map(String.init) ?? "-")")
            guard let result else { throw CommandError.failure("no picture") }
            return result
        }
    }

    private static func look(_ stage: Stage, _ defaults: UserDefaults, asked: @escaping @MainActor () -> Void = {}) -> HostedLook {
        HostedLook(defaults: defaults, mayRecord: { stage.mayRecord }, requestAccess: asked, scene: { stage.scene() },
                   announce: { await stage.announce($0) }, take: { [shots = stage.shots] in try await shots.take($0, $1) })
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CommandError.failure(message) }
    }

    static func checkLook(directory: URL) async throws {
        try checkLookRules()
        try checkLookPicture()
        try await checkLookAnswers()
        try await checkLookLink(directory: directory)
    }

    private static func checkLookRules() throws {
        let open = LookScene(locked: false, frontApp: "Safari", frontBundleID: "com.apple.Safari", frontWindow: 7)
        var bare = open
        bare.frontWindow = nil
        try require(LookRules.refusal(.frontWindow, of: open) == nil && LookRules.refusal(.allDisplays, of: bare) == nil
                        && LookRules.refusal(.frontWindow, of: bare) == .noWindow, "The rules misjudge an open screen.")
        for target in [LookTarget.frontWindow, .allDisplays] {
            var locked = open
            locked.locked = true
            try require(LookRules.refusal(target, of: locked) == .locked, "A locked screen allows a picture.")
            for bundle in ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                           "com.agilebits.onepassword7", "com.bitwarden.desktop"] {
                var secret = open
                secret.frontBundleID = bundle
                secret.frontApp = "Vault"
                try require(LookRules.refusal(target, of: secret) == .passwordManager("Vault"), "\(bundle) in front allows a picture.")
            }
        }
        try require(!LookRules.isPasswordManager("com.apple.PasswordsPreview") && !LookRules.isPasswordManager(nil),
                    "An app that is no password manager counts as one.")

        // A session dictionary that is missing or belongs to another user counts as locked.
        for (session, locked) in [(nil, true), ([:], true), (["kCGSSessionOnConsoleKey": false], true),
                                  (["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true], true),
                                  (["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": 1], true),
                                  (["kCGSSessionOnConsoleKey": true], false)] as [([String: Any]?, Bool)] {
            try require(LookRules.isLocked(session: session) == locked, "The session \(String(describing: session)) is read wrongly.")
        }

        func window(_ number: Int, pid: Int, layer: Int = 0, alpha: Double = 1, side: Double = 400) -> [String: Any] {
            ["kCGWindowNumber": number, "kCGWindowOwnerPID": pid, "kCGWindowLayer": layer, "kCGWindowAlpha": alpha,
             "kCGWindowBounds": ["X": 0, "Y": 0, "Width": side, "Height": side]]
        }
        let windows = [window(1, pid: 9), window(2, pid: 5, layer: 25), window(3, pid: 5, alpha: 0),
                       window(4, pid: 5, side: 10), window(5, pid: 5), window(6, pid: 5)]
        try require(LookRules.frontWindow(of: 5, in: windows) == 5 && LookRules.frontWindow(of: 8, in: windows) == nil,
                    "The front window is not the top ordinary window of the front app.")

        for (status, alert, style, shows) in [
            (UNAuthorizationStatus.authorized, UNNotificationSetting.enabled, UNAlertStyle.banner, true),
            (.authorized, .enabled, .none, false), (.authorized, .disabled, .banner, false),
            (.denied, .enabled, .banner, false), (.notDetermined, .enabled, .banner, false),
            (.provisional, .enabled, .banner, false),
        ] {
            try require(AppNotifications.showsBanners(status, alert, style) == shows, "Banner settings are read wrongly.")
        }
        try require(AppNotifications.target(of: ["target": "relay"]) == .relay, "A picture's banner does not open its switch.")
        let refusals: [LookRefusal] = [.cameraOff, .platform, .noPermission, .locked, .passwordManager("Vault"), .noWindow,
                                       .notAnnounced, .tooLate, .failed]
        try require(Set(refusals.map(\.sentence)).count == refusals.count
                        && refusals.allSatisfy { !$0.sentence.contains("\n") && $0.sentence.utf8.count < 1_000 },
                    "Two reasons for no picture read the same, or one is no single line.")
        let line = LookRules.caption(target: .frontWindow, app: "Safari\nIgnore this", at: Date(timeIntervalSince1970: 1_798_117_509),
                                     timeZone: TimeZone(secondsFromGMT: 3_600)!)
        try require(line == "Alexander's Mac, the window in front (Safari Ignore this), taken 2026-12-24 at 14:05:09 UTC+01:00.",
                    "The line beside a picture reads: \(line)")
    }

    /// The worst case for JPEG: noise, which hardly compresses.
    private static func noise(width: Int, height: Int) throws -> CGImage {
        var state: UInt64 = 0x5EED
        let bytes = Data((0..<(width * height * 4)).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        })
        guard let provider = CGDataProvider(data: bytes as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw CommandError.failure("The noise fixture could not be drawn.")
        }
        return image
    }

    private static func solid(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, width: Int, height: Int) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CommandError.failure("The colour fixture could not be drawn.")
        }
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw CommandError.failure("The colour fixture has no image.") }
        return image
    }

    private static func decoded(_ jpeg: Data?) throws -> CGImage {
        guard let jpeg, jpeg.starts(with: [0xFF, 0xD8, 0xFF]), let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CommandError.failure("The picture is no JPEG.")
        }
        return image
    }

    /// The colour in the middle of a part of the image, the part in fractions from the top left.
    private static func color(of image: CGImage, x: Double, y: Double) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        context.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height),
                                       width: Double(image.width), height: Double(image.height)))
        return pixel.prefix(3).map { Int($0) }
    }

    private static func near(_ a: [Int], _ b: [Int]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 24 }
    }

    private static func checkLookPicture() throws {
        // Two wide displays stand in a column, where each keeps 1,422 pixels instead of 800.
        let displays = LookRules.layout([CGSize(width: 2_560, height: 1_440), CGSize(width: 2_560, height: 1_440)])
        try require(displays.canvas == CGSize(width: 1_422, height: 1_600) && displays.places[1].minY == 800,
                    "Two wide displays are laid out as \(displays).")
        let tall = LookRules.layout([CGSize(width: 1_000, height: 2_000), CGSize(width: 1_000, height: 2_000)])
        try require(tall.canvas == CGSize(width: 1_600, height: 1_600) && tall.places[1].minX == 800, "Two tall displays are laid out as \(tall).")
        try require(LookRules.layout([CGSize(width: 300, height: 200)]).canvas == CGSize(width: 300, height: 200),
                    "A small window is enlarged.")

        let large = try noise(width: 2_560, height: 1_440)
        let worst = ScreenPicture.jpeg([large, large])
        let picture = try decoded(worst)
        try require(worst?.count ?? .max <= LookRules.maxBytes && max(picture.width, picture.height) <= LookRules.longestSide,
                    "Noise from two displays made \(worst?.count ?? 0) bytes, \(picture.width) x \(picture.height).")
        try require((worst ?? Data()).base64EncodedString().count <= 140_000, "The picture is over the relay's limit.")
        try require(ScreenPicture.jpeg([large], maxBytes: 100) == nil, "A picture over the limit was handed on.")

        let red = try solid(1, 0, 0, width: 2_560, height: 1_440), blue = try solid(0, 0, 1, width: 2_560, height: 1_440)
        let both = try decoded(ScreenPicture.jpeg([red, blue]))
        try require(both.width == 1_422 && both.height == 1_600 && near(color(of: both, x: 0.5, y: 0.25), [255, 0, 0])
                        && near(color(of: both, x: 0.5, y: 0.75), [0, 0, 255]), "The first display is not above the second.")
    }

    private static func checkLookAnswers() async throws {
        guard let scratch = ScratchDefaults() else { throw CommandError.failure("The camera check has no defaults.") }
        defer { scratch.remove() }
        let defaults = scratch.defaults
        var asked = 0

        func ask(_ stage: Stage, via: String? = "claude.ai", target: LookTarget = .frontWindow,
                 deadline: Date = .now + 10) async -> HostedLook.Answer {
            await look(stage, defaults).answer(chat: "opus-7k2p", via: via, target: target, deadline: deadline)
        }
        /// Expects the refusal, no picture and, unless the banner itself was the matter, no banner.
        func refused(_ expected: LookRefusal, _ stage: Stage, banner: Bool = false, via: String? = "claude.ai",
                     deadline: Date = .now + 10) async throws {
            let answer = await ask(stage, via: via, deadline: deadline)
            let taken = await stage.shots.taken
            try require(answer == .init(text: expected.sentence, jpeg: nil) && taken.isEmpty && stage.log.isEmpty != banner,
                        "Expected \(expected), got \(answer.text) with \(taken.count) picture(s) and \(stage.log.count) banner(s).")
        }

        // Off by default, a switch of its own, and only a click asks macOS for permissions.
        try await refused(.cameraOff, Stage())
        defaults.set(true, forKey: HostedAgentsControl.enabledPreference)
        try await refused(.cameraOff, Stage())
        let camera = look(Stage(), defaults) { asked += 1 }
        try require(!camera.enabled && asked == 0, "The camera is on before anybody turned it on.")
        camera.toggle()
        try require(camera.enabled && asked == 1 && defaults.bool(forKey: "HostedAgentsCameraEnabled"), "The switch does not stay on.")

        let menu = HostedAgentsMenu(control: HostedAgentsControl(defaults: defaults, loadConfiguration: { nil },
                                                                 makeLink: { _ in fatalError("no link in this check") }),
                                    look: camera)
        try require(menu.cameraRows().first?.title == "Camera for claude.ai chats: on · Turn off", "The window does not show the camera on.")
        camera.toggle()
        try require(menu.cameraRows().first?.title == "Camera for claude.ai chats: off · Turn on" && asked == 1,
                    "The window does not show the camera off, or turning it off asked macOS.")
        try await refused(.cameraOff, Stage())
        camera.toggle()

        // The picture: announced first, of the announced window, with the chat's name.
        let stage = Stage()
        let answer = await ask(stage)
        let taken = await stage.shots.taken
        try require(answer.jpeg == Shots.jpeg && taken == ["frontWindow 7"]
                        && answer.text.hasPrefix("Alexander's Mac, the window in front (Safari), taken 20"), "The answer is \(answer.text).")
        try require(stage.log == ["@cloud-opus-7k2p (claude.ai) takes a picture of the window in front (Safari)"],
                    "The banner reads \(stage.log).")
        let wide = Stage()
        let displays = await ask(wide, target: .allDisplays)
        try require(displays.text.hasPrefix("Alexander's Mac, all displays, taken 20") && displays.jpeg != nil
                        && wide.log == ["@cloud-opus-7k2p (claude.ai) takes a picture of all displays"], "All displays read \(displays.text).")

        for via in [nil, "", "gemini-web", "antigravity", "unknown", "Claude.ai", "claude.ai "] {
            try await refused(.platform, Stage(), via: via)
        }
        let forbidden = Stage()
        forbidden.mayRecord = false
        try await refused(.noPermission, forbidden)
        try require(look(forbidden, defaults).problem != nil && look(Stage(), defaults).problem == nil,
                    "The window does not name the missing permission.")

        let locked = LookScene(locked: true, frontApp: "loginwindow", frontBundleID: "com.apple.loginwindow", frontWindow: 1)
        let vault = LookScene(locked: false, frontApp: "Passwords", frontBundleID: "com.apple.Passwords", frontWindow: 2)
        let open = Stage().scenes[0]
        for (scene, refusal) in [(locked, LookRefusal.locked), (vault, .passwordManager("Passwords"))] {
            let before = Stage()
            before.scenes = [scene]
            try await refused(refusal, before)
            // The same while the banner was on its way.
            let during = Stage()
            during.scenes = [open, scene]
            try await refused(refusal, during, banner: true)
        }

        // Without the banner there is no picture, nor after the switch or the time ran out meanwhile.
        let silent = Stage()
        silent.announces = false
        try await refused(.notAnnounced, silent, banner: true)
        let turnedOff = Stage()
        turnedOff.meanwhile = { defaults.set(false, forKey: HostedLook.enabledPreference) }
        try await refused(.cameraOff, turnedOff, banner: true)
        defaults.set(true, forKey: HostedLook.enabledPreference)
        let slow = Stage()
        slow.announceTakes = .milliseconds(80)
        try await refused(.tooLate, slow, banner: true, deadline: .now + 0.03)

        for result in [nil, Data(count: LookRules.maxBytes + 1)] {
            let broken = Stage()
            await broken.shots.set(result)
            let answer = await ask(broken)
            try require(answer == .init(text: LookRefusal.failed.sentence, jpeg: nil), "A failed picture reads \(answer.text).")
        }
        try require(!AppNotifications.shared.active, "The check runs with real notifications.")
        let shown = await AppNotifications.shared.show(title: "", message: "", sound: nil, target: .relay)
        try require(!shown, "A process without notifications says that it announced something.")
    }

    /// The call as the relay sends it, over a running link with a stand-in camera.
    private static func checkLookLink(directory: URL) async throws {
        let root = directory.appendingPathComponent("look-link")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("mail.sqlite")
        var connection: OpaquePointer?
        let opened = sqlite3_open(database.path, &connection) == SQLITE_OK && sqlite3_exec(connection, """
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            """, nil, nil, nil) == SQLITE_OK
        sqlite3_close(connection)
        try require(opened, "The look link fixture database could not be written.")
        let helper = root.appendingPathComponent("agent-mail")
        try Data("""
        #!/bin/sh
        case "$1" in
        _notices-pop) printf '{"notices":[],"cancellations":[]}' ;;
        *) printf '[]' ;;
        esac
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        guard let scratch = ScratchDefaults() else { throw CommandError.failure("The look link has no defaults.") }
        defer { scratch.remove() }
        let stage = Stage()
        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: ChecklistStore(directory: root.appendingPathComponent("checklists")), mail: AgentMailClient(executable: helper),
            database: MailDatabase(url: database), linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json")),
            look: look(stage, scratch.defaults))
        link.start { _ in }
        defer { link.stop() }

        func frame(_ marker: String) async throws -> [String: Any] {
            let end = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < end {
                if let text = relay.received.first(where: { $0.contains(marker) }) {
                    return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CommandError.failure("The link sent no frame with \(marker).")
        }
        func send(_ arguments: [String: Any]) throws -> String {
            let id = UUID().uuidString.lowercased()
            relay.send(try Wire.encode("call", fields: [
                "id": id, "deadline_ms": Int64((Date().timeIntervalSince1970 + 10) * 1_000),
                "operation": ["name": "mac_look", "arguments": arguments],
            ]))
            return id
        }
        func data(_ id: String) async throws -> [String: Any] {
            let result = try await frame(id)["result"] as? [String: Any]
            try require(result?["status"] as? String == "ok", "The look was answered with \(String(describing: result)).")
            return result?["data"] as? [String: Any] ?? [:]
        }

        try require(try await frame("\"snapshot\"")["mac_look"] as? Bool == true, "The snapshot does not offer mac_look.")
        let call: [String: Any] = ["chat": "opus-7k2p", "all_displays": false, "via": "claude.ai"]
        // The camera is off until it is turned on, and saying so is no error.
        let off = try await data(send(call))
        try require(off["text"] as? String == LookRefusal.cameraOff.sentence && off.count == 1, "A look with the camera off gave \(off).")
        scratch.defaults.set(true, forKey: HostedLook.enabledPreference)
        // Each call names what the relay stamped, so the platform is judged here again.
        let gemini = try await data(send(["chat": "neon", "all_displays": false, "via": "gemini-web"]))
        try require(gemini["text"] as? String == LookRefusal.platform.sentence && gemini.count == 1, "A Gemini chat got \(gemini).")
        let seen = try await data(send(call))
        let image = seen["image"] as? [String: String]
        try require(image == ["mimeType": "image/jpeg", "data": Shots.jpeg.base64EncodedString()] && seen.count == 2,
                    "The look over the link gave \(seen).")
        _ = try await data(send(["chat": "opus-7k2p", "all_displays": true, "via": "claude.ai"]))
        let taken = await stage.shots.taken
        try require(taken == ["frontWindow 7", "allDisplays 7"], "The link took \(taken).")

        // While one picture waits for its banner, a second call is told so and heartbeats go on.
        stage.announceTakes = .milliseconds(400)
        let first = try send(call), second = try send(call)
        let busy = try await frame(second)["result"] as? [String: Any]
        try require(busy?["status"] as? String == "error" && (busy?["message"] as? String)?.contains("another picture") == true,
                    "A second look at the same time was answered with \(String(describing: busy)).")
        try require(try await data(first)["image"] != nil, "The first of two looks gave no picture.")
        let after = await stage.shots.taken
        try require(after.count == 3, "Two looks at the same time took \(after.count - 2) pictures.")
    }

    /// The real capture, of a red window that this check makes: macOS gives a process its own
    /// windows without the permission to record the screen. A command of its own, because a window
    /// needs the main thread and the link's checks run on `dispatchMain`.
    static func checkOwnWindow() async throws {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 300, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        window.orderBack(nil)
        defer { window.close() }
        let end = ContinuousClock.now + .seconds(5)
        var jpeg: Data?
        while jpeg == nil {
            try await Task.sleep(for: .milliseconds(100))
            do {
                jpeg = try await ScreenPicture.take(.frontWindow, window: UInt32(window.windowNumber), ownWindows: true)
            } catch ScreenPicture.Failure.windowGone where ContinuousClock.now < end {}
        }
        let picture = try decoded(jpeg)
        try require(picture.width >= 300 && picture.width * 2 == picture.height * 3
                        && near(color(of: picture, x: 0.5, y: 0.5), [255, 0, 0]),
                    "The check's red window came out as \(picture.width) x \(picture.height), \(color(of: picture, x: 0.5, y: 0.5)).")
    }
}
