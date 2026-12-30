import AppKit

extension Rules {
    /// Only a slot boundary, the end of a pause or an exhausted quota can close access.
    func secondsToClose(_ key: String, at now: Date, used: Double, active: Bool) -> Int? {
        guard enabled, !closed(at: now, target: key, usedSeconds: used) else { return nil }
        let setting = window(for: key)
        let calendar = Calendar.autoupdatingCurrent
        let horizon = now.addingTimeInterval(TimeInterval(WarningStages.horizon))
        var candidates = [Date]()
        if let pauseUntil, paused(at: now) { candidates.append(Date(timeIntervalSince1970: pauseUntil)) }
        if setting.scheduleEnabled != false, let minute = calendar.dateInterval(of: .minute, for: now) {
            let zone = calendar.timeZone
            if zone.secondsFromGMT(for: now) != zone.secondsFromGMT(for: horizon) {
                // A daylight-saving jump can cross a boundary without visiting its wall time.
                for i in 0..<(WarningStages.minutesAhead) { candidates.append(minute.end.addingTimeInterval(Double(i * 60))) }
            } else {
                let current = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
                for slot in setting.slots {
                    let clock = setting.scheduleMode == .block ? slot.start : slot.end
                    guard let hour = Int(clock.prefix(2)), let min = Int(clock.suffix(2)) else { continue }
                    let offset = (hour * 60 + min - current + 1440) % 1440
                    if offset > 0 && offset <= WarningStages.minutesAhead {
                        candidates.append(minute.start.addingTimeInterval(Double(offset * 60)))
                    }
                }
            }
        }
        let budget = Double(setting.limitMinutes ?? 0) * 60
        let midnight = budget > 0 ? calendar.dateInterval(of: .day, for: now)?.end ?? .distantFuture : .distantFuture
        let todayLimit = active ? now.addingTimeInterval(budget - used) : (used >= budget ? now : .distantFuture)
        let tomorrowLimit = active ? midnight.addingTimeInterval(budget) : .distantFuture
        if budget > 0 && active {
            if todayLimit < midnight { candidates.append(todayLimit) }
            if tomorrowLimit <= horizon { candidates.append(tomorrowLimit) }
        }
        for next in candidates.sorted() where next > now && next <= horizon && !paused(at: next) {
            // Recheck the union: another slot can extend access past this boundary.
            let expired = budget > 0 && next >= (next < midnight ? todayLimit : tomorrowLimit)
            if expired || !setting.allows(next) { return Int(ceil(next.timeIntervalSince(now))) }
        }
        return nil
    }
}

struct WarningStages {
    private static let marks = [1800, 900, 300]
    // Sample just before the first mark, even across a minute or day boundary.
    static let horizon = marks[0] + 2
    static let minutesAhead = (horizon + 59) / 60
    private var closest = [String: Int]()
    private var previews = [String: Date]()
    private var lastUpdate: Date?

    mutating func advance(_ left: [String: Int]) -> [String] {
        closest = closest.filter { left[$0.key] != nil }
        var alerts = [String]()
        for (key, seconds) in left where seconds > 0 {
            let previous = closest[key]
            // A new/extended window arms future marks, never catch up on missed ones.
            if let previous, seconds > previous + 2 {
                previews[key] = nil
                closest[key] = seconds
            } else {
                closest[key] = min(previous ?? seconds, seconds)
            }
            if seconds <= 60 {
                if (previous ?? 61) > 60 { alerts.append(key) }
            } else if let previous, previous > seconds, previous - seconds <= 3,
                      Self.marks.contains(where: { seconds <= $0 && $0 < previous }) {
                alerts.append(key)
            }
        }
        return alerts
    }

    struct Group: Equatable {
        let title: String
        let seconds: Int

        var subtitle: String {
            String(format: "До блокировки %02d:%02d", seconds / 60, seconds % 60)
        }

        init(keys: [String], names: [String: String], seconds: Int) {
            self.seconds = seconds
            if keys.count == 1, let key = keys.first, let name = names[key] {
                let label = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                title = label.isEmpty ? "Time Back" : label
                return
            }
            let sites = keys.contains { $0.hasPrefix("domain:") }
            let apps = keys.contains { $0.hasPrefix("app:") }
            let series = keys.contains(Rules.seriesKey)
            let media = keys.contains(Rules.moviesKey) || keys.contains(Rules.shortsKey)
            if sites && apps { title = "Сайты и приложения" }
            else if media { title = sites ? "Сайты и видео" : apps ? "Видео и приложения" : "Видео" }
            else if sites && series { title = "Сайты и сериалы" }
            else if apps && series { title = "Сериалы и приложения" }
            else if sites { title = "Сайты" }
            else if apps { title = "Приложения" }
            else { title = series ? "Сериалы" : "Time Back" }
        }
    }

