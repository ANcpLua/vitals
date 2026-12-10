import AppKit
import VitalsCore
import VitalsKernel

/// Owns the assertions for the lifetime of the app, including while the menu is closed.
@MainActor
final class AwakeMenu: NSObject {
    nonisolated private static let modeKey = "awakeMode"

    /// The headless CLI has no application bundle domain when invoked through its symlink.
    nonisolated static var storedMode: AwakeMode {
        let defaults = UserDefaults(suiteName: "dev.ancplua.vitals") ?? .standard
        return AwakeMode(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .off
    }

    /// `defaults write dev.ancplua.vitals awakeBatteryFloor -int N`; 0 turns the
    /// rule off. Read on every decision, so a change needs no restart.
    nonisolated static var storedBatteryFloor: Int {
        let defaults = UserDefaults(suiteName: "dev.ancplua.vitals") ?? .standard
        guard let value = defaults.object(forKey: floorKey) as? Int else { return Awake.defaultBatteryFloor }
        return min(100, max(0, value))
    }

    nonisolated private static let floorKey = "awakeBatteryFloor"

    private var mode = storedMode
    private let assertions = AwakeAssertions()
    private var context = PowerSampler.context()
    private weak var menuItem: NSMenuItem?
    private weak var detailItem: NSMenuItem?
    /// Tells the menu that the launcher button's state changed.
    var onStatusChange: (@MainActor () -> Void)?
    private var lastStatus: LauncherStatus?
    private var windowRoot: NSMenuItem?
    private let window = WindowSlot()

    private var holding: Bool { assertions.holdsSystem || assertions.holdsDisplay || assertions.overridesLidSleep }

    var status: LauncherStatus {
        .awake(mode: mode, decision: Awake.decide(mode: mode, context: context, batteryFloor: Self.storedBatteryFloor),
               holding: holding, error: assertions.lastError)
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "awake") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "awake", name: "Stay awake", caption: "Stay awake", face: .symbol("moon.zzz.fill"),
                                 status: self.status) { [weak self] in
                self?.window.toggle {
                    MenuListPanel(title: "Stay awake", autosaveName: "VitalsAwakePanel", width: 560, height: 330,
                                  source: { [weak self] in self?.windowRoot?.submenu },
                                  visibilityChanged: { [weak self] visible in
                                      guard let self else { return }
                                      self.windowRoot = visible ? self.item() : nil
                                  })
                }
            }
        }
    }

    func apply(_ context: PowerContext) {
        self.context = context
        let decision = Awake.decide(mode: mode, context: context, batteryFloor: Self.storedBatteryFloor)
        assertions.apply(decision, lidClosesSleep: context.lidClosesSleep)
        if let menuItem { update(menuItem, decision: decision) }
        let status = status
        if status != lastStatus {
            lastStatus = status
            onStatusChange?()
        }
    }

    func release() {
        assertions.releaseAll()
    }

    func item() -> NSMenuItem {
        let item = NSMenuItem()
        let submenu = NSMenu()
        submenu.appearance = NSAppearance(named: .darkAqua)
        // What the row's tooltip said, as the first line of the window.
        let detail = NSMenuItem.label("")
        submenu.addItem(detail)
        detailItem = detail
        submenu.addItem(.separator())
        for availableMode in AwakeMode.allCases {
            let choice = NSMenuItem(title: availableMode.title, action: #selector(choose(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = availableMode.rawValue
            choice.state = availableMode == mode ? .on : .off
            choice.setTitle(availableMode.title, size: 12.5)
            submenu.addItem(choice)
        }
        submenu.addItem(.separator())
        submenu.addItem(.label("Lid and display modes prevent closed-lid sleep with an external display."))
        submenu.addItem(.label("Always prevents closed-lid sleep with or without a display."))
        submenu.addItem(.label("On battery the built-in screen may sleep, and at \(Self.storedBatteryFloor)% nothing is held."))
        submenu.addItem(.label("Use one lid-sleep controller at a time, Vitals or Clamshell.app."))
        item.submenu = submenu
        menuItem = item
        update(item, decision: Awake.decide(mode: mode, context: context, batteryFloor: Self.storedBatteryFloor))
        return item
    }

    private func update(_ item: NSMenuItem, decision: AwakeDecision) {
        let title = "Stay awake · \(mode == .off ? "off" : decision.reason)"
            + (assertions.lastError.map { " · \($0)" } ?? "")
        let color: NSColor = assertions.lastError != nil
            ? Palette.coral
            : decision.warning ? Palette.amber : holding ? Palette.mint : Palette.primary
        item.setTitle(title, color: color)
        item.state = holding ? .on : .off
        let held = "system \(assertions.holdsSystem ? "held" : "free") · display \(assertions.holdsDisplay ? "held" : "free") · lid-close sleep \(assertions.overridesLidSleep ? "off" : "on")"
        let detail = "\(Awake.describe(context)) · \(held)"
        item.toolTip = detail
        // The reason usually names the lid, the power and the displays already.
        detailItem?.setTitle(title.contains(Awake.describe(context)) ? "\(title) · \(held)" : "\(title) · \(detail)",
                             color: color, size: 12)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AwakeMode(rawValue: raw) else { return }
        self.mode = mode
        let defaults = UserDefaults(suiteName: "dev.ancplua.vitals") ?? .standard
        defaults.set(raw, forKey: Self.modeKey)
        for item in sender.menu?.items ?? [] {
            guard let value = item.representedObject as? String else { continue }
            item.state = value == raw ? .on : .off
        }
        apply(PowerSampler.context())
    }
}
