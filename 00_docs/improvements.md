# LimitBar 改善まとめ

---

## 1. CPU 使用率の改善

### 原因① ウィジェット更新が毎回フルで走っていた

`usageStore.$snapshots` やウィジェット設定が変わるたびに、何も変わっていなくても `WidgetWindowController.update()` が呼ばれ、`panel.setContentSize` や `panel.level` などの AppKit の重い処理が毎回実行されていた。

`setContentSize` は AppKit の同期レイアウト計算を引き起こすため、これが頻発すると CPU を食う。

**施策：前回値を保持し、差分がある場合のみ実行する**

```swift
// 前回適用した値を保持するプロパティを追加
private var lastAppliedSize: NSSize?
private var lastAppliedLevel: NSWindow.Level?
private var lastAppliedPosition: WidgetPosition?

// 変化があった場合のみ実行、何も変わっていなければ即 return
let shouldApplySize = lastAppliedSize != newSize
guard shouldApplySize || shouldApplyLevel || shouldApplyPosition || shouldShowPanel else {
    return
}
```

さらに `setContentSize` の呼び出しを `DispatchQueue.main.async` でラップして、SwiftUI のレンダリングサイクルとの競合を回避した。

---

### 原因② Combine パイプラインに `removeDuplicates()` がなかった

ウィジェット更新の Combine パイプラインに `.removeDuplicates()` がなく、同じ状態でも下流まで流れ続け、`update()` が呼ばれ続けていた。

**施策：更新に必要なパラメータをひとつの値型にまとめ `removeDuplicates()` を挟む**

```swift
// 更新パラメータを Equatable な値型に集約
private struct WidgetUpdateState: Equatable {
    let isEnabled: Bool
    let alwaysOnTop: Bool
    let widgetSize: WidgetSize
    let widgetPosition: WidgetPosition
    let displayMode: DisplayMode
    let rowCount: Int
    // ...
}

// 状態が変わったときだけ下流に流す
widgetStatePublisher
    .removeDuplicates() // ← 追加
    .receive(on: RunLoop.main)
    .sink { ... }
```

---

### 原因③ `URLSession.shared` のデフォルトタイムアウト（60秒）が長すぎた

ネットワーク切断時などに1リクエストが最長60秒ハングし、その間タスクが宙吊りになっていた。

**施策：専用 `URLSession` を作り、タイムアウトを 15 秒に短縮**

```swift
static let limitBar: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 15 // デフォルト 60 秒 → 15 秒
    return URLSession(configuration: config)
}()
```

両プロバイダー（Codex / Claude Code）の API 呼び出しをこの専用セッションに統一した。

---

### 原因④ メニューバータイトルの更新が SwiftUI の更新サイクルと競合していた

`sink` のクロージャ内で直接 `@Published` プロパティを書き換えていたため、SwiftUI のビュー更新サイクル中に再度パブリッシュが走り、不要な再描画が繰り返されていた。

**施策：`Task { @MainActor in }` でラップして次サイクルに遅延**

```swift
.sink { [weak self] title in
    Task { @MainActor [weak self] in
        self?.menuBarTitle = title // ビュー更新サイクル完了後に実行
    }
}
```

---

## 2. 通知ロジックの改善

### 問題：ゼロリセット通知が重複・誤検知していた

以前は「使用率が 0% になった」または「前回より大幅に下がって 10% 未満になった」を同一条件で判定していた。ゼロリセットと通常のリセットが混在し、連続通知が飛ぶことがあった。

**施策：ゼロリセットと低使用率リセットを分離し、重複通知フラグを導入**

```swift
// ゼロリセット：0% ぴったりになった場合のみ
let zeroResetDetected = snapshot.clampedPercent == 0 && previous > 0

// 低使用率リセット：0% ではないが前回より大幅に下がった場合
let lowUsageResetDetected = snapshot.clampedPercent > 0
    && previous > snapshot.clampedPercent
    && snapshot.clampedPercent < 10

// ゼロリセットは1回だけ通知するフラグで管理
if zeroResetDetected, didNotifyZeroReset[snapshot.service] != true {
    notificationManager.post(...)
    didNotifyZeroReset[snapshot.service] = true
}

// 使用率が 0% より上に戻ったらフラグをリセット
if snapshot.clampedPercent > 0 {
    didNotifyZeroReset[snapshot.service] = false
}
```

