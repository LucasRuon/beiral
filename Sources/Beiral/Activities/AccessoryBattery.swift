import Foundation
import IOKit.ps

/// Headphone battery data from the same source as `pmset -g accps`. There is no public accessory API: the
/// IOKit function is resolved at runtime; if unavailable, the connection notice omits the battery level.
enum AccessoryBattery {
    struct Headset: Equatable {
        var name: String
        /// Left and right sides (AirPods), or the pair (standard headphones).
        var left: Int?
        var right: Int?
        var single: Int?
        var caseLevel: Int?

        /// The side that runs out first.
        var level: Int? { [left, right].compactMap { $0 }.min() ?? single }

        var summary: String {
            var parts: [String] = []
            if let l = left, let r = right, l != r {
                parts.append(String(localized: "L \(l)% R \(r)%"))
            } else if let v = level {
                parts.append("\(v)%")
            }
            if let c = caseLevel { parts.append(String(localized: "case \(c)%")) }
            return parts.joined(separator: " · ")
        }
    }

    private typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private static let copyByType: CopyByType? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let s = dlsym(h, "IOPSCopyPowerSourcesByType") else { return nil }
        return unsafeBitCast(s, to: CopyByType.self)
    }()
    private static let accessories: Int32 = 4

    static func headsets() -> [Headset] {
        guard let info = copyByType?(accessories)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return parse(list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
    }

    static func headset(named name: String) -> Headset? {
        headsets().first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    static func parse(_ sources: [[String: Any]]) -> [Headset] {
        func percent(_ d: [String: Any]) -> Int? {
            guard d["Is Present"] as? Bool ?? true, let now = d["Current Capacity"] as? Int,
                  let max = d["Max Capacity"] as? Int, max > 0 else { return nil }
            return min(Int((Double(now) / Double(max) * 100).rounded()), 100)
        }
        func category(_ d: [String: Any]) -> String { d["Accessory Category"] as? String ?? "" }
        // The case is a separate source, linked to the headphones by group.
        var cases: [String: Int] = [:]
        for d in sources where category(d) == "Audio Battery Case" {
            if let g = d["Group Identifier"] as? String { cases[g] = percent(d) }
        }
        return sources.compactMap { d in
            guard ["Headset", "Headphone", "Headphones"].contains(category(d)), let name = d["Name"] as? String else { return nil }
            var h = Headset(name: name, single: percent(d))
            for part in d["Combined Parts"] as? [[String: Any]] ?? [] {
                switch part["Part Identifier"] as? String {
                case "Left": h.left = percent(part)
                case "Right": h.right = percent(part)
                default: break
                }
            }
            // Only one earbud outside the case: the system sends its source alone, with the side on the item itself.
            switch d["Part Identifier"] as? String {
            case "Left" where h.left == nil && h.right == nil: h.left = h.single
            case "Right" where h.left == nil && h.right == nil: h.right = h.single
            default: break
            }
            h.caseLevel = (d["Group Identifier"] as? String).flatMap { cases[$0] }
            return h.level == nil ? nil : h
        }
    }
}
