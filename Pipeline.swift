import AppKit

struct Pipeline: Decodable {
    let title, releaseLabel: String?
    var generic: Bool { releaseLabel != nil }
    func count(_ i: Int) -> String { waiting(i) < 0 ? "—" : String(waiting(i)) }
    func summary(_ i: Int) -> String {
        let unit = generic ? (i == 0 ? " PR" : " コミット") : " PR"
        let progress = generic || i == 1 ? "" : "   処理中 \(active[i])"
        return "待ち \(count(i))\(unit)\(progress)   完了 \(completed[i][11])/h"
    }
    let periods: [[Int?]]?
    var totals: [[Int?]] {
        guard let periods, (2...3).contains(periods.count), periods.allSatisfy({ $0.count==4 }) else { return [] }
        return periods
    }
    let time, prod, held: Int
    var release: String { releaseLabel ?? "リリース" }
    let samples, completed: [[Int]]
    let active: [Int]
    let deploying: Bool
    let links: [String:String]?
    let status, phase: String?
    func url(_ key: String) -> URL? {
        guard let value = links?[key], let url = URL(string:value),
              url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil else { return nil }
        return url
    }
    var valid: Bool {
        active.count == 2 && completed.count == 2 && completed.allSatisfy({ $0.count == 12 })
        && !samples.isEmpty && samples.allSatisfy({ $0.count == 3 })
    }
    var stale: Bool { Date().timeIntervalSince1970 - Double(time) > 320 }
    func waiting(_ i: Int) -> Int { samples.last![i+1] }
    func clock(_ t: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = t == prod && time - prod > 86400 ? "M/d HH:mm" : "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(t)))
    }
}

struct Profile: Decodable {
    let key, name: String
    let failed: Bool
    let data: Pipeline?
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacLoadBar")
    static func read() -> [Profile]? {
        guard let json = try? Data(contentsOf:directory.appendingPathComponent("profiles.json")),
              let profiles = try? JSONDecoder().decode([Profile].self, from:json),
              !profiles.isEmpty else { return nil }
        return profiles
    }
}

