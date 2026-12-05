import AppKit

@MainActor
final class ResourceMenu: NSObject {
    let menu = NSMenu()
    private let summary = StatusView()
    private let readings = ReadingsView()

    override init() {
        super.init()
        menu.autoenablesItems = false
        menu.addItem(Self.displayItem(title: "System Load", view: summary))
        menu.addItem(.separator())
        menu.addItem(Self.displayItem(title: "Resource Usage", view: readings))
        menu.addItem(.separator())

        let activity = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        activity.target = self
        activity.image = menuSymbol("waveform.path.ecg.rectangle")
        menu.addItem(activity)

        let quit = NSMenuItem(title: "Quit Resource Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)

        update(ResourceSnapshot())
    }

    func update(_ reading: ResourceSnapshot) {
        summary.update(reading)
        readings.update(reading)
    }

    private static func displayItem(title: String, view: NSView) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.view = view
        item.isEnabled = false
        return item
    }

    @objc private func openActivityMonitor() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else {
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }
}

private enum MenuLayout {
    static let width: CGFloat = 286
    static let gutter: CGFloat = 15
}

private final class StatusView: NSView {
    private let icon = NSImageView()
    private let status = label(font: .systemFont(ofSize: 13, weight: .semibold))

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuLayout.width, height: 48))
        autoresizingMask = [.width]

        let title = label(font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
        title.stringValue = "Resource Monitor"
        install(title, icon, status)
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuLayout.gutter),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            icon.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
            status.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuLayout.gutter),
            status.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(_ reading: ResourceSnapshot) {
        let alerts = reading.indicators.filter { ($0.level ?? .normal) > .normal }
        let text: String
        switch (reading.level, alerts.first?.label, alerts.count) {
        case (.some(.normal), _, _):
            text = "System load is normal"
        case (.none, _, _):
            text = reading.cpuHistory.count < 5 ? "Checking system load…" : "Some readings unavailable"
        case (_, "CPU load", 1):
            text = reading.level == .critical ? "CPU load is critical" : "CPU load is elevated"
        case (_, "Memory pressure", 1):
            text = reading.level == .critical ? "Critical memory pressure" : "Elevated memory pressure"
        case (_, "Low disk space", 1):
            text = reading.level == .critical ? "Very low disk space" : "Low disk space"
        case (_, "Thermal stress", 1):
            text = reading.level == .critical ? "Critical thermal state" : "Mac is running hot"
        default:
            text = reading.level == .critical ? "Critical resource load" : "Elevated resource load"
        }
        let symbol: String
        switch reading.level {
        case .normal: symbol = "checkmark.circle.fill"
        case .elevated: symbol = "exclamationmark.circle.fill"
        case .critical: symbol = "exclamationmark.triangle.fill"
        case nil: symbol = "circle.dotted"
        }
        icon.image = menuSymbol(symbol)
        icon.contentTintColor = statusColor(reading.level)
        status.stringValue = text
        status.toolTip = alerts.count > 1 ? alerts.map(\.label).joined(separator: ", ") : nil
    }
}

private final class ReadingsView: NSView {
    private let sparkline = CPUSparkline()
    private let cpu = MetricRow(title: "CPU", symbol: "cpu")
    private let memory = MetricRow(title: "Memory", symbol: "memorychip", hasDetail: true)
    private let storage = MetricRow(title: "Startup Disk", symbol: "internaldrive", hasDetail: true)
    private let network = MetricRow(title: "Network", symbol: "arrow.up.arrow.down")
    private let thermal = MetricRow(title: "Thermal State", symbol: "thermometer.medium")

