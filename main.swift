// メニューバーに Mac の負荷を常に出す。押すと、重くしているプログラムの内訳が出る。
import AppKit

struct Load {
    var cpu = 0.0          // 全コアの使用率（0〜1）
    var queue = 0.0        // 1 分の平均で、動きたい処理の数 ÷ コア数。1 を超えると順番待ち
    var averages = [0.0, 0.0, 0.0]
    var memoryUsed = 0.0, memoryTotal = 0.0, swapUsed = 0.0
    var memoryLevel: Int32 = 1 // 1 余裕あり、2 不足ぎみ、4 不足
}

final class Meter {
    private var before: host_cpu_load_info?
    let cores = Double(ProcessInfo.processInfo.activeProcessorCount)

    func read() -> Load {
        var load = Load()
        load.cpu = cpu()
        getloadavg(&load.averages, 3)
        load.queue = load.averages[0] / cores
        load.memoryTotal = Double(ProcessInfo.processInfo.physicalMemory)
        load.memoryUsed = memory()
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { load.swapUsed = Double(swap.xsu_used) }
        size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &load.memoryLevel, &size, nil, 0)
        return load
    }

    private func cpu() -> Double {
        var now = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &now) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard ok == KERN_SUCCESS else { return 0 }
        defer { before = now }
        guard let before else { return 0 }
        let (a, b) = (now.cpu_ticks, before.cpu_ticks)
        // 並びは user, system, idle, nice。桁あふれは &- で吸収する。
        let idle = Double(a.2 &- b.2)
        let busy = Double(a.0 &- b.0) + Double(a.1 &- b.1) + Double(a.3 &- b.3)
        return busy + idle > 0 ? busy / (busy + idle) : 0
    }

    private func memory() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard ok == KERN_SUCCESS else { return 0 }
        // アクティビティモニタの「使用済みメモリ」と同じ数え方：アプリ＋固定＋圧縮。
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        return (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * Double(getpagesize())
    }
}

