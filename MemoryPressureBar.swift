import AppKit
import ServiceManagement
import UserNotifications
import UniformTypeIdentifiers
import Darwin
import Dispatch

// Foundation selects the first supported language, including per-app overrides.
func tr(_ key: String, _ value: String? = nil) -> String {
    let text = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    guard let value else { return text }
    return text.replacingOccurrences(of: "%@", with: value)
}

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

    var title: String { tr(rawValue) }
    var explanation: String { tr(rawValue + "Info") }
    var color: NSColor {
        switch self {
        case .normal: return .systemGreen
        case .warning: return .systemYellow
        case .critical: return .systemRed
        case .unknown: return .systemGray
        }
    }

    @MainActor func icon(shapes: Bool = true, sizeIndex: Int = 1) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            self.color.setFill()
            let inset = CGFloat([4, 2, 0][sizeIndex])
            let box = rect.insetBy(dx: inset, dy: inset)
            if shapes && self == .unknown {
                self.color.setStroke()
                let ring = NSBezierPath(ovalIn: box.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                ring.stroke()
                return true
            } else if shapes && (self == .warning || self == .critical) {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: box.midX, y: box.maxY))
                if self == .warning {
                    path.line(to: NSPoint(x: box.minX, y: box.minY))
                    path.line(to: NSPoint(x: box.maxX, y: box.minY))
                } else {
                    path.line(to: NSPoint(x: box.minX, y: box.midY))
                    path.line(to: NSPoint(x: box.midX, y: box.minY))
                    path.line(to: NSPoint(x: box.maxX, y: box.midY))
                }
                path.close()
                path.fill()
                return true
            } else {
                NSBezierPath(ovalIn: box).fill()
                if shapes { return true }
            }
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
        image.accessibilityDescription = tr("pressure", title)
        return image
    }
}

struct MemoryStats: Codable {
    let physicalBytes: UInt64
    var usedBytes: UInt64?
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
            let internalPages = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))
            result.usedBytes = (UInt64(internalPages) + UInt64(stats.wire_count)
                                + UInt64(stats.compressor_page_count)) * UInt64(pageSize)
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
    guard let value else { return tr("unavailable") }
    return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
}

struct ProcessReading: Sendable {
    let pid: Int32
    let name: String
    let rss: UInt64
}

struct LimitTracker {
    private var previous: [Int32: String] = [:]
    private var notified: Set<Int32> = []

    // Two consecutive samples suppress brief bursts. Falling below the
    // threshold or leaving the process list rearms the alert for a PID.
    mutating func update(_ readings: [ProcessReading], limit: UInt64) -> [ProcessReading] {
        var current: [Int32: String] = [:]
        var alerts: [ProcessReading] = []
        for row in readings where row.rss > limit {
            current[row.pid] = row.name
            if previous[row.pid] != row.name { notified.remove(row.pid) }
            else if notified.insert(row.pid).inserted { alerts.append(row) }
        }
        notified.formIntersection(current.keys)
        previous = current
        return alerts
    }
}

struct AppRSS: Sendable, Equatable {
    let name: String
    let rss: UInt64
}

struct ProcessSample: Sendable {
    let time: Date
    let apps: [AppRSS]
    let gradle: Int?
    var top: ArraySlice<AppRSS> { apps.prefix(5) }

