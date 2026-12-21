import AppKit
import Darwin
import Dispatch

// Pressure comes from the OS, never from a RAM/swap percentage.
enum Pressure: String, Codable {
    case normal, warning, critical, unknown

    init(kernelValue: Int32) {
        switch kernelValue {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    init(events: DispatchSource.MemoryPressureEvent) {
        // GCD can coalesce events. Prefer the most severe pending signal.
        if events.contains(.critical) { self = .critical }
        else if events.contains(.warning) { self = .warning }
        else if events.contains(.normal) { self = .normal }
        else { self = .unknown }
    }

    var title: String { rawValue.capitalized }
    var explanation: String {
        switch self {
        case .normal: return "Memory pressure is normal."
        case .warning: return "Memory is under pressure. Consider closing heavy apps."
        case .critical: return "Memory pressure is critical. Close heavy apps."
        case .unknown: return "Waiting for a confirmed system pressure reading."
        }
    }
    var color: NSColor {
        switch self {
        case .normal: return .systemGreen
        case .warning: return .systemYellow
        case .critical: return .systemRed
        case .unknown: return .systemGray
        }
    }

    @MainActor func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            self.color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            NSColor.black.withAlphaComponent(0.75).setFill()
            // One/two/three bars also distinguish the states without color.
            let count: Int
            switch self {
            case .normal: count = 1
            case .warning: count = 2
            case .critical: count = 3
            case .unknown: count = 0
            }
            if count == 0 {
                NSBezierPath(roundedRect: NSRect(x: 5, y: 8, width: 8, height: 2),
                             xRadius: 1, yRadius: 1).fill()
            } else {
                let width = CGFloat(count * 2 + (count - 1))
                for index in 0..<count {
                    NSBezierPath(roundedRect: NSRect(x: (18 - width) / 2 + CGFloat(index * 3),
                                                    y: 6, width: 2, height: 6),
                                 xRadius: 0.6, yRadius: 0.6).fill()
                }
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Memory pressure: \(title)"
        return image
    }
}

struct MemoryStats: Codable {
    let physicalBytes: UInt64
    var freeBytes: UInt64?
    var wiredBytes: UInt64?
    var compressorBytes: UInt64?
    var swapUsedBytes: UInt64?
    var swapAllocatedBytes: UInt64?

    static func read() -> MemoryStats {
        var result = MemoryStats(physicalBytes: ProcessInfo.processInfo.physicalMemory)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size
                                          / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if status == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS {
            result.freeBytes = UInt64(stats.free_count) * UInt64(pageSize)
            result.wiredBytes = UInt64(stats.wire_count) * UInt64(pageSize)
            // Physical space occupied by the compressor, not uncompressed size.
            result.compressorBytes = UInt64(stats.compressor_page_count) * UInt64(pageSize)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0,
           size == MemoryLayout<xsw_usage>.size {
            result.swapUsedBytes = swap.xsu_used
            result.swapAllocatedBytes = swap.xsu_total
        }
        return result
    }
}

// This sysctl is NOT a documented Apple API contract. It gives an instantaneous
// kernel reading where available. GCD below is the supported notification API.
// Disable this query entirely with --public-api-only; never guess on failure.
func readKernelPressure() -> Pressure? {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0,
          size == MemoryLayout<Int32>.size else { return nil }
    let pressure = Pressure(kernelValue: value)
    return pressure == .unknown ? nil : pressure
}

func bytes(_ value: UInt64?) -> String {
    guard let value else { return "Unavailable" }
    return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
}

struct PressureSample {
    let date: Date
    let pressure: Pressure
    let live: Bool
}

struct PressureHistory {
    private(set) var samples: [PressureSample] = []
    mutating func append(_ sample: PressureSample, now: Date = Date()) {
        samples.removeAll { now.timeIntervalSince($0.date) > 305 }
        guard now.timeIntervalSince(sample.date) <= 305 else { return }
        guard samples.last?.date != sample.date else { return }
        if let last = samples.last, sample.date.timeIntervalSince(last.date) < 1,
           sample.live, last.live {
            samples.removeLast()
        }
        samples.append(sample)
        if samples.count > 600 { samples.removeFirst(samples.count - 600) }
    }
}

@MainActor
final class PressureChartView: NSView {
    var samples: [PressureSample] = [] { didSet { needsDisplay = true } }
    var now = Date()
    var caption = "MEMORY PRESSURE · LAST 5 MINUTES"
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 182))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Memory pressure history for the last five minutes. Green: normal. Yellow: warning. Red: critical. Empty space: no reading.")
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let plot = NSRect(x: 72, y: 35, width: 270, height: 100)
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 10,
                   color: NSColor = .secondaryLabelColor, bold: Bool = false) {
            let font = bold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size)
            (text as NSString).draw(at: NSPoint(x: x, y: y),
                                   withAttributes: [.font: font, .foregroundColor: color])
        }
        func y(_ pressure: Pressure) -> CGFloat {
            switch pressure {
            case .critical: return plot.minY + 12
            case .warning: return plot.midY
            case .normal, .unknown: return plot.maxY - 12
            }
        }
        func x(_ date: Date) -> CGFloat {
            plot.minX + CGFloat(1 - now.timeIntervalSince(date) / 300) * plot.width
        }
        label(caption, x: 18, y: 9, size: 10, bold: true)
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        NSBezierPath(roundedRect: plot, xRadius: 5, yRadius: 5).fill()
        for state in [Pressure.critical, .warning, .normal] {
            label(state.title, x: 18, y: y(state) - 6, size: 10)
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: plot.minX, y: y(state)))
            grid.line(to: NSPoint(x: plot.maxX, y: y(state)))
            grid.lineWidth = 0.5
            grid.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot).addClip()
        for (index, sample) in samples.enumerated() where sample.pressure != .unknown {
            let start = x(sample.date)
            guard start <= plot.maxX else { continue }
            if sample.live {
                // A reading covers only its short sampling interval. Never
                // stretch a reading across sleep or a long collection gap.
                let nextDate = index + 1 < samples.count ? samples[index + 1].date : now
                let endDate = min(nextDate, sample.date.addingTimeInterval(6), now)
                let end = max(start + 1.5, x(endDate))
                sample.pressure.color.withAlphaComponent(0.24).setFill()
                NSBezierPath(rect: NSRect(x: start, y: y(sample.pressure),
                                         width: end - start, height: plot.maxY - y(sample.pressure))).fill()
                sample.pressure.color.setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: start, y: y(sample.pressure)))
                line.line(to: NSPoint(x: end, y: y(sample.pressure)))
                line.lineWidth = 2.5
                line.stroke()
                // Draw a vertical step only between adjacent confirmed readings.
                if index + 1 < samples.count {
                    let next = samples[index + 1]
                    if next.live, next.pressure != .unknown,
                       next.date.timeIntervalSince(sample.date) <= 6 {
                        let step = NSBezierPath()
                        step.move(to: NSPoint(x: x(next.date), y: y(sample.pressure)))
                        step.line(to: NSPoint(x: x(next.date), y: y(next.pressure)))
                        step.lineWidth = 1
                        step.stroke()
                    }
                }
            } else {
                // Public-API-only notifications are observations at a moment,
                // not a promise about unobserved intervals.
                sample.pressure.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: start - 2, y: y(sample.pressure) - 2,
                                           width: 4, height: 4)).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        label("5 min ago", x: plot.minX, y: 140)
        label("Now", x: plot.maxX - 21, y: 140)
        label("Blank areas mean no recorded reading", x: plot.minX, y: 158, size: 9)
        if !samples.contains(where: { $0.pressure != .unknown && now.timeIntervalSince($0.date) <= 300 }) {
            label("Collecting system readings…", x: plot.minX + 25, y: plot.midY - 6, size: 11)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var pressureSource: DispatchSourceMemoryPressure?
    private var timer: Timer?
    private var pressure: Pressure = .unknown
    private var origin = "none"
    private var observedAt: Date?
    private var stats = MemoryStats.read()
    private var rows: [String: NSMenuItem] = [:]
    private var history = PressureHistory()
    private let chart = PressureChartView()
    private let publicAPIOnly = CommandLine.arguments.contains("--public-api-only")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep repeated launches from creating multiple menu bar icons.
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        statusItem = NSStatusBar.system.statusItem(withLength: 26)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        addRow("pressure", to: menu)
        addRow("explanation", to: menu)
        let chartItem = NSMenuItem()
        chartItem.view = chart
        menu.addItem(chartItem)
        menu.addItem(.separator())
        for key in ["total", "free", "wired", "compressed", "swap", "allocated"] {
            addRow(key, to: menu)
        }
        menu.addItem(.separator())
        addRow("source", to: menu)
        let activity = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        activity.target = self
        menu.addItem(activity)
        let quit = NSMenuItem(title: "Quit Memory Pressure Bar", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressureSource = source
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let events = self.pressureSource?.data else { return }
                let next = Pressure(events: events)
                guard next != .unknown else { return }
                self.pressure = next
                self.origin = "notification"
                self.observedAt = Date()
                self.refresh()
            }
        }
        source.activate()
        refresh()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common) // Continue refreshing with the menu open.
        self.timer = timer
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    private func addRow(_ key: String, to menu: NSMenu) {
        let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        row.isEnabled = false
        rows[key] = row
        menu.addItem(row)
    }

    private func refresh() {
        if !publicAPIOnly, let current = readKernelPressure() {
            pressure = current
            origin = "kernel"
            observedAt = Date()
        } else if origin == "kernel" {
            // A failed current-state query must not leave a stale green icon.
            pressure = .unknown
            origin = "none"
            observedAt = nil
        }
        stats = MemoryStats.read()
        let now = Date()
        if origin == "notification", let observedAt {
            history.append(PressureSample(date: observedAt, pressure: pressure, live: false), now: now)
        } else {
            history.append(PressureSample(date: now, pressure: pressure, live: origin == "kernel"), now: now)
        }
        chart.now = now
        chart.samples = history.samples
        render()
    }

    private func render() {
        let sourceText: String
        if origin == "kernel" {
            sourceText = "Live system reading · refreshes every 5 seconds"
        } else if let observedAt {
            let time = DateFormatter.localizedString(from: observedAt, dateStyle: .none, timeStyle: .medium)
            sourceText = "Last system signal: \(time)"
        } else {
            sourceText = "No current pressure reading available"
        }
        let prefix = origin == "notification" ? "Last signaled pressure" : "Memory pressure"
        rows["pressure"]?.title = "\(prefix): \(pressure.title)"
        rows["pressure"]?.image = pressure.icon()
        rows["explanation"]?.title = pressure.explanation
        rows["total"]?.title = "Physical RAM: \(bytes(stats.physicalBytes))"
        rows["free"]?.title = "Free RAM: \(bytes(stats.freeBytes))"
        rows["wired"]?.title = "Wired RAM: \(bytes(stats.wiredBytes))"
        rows["compressed"]?.title = "Compressor RAM: \(bytes(stats.compressorBytes))"
        rows["swap"]?.title = "Swap used: \(bytes(stats.swapUsedBytes))"
        rows["allocated"]?.title = "Swap allocated: \(bytes(stats.swapAllocatedBytes))"
        rows["source"]?.title = sourceText
        statusItem.button?.image = pressure.icon()
        statusItem.button?.toolTip = "\(prefix): \(pressure.title)\n\(sourceText)\nRAM: \(bytes(stats.physicalBytes)) · Swap used: \(bytes(stats.swapUsedBytes))"
        statusItem.button?.setAccessibilityLabel("\(prefix): \(pressure.title)")
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    @objc private func didWake(_ notification: Notification) {
        pressure = .unknown
        origin = "none"
        observedAt = nil
        refresh()
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        pressureSource?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}

// A read-only diagnostic path allows validation without launching the UI or
// creating artificial memory pressure on the user's machine.
if CommandLine.arguments.contains("--snapshot") {
    struct Snapshot: Encodable {
        let pressure: Pressure
        let pressureSource: String
        let memory: MemoryStats
    }
    let publicOnly = CommandLine.arguments.contains("--public-api-only")
    let pressure = publicOnly ? nil : readKernelPressure()
    let snapshot = Snapshot(pressure: pressure ?? .unknown,
                            pressureSource: pressure == nil ? "unavailable" : "kernel-sysctl",
                            memory: MemoryStats.read())
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        FileHandle.standardOutput.write(try encoder.encode(snapshot))
        print()
    } catch {
        fputs("Cannot encode memory snapshot: \(error)\n", stderr)
        exit(1)
    }
} else if let index = CommandLine.arguments.firstIndex(of: "--render-chart"),
          CommandLine.arguments.count > index + 1 {
    // Development preview: clearly labeled illustrative data, never used by the app.
    _ = NSApplication.shared
    let chart = PressureChartView()
    let now = Date()
    chart.now = now
    chart.caption = "CHART PREVIEW · ILLUSTRATIVE DATA"
    chart.samples = stride(from: 0, through: 300, by: 5).map { seconds in
        let state: Pressure = seconds < 90 ? .normal : seconds < 150 ? .warning : seconds < 195 ? .critical : .normal
        return PressureSample(date: now.addingTimeInterval(Double(seconds - 300)), pressure: state, live: true)
    }
    let image = NSImage(size: chart.bounds.size, flipped: true) { rect in
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        chart.draw(rect)
        return true
    }
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot render chart") }
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    print("Rendered illustrative chart preview.")
} else if CommandLine.arguments.contains("--self-test") {
    precondition(Pressure(kernelValue: 1) == .normal)
    precondition(Pressure(kernelValue: 2) == .warning)
    precondition(Pressure(kernelValue: 4) == .critical)
    precondition(Pressure(kernelValue: 0) == .unknown)
    precondition(Pressure(kernelValue: 8) == .unknown)
    precondition(Pressure(events: []) == .unknown)
    precondition(Pressure(events: [.normal, .warning]) == .warning)
    precondition(Pressure(events: [.normal, .warning, .critical]) == .critical)
    for state in [Pressure.normal, .warning, .critical, .unknown] {
        precondition(state.icon().size == NSSize(width: 18, height: 18))
    }
    var history = PressureHistory()
    let now = Date()
    history.append(PressureSample(date: now.addingTimeInterval(-400), pressure: .critical, live: true), now: now.addingTimeInterval(-400))
    history.append(PressureSample(date: now, pressure: .normal, live: true), now: now)
    precondition(history.samples.count == 1) // Old history must be discarded.
    history.append(PressureSample(date: now.addingTimeInterval(0.1), pressure: .warning, live: true), now: now)
    precondition(history.samples.count == 1 && history.samples[0].pressure == .warning)
    print("Passed: pressure mapping, unknown values, coalesced events, four icons, history expiry and deduplication.")
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
}