/// 同じ名前のプログラムをまとめた、CPU の多い順。
func heaviest(_ limit: Int) -> [(name: String, count: Int, cpu: Double)] {
    let ps = Process(), out = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-Aceo", "pcpu=,comm="]
    ps.standardOutput = out
    guard (try? ps.run()) != nil else { return [] }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    var found: [String: (count: Int, cpu: Double)] = [:]
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let cpu = Double(parts[0]) else { continue }
        var name = parts[1].trimmingCharacters(in: .whitespaces)
        if let helper = name.range(of: " Helper") { name = String(name[..<helper.lowerBound]) }
        let old = found[name] ?? (0, 0)
        found[name] = (old.count + (cpu >= 0.1 ? 1 : 0), old.cpu + cpu)
    }
    return found.filter { $0.value.cpu >= 1 }.sorted { $0.value.cpu > $1.value.cpu }.prefix(limit)
        .map { ($0.key, $0.value.count, $0.value.cpu) }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item: NSStatusItem = {
        // 左端に置くと、ノッチや「«」に隠れる。はじめだけ右寄りに置き、動かしたあとはその位置を守る。
        let position = "NSStatusItem Preferred Position load"
        if UserDefaults.standard.object(forKey: position) == nil { UserDefaults.standard.set(260, forKey: position) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "load"
        return item
    }()
    private var profiles = Profile.read() ?? []
    private var selected: Profile? {
        let key = UserDefaults.standard.string(forKey:"profile")
        return profiles.first { $0.key == key } ?? profiles.first
    }
    private var pipeline: Pipeline? {
        guard let data = selected?.data, data.valid else { return nil }
        return data
    }
    private var failed: Bool { configError || selected?.failed == true }
    private var configError = false
    private var refreshing = false
    private var nextRefresh = Date.distantPast
    private func refresh() {
        guard !refreshing, Date() >= nextRefresh,
              let script = Bundle.main.path(forResource: "metrics", ofType:"py") else { return }
        refreshing = true
        nextRefresh = Date().addingTimeInterval(120)
        DispatchQueue.global(qos: .utility).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            task.arguments = ["-B", script]
            task.standardOutput = FileHandle.nullDevice
            var ok = false
            do {
                try task.run()
                task.waitUntilExit()
                ok = task.terminationStatus == 0
            } catch { NSLog("集計の起動に失敗 %@", error.localizedDescription) }
            let result = ok ? Profile.read() : nil
            DispatchQueue.main.async {
                self.refreshing = false
                self.configError = result == nil
                if let result { self.profiles = result }
                self.shown = ""
            }
        }
    }
    private var shown = ""
    private let meter = Meter()
    private var load = Load()
    private var timer: Timer?
    private var programs: [(name: String, count: Int, cpu: Double)]?
    private var open = false

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        _ = meter.read()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 1
        // メニューを開いている間も動かす。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.update() }
    }

    private func update() {
        refresh()
        load = meter.read()
        // 混み具合の色：コア数の 1 倍までは普通、2 倍まで橙、それより上は赤。
        let color: NSColor? = load.queue > 2 || load.memoryLevel >= 4 ? .systemRed
            : load.queue > 1 || load.memoryLevel >= 2 ? .systemOrange : nil
        // 絵を替えるたびに OS のメニューバーが重い描き直しをするので、5% 刻み・0.5 倍刻みで替える。
        let lines = [
            String(format: "CPU %.0f%%", (load.cpu * 20).rounded() * 5),
            String(format: "待ち %.1f倍", (load.queue * 2).rounded() / 2),
        ]
        let menuNeedsRefresh = item.menu?.highlightedItem?.submenu == nil
        let warning = failed || pipeline?.stale == true
        let extra = ["M", "R"].enumerated().map { i, key in
            guard let pipeline else { return key + " —" }
            let signal = i == 1 && pipeline.deploying ? "▶" : " "
            return "\(key)\(signal)\(pipeline.count(i))  \(pipeline.completed[i][11])/h"
        }
        let text = (lines + extra).joined(separator: " ") + (warning ? " !" : "")
        item.button?.toolTip = (selected?.name ?? "GitHub") + "\nM マージ / R \(pipeline?.release ?? "リリース")\n待ち件数・直近60分の完了数・12時間の推移" + (warning ? "\n更新停止" : "")
        if text != shown {
            shown = text
            item.button?.image = picture(lines + extra, color, warning)
            item.button?.setAccessibilityLabel("Mac の負荷 " + text)
        }
        if open && menuNeedsRefresh { fill() }
    }

    /// 2 段の小さな文字。幅を取ると、メニューバーの「«」に隠れる。
    private func picture(_ lines: [String], _ color: NSColor?, _ warning: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let texts = lines.map {
            NSAttributedString(string: $0, attributes: [.font: font, .foregroundColor: color ?? .black])
        }
        // 桁が変わるたびに、となりの絵が動かないように幅を決めておく。
        let widest = NSAttributedString(string: "待ち 10.0倍", attributes: [.font: font]).size().width
        let cpuWidth = ceil(max(widest, texts.prefix(2).map { $0.size().width }.max() ?? 0))
        let column = cpuWidth+9
        let graph = column + ceil(max(57, texts.suffix(2).map { $0.size().width }.max() ?? 0))+4
        let size = NSSize(width: graph+37, height: 22)
        let image = NSImage(size: size)
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        for (text, y) in zip(texts, [10.5, 0.0]) {
            text.draw(at: NSPoint(x: (cpuWidth - text.size().width) / 2, y: y))
        }
        (color ?? NSColor.black).withAlphaComponent(0.4).setFill()
        NSRect(x:cpuWidth+4,y:2,width:0.7,height:18).fill()
        for i in 0...1 {
            let y = i == 0 ? 10.5 : 0.0
            texts[2+i].draw(at: NSPoint(x: column, y:y))
            if warning {
                ("!" as NSString).draw(at: NSPoint(x:graph,y:y),withAttributes:[.font:font,.foregroundColor:color ?? NSColor.black])
            } else if let values = pipeline?.completed[i] {
                let high = CGFloat(max(1,values.max()!))
                for (j,v) in values.enumerated() {
                    (color ?? NSColor.black).withAlphaComponent(v == 0 ? 0.32 : 1).setFill()
                    NSRect(x:graph+CGFloat(j*3),y:y+2,width:2,height:max(v == 0 ? 1 : 2,8*CGFloat(v)/high)).fill()
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(bitmap)
        // 普通のときは、明るい・暗いメニューバーに合わせて OS が色を付ける。
        image.isTemplate = color == nil
        return image
    }

    func menuWillOpen(_: NSMenu) { open = true; fill(); look() }
    func menuDidClose(_: NSMenu) { open = false }

    private func look() {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = heaviest(8)
            // メニューを開いている間は、ふつうの順番では届かないことがある。
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { self.programs = found; if self.open { self.fill() } }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private func fill() {
        guard let menu = item.menu else { return }
        menu.removeAllItems()
        func line(_ left: String, _ right: String, color: NSColor = .labelColor) {
            let row = NSMenuItem()
            let view = NSView(frame:NSRect(x:0,y:0,width:348,height:24))
            view.autoresizingMask = [.width]
            for (title, trailing) in [(right,true),(left,false)] {
                let label = NSTextField(labelWithString:title)
                label.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
                label.textColor = color
                label.sizeToFit()
                let x = trailing ? view.bounds.width-16-label.frame.width : 16
                label.setFrameOrigin(NSPoint(x:x,y:(24-label.frame.height)/2))
                label.autoresizingMask = trailing ? [.minXMargin] : [.maxXMargin]
                view.addSubview(label)
            }
            row.view = view
            menu.addItem(row)
        }
        func short(_ value: String, width: CGFloat) -> String {
            let attrs: [NSAttributedString.Key:Any] = [.font:NSFont.menuFont(ofSize:14)]
            var text = value
            while !text.isEmpty && (text as NSString).size(withAttributes:attrs).width > width { text.removeLast() }
            return text == value ? text : text+"…"
        }
        func action(_ title:String, _ selector:Selector, _ value:Any? = nil, in parent:NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title:title,action:selector,keyEquivalent:"")
            item.target = self
            item.representedObject = value
            parent.addItem(item)
            return item
        }
        if profiles.count > 1 {
            let choice = NSMenuItem(title:short("リポジトリ · \(selected?.name ?? "")", width:255),action:nil,keyEquivalent:"")
            let list = NSMenu()
            for profile in profiles {
                let totals: String = profile.data.flatMap { $0.valid ? "    M \($0.count(0)) · R \($0.count(1))" : nil } ?? ""
                let row = action(profile.name + totals + (profile.failed ? " ⚠" : ""), #selector(selectProfile(_:)), profile.key, in:list)
                row.state = profile.key == selected?.key ? .on : .off
            }
            choice.submenu = list
            menu.addItem(choice)
        }
        if let pipeline {
            let chart = NSMenuItem()
            chart.view = PipelineGraph(pipeline, failed:failed)
            menu.addItem(chart)
            if let url = pipeline.url("job") ?? pipeline.url("release"), let rawStatus = pipeline.status {
                let status = rawStatus.replacingOccurrences(of:"配備",with:"リリース")
                let row = action("↗  " + short(status,width:240), #selector(openLink(_:)), url, in:menu)
                row.toolTip = status
            }
            let sources = NSMenu()
            for (key,title) in [("merge","マージ候補"),("merged","マージ済みのPR"),("release","リリース記録"),
                                ("job","リリースジョブ"),("latest","直近のリリース成功記録"),("diff",pipeline.deploying && !pipeline.generic ? "リリース対象の差分" : "未リリースの差分"),("waiting","次回リリースの差分")] {
                if let url = pipeline.url(key) { _ = action(title,#selector(openLink(_:)),url,in:sources) }
            }
            if sources.numberOfItems > 0 {
                let links = NSMenuItem(title:"GitHub で確認",action:nil,keyEquivalent:"")
                links.submenu = sources
                menu.addItem(links)
            }
        } else {
            line("GitHub", failed ? "更新失敗" : "集計中…")
        }
        menu.addItem(.separator())
        if configError { line("設定・更新エラー", "設定を確認してください", color:.systemOrange) }
        _ = action("設定ファイルを開く…",#selector(settings),in:menu)
        _ = action("今すぐ更新",#selector(forceRefresh),in:menu)
        menu.addItem(.separator())
        let giga = { (bytes: Double) in String(format: "%.1f GB", bytes / 1_073_741_824) }
        let state = load.queue > 2 ? "とても混んでいます" : load.queue > 1 ? "混んでいます" : "余裕があります"
        menu.addItem(.sectionHeader(title: state))
        line("CPU", String(format: "%.0f%%", load.cpu * 100))
        line("順番待ち", String(format: "コア数の %.1f 倍", load.queue))
        line("1 分・5 分・15 分の平均", load.averages.map { String(format: "%.0f", $0) }.joined(separator: " ・ "))
        line("メモリ", "\(giga(load.memoryUsed)) / \(giga(load.memoryTotal))",
             color: load.memoryLevel >= 4 ? .systemRed : load.memoryLevel >= 2 ? .systemOrange : .labelColor)
        line("スワップ", giga(load.swapUsed))
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "重いプログラム（100% = 1 コア分）"))
        if let programs {
            for program in programs.prefix(4) {
                line(short(program.count > 1 ? "\(program.name) ×\(program.count)" : program.name,width:222), String(format: "%.0f%%", program.cpu))
            }
            if programs.count > 4 {
                let more = NSMenuItem(title:"ほかのプログラム",action:nil,keyEquivalent:"")
                let list = NSMenu()
                for p in programs.dropFirst(4) {
                    let name = p.count > 1 ? "\(p.name) ×\(p.count)" : p.name
                    list.addItem(withTitle:name + String(format:"   %.0f%%",p.cpu),action:nil,keyEquivalent:"")
                }
                more.submenu = list
                menu.addItem(more)
            }
        } else { line("調べています…", "") }
        menu.addItem(.separator())
        let monitor = NSMenuItem(title: "アクティビティモニタを開く", action: #selector(openMonitor), keyEquivalent: "")
        let quit = NSMenuItem(title: "終了（次のログインで再び始まります）", action: #selector(quit), keyEquivalent: "")
        for button in [monitor, quit] { button.target = self; menu.addItem(button) }
        let width = menu.size.width
        for view in menu.items.compactMap({ $0.view }) {
            view.setFrameSize(NSSize(width:width,height:view.frame.height))
        }
    }

    @objc private func selectProfile(_ sender:NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        UserDefaults.standard.set(key,forKey:"profile")
        shown = ""
        update()
    }
    @objc private func openLink(_ sender:NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }
    @objc private func settings() {
        let file = Profile.directory.appendingPathComponent("settings.json")
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.TextEdit") {
            NSWorkspace.shared.open([file],withApplicationAt:editor,configuration:NSWorkspace.OpenConfiguration(), completionHandler:nil)
        } else { NSWorkspace.shared.open(file) }
    }
    @objc private func forceRefresh() {
        nextRefresh = .distantPast
        refresh()
    }

    @objc private func openMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

if CommandLine.arguments.contains("--once") {
    let meter = Meter()
    _ = meter.read()
    Thread.sleep(forTimeInterval: 1)
    print(meter.read())
    for program in heaviest(8) { print(program) }
    exit(0)
}
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { App() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