    // Group helper processes by the outer .app, like the supplied menu prototype.
    // RSS includes shared pages. This is not an attribution of pressure or savings.
    static func parse(_ list: String) -> [ProcessReading] {
        var processes: [ProcessReading] = []
        for line in list.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int32(fields[0]), let kb = UInt64(fields[1]), kb > 0 else { continue }
            let command = String(fields[2]).trimmingCharacters(in: .whitespaces)
            let end = command.range(of: ".app/", options: .caseInsensitive)?.lowerBound ?? command.endIndex
            let name = (String(command[..<end]) as NSString).lastPathComponent
            guard !name.isEmpty else { continue }
            processes.append(.init(pid: pid, name: name, rss: kb * 1024))
        }
        return processes
    }

    static func readProcesses() -> [ProcessReading] {
        guard let (status, list) = output("/bin/ps", ["-axww", "-o", "pid=,rss=,comm="]), status == 0 else { return [] }
        return parse(list)
    }

    static func grouped(_ processes: [ProcessReading]) -> [AppRSS] {
        var totals: [String: UInt64] = [:]
        for row in processes { totals[row.name, default: 0] += row.rss }
        return totals.map { AppRSS(name: $0.key, rss: $0.value) }
            .sorted { $0.rss == $1.rss ? $0.name < $1.name : $0.rss > $1.rss }
    }

    static func output(_ executable: String, _ args: [String]) -> (Int32, String)? {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = args
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return (child.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func read() -> Self {
        let processes = readProcesses()
        let gradle = output("/usr/bin/pgrep", ["-f", "org[.]gradle[.]launcher[.]daemon[.]bootstrap[.]GradleDaemon"])
        let count: Int? = gradle.flatMap { result in
            if result.0 == 1 { return 0 }
            guard result.0 == 0 else { return nil }
            return result.1.split(whereSeparator: \.isNewline).count
        }
        return Self(time: Date(), apps: grouped(processes), gradle: count)
    }
}

struct Incident {
    let time: Date
    let from: Pressure
    let pressure: Pressure
    let swapBefore: UInt64?
    let swap: UInt64?
    var sample: ProcessSample?
    var growth: AppRSS?
    var interval: Int?

    mutating func attach(_ current: ProcessSample, before: ProcessSample?) {
        guard (0...6).contains(current.time.timeIntervalSince(time)) else {
            sample = ProcessSample(time: time, apps: [], gradle: nil)
            return
        }
        sample = ProcessSample(time: current.time, apps: Array(current.top), gradle: current.gradle)
        guard let before, before.time < time, time.timeIntervalSince(before.time) <= 30,
              !before.apps.isEmpty, !current.apps.isEmpty else { return }
        let prior = Dictionary(uniqueKeysWithValues: before.apps.map { ($0.name, $0.rss) })
        interval = max(1, Int(current.time.timeIntervalSince(before.time).rounded()))
        for app in current.apps {
            guard let old = prior[app.name], app.rss > old else { continue }
            let increase = app.rss - old
            if increase > (growth?.rss ?? 0) { growth = AppRSS(name: app.name, rss: increase) }
        }
    }

    var headline: String {
        let clock = DateFormatter.localizedString(from: time, dateStyle: .none, timeStyle: .medium)
        return "\(clock)    \(from.title) → \(pressure.title)"
    }
    var detail: String {
        guard let sample else { return tr("reading") }
        guard let largest = sample.apps.first else { return tr("unavailable") }
        if let interval, let growth {
            return tr("growth", "\(interval)") + "   \(growth.name.prefix(40))  +\(bytes(growth.rss))"
        }
        return tr("largest") + "   \(largest.name.prefix(40))  \(bytes(largest.rss))"
    }
    var swapText: String {
        guard let swapBefore, let swap, swap != swapBefore else { return tr("swap", bytes(swap)) }
        let delta = swap > swapBefore ? "+" + bytes(swap - swapBefore) : "−" + bytes(swapBefore - swap)
        return tr("swap", bytes(swap)) + "  (" + delta + ")"
    }
}

struct SpikeLog {
    private var previous: Pressure = .unknown
    private var previousTime: Date?
    private var previousSwap: UInt64?
    private(set) var items: [Incident] = []
    var lastChange: (Pressure, Pressure, Date)?

    mutating func observe(_ next: Pressure, swap: UInt64?, at time: Date) -> Bool {
        // Preserve six recent entries even after they scroll out of the chart.
        while items.count > 6, let oldest = items.last, time.timeIntervalSince(oldest.time) > 300 {
            items.removeLast()
        }
        defer { previous = next; previousTime = time; previousSwap = swap }
        guard let previousTime, (0...6).contains(time.timeIntervalSince(previousTime)),
              previous != .unknown, next != .unknown else { lastChange = nil; return false }
        guard next != previous else { return false }
        lastChange = (previous, next, time)
        guard (previous == .normal && next == .warning) ||
              (next == .critical && previous != .critical) else { return false }
        items.insert(Incident(time: time, from: previous, pressure: next,
                              swapBefore: previousSwap, swap: swap), at: 0)
        if items.count > 600 { items.removeLast() }
        return true
    }

    mutating func attach(_ sample: ProcessSample, to date: Date, before: ProcessSample?) {
        guard let index = items.firstIndex(where: { $0.time == date }) else { return }
        items[index].attach(sample, before: before)
    }
}

struct Recording: Sendable {
    // Keep measured display names, never arguments or paths.
    struct Point: Sendable {
        let time: Date
        let apps: [AppRSS]
        let pressure: Pressure
        let swap: UInt64?
    }
    private(set) var points: [Point] = []
    mutating func append(_ point: Point) {
        points.append(point)
        if points.count > 360 { points.removeFirst() }
    }
    static func field(_ name: String) -> String {
        // Prevent spreadsheet formulas in executable names.
        let risky = name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { "=+-@＝＋－＠".contains($0) } ?? false
        let safe = (risky ? "'" : "") + name.replacingOccurrences(of: "\t", with: " ")
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    func csv() -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result = "time_utc,app,resident_bytes,pressure,swap_used_bytes\r\n"
        for p in points {
            let t = iso.string(from: p.time)
            let tail = ",\(p.pressure.rawValue),\(p.swap.map(String.init) ?? "")\r\n"
            if p.apps.isEmpty { result += t + ",," + tail }
            for app in p.apps { result += t + "," + Self.field(app.name) + ",\(app.rss)" + tail }
        }
        return result
    }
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
           sample.live, last.live, sample.pressure == last.pressure {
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
    var caption = tr("caption").localizedUppercase
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 182))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(tr("chartDescription"))
    }
    required init?(coder: NSCoder) { nil }

    private let states: [Pressure] = [.critical, .warning, .normal]
    private func width(_ text: String, size: CGFloat = 10) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width)
    }
    private lazy var left = max(72, 28 + (states.map { width($0.title) }.max() ?? 0))
    private var plot: NSRect { NSRect(x: left, y: 35, width: bounds.width - left - 18, height: 100) }
    private func y(_ pressure: Pressure) -> CGFloat {
        switch pressure {
        case .critical: return plot.minY + 12
        case .warning: return plot.midY
        case .normal, .unknown: return plot.maxY - 12
        }
    }
    private func x(_ date: Date) -> CGFloat {
        plot.minX + CGFloat(1 - now.timeIntervalSince(date) / 300) * plot.width
    }
    var markers: [Incident] = [] {
        didSet {
            needsDisplay = true
            setAccessibilityValue(markers.prefix(6).map { $0.headline + " " + $0.detail }.joined(separator: ". "))
        }
    }
    private var hovered: Date?
    private var tracking: Timer?

    // NSMenu runs a tracking loop that can consume ordinary mouseMoved events.
    // Read the pointer in our own window only while this menu is open.
    func startTracking() {
        stopTracking()
        let scroll = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                // The five-minute plot moves less than one point per second.
                // Advance it between polls only while the menu is visible.
                let clock = Date()
                if scroll, clock.timeIntervalSince(self.now) >= 0.1 {
                    self.now = clock
                    if let oldest = self.markers.last, clock.timeIntervalSince(oldest.time) > 300 {
                        self.markers.removeAll { clock.timeIntervalSince($0.time) > 300 }
                    }
                    if !self.samples.isEmpty { self.needsDisplay = true }
                }
                guard !self.markers.isEmpty else { return }
                self.hover(at: self.convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        tracking = timer
    }
    func stopTracking() {
        tracking?.invalidate()
        tracking = nil
        hovered = nil
        needsDisplay = true
    }
    @discardableResult
    func hover(at point: NSPoint) -> Date? {
        var selection: Date?
        var closest = CGFloat.infinity
        if plot.insetBy(dx: -10, dy: 0).contains(point) {
            for event in markers {
                let dx = abs(x(event.time) - point.x)
                guard dx <= 9 else { continue }
                let dy = abs(y(event.pressure) - point.y)
                let score = dx + min(dy, 40) * 0.2
                if score < closest { selection = event.time; closest = score }
            }
        }
        if hovered != selection { hovered = selection; needsDisplay = true }
        return selection
    }

    func markerPosition(_ event: Incident) -> NSPoint {
        NSPoint(x: x(event.time), y: y(event.pressure))
    }
    private func drawEvents() {
        let selected = markers.first { $0.time == hovered }
        if let selected {
            let guide = NSBezierPath()
            guide.move(to: NSPoint(x: x(selected.time), y: plot.minY))
            guide.line(to: NSPoint(x: x(selected.time), y: plot.maxY))
            guide.setLineDash([2, 3], count: 2, phase: 0)
            NSColor.secondaryLabelColor.setStroke()
            guide.stroke()
        }
        for event in markers.reversed() {
            let radius: CGFloat = hovered == event.time ? 6 : 4.5
            let dot = NSBezierPath(ovalIn: NSRect(x: x(event.time) - radius, y: y(event.pressure) - radius,
                                                   width: radius * 2, height: radius * 2))
            NSColor.windowBackgroundColor.setStroke()
            dot.lineWidth = 4
            dot.stroke()
            event.pressure.color.setFill()
            dot.fill()
            NSColor.labelColor.withAlphaComponent(0.85).setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }
        guard let event = selected else { return }
        let rect = NSRect(x: 10, y: 96, width: bounds.width - 20, height: 82)
        let card = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        NSColor.controlBackgroundColor.setFill()
        card.fill()
        NSColor.separatorColor.setStroke()
        card.stroke()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let lines = [event.headline, event.detail, event.swapText, tr("clue")]
        for (index, line) in lines.enumerated() {
            let font = NSFont.systemFont(ofSize: index == 3 ? 10.5 : 12, weight: index == 0 ? .semibold : .regular)
            let area = NSRect(x: rect.minX + 11, y: rect.minY + 6 + CGFloat(index) * 18,
                              width: rect.width - 22, height: 17)
            (line as NSString).draw(in: area, withAttributes: [.font: font, .paragraphStyle: style,
                .foregroundColor: index == 3 ? NSColor.secondaryLabelColor : NSColor.labelColor])
        }
    }

    // Join only consecutive live readings. Every curve ends at the measured
    // level and event time. Short-lived peaks keep their full height.
    private func drawRun(_ run: ArraySlice<PressureSample>, through endDate: Date, in context: CGContext) {
        guard let first = run.first, let last = run.last else { return }
        let start = x(first.date)
        let end = x(min(endDate, last.date.addingTimeInterval(6), now))
        guard end >= plot.minX, start <= plot.maxX, end >= start else { return }
        if end == start {
            context.setFillColor(first.pressure.color.cgColor)
            context.fillEllipse(in: CGRect(x: start - 1.5, y: y(first.pressure) - 1.5, width: 3, height: 3))
            return
        }
        let trace = CGMutablePath()
        var level = first.pressure
        var since = start
        trace.move(to: CGPoint(x: start, y: y(level)))
        var colors = [level.color.cgColor]
        var stops: [CGFloat] = [0]
        for reading in run.dropFirst() where reading.pressure != level {
            let target = x(reading.date)
            let a = y(level), b = y(reading.pressure)
            let span = min(abs(b - a) > 40 ? 18 : 14, (target - since) * 0.75)
            let shoulder = target - span
            trace.addLine(to: CGPoint(x: shoulder, y: a))
            trace.addCurve(to: CGPoint(x: target, y: b),
                           control1: CGPoint(x: shoulder + span * 0.62, y: a),
                           control2: CGPoint(x: target - span * 0.62, y: b))
            colors.append(level.color.cgColor)
            colors.append(reading.pressure.color.cgColor)
            stops.append((shoulder - start) / (end - start))
            stops.append((target - start) / (end - start))
            level = reading.pressure
            since = target
        }
        trace.addLine(to: CGPoint(x: end, y: y(level)))
        let gradient = colors.count > 1
            ? CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: stops)
            : nil
        func paint() {
            if let gradient {
                context.drawLinearGradient(gradient, start: CGPoint(x: start, y: 0), end: CGPoint(x: end, y: 0),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            } else {
                context.setFillColor(level.color.cgColor)
                context.fill(plot)
            }
        }
        context.saveGState()
        context.addPath(trace)
        context.addLine(to: CGPoint(x: end, y: plot.maxY))
        context.addLine(to: CGPoint(x: start, y: plot.maxY))
        context.closePath()
        context.clip()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        paint()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(areaFade, start: CGPoint(x: 0, y: plot.minY),
                                   end: CGPoint(x: 0, y: plot.maxY), options: [])
        context.endTransparencyLayer()
        context.restoreGState()

        context.saveGState()
        context.addPath(trace)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(2.4)
        context.replacePathWithStrokedPath()
        context.clip()
        paint()
        context.restoreGState()
    }

    private let areaFade = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                      colorComponents: [1, 0.32, 1, 0.065], locations: [0, 1], count: 2)!

    private func drawTrace() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: plot)
        var index = 0
        while index < samples.count {
            let first = samples[index]
            guard first.date <= now else { break }
            index += 1
            if first.pressure == .unknown { continue }
            if !first.live {
                // A notification represents one instant, never a continuous interval.
                context.setFillColor(first.pressure.color.cgColor)
                context.fillEllipse(in: CGRect(x: x(first.date) - 2, y: y(first.pressure) - 2, width: 4, height: 4))
                continue
            }
            let start = index - 1
            while index < samples.count {
                let next = samples[index]
                let seconds = next.date.timeIntervalSince(samples[index - 1].date)
                guard next.date <= now, next.live, next.pressure != .unknown,
                      seconds > 0, seconds <= 6 else { break }
                index += 1
            }
            // End at the last observation before a gap. Only the latest
            // sample can extend to the live edge while awaiting the next poll.
            let boundary = index < samples.count ? samples[index - 1].date : now
            drawRun(samples[start..<index], through: boundary, in: context)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 10,
                   color: NSColor = .secondaryLabelColor, bold: Bool = false) {
            let font = bold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size)
            (text as NSString).draw(at: NSPoint(x: x, y: y),
                                   withAttributes: [.font: font, .foregroundColor: color])
        }
        label(caption, x: 18, y: 9, size: 10, bold: true)
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        NSBezierPath(roundedRect: plot, xRadius: 5, yRadius: 5).fill()
        for state in states {
            label(state.title, x: 18, y: y(state) - 6, size: 10)
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: plot.minX, y: y(state)))
            grid.line(to: NSPoint(x: plot.maxX, y: y(state)))
            grid.lineWidth = 0.5
            grid.stroke()
        }
        drawTrace()
        label(tr("ago"), x: plot.minX, y: 140)
        label(tr("now"), x: plot.maxX - width(tr("now")), y: 140)
        label(tr(markers.isEmpty ? "gaps" : "hover"), x: plot.minX, y: 158, size: 9)
        drawEvents()
        if !samples.contains(where: { $0.pressure != .unknown && now.timeIntervalSince($0.date) <= 300 }) {
            label(tr("collecting"), x: plot.midX - width(tr("collecting"), size: 11) / 2, y: plot.midY - 6, size: 11)
        }
    }
}

