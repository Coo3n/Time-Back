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
    private let additional = NSTextField(labelWithString: "")
    private var until = Date.distantPast
    private var visible = [String]()

    private func makePanel() -> NSPanel {
        let box = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 268, height: 58),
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
        additional.font = .systemFont(ofSize: 12, weight: .semibold)
        additional.textColor = icon.contentTintColor
        subtitle.frame = NSRect(x: 47, y: 10, width: 208, height: 17)
        subtitle.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        for child in [icon, title, additional, subtitle] { content.addSubview(child) }
        box.contentView = content
        return box
    }

    private func configure(name: String, others: Int, seconds: Int) {
        let label = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        title.stringValue = label.isEmpty ? "Приложение" : label
        // Even a long name must leave room for the count and the entire timer.
        additional.isHidden = others == 0
        additional.stringValue = "+\(others)"
        additional.sizeToFit()
        additional.setFrameOrigin(NSPoint(x: subtitle.frame.maxX - additional.frame.width, y: 30))
        title.frame.size.width = subtitle.frame.width - (others == 0 ? 0 : additional.frame.width + 6)
        subtitle.stringValue = String(format: "До закрытия %d:%02d", seconds / 60, seconds % 60)
        subtitle.textColor = seconds <= 10 ? NSColor(red: 1, green: 0.76, blue: 0.48, alpha: 1)
                                          : NSColor(white: 0.85, alpha: 1)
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
        configure(name: names[first] ?? "", others: visible.count - 1, seconds: seconds)
        if !box.isVisible || !alerts.isEmpty {
            box.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - box.frame.width - 18,
                                             y: screen.visibleFrame.maxY - 18))
            box.orderFrontRegardless()
        }
    }
}