final class PipelineGraph: NSView {
    let data: Pipeline
    let failed: Bool
    override var isFlipped: Bool { true }
    init(_ data: Pipeline, failed: Bool) {
        self.data = data
        self.failed = failed
        super.init(frame: NSRect(x: 0, y: 0, width: 348, height: data.totals.isEmpty ? 245 : 265 + CGFloat(data.totals.count)*19))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([0,1].map { i in
            "\(i == 0 ? "マージ" : data.release) \(data.summary(i))"
        }.joined(separator: "。"))
    }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor:.pointingHand)
    }
    func link(at pt: NSPoint) -> URL? {
        guard bounds.contains(pt) else { return nil }
        if pt.y >= 243 {
            let row = Int((pt.y-263)/19)
            guard pt.y>=263, row<data.totals.count else { return nil }
            return data.url(row==0 ? "merged" : "latest") ?? data.url("release")
        }
        let slot = min(11,max(0,Int((pt.x-16)*12/(bounds.width-32))))
        let merge = pt.y < 124
        let key = (merge ? "m" : "r") + String(slot)
        let graph = (70...114).contains(pt.y) || (147...191).contains(pt.y)
        let fallback = merge ? data.url("merge") : (data.url("job") ?? data.url("release"))
        return (graph ? data.url(key) : nil) ?? fallback
    }
    override func mouseUp(with event: NSEvent) {
        if let url = link(at:convert(event.locationInWindow, from:nil)) {
            enclosingMenuItem?.menu?.cancelTracking()
            NSWorkspace.shared.open(url)
        }
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let left: CGFloat = 16, width = bounds.width - 32
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 11,
                  _ color: NSColor = .secondaryLabelColor, _ weight: NSFont.Weight = .regular, right: Bool = false) {
            let str = NSAttributedString(string: s, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color])
            str.draw(at: NSPoint(x: right ? x-str.size().width : x, y: y))
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor, _ r: CGFloat = 0) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x:x, y:y, width:w, height:h), xRadius:r, yRadius:r).fill()
        }
        text(String((data.title ?? "GitHub").prefix(18)), left, 3, 13, .labelColor, .bold)
        let status = failed || data.stale ? "更新停止 · 前回 " : "更新 "
        text(status+data.clock(data.time), left+width, 4, 11, failed || data.stale ? .systemOrange : .secondaryLabelColor, right:true)
        text("━ 待ち", left, 26, 11, .labelColor)
        text(data.generic ? "▰ 完了数 / 時間" : "▰ 完了 PR / 時間", left+57, 26)
        text("直近12時間", left+width, 26, right:true)
        for i in 0...1 {
            let color: NSColor = i == 0 ? .systemBlue : .systemTeal
            let y: CGFloat = 47 + 77 * CGFloat(i)
            text(i == 0 ? "マージ" : data.release, left, y, 13, .labelColor, .semibold)
            text(data.summary(i),
                 left+width, y+1, 12, .labelColor, .medium, right:true)
            let top = y+23, bottom = top+44
            let values = data.completed[i]
            let peak = max(1, values.max()!, data.samples.map { $0[i+1] }.max()!)
            let step = width/12
            rect(left, top, width, 46, NSColor.labelColor.withAlphaComponent(0.045), 5)
            for (j, value) in values.enumerated() {
                let x = left + CGFloat(j)*step
                let h = 28 * CGFloat(value)/CGFloat(peak)
                if j > 0 { rect(x, top+2, 0.5, 42, .separatorColor) }
                if value > 0 {
                    rect(x+3, bottom-h, step-6, h, color.withAlphaComponent(0.48), 2)
                    text(String(value), x+step/2+CGFloat(String(value).count)*3, top+1, 10, .labelColor, .semibold, right:true)
                }
            }
            if data.waiting(i) < 0 { continue }
            let path = NSBezierPath()
            var last = 0
            for p in data.samples {
                if p[i+1] < 0 { last = 0; continue }
                let x = left + (1-CGFloat(data.time-p[0])/43200)*(width-4)+2
                let point = NSPoint(x:x,y:bottom-28*CGFloat(p[i+1])/CGFloat(peak))
                if p[0]-last > 320 { path.move(to:point) } else { path.line(to:point) }
                last = p[0]
            }
            color.setStroke()
            path.lineWidth = 2
            path.stroke()
            let dot = path.currentPoint
            rect(dot.x-3, dot.y-3, 6, 6, color, 3)
        }
        for h in [12,9,6,3,0] {
            let x = left+width*CGFloat(12-h)/12
            text(h == 0 ? "現在" : data.clock(data.time-h*3600), x-(h==0 || h==12 ? 0 : 14), 198, 10, .secondaryLabelColor, right:h==0)
        }
        text(data.generic ? "GitHub" : "保留 \(data.held) 件", left, 220)
        text(data.deploying ? (data.generic ? "リリース中" : "\(data.phase ?? "リリース中") 1回 · 対象 \(data.active[1]) PR") : (data.prod == 0 ? "リリース履歴なし" : "前回 "+data.release+" "+data.clock(data.prod)), left+width, 220, 11,
             data.deploying ? .systemTeal : .secondaryLabelColor, .medium, right:true)
        if !data.totals.isEmpty {
            rect(left,243,width,0.5,.separatorColor)
            let labels = data.totals.count == 3 ? ["マージ PR","リリース PR","リリース回数"] : ["マージ PR","リリース回数"]
            let positions = (1...4).map { left + 84 + (width-84)*CGFloat($0)/4 }
            text("直近の実績",left,247,11,.secondaryLabelColor,.semibold)
            for (j,title) in ["1時間","24時間","7日","30日"].enumerated() {
                text(title,positions[j],247,11,.secondaryLabelColor,.medium,right:true)
            }
            for (i,row) in data.totals.enumerated() {
                let y = CGFloat(264+i*19)
                let color: NSColor = i==0 ? .systemBlue : .systemTeal
                rect(left,y+4,3,9,color,1.5)
                text(labels[i],left+8,y,11,.labelColor,.medium)
                for (j,n) in row.enumerated() {
                    text(n.map(String.init) ?? "—",positions[j],y,12,.labelColor,.semibold,right:true)
                }
            }
        }
    }
}