// Noninteractive readings should stay legible even though they are not actions.
@MainActor
final class ReadingView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private let headline: Bool

    init(_ text: String, headline: Bool = false, secondary: Bool = false) {
        self.headline = headline
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: headline ? 26 : 22))
        label.font = .systemFont(ofSize: secondary ? 12 : 13, weight: headline ? .semibold : .regular)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.autoresizingMask = [.width]
        symbol.frame = NSRect(x: 15, y: 4, width: 18, height: 18)
        symbol.isHidden = !headline
        symbol.setAccessibilityElement(false)
        addSubview(symbol)
        addSubview(label)
        update(text)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ text: String, image: NSImage? = nil) {
        label.stringValue = text
        symbol.image = image
        let left: CGFloat = headline ? 39 : 16
        let size = label.fittingSize
        let needed = min(540, ceil(size.width) + left + 20)
        if needed > frame.width { setFrameSize(NSSize(width: needed, height: frame.height)) }
        label.frame = NSRect(x: left, y: floor((bounds.height - size.height) / 2),
                             width: bounds.width - left - 14, height: size.height)
        label.toolTip = needed >= 540 ? text : nil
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
    private var rows: [String: ReadingView] = [:]
    private var history = PressureHistory()
    private let chart = PressureChartView()
    private let publicAPIOnly = CommandLine.arguments.contains("--public-api-only")

    private var alertTimer: Timer?
    private var tracker = LimitTracker()
    private var limitChoice = 0
    private var limitBusy = false
    private var limitGeneration = UUID()

    private func limitLabel(_ choice: Int) -> String {
        if choice == 0 { return tr("off") }
        if choice < 0 {
            let percent = (Double(-choice) / 100).formatted(.percent)
            return "\(percent) · \(bytes(limitBytes(choice)))"
        }
        return bytes(limitBytes(choice))
    }

    private func limitBytes(_ choice: Int) -> UInt64 {
        choice < 0 ? stats.physicalBytes * UInt64(-choice) / 100 : UInt64(choice) * 1_073_741_824
    }

    @objc private func chooseLimit(_ item: NSMenuItem) {
        let choice = item.tag
        alertTimer?.invalidate()
        limitChoice = 0
        tracker = LimitTracker()
        let generation = UUID()
        limitGeneration = generation
        guard choice != 0 else { return }
        Task { @MainActor [self] in
            do {
                let center = UNUserNotificationCenter.current()
                let authorized = try await center.requestAuthorization(options: [.alert])
                guard generation == limitGeneration else { return }
                guard authorized else {
                    let alert = NSAlert()
                    alert.messageText = tr("denied")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                    return
                }
                limitChoice = choice
                checkLimit()
                let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.checkLimit() }
                }
                timer.tolerance = 1
                RunLoop.main.add(timer, forMode: .common)
                alertTimer = timer
            } catch {
                NSApp.activate(ignoringOtherApps: true)
                NSAlert(error: error).runModal()
            }
        }
    }

    private func checkLimit() {
        guard limitChoice != 0, !limitBusy else { return }
        limitBusy = true
        let generation = limitGeneration
        worker.async { [weak self] in
            let readings = ProcessSample.readProcesses()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.limitBusy = false
                guard self.limitGeneration == generation, self.limitChoice != 0 else { return }
                let threshold = self.limitBytes(self.limitChoice)
                let hits = self.tracker.update(readings, limit: threshold)
                guard !hits.isEmpty else { return }
                let message = UNMutableNotificationContent()
                message.title = tr("limitTitle", self.limitLabel(self.limitChoice))
                message.body = hits.sorted { $0.rss > $1.rss }.prefix(5)
                    .map { "\($0.name.prefix(48)) (\($0.pid)) · \(bytes($0.rss))" }.joined(separator: "\n")
                let request = UNNotificationRequest(identifier: UUID().uuidString, content: message, trigger: nil)
                UNUserNotificationCenter.current().add(request) { error in
                    if let error { NSLog("Memory Pressure Bar: %@", error.localizedDescription) }
                }
            }
        }
    }

    private let worker = DispatchQueue(label: "local.memorypressurebar.processes", qos: .utility)
    private var live: ProcessSample?
    private var spikes = SpikeLog()
    private var inFlight = 0
    private var recording = Recording()
    private var session: UUID?
    private var recordTimer: Timer?
    private var interval: Int = 15
    private let topMenu = NSMenu()
    private let spikeMenu = NSMenu()
    private let captureMenu = NSMenu()
    private let iconMenu = NSMenu()
    private var loginItem: NSMenuItem!
    private var compact = UserDefaults.standard.object(forKey: "compact") as? Bool ?? true
    private var shapes = UserDefaults.standard.object(forKey: "shapes") as? Bool ?? true
    private var sizeIndex = min(2, max(0, UserDefaults.standard.object(forKey: "dotSize") as? Int ?? 1))

    @discardableResult
    private func entry(_ menu: NSMenu, _ title: String, _ action: Selector? = nil,
                       submenu: NSMenu? = nil, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if action == nil && submenu == nil {
            item.view = ReadingView(title)
        }
        item.target = self
        item.isEnabled = action != nil || submenu != nil
        item.state = checked ? .on : .off
        if let submenu {
            submenu.autoenablesItems = false
            submenu.title = title
            item.submenu = submenu
        }
        menu.addItem(item)
        return item
    }

    private func setupFeatures(_ menu: NSMenu) {
        entry(menu, tr("processes"), submenu: topMenu)
        entry(menu, tr("spikes"), submenu: spikeMenu)
        entry(menu, tr("tracking"), submenu: captureMenu)
        menu.addItem(.separator())
        entry(menu, tr("appearance"), submenu: iconMenu)
        loginItem = entry(menu, tr("login"), #selector(toggleLogin))
        for child in [topMenu, spikeMenu, captureMenu, iconMenu] { child.delegate = self }
        updateLogin()
        showTop()
        showSpikes()
        showIconOptions()
        showCapture()
    }

    private func list(_ sample: ProcessSample?, in menu: NSMenu, previous: ProcessSample? = nil) {
        guard let sample else { entry(menu, tr("reading")); return }
        entry(menu, tr("sample", timeLabel(sample.time)))
        if sample.apps.isEmpty { entry(menu, tr("unavailable")) }
        for app in sample.top {
            var text = "\(app.name.prefix(54))    \(bytes(app.rss))"
            if let before = previous?.apps.first(where: { $0.name == app.name }), before.rss != app.rss {
                let up = app.rss > before.rss
                let delta = up ? app.rss - before.rss : before.rss - app.rss
                text += "   " + (up ? "+" : "−") + bytes(delta)
            }
            entry(menu, text)
        }
        entry(menu, tr("gradle", sample.gradle.map(String.init) ?? tr("unavailable")))
    }

    private var topVisible = false
    private var limitVisible = false
    private var previousLive: ProcessSample?
    private func showTop() {
        topMenu.removeAllItems()
        list(live, in: topMenu, previous: previousLive)
        topMenu.addItem(.separator())
        entry(topMenu, tr("refresh"), #selector(refreshList))
        let limits = NSMenu()
        limits.delegate = self
        entry(limits, tr("sustained"))
        for choice in [0, 1, 2, 4, 8, -10, -20, -30] {
            entry(limits, limitLabel(choice), #selector(chooseLimit(_:)), checked: choice == limitChoice).tag = choice
        }
        entry(topMenu, tr("limit"), submenu: limits)
    }

    private func showSpikes() {
        spikeMenu.removeAllItems()
        if let (old, new, time) = spikes.lastChange {
            entry(spikeMenu, tr("change", "\(old.title) → \(new.title) · \(timeLabel(time))"))
            spikeMenu.addItem(.separator())
        }
        if spikes.items.isEmpty { entry(spikeMenu, tr("noSpikes")) }
        for spike in spikes.items.prefix(6) {
            let details = NSMenu()
            entry(details, spike.detail)
            entry(details, spike.swapText)
            entry(details, tr("clue"))
            details.addItem(.separator())
            list(spike.sample, in: details)
            entry(spikeMenu, spike.headline, submenu: details)
        }
    }

    private func timeLabel(_ time: Date) -> String {
        DateFormatter.localizedString(from: time, dateStyle: .none, timeStyle: .medium)
    }

    private var baseline: ProcessSample?
    private var wakeGeneration = UUID()
    private func updateMarkers() {
        chart.markers = spikes.items.filter { (0...300).contains(chart.now.timeIntervalSince($0.time)) }
    }

    // Keep one recent comparison point, separate from opt-in CSV history.
    private func collect(incident: Date? = nil, recordingID: UUID? = nil, baselineOnly: Bool = false) {
        if inFlight > 0 && incident == nil && recordingID == nil { return }
        let before = incident == nil ? nil : baseline
        let generation = wakeGeneration
        let state = origin == "kernel" ? pressure : Pressure.unknown
        let swap = stats.swapUsedBytes
        inFlight += 1
        worker.async { [weak self] in
            let sample: ProcessSample
            if baselineOnly {
                let groups = ProcessSample.grouped(ProcessSample.readProcesses())
                sample = ProcessSample(time: Date(), apps: groups, gradle: nil)
            } else { sample = ProcessSample.read() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight -= 1
                guard generation == self.wakeGeneration else { return }
                if !sample.apps.isEmpty { self.baseline = sample }
                if baselineOnly {
                    if self.topVisible && self.live == nil { self.collect() }
                    return
                }
                self.previousLive = self.live
                self.live = sample
                if let incident {
                    self.spikes.attach(sample, to: incident, before: before)
                    self.updateMarkers()
                }
                if let recordingID, recordingID == self.session {
                    self.recording.append(.init(time: sample.time, apps: sample.apps, pressure: state, swap: swap))
                }
                if self.topVisible && !self.limitVisible { self.showTop() }
            }
        }
    }
    @objc private func refreshList() { collect() }

    private func showCapture() {
        captureMenu.removeAllItems()
        entry(captureMenu, tr("local"))
        entry(captureMenu, tr("reports", String(recording.points.count)))
        entry(captureMenu, tr(session == nil ? "record" : "stop"), #selector(toggleRecording))
        let rates = NSMenu()
        for seconds in [5, 15, 60] {
            let duration = Measurement(value: Double(seconds), unit: UnitDuration.seconds)
            let title = duration.formatted(.measurement(width: .abbreviated, usage: .asProvided))
            entry(rates, title, #selector(setInterval(_:)), checked: interval == seconds).tag = seconds
        }
        entry(captureMenu, tr("interval"), submenu: rates).isEnabled = session == nil
        let recent = NSMenu()
        for sample in recording.points.suffix(12).reversed() {
            let details = NSMenu()
            entry(details, tr("swap", bytes(sample.swap)))
            if sample.apps.isEmpty { entry(details, tr("unavailable")) }
            for app in sample.apps.prefix(10) { entry(details, "\(app.name.prefix(54))   \(bytes(app.rss))") }
            entry(recent, "\(timeLabel(sample.time)) · \(sample.pressure.title)", submenu: details)
        }
        entry(captureMenu, tr("recent"), submenu: recent).isEnabled = !recording.points.isEmpty
        entry(captureMenu, tr("export"), #selector(exportCSV)).isEnabled = !recording.points.isEmpty
        entry(captureMenu, tr("clear"), #selector(clearRecording)).isEnabled = session == nil && !recording.points.isEmpty
    }

    @objc private func setInterval(_ item: NSMenuItem) { interval = item.tag }
    @objc private func clearRecording() { recording = Recording() }
    @objc private func toggleRecording() {
        if session != nil {
            recordTimer?.invalidate()
            recordTimer = nil
            session = nil
        } else {
            let id = UUID()
            session = id
            refresh()
            collect(recordingID: id)
            let timer = Timer(timeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.session == id, self.inFlight == 0 else { return }
                    self.refresh()
                    self.collect(recordingID: id)
                }
            }
            recordTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        captureMenu.supermenu?.items.first(where: { $0.submenu === captureMenu })?.title = (session == nil ? "" : "●  ") + tr("tracking")
    }

    @objc private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MemoryPressureBar.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let report = recording
        worker.async {
            do { try report.csv().write(to: destination, atomically: true, encoding: .utf8) }
            catch { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
        }
    }

    private func showIconOptions() {
        iconMenu.removeAllItems()
        entry(iconMenu, tr("compact"), #selector(toggleCompact), checked: compact)
        entry(iconMenu, tr("shapes"), #selector(toggleShapes), checked: shapes)
        iconMenu.addItem(.separator())
        for (index, key) in ["small", "medium", "large"].enumerated() {
            entry(iconMenu, tr(key), #selector(changeSize(_:)), checked: sizeIndex == index).tag = index
        }
    }
    @objc private func toggleCompact() {
        compact.toggle()
        UserDefaults.standard.set(compact, forKey: "compact")
        render()
    }
    @objc private func toggleShapes() {
        shapes.toggle()
        UserDefaults.standard.set(shapes, forKey: "shapes")
        render()
    }
    @objc private func changeSize(_ item: NSMenuItem) {
        sizeIndex = item.tag
        UserDefaults.standard.set(sizeIndex, forKey: "dotSize")
        render()
    }
    private func updateLogin() {
        let status = SMAppService.mainApp.status
        loginItem.title = tr(status == .requiresApproval ? "approve" : "login")
        loginItem.state = status == .enabled ? .on : .off
    }
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.informativeText = tr("loginError") + "\n" + error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        updateLogin()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep repeated launches from creating multiple menu bar icons.
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        addRow("pressure", to: menu)
        addRow("explanation", to: menu)
        let chartItem = NSMenuItem()
        chartItem.view = chart
        menu.addItem(chartItem)
        menu.addItem(.separator())
        for key in ["used", "total", "free", "wired", "compressed", "swap", "allocated"] {
            addRow(key, to: menu)
        }
        menu.addItem(.separator())
        addRow("source", to: menu)
        setupFeatures(menu)
        let activity = NSMenuItem(title: tr("openMonitor"), action: #selector(openActivityMonitor), keyEquivalent: "")
        activity.target = self
        menu.addItem(activity)
        let quit = NSMenuItem(title: tr("quit"), action: #selector(quit), keyEquivalent: "q")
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
        let view = ReadingView("", headline: key == "pressure", secondary: key == "source" || key == "explanation")
        row.view = view
        rows[key] = view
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
        let readingTime = observedAt ?? now
        if spikes.observe(pressure, swap: stats.swapUsedBytes, at: readingTime) {
            collect(incident: readingTime)
        } else if baseline.map({ now.timeIntervalSince($0.time) >= 14 }) ?? true {
            collect(baselineOnly: true)
        }
        chart.now = now
        chart.samples = history.samples
        updateMarkers()
        render()
    }

    private func render() {
        let sourceText: String
        if origin == "kernel" {
            sourceText = tr("live")
        } else if let observedAt {
            let time = DateFormatter.localizedString(from: observedAt, dateStyle: .none, timeStyle: .medium)
            sourceText = tr("lastSignal", time)
        } else {
            sourceText = tr("noReading")
        }
        let headline = tr(origin == "notification" ? "lastPressure" : "pressure", pressure.title)
        rows["pressure"]?.update(headline, image: pressure.icon(shapes: shapes))
        rows["explanation"]?.update(pressure.explanation)
        rows["used"]?.update(tr("used", bytes(stats.usedBytes)))
        rows["total"]?.update(tr("total", bytes(stats.physicalBytes)))
        rows["free"]?.update(tr("free", bytes(stats.freeBytes)))
        rows["wired"]?.update(tr("wired", bytes(stats.wiredBytes)))
        rows["compressed"]?.update(tr("compressed", bytes(stats.compressorBytes)))
        rows["swap"]?.update(tr("swap", bytes(stats.swapUsedBytes)))
        rows["allocated"]?.update(tr("allocated", bytes(stats.swapAllocatedBytes)))
        rows["source"]?.update(sourceText)
        statusItem.button?.image = pressure.icon(shapes: shapes, sizeIndex: sizeIndex)
        statusItem.button?.imagePosition = compact ? .imageOnly : .imageLeading
        statusItem.button?.title = compact ? "" : " " + pressure.title
        statusItem.button?.toolTip = [headline, sourceText, tr("total", bytes(stats.physicalBytes)),
                                      tr("swap", bytes(stats.swapUsedBytes))].joined(separator: "\n")
        statusItem.button?.setAccessibilityLabel(headline)
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu.supermenu === topMenu { limitVisible = true }
        else if menu === topMenu {
            topVisible = true
            showTop()
            if live.map({ Date().timeIntervalSince($0.time) > 5 }) ?? true { collect() }
        } else if menu === spikeMenu { showSpikes() }
        else if menu === iconMenu { showIconOptions() }
        else if menu === captureMenu { showCapture() }
        else if menu === statusItem.menu {
            refresh()
            chart.startTracking()
            updateLogin()
            if live.map({ Date().timeIntervalSince($0.time) > 5 }) ?? true { collect() }
        }
    }
    func menuDidClose(_ menu: NSMenu) {
        if menu === statusItem.menu { chart.stopTracking() }
        if menu === topMenu { topVisible = false }
        if menu.supermenu === topMenu { limitVisible = false }
    }

    @objc private func didWake(_ notification: Notification) {
        pressure = .unknown
        origin = "none"
        observedAt = nil
        _ = spikes.observe(.unknown, swap: nil, at: Date())
        tracker = LimitTracker()
        wakeGeneration = UUID()
        baseline = nil
        live = nil
        previousLive = nil
        refresh()
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        alertTimer?.invalidate()
        recordTimer?.invalidate()
        timer?.invalidate()
        pressureSource?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}

// A read-only diagnostic path allows validation without launching the UI or
// creating artificial memory pressure on the user's machine.
if CommandLine.arguments.contains("--check-processes") {
    let sample = ProcessSample.read()
    print("Groups:", sample.apps.count, "Top:", sample.top.count, "Gradle query:", sample.gradle != nil)
    guard !sample.apps.isEmpty else { exit(1) }
} else if CommandLine.arguments.contains("--check-language") {
    print(Bundle.main.preferredLocalizations.first ?? "?", tr("pressure", Pressure.normal.title))
} else if CommandLine.arguments.contains("--snapshot") {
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
    if CommandLine.arguments.contains("--preview-light") { NSApp.appearance = NSAppearance(named: .aqua) }
    let chart = PressureChartView()
    let now = Date()
    chart.now = now
    chart.caption = tr("preview").localizedUppercase
    chart.samples = stride(from: 0, through: 300, by: 5).map { seconds in
        let state: Pressure = seconds < 90 ? .normal : seconds < 150 ? .warning : seconds < 195 ? .critical : .normal
        return PressureSample(date: now.addingTimeInterval(Double(seconds - 300)), pressure: state, live: true)
    }
    if CommandLine.arguments.contains("--preview-gaps") {
        // Windows with missing data, a single event and a one-poll peak.
        chart.samples = chart.samples.enumerated().compactMap { index, sample -> PressureSample? in
            if (6...14).contains(index) || (40...48).contains(index) { return nil }
            if index == 51 { return PressureSample(date: sample.date, pressure: .warning, live: false) }
            if index == 52 { return PressureSample(date: sample.date, pressure: .unknown, live: false) }
            if (31...38).contains(index) { return PressureSample(date: sample.date, pressure: .normal, live: true) }
            return sample
        }
    }
    var preview = SpikeLog()
    for point in chart.samples {
        let swap: UInt64 = point.pressure == .critical ? 805306368 : 536870912
        if preview.observe(point.live ? point.pressure : .unknown, swap: swap, at: point.date) {
            let before = ProcessSample(time: point.date.addingTimeInterval(-15), apps: [
                AppRSS(name: "Editor", rss: 2147483648), AppRSS(name: "Safari", rss: 536870912)], gradle: nil)
            let after = ProcessSample(time: point.date, apps: [
                AppRSS(name: "Editor", rss: 2147483648), AppRSS(name: "Safari", rss: 939524096)], gradle: nil)
            preview.attach(after, to: point.date, before: before)
        }
    }
    chart.markers = preview.items
    precondition(chart.markers.count == 2)
    let peak = chart.markerPosition(chart.markers[0])
    precondition(chart.hover(at: peak) == chart.markers[0].time)
    precondition(chart.hover(at: .zero) == nil)
    if CommandLine.arguments.contains("--preview-hover") {
        let index = CommandLine.arguments.contains("--preview-warning") ? 1 : 0
        precondition(chart.hover(at: chart.markerPosition(chart.markers[index])) == chart.markers[index].time)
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
    precondition(history.samples.count == 2 && history.samples.last?.pressure == .warning)
    history.append(PressureSample(date: now.addingTimeInterval(0.2), pressure: .warning, live: true), now: now)
    precondition(history.samples.count == 2)
    let fixture = "  1 500 /Applications/Example App.app/Contents/MacOS/Example App\n"
        + "2 250 /Applications/Example App.app/Contents/Helpers/Web.app/Web\n3 600 /bin/other\n"
    let apps = ProcessSample.grouped(ProcessSample.parse(fixture))
    precondition(apps == [AppRSS(name: "Example App", rss: 750*1024), AppRSS(name: "other", rss: 600*1024)])
    var log = SpikeLog()
    precondition(!log.observe(.warning, swap: 0, at: now.addingTimeInterval(-2)))
    precondition(!log.observe(.normal, swap: 0, at: now.addingTimeInterval(-1)))
    precondition(log.observe(.warning, swap: 0, at: now))
    precondition(!log.observe(.warning, swap: 0, at: now))
    precondition(log.observe(.critical, swap: 100, at: now.addingTimeInterval(1)))
    let prior = ProcessSample(time: now.addingTimeInterval(-15),
                              apps: [.init(name: "Example App", rss: 750*1024), .init(name: "other", rss: 10*1024)], gradle: nil)
    log.attach(.init(time: now, apps: apps, gradle: 0), to: now, before: prior)
    precondition(log.items[1].sample?.top.first?.name == "Example App")
    precondition(log.items[1].growth == AppRSS(name: "other", rss: 590*1024))
    precondition(log.items[1].interval == 15)
    var noBaseline = log.items[0]
    noBaseline.attach(.init(time: now.addingTimeInterval(1), apps: apps, gradle: 0),
                      before: .init(time: now.addingTimeInterval(-31), apps: prior.apps, gradle: nil))
    precondition(noBaseline.growth == nil && noBaseline.sample?.top.first == apps.first)
    precondition(!log.observe(.warning, swap: 0, at: now.addingTimeInterval(1.5)))
    for i in 2...12 { _ = log.observe(i % 2 == 0 ? .normal : .warning, swap: nil, at: now.addingTimeInterval(Double(i))) }
    precondition(log.items.count == 7)
    precondition(!log.observe(.critical, swap: 0, at: now.addingTimeInterval(400)))
    precondition(log.items.count == 6 && log.items.last?.time != now)
    print("Passed rising edges, gaps, matched RSS growth, stale baseline and marker retention.")
    var report = Recording()
    for i in 0...360 {
        report.append(.init(time: now.addingTimeInterval(Double(i)), apps: apps, pressure: .normal, swap: 0))
    }
    precondition(report.points.count == 360 && report.csv().contains(",\"Example App\",768000,normal,0"))
    precondition(Recording.field("=1+1") == "\"'=1+1\"")
    precondition(Recording.field("a,b\"") == "\"a,b\"\"\"")
    var limits = LimitTracker()
    let large = ProcessReading(pid: 20, name: "Example", rss: 301)
    let small = ProcessReading(pid: 20, name: "Example", rss: 300)
    precondition(limits.update([large], limit: 300).isEmpty)
    precondition(limits.update([large], limit: 300).count == 1)
    precondition(limits.update([large], limit: 300).isEmpty)
    precondition(limits.update([small], limit: 300).isEmpty)
    precondition(limits.update([large], limit: 300).isEmpty)
    precondition(limits.update([large], limit: 300).count == 1)
    print("Passed sustained threshold, deduplication and rearming.")
    print("Passed process grouping, spike history, CSV escaping and retention.")
    print("Passed: pressure mapping, unknown values, coalesced events, four icons, history expiry and deduplication.")
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
}
