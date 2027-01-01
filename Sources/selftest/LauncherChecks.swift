import Foundation
import os
import VitalsCore
import VitalsKernel

// A launcher button replaces a text row, so its state must say what the row said: the tone picks
// the colour, the badge a count or a mark, the text the words. A wrong tone hides a problem behind
// a calm button, and a missing badge leaves colour as the only sign.

func runLauncherChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("launcher: \(message)") }
    }
    // The open menu ends before its screen does. The numbers are those of 2026-12-26: a screen of 1470
    // points and a menu of 926 that stood from 583 to 1509.
    expect(MenuFit.widthLimit(menuLeft: 583, menuRight: 1509, screenRight: 1470, drawn: 926, least: 388) == 881,
           "a menu past the screen's right edge was not told the width that fits from its left edge on")
    expect(MenuFit.widthLimit(menuLeft: 544, menuRight: 1470, screenRight: 1470, drawn: 926, least: 388) == nil
               && MenuFit.widthLimit(menuLeft: 544, menuRight: 1470.4, screenRight: 1470, drawn: 926, least: 388) == nil
               && MenuFit.widthLimit(menuLeft: 1043, menuRight: 1431, screenRight: 1470, drawn: 388, least: 388) == nil,
           "a menu that lies within its screen was made narrower")
    expect(MenuFit.widthLimit(menuLeft: 1300, menuRight: 1688, screenRight: 1470, drawn: 388, least: 388) == 388,
           "a menu was made narrower than its one column")
    // Since macOS 27.3 the window ends before the screen does, and the third column is cut off (2027-01-01).
    expect(MenuFit.widthLimit(menuLeft: 583, menuRight: 1465, screenRight: 1470, drawn: 926, least: 388) == 882,
           "a menu that macOS cut off at the screen's edge was not drawn narrower")
    expect(MenuFit.widest(screen: 1470) == 882, "the menu is drawn wider than macOS shows it")
    // A column goes while the menu is open. macOS leaves the window at 882 points, and the two columns need 674.
    expect(MenuFit.openWidth(wanted: 674, shown: 882, limit: 1446) == 882, "the open menu stands empty where a column was")
    expect(MenuFit.openWidth(wanted: 674, shown: 0, limit: 1446) == 674 && MenuFit.openWidth(wanted: 926, shown: 674, limit: 1446) == 926,
           "the menu opens wider than it needs, or has no room for a new column")
    expect(MenuFit.openWidth(wanted: 926, shown: 926, limit: 882) == 882, "the width that ran past the screen's edge came back")
    // The agents' columns leave room for the quotas (202), the Agents header (68) and Quit, on the built-in
    // display as on a large one.
    for screen in [923.0, 1121] {
        let board = MenuFit.boardLimit(screenHeight: screen, above: 270)
        expect(board + 270 + MenuFit.chrome == screen, "the agents' columns push Quit off a screen of \(screen) points")
    }
    expect(MenuFit.boardLimit(screenHeight: 300, above: 270) == MenuFit.leastBoard, "a low screen leaves no agent to see")
    // The locked menu stands where the menu stood, and as a whole on its screen.
    let screen = (left: 0.0, right: 1470.0, bottom: 0.0, top: 923.0)
    let there = MenuFit.corner(left: 300, top: 923, width: 674, height: 600, screen: screen)
    expect(there.x == 300 && there.y == 323, "the locked menu moved although it had room")
    let moved = MenuFit.corner(left: 1100, top: 950, width: 674, height: 600, screen: screen)
    expect(moved.x + 674 == 1470 - MenuFit.margin && moved.y == 323, "the locked menu ends past the screen's edge or under the menu bar")
    let locked790 = MenuFit.corner(left: 790, top: 923, width: 674, height: 600, screen: screen)
    expect(locked790.x == 790, "the menu jumps sideways when it is locked")
    let wide = MenuFit.corner(left: 20, top: 923, width: 1480, height: 940, screen: screen)
    expect(wide.x == 0 && wide.y == 0, "a locked menu larger than its screen does not begin on it")
    let unlocked = MenuLock(isLocked: false), locked = unlocked.toggled
    expect(locked.isLocked && locked.toggled == unlocked && locked.symbol != unlocked.symbol && locked.value != unlocked.value,
           "the menu's lock tells its two states by colour alone")
    expect(unlocked.toolTip.contains("⌘L") && !locked.toolTip.contains("⌘"),
           "the menu's lock does not name its key, or names it while the app in front has the keyboard")
    for tone in LauncherStatus.Tone.allCases where tone != .neutral {
        expect(tone.mark != nil, "the tone \(tone.rawValue) has no mark, so its colour would be the only sign")
    }
    expect(LauncherStatus(.neutral, "idle").badge == nil, "a neutral state got a badge")
    expect(LauncherStatus(.attention, "many", count: 120).badge == "99+" && LauncherStatus(.good, "none", count: 0).badge == "✓",
           "a count over 99 is not capped, or a count of zero replaced the mark")

    expect(LauncherStatus.checklists(open: 2) == LauncherStatus(.neutral, "2 open lists")
               && LauncherStatus.checklists(open: 1).text == "1 open list" && LauncherStatus.checklists(open: 2).badge == nil,
           "the checklists button says more than how many lists are open")
    expect(LauncherStatus.board(stuck: false).badge == nil && LauncherStatus.board(stuck: true).tone == .bad
               && LauncherStatus.board(stuck: true).badge == "!",
           "the button I have time counts, or hides that somebody is stuck")

    let present = KeyStatus(entry: KeyEntry(name: "one", storage: .reference("vault")), presence: .present,
                            authentication: [KeyAuthentication(label: "api", state: "valid", detail: "", checkedAt: "2026-01-01T00:00:00Z")])
    let missing = KeyStatus(entry: KeyEntry(name: "two", storage: .reference("vault")), presence: .missing)
    let stale = KeyStatus(entry: KeyEntry(name: "three", storage: .reference("vault")), presence: .present,
                          authentication: [KeyAuthentication(label: "api", state: "unknown", detail: "", checkedAt: "2026-01-01T00:00:00Z")])
    let keys = LauncherStatus.keys([present, missing, stale])
    expect(keys.tone == .attention && keys.badge == "2" && keys.text == Keys.summary([present, missing, stale]),
           "one missing key and one that needs attention read \(keys)")
    expect(LauncherStatus.keys([present]).tone == .good && LauncherStatus.keys([present]).badge == "✓", "a healthy register is not good")
    expect(LauncherStatus.keys([present], checking: true).text.hasSuffix(" · checking"), "a running check is not named")
    expect(LauncherStatus.keys([], registerError: "keys.json is not valid JSON").tone == .bad, "an unreadable register is not bad")
    expect(LauncherStatus.keys([], hasRegister: false).tone == .off, "a missing register is not off")

    expect(LauncherStatus.dotfiles(checks: 3, failed: 0, checking: false) == LauncherStatus(.good, "In sync"), "dotfiles in sync")
    expect(LauncherStatus.dotfiles(checks: 3, failed: 2, checking: false).badge == "2", "two failed dotfiles checks are not counted")
    expect(LauncherStatus.dotfiles(checks: 0, failed: 0, checking: true).text == "Checking", "a first dotfiles check is not named")

    let holding = AwakeDecision(holdSystem: true, holdDisplay: false, overrideLidSleep: true, reason: "holding · lid open", warning: false)
    let cannot = AwakeDecision(holdSystem: false, holdDisplay: false, overrideLidSleep: false, reason: "battery at 8%", warning: true)
    expect(LauncherStatus.awake(mode: .always, decision: holding, holding: true, error: nil) == LauncherStatus(.good, "holding · lid open"),
           "a held Mac is not on")
    expect(LauncherStatus.awake(mode: .off, decision: holding, holding: false, error: nil).tone == .off, "Stay awake off is not off")
    expect(LauncherStatus.awake(mode: .always, decision: cannot, holding: false, error: nil).tone == .attention,
           "a mode that cannot hold reads as off instead of a warning")
    expect(LauncherStatus.awake(mode: .always, decision: holding, holding: true, error: "IOKit refused").tone == .bad,
           "an assertion error is not bad")

    expect(LauncherStatus.system(pressure: .green, networkPerProcess: false).tone == .good
           && LauncherStatus.system(pressure: .yellow, networkPerProcess: true).tone == .attention
           && LauncherStatus.system(pressure: .red, networkPerProcess: true).tone == .bad, "memory pressure does not set the System tone")
    expect(LauncherStatus.system(pressure: .yellow, networkPerProcess: true).text.contains("network per process on")
           && LauncherStatus.system(pressure: .yellow, networkPerProcess: false).text.contains("network per process off"),
           "the System button hides the network switch's state")

    for link in LauncherStatus.RelayLink.allCases {
        expect(link.word.hasPrefix("RELAY "), "the relay pill for \(link) lost its word")
    }
    expect(LauncherStatus.relay(.connected, label: "Connected since 21:52") == LauncherStatus(.good, "Connected since 21:52")
           && LauncherStatus.relay(.off, label: "Off").tone == .off && LauncherStatus.relay(.connecting, label: "Connecting").tone == .attention
           && LauncherStatus.relay(.notSetUp, label: "Not set up").tone == .bad, "the relay link does not set the tone")

    let clipboard = ClipboardSummary(entries: 200, images: 30, limit: ClipboardLimit(stored: 200))
    let allowed = LauncherStatus.clipboard(clipboard, hotkey: "⌃⇧V", access: .allowed, error: nil)
    expect(allowed.tone == .neutral && !allowed.text.hasPrefix("Clipboard") && allowed.text.contains("⌃⇧V"),
           "an allowed clipboard reads \(allowed)")
    expect(LauncherStatus.clipboard(clipboard, hotkey: "⌃⇧V", access: .denied, error: nil).tone == .bad
           && LauncherStatus.clipboard(clipboard, hotkey: "⌃⇧V", access: .allowed, error: "disk full").tone == .bad,
           "a clipboard that loses copies is not bad")

    expect(LauncherStatus.servers(0, tools: 0, probing: false).tone == .off
           && LauncherStatus.servers(1, tools: 1, probing: true).text == "1 server · 1 tool · checking", "the MCP button counts wrongly")
    expect(LauncherStatus.transcripts(files: 0).tone == .off && LauncherStatus.transcripts(files: 23).text == "23 files",
           "the Transcripts button counts wrongly")
    expect(["relay", "placement", "keys", "dotfiles", "awake", "mcp", "hotkeys", "adapter.owners"].allSatisfy { LauncherPage(of: $0) == .second }
               && ["system", "checklists", "board", "clipboard", "messages", "transcripts", "x-clips", "sketch", "canaries", "adapter.disk"]
                   .allSatisfy { LauncherPage(of: $0) == .first },
           "a feature stands on the wrong page")
    let calm = LauncherStatus(.good, "fine"), off = LauncherStatus(.off, "off")
    let look = LauncherStatus(.attention, "2 missing", count: 2), broken = LauncherStatus(.bad, "unreadable")
    expect(LauncherStatus.page([("API keys", calm), ("Stay awake", off)]) == LauncherStatus(.neutral, "nothing there wants a look")
               && LauncherStatus.page([("API keys", calm)]).badge == nil,
           "the page button calls for a look at a page where nothing is wrong")
    expect(LauncherStatus.page([("API keys", look), ("Dotfiles", look)]) == LauncherStatus(.attention, "wants a look: API keys, Dotfiles")
               && LauncherStatus.page([("API keys", look)]).badge == "!",
           "the page button hides what wants a look, or shows a number beside the page's")
    expect(LauncherStatus.page([("API keys", look), ("Dotfiles", broken)])
               == LauncherStatus(.bad, "broken: Dotfiles · wants a look: API keys"),
           "the page button does not put what is broken first")
    print("ok    launcher: each button's tone, badge and words for checklists, keys, dotfiles, Stay awake, System, relay, clipboard, MCP and transcripts")
}

