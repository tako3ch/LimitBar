import AppKit
import SwiftUI

/// MenuBarExtra のラベル用ラッパー。
/// usageStore / settings を @ObservedObject で直接観測することで、
/// LimitBarApp.body の再評価に依存せずデータ変化時に即座に再描画される。
struct MenuBarLabelWrapper: View {
    @ObservedObject var usageStore: UsageStore
    @ObservedObject var settings: SettingsStore
    let iconImage: NSImage?

    var body: some View {
        MenuBarStatusLabel(
            snapshots: usageStore.snapshots,
            labelStyle: settings.menuBarLabelStyle,
            connectedServiceIDs: settings.connectedServices.map(\.rawValue),
            serviceOrder: settings.widgetServiceOrder,
            iconImage: iconImage,
            showWeeklyInMenuBar: settings.showWeeklyInMenuBar
        )
    }
}

struct MenuBarStatusLabel: View {
    let snapshots: [UsageSnapshot]
    let labelStyle: MenuBarLabelStyle
    let connectedServiceIDs: [String]
    let serviceOrder: [String]
    let iconImage: NSImage?
    let showWeeklyInMenuBar: Bool

    private static let braille: [Character] = [" ", "⣀", "⣄", "⣤", "⣦", "⣶", "⣷", "⣿"]

    var body: some View {
        HStack(spacing: 5) {
            if let iconImage {
                Image(nsImage: iconImage)
            }

            switch labelStyle {
            case .percentage:
                if !percentageParts.isEmpty {
                    percentageLabel
                }
            case .braille:
                if !connectedSnapshots.isEmpty {
                    brailleContent
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.09))
                        )
                }
            }
        }
    }

    // MARK: - Percentage

    /// 各サービスの表示ブロックを HStack で並べる
    private var percentageLabel: some View {
        HStack(spacing: 4) {
            ForEach(connectedSnapshots.indices, id: \.self) { i in
                if i > 0 {
                    Text("/")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.35))
                }
                snapshotPercentageBlock(connectedSnapshots[i])
            }
        }
    }

    /// 1 サービス分のバッジ + パーセント表示
    @ViewBuilder
    private func snapshotPercentageBlock(_ snapshot: UsageSnapshot) -> some View {
        HStack(spacing: 3) {
            serviceBadge(snapshot.service)

            Text("5h:")
                .font(.system(size: 10))
                .foregroundStyle(Color.primary.opacity(0.45))
            Text("\(Int(snapshot.clampedPercent))%")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(usageColor(for: snapshot.clampedPercent))

            if showWeeklyInMenuBar, let weekly = snapshot.clampedWeeklyPercent {
                Text("7d:")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.45))
                Text("\(Int(weekly))%")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(usageColor(for: weekly))
            }
        }
    }

    /// サービスラベルのバッジ（背景ベタ + 白文字）
    private func serviceBadge(_ service: ServiceKind) -> some View {
        Text(service.shortLabel)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(badgeColor(for: service))
            )
    }

    /// 使用率に応じた色（0% = 緑, 100% = 赤）
    private func usageColor(for percent: Double) -> Color {
        let ratio = min(max(percent / 100.0, 0), 1)
        let hue = (1.0 - ratio) * (120.0 / 360.0)
        return Color(hue: hue, saturation: 0.85, brightness: 0.75)
    }

    /// サービスバッジの背景色
    private func badgeColor(for service: ServiceKind) -> Color {
        switch service {
        case .codex:
            return Color(red: 0.12, green: 0.12, blue: 0.12)
        case .claudeCode:
            return Color(red: 0.85, green: 0.38, blue: 0.15)
        }
    }

    /// `percentageText` の代わりに使う空チェック用プロパティ
    private var percentageParts: [UsageSnapshot] { connectedSnapshots }

    // MARK: - Braille

    private var brailleContent: some View {
        HStack(spacing: 6) {
            ForEach(connectedSnapshots) { snapshot in
                serviceView(snapshot: snapshot)
            }
        }
    }

    @ViewBuilder
    private func serviceView(snapshot: UsageSnapshot) -> some View {
        HStack(spacing: 2) {
            if connectedSnapshots.count > 1 {
                Text(snapshot.service.shortLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.45))
            }

            if snapshot.clampedWeeklyPercent != nil {
                Text("5h")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.35))
                coloredBrailleBar(percent: snapshot.clampedPercent)
                Text("7d")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.35))
                coloredBrailleBar(percent: snapshot.clampedWeeklyPercent!)
            } else {
                coloredBrailleBar(percent: snapshot.clampedPercent)
            }
        }
    }

    private func coloredBrailleBar(percent: Double, width: Int = 4) -> some View {
        let chars = makeBrailleChars(percent: percent, width: width)
        return HStack(spacing: 0) {
            ForEach(chars.indices, id: \.self) { i in
                let isOff = chars[i] == " "
                // 0% 側で chars[i] が空白だと「実質描画されない」ので、
                // オフでも薄くドットが見える文字を表示する。
                let displayChar = isOff ? Self.braille[1] : chars[i]
                Text(String(displayChar))
                    .font(.system(size: 13))
                    .foregroundStyle(
                        chars[i] == " "
                            ? Color.primary.opacity(0.2)
                            : barColor(position: i, width: width)
                    )
            }
        }
    }

    // MARK: - Helpers

    private func makeBrailleChars(percent: Double, width: Int) -> [Character] {
        let level = min(max(percent, 0), 100) / 100.0
        return (0..<width).map { i in
            let segStart = Double(i) / Double(width)
            let segEnd = Double(i + 1) / Double(width)
            if level >= segEnd {
                return Self.braille[7]
            } else if level <= segStart {
                return Self.braille[0]
            } else {
                let frac = (level - segStart) / (segEnd - segStart)
                return Self.braille[min(Int(frac * 7), 7)]
            }
        }
    }

    private func barColor(position: Int, width: Int) -> Color {
        let ratio = width > 1 ? Double(position) / Double(width - 1) : 0.0
        let hue = (1.0 - ratio) * (120.0 / 360.0)
        return Color(hue: hue, saturation: 0.85, brightness: 0.85)
    }

    private var connectedSnapshots: [UsageSnapshot] {
        let filtered = snapshots
            .filter { connectedServiceIDs.contains($0.service.rawValue) }
            .sorted {
                let ia = serviceOrder.firstIndex(of: $0.service.rawValue) ?? Int.max
                let ib = serviceOrder.firstIndex(of: $1.service.rawValue) ?? Int.max
                return ia < ib
            }
        // connectedServiceIDs が空でも snapshots があれば全件表示する
        if filtered.isEmpty && !snapshots.isEmpty {
            return snapshots.sorted {
                let ia = serviceOrder.firstIndex(of: $0.service.rawValue) ?? Int.max
                let ib = serviceOrder.firstIndex(of: $1.service.rawValue) ?? Int.max
                return ia < ib
            }
        }
        return filtered
    }
}
