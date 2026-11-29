import Foundation

@MainActor
protocol HostedAgentsLinkControl: AnyObject {
    func start(onStatus: @escaping (Date?) -> Void)
    func stop()
}

@MainActor
final class HostedAgentsControl {
    static let enabledPreference = "HostedAgentsEnabled"

    enum State: Equatable {
        case off, connecting, connected(Date), notSetUp

        var label: String {
            switch self {
            case .off: return "Off"
            case .connecting: return "Connecting"
            case .connected(let date):
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "HH:mm"
                return "Connected since \(formatter.string(from: date))"
            case .notSetUp: return "Not set up"
            }
        }
    }

    private let defaults: UserDefaults
    private let loadConfiguration: () -> HostedAgentsConfiguration?
    private let makeLink: (HostedAgentsConfiguration) -> any HostedAgentsLinkControl
    private var link: (id: UUID, configuration: HostedAgentsConfiguration, client: any HostedAgentsLinkControl)?

    private(set) var state = State.off
    var onChange: (() -> Void)?
    var enabled: Bool { defaults.bool(forKey: Self.enabledPreference) }
    var title: String { "Hosted agents · \(state.label)" }

    convenience init() {
        let defaults = UserDefaults.standard
        self.init(defaults: defaults, loadConfiguration: {
            HostedAgentsConfiguration.load(endpoint: defaults.string(forKey: HostedAgentsConfiguration.urlPreference))
        }, makeLink: { HostedAgentsLink(configuration: $0) })
    }

    init(defaults: UserDefaults, loadConfiguration: @escaping () -> HostedAgentsConfiguration?,
         makeLink: @escaping (HostedAgentsConfiguration) -> any HostedAgentsLinkControl) {
        self.defaults = defaults
        self.loadConfiguration = loadConfiguration
        self.makeLink = makeLink
    }

    func refresh() {
        reconcile(loadConfiguration())
    }

    func toggle() {
        if enabled {
            defaults.set(false, forKey: Self.enabledPreference)
            stop()
            refresh()
        } else if let configuration = loadConfiguration() {
            defaults.set(true, forKey: Self.enabledPreference)
            reconcile(configuration)
        } else {
            setState(.notSetUp)
        }
    }

    func stop() {
        let previous = link
        link = nil
        previous?.client.stop()
    }

    private func reconcile(_ configuration: HostedAgentsConfiguration?) {
        guard let configuration else {
            stop()
            setState(.notSetUp)
            return
        }
        guard enabled else {
            stop()
            setState(.off)
            return
        }
        guard link?.configuration != configuration else { return }
        stop()
        let id = UUID()
        let client = makeLink(configuration)
        link = (id, configuration, client)
        setState(.connecting)
        client.start { [weak self] date in
            guard let self, self.link?.id == id else { return }
            self.setState(date.map(State.connected) ?? .connecting)
        }
    }

    private func setState(_ state: State) {
        guard self.state != state else { return }
        self.state = state
        onChange?()
    }
}