/// Agents write their files several times a second; the readings must not follow every write.
/// Three pieces of work asked for at once run one after the other, each gets its own result, and the next still runs later.
func runOneAtATimeChecks() async {
    let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, order: [Int]()))
    let queue = OneAtATime()
    @Sendable func work(_ number: Int) async -> Int {
        running.withLock { $0.now += 1; $0.most = max($0.most, $0.now); $0.order.append(number) }
        try? await Task.sleep(for: .milliseconds(20))
        running.withLock { $0.now -= 1 }
        return number * 10
    }
    let results = await withTaskGroup(of: Int.self) { group in
        for number in 1...3 { group.addTask { await queue.run { await work(number) } } }
        return await group.reduce(into: Set<Int>()) { $0.insert($1) }
    }
    let after = await queue.run { await work(4) }
    let seen = running.withLock { $0 }
    guard results == [10, 20, 30], after == 40, seen.most == 1, seen.order.count == 4 else {
        fail("one at a time: \(seen.most) ran at once, results \(results.sorted()) and \(after)")
    }
    print("ok    one at a time: the large programs never run side by side")
}

func runScanPaceChecks() {
    func expect(_ delay: Duration, menuOpen: Bool, since: Duration?, _ message: String) {
        let read = ScanPace.delay(pause: menuOpen ? ScanPace.menu : ScanPace.window, sinceLast: since)
        if read != delay { fail("scan pace: \(message): \(read), not \(delay)") }
    }
    expect(.milliseconds(200), menuOpen: false, since: nil, "the first reading waits")
    expect(.milliseconds(200), menuOpen: false, since: .seconds(60), "a change after a quiet minute waits")
    expect(.seconds(4), menuOpen: false, since: .seconds(1), "a window reads again too soon or too late")
    expect(.seconds(1), menuOpen: true, since: .seconds(1), "the open menu reads again too soon or too late")
    expect(.milliseconds(200), menuOpen: false, since: .milliseconds(4_900), "a burst at the end of the pause is split")
    guard ScanPace.delay(pause: ScanPace.window, sinceLast: .seconds(1), slowed: true) == .seconds(14),
          ScanPace.delay(pause: ScanPace.window, sinceLast: nil, slowed: true) == .milliseconds(200) else {
        fail("scan pace: a slowed Vitals does not keep three times the distance, or lets the first change wait")
    }
    guard ScanPace.hurried(sinceLast: nil) == .zero, ScanPace.hurried(sinceLast: .seconds(9)) == .zero,
          ScanPace.hurried(sinceLast: .milliseconds(500)) == .milliseconds(1_500) else {
        fail("scan pace: an agent that signed in waits for more than 2 s, or not at all right after a reading")
    }
    guard ScanPace.pause(menuOpenFor: nil) == ScanPace.window, ScanPace.pause(menuOpenFor: .seconds(19)) == ScanPace.menu,
          ScanPace.pause(menuOpenFor: .seconds(20)) == ScanPace.window else {
        fail("scan pace: a menu that is looked at reads as seldom as a window, or one left open as often as at first")
    }
    // agent-mail's database: read at once after a quiet second, and once a second while agents write all the time.
    func mail(_ since: Duration?) -> Duration { ScanPace.next(burst: .milliseconds(60), apart: ScanPace.mail, sinceLast: since) }
    guard mail(nil) == .milliseconds(60), mail(.seconds(5)) == .milliseconds(60), mail(.milliseconds(300)) == .milliseconds(700),
          mail(.milliseconds(990)) == .milliseconds(60) else {
        fail("scan pace: the mail database is read too often, or a change after a quiet second waits")
    }
    // Dotfiles and API keys: a menu opened every two minutes for an hour starts their programs once, a window has them fresh.
    var checkedAt: Duration?
    var checks = 0
    for opening in 0..<30 {
        let now = Duration.seconds(120 * opening)
        if ButtonCheckPace.isDue(.menu, sinceLast: checkedAt.map { now - $0 }, slowed: false) { checks += 1; checkedAt = now }
    }
    let reuse = ButtonCheckPace.Opened.window(reuse: .seconds(300))
    guard checks == 1, ButtonCheckPace.isDue(.menu, sinceLast: .seconds(3_600), slowed: false),
          !ButtonCheckPace.isDue(.menu, sinceLast: nil, slowed: true), !ButtonCheckPace.isDue(.menu, sinceLast: .seconds(9_000), slowed: true),
          ButtonCheckPace.isDue(reuse, sinceLast: nil, slowed: true), ButtonCheckPace.isDue(reuse, sinceLast: .seconds(300), slowed: true),
          !ButtonCheckPace.isDue(reuse, sinceLast: .seconds(299), slowed: false) else {
        fail("button checks: \(checks) in an hour of openings, or a slowed menu starts them, or a window does not")
    }
    // A change every 100 ms for a minute.
    var last: Duration?
    var next: Duration?
    var readings = 0
    for tick in 0..<600 {
        let now = Duration.milliseconds(100 * tick)
        if let due = next, now >= due { readings += 1; last = now; next = nil }
        if next == nil { next = now + ScanPace.delay(pause: ScanPace.window, sinceLast: last.map { now - $0 }) }
    }
    guard readings == 12 else { fail("scan pace: \(readings) readings in a busy minute, not 12") }
    print("ok    scan pace: a quiet window answers at once, a busy one reads every 5 s")
}

