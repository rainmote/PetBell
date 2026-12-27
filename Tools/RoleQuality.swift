import Foundation

enum QualityTier: String, Codable {
    case basic, premium
    var title: String { self == .premium ? "精品级" : "基础级" }
}

// Percentage of the visible preview whose premultiplied BGRA channels changed by at least 16/255.
// Pixels near the alpha boundary are included. Compare the same square preview for video and images.
func changedPercent(_ a: Data, _ b: Data) -> Double {
    precondition(a.count == b.count && !a.isEmpty && a.count % 4 == 0)
    return a.withUnsafeBytes { (x: UnsafeRawBufferPointer) in
        b.withUnsafeBytes { (y: UnsafeRawBufferPointer) in
            var count = 0
            for i in stride(from: 0, to: a.count, by: 4) {
                if abs(Int(x[i]) - Int(y[i])) >= 16 || abs(Int(x[i + 1]) - Int(y[i + 1])) >= 16
                    || abs(Int(x[i + 2]) - Int(y[i + 2])) >= 16 || abs(Int(x[i + 3]) - Int(y[i + 3])) >= 16
                {
                    count += 1
                }
            }
            return Double(count) * 400 / Double(a.count)
        }
    }
}

struct QualityMetric: Encodable {
    let label: String
    let unit: String
    let actual: Double
    let basic: Double
    let premium: Double
    let maximum: Bool
    let source: String?
    let basicPassed: Bool
    let premiumPassed: Bool

    init(
        _ label: String, _ unit: String, _ actual: Double, _ basic: Double, _ premium: Double,
        maximum: Bool = false, source: String? = nil
    ) {
        self.label = label
        self.unit = unit
        self.actual = actual
        self.basic = basic
        self.premium = premium
        self.maximum = maximum
        self.source = source
        // ImageIO returns per-frame APNG delays as floats, e.g. 0.40000000596 instead of 0.4.
        func meets(_ target: Double) -> Bool {
            maximum ? actual <= target + 0.000001 : actual + 0.000001 >= target
        }
        basicPassed = meets(basic)
        premiumPassed = meets(premium)
    }

    func passes(_ tier: QualityTier) -> Bool { tier == .premium ? premiumPassed : basicPassed }

    func summary(_ tier: QualityTier) -> String {
        let threshold = tier == .premium ? premium : basic
        let location = source.map { "（\($0)）" } ?? ""
        func value(_ v: Double) -> String {
            String(format: "%.3f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        return
            "\(label) \(value(actual))\(unit)，\(tier.title)要求 \(maximum ? "≤" : "≥") \(value(threshold))\(unit)\(location)"
    }
}

struct AnimationQuality: Encodable {
    // Include only scalar metrics in the report, never decoded image data.
    struct Clip {
        let frames: Int
        let seconds: Double
        let changes: Int
        let first: Data
        let last: Data
        var averageFPS: Double { seconds > 0 ? Double(frames) / seconds : 0 }
        var changesPerSecond: Double { seconds > 0 ? Double(changes) / seconds : 0 }
    }

    struct Seam: Encodable {
        let pose: String
        let from: String
        let to: String
        let percent: Double
    }

    let grade: String
    let totalFrames: Int
    let totalChanges: Int
    let totalSeconds: Double
    let playlistSeconds: [String: Double]
    let seams: [Seam]
    let metrics: [QualityMetric]

    var title: String { QualityTier(rawValue: grade)?.title ?? "未达基础级" }

    // Called only for verified packages. The clips dictionary is unique by file, even for a shared clip.
    init?(clips: [String: Clip], playlists: [String: [String]]) {
        let ordered = clips.sorted { $0.key < $1.key }
        guard playlists.count == 8, Set(playlists.values.joined()) == Set(clips.keys),
            let slowest = ordered.min(by: { $0.value.averageFPS < $1.value.averageFPS }),
            let stillest = ordered.min(by: { $0.value.changesPerSecond < $1.value.changesPerSecond })
        else { return nil }
        totalFrames = ordered.reduce(0) { $0 + $1.value.frames }
        totalChanges = ordered.reduce(0) { $0 + $1.value.changes }
        totalSeconds = ordered.reduce(0) { $0 + $1.value.seconds }
        var seconds: [String: Double] = [:]
        var joins: [Seam] = []
        for (pose, order) in playlists.sorted(by: { $0.key < $1.key }) {
            guard !order.isEmpty else { return nil }
            for (i, name) in order.enumerated() {
                let next = order[(i + 1) % order.count]
                guard let from = clips[name], let to = clips[next] else { return nil }
                seconds[pose, default: 0] += from.seconds
                joins.append(
                    Seam(
                        pose: pose, from: name, to: next,
                        percent: changedPercent(from.last, to.first)))
            }
        }
        playlistSeconds = seconds
        seams = joins
        guard let worst = joins.max(by: { $0.percent < $1.percent }) else { return nil }
        metrics = [
            QualityMetric("独立动画", "段", Double(clips.count), 8, 15),
            QualityMetric("最低平均帧率", " fps", slowest.value.averageFPS, 2.5, 24, source: slowest.key),
            QualityMetric("最低有效变化频率", "次/秒", stillest.value.changesPerSecond, 2, 6, source: stillest.key),
            QualityMetric("待机一轮", "秒", seconds["resting"] ?? 0, 1.5, 30),
            QualityMetric("忙碌一轮", "秒", seconds["busy"] ?? 0, 1, 40),
            QualityMetric("待确认一轮", "秒", seconds["waiting"] ?? 0, 1, 15),
            QualityMetric("去重总时长", "秒", totalSeconds, 10, 100),
            QualityMetric(
                "最大接缝变化", "%", worst.percent, 40, 30, maximum: true,
                source: "\(worst.from) → \(worst.to)"),
        ]
        if metrics.allSatisfy(\.premiumPassed) {
            grade = QualityTier.premium.rawValue
        } else if metrics.allSatisfy(\.basicPassed) {
            grade = QualityTier.basic.rawValue
        } else {
            grade = "belowBasic"
        }
    }
}