---

## 3. ウィジェットのリセット時間表示

### 追加内容

`UsageSnapshot` に `resetAt`（5時間制限のリセット時刻）と `weeklyResetAt`（週次制限のリセット時刻）を追加し、ウィジェット上にカウントダウン形式で表示するようにした。

- **5時間制限**：残り時間を `Xh Ym` 形式で表示
- **週次制限**：リセット日時を `M/d(曜) HH:mm` 形式で表示

```swift
var resetLabel: String? {
    guard let date = resetAt else { return nil }
    let remaining = date.timeIntervalSinceNow
    guard remaining > 0 else { return nil }

    if isWeekly {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d(E) HH:mm"
        return formatter.string(from: date)
    } else {
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(max(minutes, 1))m"
    }
}
```

両プロバイダーがそれぞれのAPIレスポンスからリセット時刻を抽出し、`UsageSnapshot` に詰めて渡すようにした。

---

## 4. WidgetLayout の抽出

### 問題：ウィジェットのサイズ計算が各所に散らばっていた

`FloatingWidgetView` と `WidgetWindowController` でそれぞれ独自にサイズを計算しており、ずれが生じやすい状態だった。

**施策：`WidgetLayout` 構造体に集約**

```swift
struct WidgetLayout {
    let displayMode: DisplayMode
    let widgetSize: WidgetSize

    var width: CGFloat { widgetSize == .small ? 160 : 200 }

    func height(forRowCount rowCount: Int) -> CGFloat {
        // ヘッダー + 行数 × 行の高さ
        ...
    }
}
```

`FloatingWidgetView` と `WidgetWindowController` の両方がこの構造体を参照するため、サイズの一貫性が保たれるようになった。

---

## 5. SettingsStore のキー管理改善

### 問題：`UserDefaults` のキーが文字列リテラルで散らばっていた

`UserDefaults` への読み書きで `"widgetEnabled"` のような文字列リテラルを各 `didSet` に直接書いていたため、タイポによるバグが起きやすかった。

**施策：`enum` でキーを一元管理**

```swift
private enum Keys: String {
    case widgetEnabled
    case widgetAlwaysOnTop
    case widgetSize
    // ...
}

// 読み書きがタイポしにくくなる
UserDefaults.standard.set(newValue, forKey: Keys.widgetEnabled.rawValue)
```

---

## 6. メニューバーアイコンの追加

メニューバーのタイトル部分がテキストのみだったため、アイコン（`gauge.with.needle.fill`）を追加。視認性を向上させた。

また `MenuBarExtra` の `isInserted` バインディングに `Task { @MainActor in }` を噛ませていた不要なラップを除去し、`setMenuBarEnabledFromUI()` に変更。重複更新を防ぐガードを追加した。

```swift
func setMenuBarEnabledFromUI(_ value: Bool) {
    guard menuBarEnabled != value else { return } // 同値なら何もしない
    menuBarEnabled = value
}
```

---

## まとめ

| 改善内容 | 主な効果 |
|---|---|
| ウィジェット更新の差分チェック | CPU 使用率の削減 |
| `removeDuplicates()` の追加 | 不要な再描画・更新の削減 |
| `URLSession` タイムアウト短縮 | ハング時間の短縮（60秒→15秒） |
| 通知ロジックの分離 | 重複・誤通知の解消 |
| リセット時間表示の追加 | 次のリセットまでの時間が一目でわかる |
| `WidgetLayout` の抽出 | サイズ計算の一元管理 |
| `UserDefaults` キーの `enum` 化 | タイポバグの防止 |
| メニューバーアイコン追加 | 視認性の向上 |
