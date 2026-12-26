import Foundation

/// Which open checklists belong together, from what every list already says about itself: the folder it was made
/// in, its title and who made it. Each group is a project and has its name, so the colour only repeats a word.
///
/// Measured on 31 open lists on 2026-12-26: 10 lay in a folder that only collects others (the home folder,
/// `RiderProjects`), and the wording of the items said nothing, since two lists of one project were hardly more
/// alike than two of different ones. So a collecting folder makes no group, and the items are not read.
public enum ChecklistGroups {
    public struct Group: Equatable, Sendable {
        /// The project's folder, as it is named on the Mac.
        public let name: String
        /// Which of the colours, 0 up to `shades`.
        public let shade: Int
    }

    public static let shades = 8

    /// The group of each list by its ID. A list that fits nowhere, fits two projects alike or would stand alone
    /// has none.
    /// - Parameter byHand: The project of each list that was moved to it, empty for none. It counts for that list
    ///   alone and changes nothing about the others.
    public static func of(_ lists: [ChecklistSummary], byHand: [String: String] = [:]) -> [String: Group] {
        let open = lists.filter { $0.finishedAt == nil }
        let folders = Dictionary(open.map { ($0.id, path($0.workspace)) }, uniquingKeysWith: { first, _ in first })
        let all = Set(folders.values)
        func collects(_ folder: [String]) -> Bool {
            folder.count < 3 || all.contains { $0.count > folder.count && $0.starts(with: folder) }
        }
        let homes = folders.compactMapValues { collects($0) ? nil : $0.last }
        let titles = Dictionary(open.map { ($0.id, words($0.title)) }, uniquingKeysWith: { first, _ in first })

        // A project with a single list is none, and its list may belong to one that its title names.
        var projects = Set(homes.values)
        var found: [String: String] = [:]
        while true {
            found = [:]
            for list in open {
                let named = projects.filter { contains(titles[list.id] ?? [], words($0)) }
                if let home = homes[list.id], projects.contains(home) {
                    found[list.id] = home
                } else if named.count == 1 {
                    found[list.id] = named.first
                }
            }
            let sizes = Dictionary(found.values.map { ($0, 1) }, uniquingKeysWith: +)
            let kept = projects.filter { sizes[$0, default: 0] > 1 }
            if kept == projects { break }
            projects = kept
        }

        // What is left goes to the project for which its maker made at least two lists and more than for any other.
        var made: [String: [String: Int]] = [:]
        for list in open {
            if let project = found[list.id], let maker = author(of: list) { made[maker, default: [:]][project, default: 0] += 1 }
        }
        for list in open where found[list.id] == nil {
            // A title that names two projects belongs to both, whoever made it.
            guard !projects.contains(where: { contains(titles[list.id] ?? [], words($0)) }), let maker = author(of: list),
                  let best = made[maker]?.max(by: { $0.value < $1.value }), best.value > 1,
                  made[maker]?.values.filter({ $0 == best.value }).count == 1 else { continue }
            found[list.id] = best.key
        }

        for list in open {
            if let name = byHand[list.id] { found[list.id] = name.isEmpty ? nil : name }
        }
        let shade = colours(of: Set(found.values))
        return found.mapValues { Group(name: $0, shade: shade[$0] ?? 0) }
    }

    /// A project keeps its colour while lists come and go. Only where two want the same one does the later in the
    /// alphabet take the next that is free.
    private static func colours(of projects: Set<String>) -> [String: Int] {
        var taken: Set<Int> = []
        var result: [String: Int] = [:]
        for project in projects.sorted() {
            let wanted = Int(project.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } % UInt32(shades))
            let shade = (0..<shades).map { (wanted + $0) % shades }.first { !taken.contains($0) } ?? wanted
            taken.insert(shade)
            result[project] = shade
        }
        return result
    }

    private static func author(of list: ChecklistSummary) -> String? {
        guard let maker = list.createdBy, !maker.human, maker.name != "cli" else { return nil }
        return maker.name
    }

    private static func path(_ workspace: String) -> [String] {
        workspace.split(separator: "/").map(String.init)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Whether the words stand in the title next to each other: `agents-relay` is not any `relay`.
    private static func contains(_ title: [String], _ name: [String]) -> Bool {
        guard !name.isEmpty, title.count >= name.count else { return false }
        return (0...(title.count - name.count)).contains { title[$0..<($0 + name.count)].elementsEqual(name) }
    }
}

extension WorkChecklist {
    /// Every item is ticked, and nobody has finished the list yet.
    public var allTicked: Bool { finishedAt == nil && !items.isEmpty && items.allSatisfy(\.done) }

    /// What is left to do, which is what a block says: `4 left`, `done`, or nothing for a list without items.
    public var leftText: String? {
        let left = items.lazy.filter { !$0.done }.count
        return items.isEmpty ? nil : left == 0 ? "done" : "\(left) left"
    }
}
