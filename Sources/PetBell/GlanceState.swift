import AppKit
import PetBellCore

extension Notice {
    func isGlanceCompletion(now: Date) -> Bool {
        let age = now.timeIntervalSince(at)
        return !opened && row.phase == .completed && age >= 0 && age < 3600
    }
}

struct GlanceSnapshot {
    let live: [Row]
    let done: [Notice]
    init(active: [Row], recent: [Notice], enabled: Set<Source>, now: Date) {
        live = active.filter { $0.phase.active && enabled.contains($0.source) }.sorted {
            if $0.phase != $1.phase { return $0.phase == .waiting }
            return $0.at == $1.at ? $0.serial > $1.serial : $0.at > $1.at
        }
        done = recent.filter { enabled.contains($0.row.source) && $0.isGlanceCompletion(now: now) }
            .sorted { $0.at > $1.at }
    }
    var empty: Bool { live.isEmpty && done.isEmpty }
}

extension PetModel {
    func glance(now: Date = Date()) -> GlanceSnapshot {
        GlanceSnapshot(active: running, recent: recent + glanceOverflow, enabled: enabled, now: now)
    }

    // Opening the whole activity page clears the menu badge, never these per-notice visit flags.
    func markOpened(_ id: UUID) {
        if let i = recent.firstIndex(where: { $0.id == id }) {
            guard !recent[i].opened || unread.contains(id) else { return }
            recent[i].opened = true
            unread.remove(id)
            persistHistory()
        } else {
            guard let i = glanceOverflow.firstIndex(where: { $0.id == id }) else { return }
            glanceOverflow.remove(at: i)
        }
        layout?()
    }

    func limitHistory(now: Date = Date()) {
        guard recent.count > HistoryStore.capacity else { return }
        let extra = recent.dropFirst(HistoryStore.capacity)
        // A burst of unrelated activity must not evict an unvisited completion during its hour.
        // Only the regular bounded, redacted history is written to disk.
        glanceOverflow.append(contentsOf: extra.filter { $0.isGlanceCompletion(now: now) })
        for note in extra { unread.remove(note.id) }
        recent.removeLast(recent.count - HistoryStore.capacity)
    }

    func forgetDesignBaseline(now: Date = Date()) {
        designCutoff = now
        if !preview { defaults.set(now.timeIntervalSince1970, forKey: "designHistoryClearedAt") }
    }

    /// Restore a short, silent baseline without replaying notifications or storing project titles.
    /// A saved notice keeps its own ID, click state and timestamp even after relaunch.
    func restoreDesignCompletions(_ signals: [Signal], now: Date = Date()) {
        guard remember, enabled.contains(.openDesign) else { return }
        let eligible = signals.filter {
            $0.source == .openDesign && $0.baseline && $0.phase == .completed && $0.at > designCutoff
                && (0..<3600).contains(now.timeIntervalSince($0.at))
        }
        guard !eligible.isEmpty else { return }
        var snapshot = recent
        var known = Set((snapshot + glanceOverflow).filter { $0.row.source == .openDesign }.map { $0.row.id })
        var modified = false
        for event in eligible where !known.contains(event.key) {
            guard let id = event.designCompletionID else { continue }
            if let index = snapshot.firstIndex(where: {
                $0.row.source == .openDesign && $0.row.phase == .completed && $0.id == id
            }) {
                let saved = snapshot[index]
                let row = Row(signal: event, serial: saved.row.serial)
                snapshot[index] = Notice(row, at: saved.at, id: saved.id, opened: saved.opened)
            } else {
                let row = Row(signal: event, serial: -(snapshot.count + 1))
                snapshot.append(Notice(row, at: event.at, id: id))
            }
            known.insert(event.key)
            modified = true
        }
        guard modified else { return }
        recent = snapshot.sorted { $0.at > $1.at }
        limitHistory(now: now)
        persistHistory()
        layout?()
    }
}

/// A small dwell prevents flicker on the way across the desktop. After a click the pointer must
/// leave the pet before the panel can open again. Use monotonic time for both delays.
struct GlanceTrigger {
    enum Zone { case pet, panel, passage, outside }
    private(set) var visible = false
    private var entered: TimeInterval?
    private var exited: TimeInterval?
    private var locked = false
    static let dwell = 0.28
    static let grace = 0.34
    mutating func close(lock: Bool = true) {
        visible = false
        entered = nil
        exited = nil
        locked = lock
    }
    mutating func update(_ zone: Zone, at time: TimeInterval) -> Bool {
        if locked {
            if zone != .pet { locked = false }
            return false
        }
        if visible {
            if zone == .panel || zone == .pet {
                exited = nil
            } else {
                let since = exited ?? time
                exited = since
                let delay = zone == .passage ? 0.80 : Self.grace
                if time - since >= delay { close(lock: false) }
            }
        } else if zone == .pet {
            let since = entered ?? time
            entered = since
            if time - since >= Self.dwell {
                visible = true
                entered = nil
            }
        } else {
            entered = nil
        }
        return visible
    }
}

enum GlancePlacement {
    static func frame(pet: NSRect, screen: NSRect, bubble: NSRect?, size: NSSize) -> NSRect {
        let w = min(size.width, max(1, screen.width - 12)), h = min(size.height, max(1, screen.height - 12))
        let padding: CGFloat = 5
        let side = pet.insetBy(dx: pet.width * 0.055, dy: 0)
        let obstacle = bubble.map { side.union($0.insetBy(dx: 9, dy: 10)) } ?? side
        let left = obstacle.minX - screen.minX, right = screen.maxX - obstacle.maxX
        let x: CGFloat, y: CGFloat
        if max(left, right) >= w + 10 {
            x = left >= right ? obstacle.minX - w - padding : obstacle.maxX + padding
            y = pet.midY - h / 2
        } else {
            x = pet.midX - w / 2
            y =
                screen.maxY - obstacle.maxY > obstacle.minY - screen.minY
                ? obstacle.maxY + padding : obstacle.minY - h - padding
        }
        return NSRect(x: x, y: y, width: w, height: h).contained(by: screen, inset: 6)
    }

    static func zone(_ point: NSPoint, overPet: Bool, pet: NSRect, panel: NSRect?) -> GlanceTrigger.Zone {
        if overPet { return .pet }
        guard let panel else { return .outside }
        if panel.insetBy(dx: -3, dy: -3).contains(point) { return .panel }
        // Leave enough time to cross the transparent margin, but do not hold the panel open forever.
        let band = pet.insetBy(dx: pet.width * 0.14, dy: pet.height * 0.08)
        let joined = band.union(panel)
        if joined.contains(point) && (band.minY...band.maxY).contains(point.y) { return .passage }
        if joined.contains(point) && (band.minX...band.maxX).contains(point.x) { return .passage }
        return .outside
    }
}
