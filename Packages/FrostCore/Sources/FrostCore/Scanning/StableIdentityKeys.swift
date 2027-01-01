import ApplicationServices
import Foundation

/// Keeps the identity keys of one app's icons the same while some of them are hidden or gone.
///
/// macOS 27 leaves a hidden icon out of its app's list, and the key of an icon without a name of its own is its place
/// in that list (`ItemIdentityKey`). So an icon keeps the key it had, recognized by its Accessibility element. That
/// element stays the same while another icon is hidden, but not when the app removes one: the next icon then takes over
/// its element. Where the order table can tell which icon it is (`OrderTableKeys`), that goes first.
struct StableIdentityKeys<Element> {
    private var known: [(element: Element, key: String)] = []
    private let isSame: (Element, Element) -> Bool

    init(isSame: @escaping (Element, Element) -> Bool) { self.isSame = isSame }

    /// - Parameters:
    ///   - derived: the keys derived from this list.
    ///   - byOrder: the keys the order table gives, where it can tell.
    ///   - isComplete: every icon is drawn, so one that is missing is gone.
    /// - Returns: each icon's key; nil for one that can't be told yet.
    mutating func keys(for elements: [Element], derived: [String], byOrder: [Int: String] = [:],
                       isComplete: Bool) -> [String?] {
        let isSame = isSame
        let isPresent = { (old: Element) in elements.contains { isSame($0, old) } }
        if isComplete { known.removeAll { !isPresent($0.element) } }
        let isMissingOne = known.contains { !isPresent($0.element) }
        let numbered = Set(known.compactMap { ItemIdentityKey.numberedBase(of: $0.key) })
        func base(_ key: String) -> String? {
            ItemIdentityKey.numberedBase(of: key) ?? (numbered.contains(key + "#") ? key + "#" : nil)
        }

        var result: [String?] = elements.indices.map { byOrder[$0] ?? (base(derived[$0]) == nil ? derived[$0] : nil) }
        var used = Set(result.compactMap { $0 })
        for index in elements.indices where result[index] == nil {
            guard let old = known.first(where: { isSame($0.element, elements[index]) })?.key,
                  ItemIdentityKey.numberedBase(of: old) == base(derived[index]), used.insert(old).inserted else { continue }
            result[index] = old
        }
        // A new icon whose key is a number gets a free one, but not while an icon that may have it is hidden.
        for index in elements.indices where result[index] == nil && !isMissingOne {
            guard let base = base(derived[index]) else { continue }
            let free = ([derived[index]] + (0...elements.count + used.count).map { "\(base)\($0)" })
                .first { ItemIdentityKey.numberedBase(of: $0) != nil && !used.contains($0) }
            if let free { used.insert(free) }
            result[index] = free
        }
        known.removeAll { old in used.contains(old.key) || isPresent(old.element) }
        for (element, key) in zip(elements, result) { if let key { known.append((element: element, key: key)) } }
        return result
    }
}

/// `StableIdentityKeys` of every running app, for reads on any thread.
final class StableIdentityKeysByProcess: @unchecked Sendable {
    static let shared = StableIdentityKeysByProcess()
    private let lock = NSLock()
    private var processes: [pid_t: StableIdentityKeys<AXUIElement>] = [:]

    func keys(pid: pid_t, for elements: [AXUIElement], derived: [String], byOrder: [Int: String] = [:],
              isComplete: Bool) -> [String?] {
        lock.withLock {
            processes[pid, default: StableIdentityKeys { CFEqual($0, $1) }]
                .keys(for: elements, derived: derived, byOrder: byOrder, isComplete: isComplete)
        }
    }

    func keepOnly(_ running: Set<pid_t>) {
        lock.withLock { processes = processes.filter { running.contains($0.key) } }
    }
}

/// Tells an app's icons without names apart by their place among the other icons: the bar is ordered by the numbers in
/// the order table, so an icon is the one whose number fits between those of its neighbours.
public struct OrderTableKeys: Sendable {
    /// The number of each icon whose entry is known: app -> key -> number.
    let numbers: [String: [String: Double]]
    /// Frost's own icons: where they are, and their numbers.
    let own: [Place]

    public struct Place: Sendable {
        let x: Double
        let number: Double
    }

    struct Icon {
        let bundleID: String
        let derivedKey: String
        let frame: CGRect
    }

    /// The keys of the icons that need it: those of an app that has fewer unnamed icons drawn than are known. By index.
    func keys(for icons: [Icon]) -> [Int: String] {
        func base(_ icon: Icon) -> String? { numberedBase(icon.derivedKey, in: icon.bundleID) }
        let drawn = icons.indices.filter { icons[$0].frame.width > 0 }
        let groups = Dictionary(grouping: drawn.filter { base(icons[$0]) != nil }) {
            [icons[$0].bundleID, base(icons[$0]) ?? ""]
        }
        func candidates(_ group: [String]) -> [String: Double] {
            (numbers[group[0]] ?? [:]).filter { ItemIdentityKey.numberedBase(of: $0.key) == group[1] }
        }
        let unclear = groups.filter { $0.value.count < candidates($0.key).count }
        let unclearIcons = Set(unclear.values.joined())
        let places = own + drawn.filter { !unclearIcons.contains($0) }.compactMap { index in
            numbers[icons[index].bundleID]?[icons[index].derivedKey].map { Place(x: icons[index].frame.midX, number: $0) }
        }
        var result: [Int: String] = [:]
        for (group, members) in unclear {
            var found: [Int: String] = [:]
            for index in members {
                // How many neighbours are on the wrong side. One may be: its number can be older than its place.
                let wrong = candidates(group).mapValues { number in
                    places.count { ($0.x > icons[index].frame.midX) != ($0.number < number) }
                }
                guard let least = wrong.values.min(), least <= 1 else { continue }
                let best = wrong.filter { $0.value == least }
                if best.count == 1, let key = best.first?.key { found[index] = key }
            }
            if Set(found.values).count == found.count { result.merge(found) { a, _ in a } }
        }
        return result
    }

    private func numberedBase(_ key: String, in bundleID: String) -> String? {
        if let base = ItemIdentityKey.numberedBase(of: key) { return base }
        // The only one of several icons with the same text has no number in its key.
        let base = key + "#"
        return numbers[bundleID]?.keys.contains { ItemIdentityKey.numberedBase(of: $0) == base } == true ? base : nil
    }
}