    mutating func visible(_ left: [String: Int], names: [String: String], now: Date) -> [Group] {
        // Waking, switching clocks and resuming a quota must not replay old previews.
        if let lastUpdate, !(0...3.5).contains(now.timeIntervalSince(lastUpdate)) {
            closest.removeAll()
            previews.removeAll()
        }
        lastUpdate = now
        for key in advance(left) where (left[key] ?? 0) > 60 {
            previews[key] = now.addingTimeInterval(10)
        }
        previews = previews.filter { key, expiry in
            guard let seconds = left[key] else { return false }
            return seconds > 60 && seconds <= Self.marks[0] && now < expiry
        }
        // A final countdown and several early reminders can all be due in one tick.
        let previewTimes = Set(previews.keys.compactMap { left[$0] })
        var byTime = [Int: [String]]()
        for (key, seconds) in left where (1...60).contains(seconds) || previewTimes.contains(seconds) {
            byTime[seconds, default: []].append(key)
        }
        return byTime.keys.sorted().map { Group(keys: byTime[$0]!, names: names, seconds: $0) }
    }
}

struct WarningStack {
    static let height: CGFloat = 58
    static let gap: CGFloat = 10
    static let margin: CGFloat = 18
    let visible: ArraySlice<WarningStages.Group>
    let more: Int
    let inset: CGFloat

    init(_ groups: [WarningStages.Group], workHeight: CGFloat) {
        inset = min(Self.margin, max(0, (workHeight - Self.height) / 2))
        let capacity = Int((workHeight - 2 * inset + Self.gap) / (Self.height + Self.gap))
        visible = groups.prefix(max(0, min(6, capacity)))
        more = groups.count - visible.count
    }
}

/// Agent-owned, non-activating notifications, including over full-screen games.
final class ClosingWarning {
    private var stages = WarningStages()
    private var panels = [WarningPanel]()

    func update(_ remaining: [String: Int], names: [String: String], now: Date) {
        let groups = stages.visible(remaining, names: names, now: now)
        let screen = groups.isEmpty ? nil : (NSScreen.main ?? NSScreen.screens.first)
        let frame = screen?.visibleFrame ?? .zero
        let stack = WarningStack(groups, workHeight: frame.height)
        for panel in panels.dropFirst(stack.visible.count) { panel.hide() }
        var top = frame.maxY - stack.inset
        for (index, group) in stack.visible.enumerated() {
            if panels.count == index { panels.append(WarningPanel()) }
            panels[index].show(group, more: index == stack.visible.count - 1 ? stack.more : 0,
                               right: frame.maxX - WarningStack.margin, top: top)
            top -= WarningStack.height + WarningStack.gap
        }
    }
}

private final class WarningPanel {
    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let overflow = NSTextField(labelWithString: "")

    private func makePanel() -> NSPanel {
        let box = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 268, height: WarningStack.height),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        box.level = .statusBar
        box.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        box.hidesOnDeactivate = false
        box.isOpaque = false
        box.ignoresMouseEvents = true
        box.backgroundColor = .clear
        box.hasShadow = true
        let content = NSView(frame: box.frame)
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(srgbRed: 0.095, green: 0.119, blue: 0.2, alpha: 0.98).cgColor
        content.layer?.cornerRadius = 15
        content.layer?.cornerCurve = .continuous
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        let icon = NSImageView(frame: NSRect(x: 13, y: 17, width: 24, height: 24))
        icon.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 20, weight: .medium)
        icon.contentTintColor = NSColor(red: 0.55, green: 0.72, blue: 1, alpha: 1)
        title.frame = NSRect(x: 47, y: 29, width: 208, height: 18)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .white
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        subtitle.frame = NSRect(x: 47, y: 10, width: 208, height: 17)
        subtitle.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        overflow.font = .systemFont(ofSize: 12, weight: .semibold)
        overflow.textColor = icon.contentTintColor
        for child in [icon, title, subtitle, overflow] { content.addSubview(child) }
        box.contentView = content
        return box
    }

    func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    func show(_ group: WarningStages.Group, more: Int, right: CGFloat, top: CGFloat) {
        let box = panel ?? makePanel()
        panel = box
        title.stringValue = group.title
        overflow.isHidden = more == 0
        if more > 0 {
            overflow.stringValue = "ещё \(more)"
            overflow.sizeToFit()
            overflow.setFrameOrigin(NSPoint(x: subtitle.frame.maxX - overflow.frame.width, y: 30))
        }
        title.frame.size.width = subtitle.frame.width - (more == 0 ? 0 : overflow.frame.width + 8)
        subtitle.stringValue = group.subtitle
        subtitle.textColor = group.seconds <= 10 ? NSColor(red: 1, green: 0.76, blue: 0.48, alpha: 1)
                                                 : NSColor(white: 0.85, alpha: 1)
        let x = right - box.frame.width
        if box.frame.minX != x || box.frame.maxY != top {
            box.setFrameTopLeftPoint(NSPoint(x: x, y: top))
        }
        if !box.isVisible { box.orderFrontRegardless() }
    }
}