    init() {
        let rows = [cpu, memory, storage, network, thermal]
        let height = rows.reduce(CGFloat(2)) { $0 + $1.rowHeight }
        super.init(frame: NSRect(x: 0, y: 0, width: MenuLayout.width, height: height))
        autoresizingMask = [.width]

        install(rows)
        for (index, row) in rows.enumerated() {
            let nextTop = index == 0 ? topAnchor : rows[index - 1].bottomAnchor
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: nextTop, constant: index == 0 ? 1 : 0),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuLayout.gutter),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuLayout.gutter),
                row.heightAnchor.constraint(equalToConstant: row.rowHeight)
            ])
        }
        cpu.attachSparkline(sparkline)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ reading: ResourceSnapshot) {
        cpu.value.stringValue = reading.cpu.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
        cpu.value.textColor = readingColor(reading.cpuLevel)
        cpu.value.toolTip = "CPU usage across all cores. Warnings use a 10-second average."
        sparkline.samples = reading.cpuHistory

        if let ram = reading.memory {
            memory.value.stringValue = "\(ramSize(ram.used)) / \(ramSize(ram.total)) GB"
        } else {
            memory.value.stringValue = "—"
        }
        let pressure: String
        switch reading.pressure {
        case .normal: pressure = "Normal pressure"
        case .elevated: pressure = "Elevated pressure"
        case .critical: pressure = "Critical pressure"
        case nil: pressure = "Pressure unavailable"
        }
        let swap = reading.memory?.swap.map { "\(ramSize($0)) GB swap" }
        memory.detail?.stringValue = [pressure, swap].compactMap { $0 }.joined(separator: "  ·  ")
        memory.detail?.textColor = readingColor(reading.pressure, normal: .secondaryLabelColor)

        storage.value.stringValue = reading.storage.map { "\(diskSize($0.available)) free" } ?? "—"
        storage.value.textColor = readingColor(reading.storage?.level)
        storage.detail?.stringValue = reading.storage.map { "\(diskSize($0.total)) capacity" } ?? "Capacity unavailable"

        network.value.stringValue = reading.network.map { "↓ \(rate($0.download))   ↑ \(rate($0.upload))" } ?? "—"
        network.value.setAccessibilityLabel(reading.network.map {
            "Download \(rate($0.download)), upload \(rate($0.upload))"
        } ?? "Network throughput unavailable")

        let thermalText: String
        switch reading.thermal {
        case .some(.nominal): thermalText = "Normal"
        case .some(.fair): thermalText = "Fair"
        case .some(.serious): thermalText = "Serious"
        case .some(.critical): thermalText = "Critical"
        case .none: thermalText = "—"
        @unknown default: thermalText = "—"
        }
        thermal.value.stringValue = thermalText
        thermal.value.textColor = readingColor(reading.thermalLevel)
    }

    private func ramSize(_ bytes: UInt64) -> String {
        (Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(0...1)))
    }

    private func diskSize(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .decimal)
    }

    private func rate(_ value: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var scaled = value
        var index = 0
        while scaled >= 1_000, index < units.count - 1 {
            scaled /= 1_000
            index += 1
        }
        let formatted = scaled.formatted(.number.precision(.fractionLength(index == 0 ? 0...0 : 0...1)))
        return "\(formatted) \(units[index])"
    }
}

private final class MetricRow: NSView {
    let value = label(font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium))
    let detail: NSTextField?
    private let name: NSTextField

    var rowHeight: CGFloat { detail == nil ? 27 : 42 }

    init(title: String, symbol: String, hasDetail: Bool = false) {
        name = label(font: .systemFont(ofSize: 13))
        detail = hasDetail ? label(font: .systemFont(ofSize: 11), color: .secondaryLabelColor) : nil
        super.init(frame: .zero)

        let icon = NSImageView()
        icon.image = menuSymbol(symbol)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        name.stringValue = title
        value.alignment = .right
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        install(icon, name, value)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            name.centerYAnchor.constraint(equalTo: topAnchor, constant: 13.5),
            name.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -9),
            value.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            value.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        if let detail {
            install(detail)
            NSLayoutConstraint.activate([
                detail.leadingAnchor.constraint(equalTo: name.leadingAnchor),
                detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                detail.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1)
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    func attachSparkline(_ sparkline: CPUSparkline) {
        install(sparkline)
        NSLayoutConstraint.activate([
            sparkline.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            sparkline.trailingAnchor.constraint(equalTo: value.trailingAnchor, constant: -57),
            sparkline.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 14),
            sparkline.widthAnchor.constraint(equalToConstant: 87),
            sparkline.heightAnchor.constraint(equalToConstant: 17)
        ])
    }
}

private final class CPUSparkline: NSView {
    var samples: [Double] = [] {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = "CPU usage over the past minute"
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let inset = bounds.insetBy(dx: 2, dy: 2)
        NSColor.separatorColor.setStroke()
        let baseline = NSBezierPath()
        baseline.move(to: NSPoint(x: inset.minX, y: inset.minY))
        baseline.line(to: NSPoint(x: inset.maxX, y: inset.minY))
        baseline.lineWidth = 0.5
        baseline.stroke()

        let points = samples.enumerated().map { index, value in
            NSPoint(x: inset.maxX - inset.width * CGFloat(samples.count - 1 - index) / 29,
                    y: inset.minY + inset.height * value)
        }
        guard let first = points.first, let last = points.last else { return }
        NSColor.controlAccentColor.set()
        let line = NSBezierPath()
        line.move(to: first)
        for point in points.dropFirst() { line.line(to: point) }
        line.lineWidth = 1.25
        line.lineJoinStyle = .round
        line.stroke()
        NSBezierPath(ovalIn: NSRect(x: last.x - 1.5, y: last.y - 1.5, width: 3, height: 3)).fill()
    }
}

private extension NSView {
    func install(_ views: NSView...) { install(views) }

    func install(_ views: [NSView]) {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
    }
}

@MainActor
private func label(font: NSFont, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = font
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    return field
}

@MainActor
private func menuSymbol(_ name: String) -> NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
}

private func statusColor(_ load: LoadLevel?) -> NSColor {
    switch load {
    case .normal: .systemGreen
    case .elevated: .systemOrange
    case .critical: .systemRed
    case nil: .secondaryLabelColor
    }
}

private func readingColor(_ load: LoadLevel?, normal: NSColor = .labelColor) -> NSColor {
    switch load {
    case .normal, nil: normal
    case .elevated, .critical: statusColor(load)
    }
}
