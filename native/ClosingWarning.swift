import AppKit

extension Rules {
    /// Next transition, accounting for overlapping slots, midnight and a running quota.
    func secondsToClose(_ key: String, at now: Date, used: Double, active: Bool) -> Int? {
        guard enabled, !closed(at: now, target: key, usedSeconds: used) else { return nil }
        let setting = window(for: key)
        let calendar = Calendar.autoupdatingCurrent
        let horizon = now.addingTimeInterval(300)
        var candidates = [Date]()
        if let pauseUntil, paused(at: now) { candidates.append(Date(timeIntervalSince1970: pauseUntil)) }
        if let limit = setting.limitMinutes, limit > 0, active {
            candidates.append(now.addingTimeInterval(Double(limit * 60) - used))
        }
        if setting.scheduleEnabled != false, let minute = calendar.dateInterval(of: .minute, for: now) {
            for i in 0..<5 { candidates.append(minute.end.addingTimeInterval(Double(i * 60))) }
        }
        for next in candidates.sorted() where next > now && next <= horizon {
            let elapsed = next.timeIntervalSince(now)
            let expected = calendar.isDate(next, inSameDayAs: now) ? used + (active ? elapsed : 0) : 0
            if closed(at: next, target: key, usedSeconds: expected) { return Int(ceil(elapsed)) }
        }
        return nil
    }
}

struct WarningStages {
    private var seen = [String: Int]()
    mutating func advance(_ left: [String: Int]) -> [String] {
        seen = seen.filter { left[$0.key] != nil }
        var alerts = [String]()
        for (key, seconds) in left {
            let stage = seconds <= 10 ? 3 : seconds <= 60 ? 2 : 1
            if stage > (seen[key] ?? 0) { alerts.append(key); seen[key] = stage }
        }
        return alerts
    }
}

/// Agent-owned, non-activating notification, including over full-screen games.
final class ClosingWarning {
    private var stages = WarningStages()
    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var until = Date.distantPast
    private var visible = [String]()

    private func makePanel() -> NSPanel {
        let box = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 352, height: 80),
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
        content.layer?.cornerRadius = 17
        let icon = NSImageView(frame: NSRect(x: 16, y: 19, width: 42, height: 42))
        icon.image = NSImage(systemSymbolName: "clock.badge.exclamationmark", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 29, weight: .medium)
        icon.contentTintColor = NSColor(red: 0.55, green: 0.72, blue: 1, alpha: 1)
        title.frame = NSRect(x: 68, y: 39, width: 269, height: 22)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        subtitle.frame = NSRect(x: 68, y: 18, width: 269, height: 18)
        subtitle.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        subtitle.textColor = NSColor(white: 0.88, alpha: 1)
        for child in [icon, title, subtitle] { content.addSubview(child) }
        box.contentView = content
        return box
    }

    func update(_ remaining: [String: Int], names: [String: String], now: Date) {
        let alerts = stages.advance(remaining)
        if !alerts.isEmpty {
            visible = alerts.sorted { remaining[$0]! < remaining[$1]! }
            until = now.addingTimeInterval(10)
        }
        visible.removeAll { remaining[$0] == nil }
        guard now < until, let first = visible.first, let seconds = remaining[first],
              let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel?.orderOut(nil)
            return
        }
        let box = panel ?? makePanel()
        panel = box
        title.stringValue = visible.compactMap { names[$0] }.joined(separator: ", ")
        subtitle.stringValue = String(format: "Time Back  ·  До закрытия %d:%02d", seconds / 60, seconds % 60)
        if !box.isVisible || !alerts.isEmpty {
            box.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - box.frame.width - 18,
                                             y: screen.visibleFrame.maxY - 18))
            box.orderFrontRegardless()
        }
    }
}
