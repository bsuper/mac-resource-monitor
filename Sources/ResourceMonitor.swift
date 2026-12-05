import AppKit
import CoreFoundation

@main
struct ResourceMonitor {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = MonitorDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class MonitorDelegate: NSObject, NSApplicationDelegate {
    private let resourceMenu = ResourceMenu()
    private let queue = DispatchQueue(label: "ResourceMonitor.sampling", qos: .utility)
    private var statusItem: NSStatusItem?
    private var timer: (any DispatchSourceTimer)?
    private var displayedCPU: String?
    private var displayedLevel: LoadLevel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: 61)
        statusItem = item
        item.menu = resourceMenu.menu
        item.button?.imagePosition = .imageLeft
        updateStatusItem(ResourceSnapshot())

        let sampler = SystemSampler()
        let samplingQueue = queue
        samplingQueue.async { sampler.observePressure(on: samplingQueue) }
        let timer = DispatchSource.makeTimerSource(queue: samplingQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(200))
        timer.setEventHandler { @Sendable [weak self] in
            let snapshot = sampler.sample()
            let runLoop = CFRunLoopGetMain()
            let modes = [RunLoop.Mode.common.rawValue, RunLoop.Mode.eventTracking.rawValue] as CFArray
            CFRunLoopPerformBlock(runLoop, modes) { @Sendable [weak self] in
                MainActor.assumeIsolated {
                    self?.resourceMenu.update(snapshot)
                    self?.updateStatusItem(snapshot)
                }
            }
            CFRunLoopWakeUp(runLoop)
        }
        self.timer = timer
        timer.resume()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItem?.button?.performClick(nil)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.cancel()
    }

    private func updateStatusItem(_ reading: ResourceSnapshot) {
        guard let button = statusItem?.button else { return }
        let label = reading.cpu.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
        let level = reading.level
        guard displayedCPU != label || displayedLevel != level else { return }
        displayedCPU = label
        displayedLevel = level
        button.attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        ])
        let symbol: String
        let status: String
        switch level {
        case .normal:
            symbol = "waveform.path"
            status = "System load is normal"
        case .elevated:
            symbol = "exclamationmark.circle.fill"
            status = "Elevated system load"
        case .critical:
            symbol = "exclamationmark.triangle.fill"
            status = "Critical system load"
        case nil:
            symbol = "waveform"
            status = "Checking system load"
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        button.image = image
        button.setAccessibilityLabel("Resource Monitor, CPU \(label), \(status)")
        button.toolTip = "Resource Monitor · CPU \(label) · \(status)"
    }
}