/// Every window has a key of its own, and none takes a letter that moves the selection in text or changes its place.
/// Other keys are taken only when nothing else has them.
func runWindowKeyChecks() {
    let standard = WindowKey.standard
    guard Set(standard.map(\.keys.code)).count == standard.count, Set(standard.map(\.keys.letter)).count == standard.count,
          Set(standard.map(\.feature)).count == standard.count else { fail("window keys: two windows share a key") }
    guard standard.allSatisfy({ !"ABEFNPYZ".contains($0.keys.letter) }) else { fail("window keys: a letter that text editing or a German keyboard needs") }
    guard standard.allSatisfy({ KeyCombination(typed: "ctrl+shift+\($0.keys.letter)") == $0.keys }) else { fail("window keys: a letter stands in another place when it is typed") }
    guard WindowKey.of("clipboard")?.sign == "⌃⇧V", WindowKey.of("dotfiles")?.keys.spoken == "Control Shift G", WindowKey.of("agents") == nil,
          WindowKey.of("messages")?.line == "⌃⇧M  Control Shift M       messages     Message agents" else {
        fail("window keys: \(standard.map(\.line))")
    }

    var keys = WindowKeys()
    func choose(_ typed: String?, _ feature: String) -> String? {
        keys.choose(typed.flatMap(KeyCombination.init(typed:)), for: feature) { $0.sign == "⌃⌘F" }
    }
    guard KeyCombination(typed: "alt+cmd+j")?.sign == "⌥⌘J", KeyCombination(typed: "hyper+j") == nil, KeyCombination(typed: "ctrl+z") == nil else {
        fail("window keys: typed keys are read wrong")
    }
    let refused = [choose("ctrl+shift+l", "messages"), choose("cmd+c", "messages"), choose("alt+shift+j", "messages"),
                   choose("ctrl+cmd+f", "messages"), choose("ctrl+alt+h", "messages"), choose("ctrl+alt+r", "messages"), choose("ctrl+shift+j", "nothing")]
    guard refused.allSatisfy({ $0 != nil }), refused[0] == "⌃⇧L opens Progress checklists already.", refused[3] == "macOS uses ⌃⌘F itself.",
          keys == WindowKeys() else { fail("window keys: keys that are taken were given away: \(refused)") }
    guard choose("ctrl+shift+j", "messages") == nil, keys.of("messages")?.sign == "⌃⇧J", choose("ctrl+shift+m", "clipboard") == nil,
          choose(nil, "messages") == "⌃⇧M opens Clipboard already.", WindowKeys(kept: keys.kept) == keys,
          LauncherStatus.hotkeys(keys, refused: []).text == "14 windows have a key · 2 changed" else { fail("window keys: a change is lost: \(keys)") }
    guard choose(nil, "clipboard") == nil, choose("ctrl+shift+m", "messages") == nil, keys.chosen.isEmpty, keys.kept == nil,
          WindowKeys(kept: Data("{".utf8)) == keys else { fail("window keys: the way back to the standard keeps something: \(keys)") }
    let free = keys.free { $0.sign == "⌃⌥⌘A" }
    guard free.first?.sign == "⌃⌥⌘0", !free.contains(where: { $0.sign == "⌃⌥⌘A" }), free.count == 33,
          LauncherStatus.hotkeys(keys, refused: ["Clipboard"]).tone == .attention else { fail("window keys: free are \(free.map(\.sign))") }
    print("ok    window keys: \(standard.count) windows, a key each; taken keys are refused, and changes come back")
}
