# Codex と Claude Code の使用率をメニューバーで常時監視する macOS アプリを作った

---

AI コーディングツールの使用制限、気にしてますか？

Codex も Claude Code も、ちゃんと使用率の上限があります。でも確認しようとすると、ブラウザを開いてダッシュボードに飛んで……と地味に手間がかかる。作業の流れを止めたくないので、いっそメニューバーに常駐させることにしました。

それが **LimitBar** です。

---

## 何ができるか

- Codex と Claude Code の使用率をメニューバーにリアルタイム表示
- クリックするとドロップダウンで詳細確認
- 画面に貼り付けておけるフローティングウィジェット（常時前面表示も可）
- しきい値（デフォルト90%）を超えたら通知
- 使用量がリセットされたことも通知で検知

![スクリーンショット（メニューバーとウィジェット）]()

---

## 設計の核心：認証情報をどう取得するか

このアプリでいちばん悩んだのがここです。Codex も Claude Code も、公式の使用量確認 API は公開されていません。ブラウザでログインした状態でしか見られないエンドポイントを使っています。

### Codex の場合

Codex CLI は認証情報を `~/.codex/auth.json` に保存します。ここから Bearer トークンを読んで API を叩くだけです。

```swift
// auth.json から読んだトークンをそのままリクエストヘッダに
let request = try session.makeRequest(
    url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
    userAgent: Self.browserUserAgent
)
```

レスポンスの `rate_limit.primary_window.used_percent` が使用率です。週次制限は `secondary_window` に入っています。

### Claude Code の場合

こちらはもう少し複雑で、3段階のフォールバックにしました。

1. アプリ内に保存したセッション
2. Chrome / Safari / Brave / Arc などのブラウザ Cookie
3. Claude Desktop App が持っている SQLite の Cookie DB を直接読む

```swift
// Claude Desktop App の Cookie を SQLite から取得
let databaseURL = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/Claude/Cookies")

let cookies = try loadCookies(from: databaseURL, matching: ["%claude.ai%", "%anthropic.com%"])
let organizationID = cookies.first { $0.name == "lastActiveOrg" }?.value
```

Claude Desktop をインストールしていれば、追加ログイン不要で即使えるようにしたかったので、この3段フォールバックが必要でした。

エンドポイントはこちらです。

```
GET https://claude.ai/api/organizations/{organizationID}/usage
```

`five_hour.utilization` が5時間制限の使用率、`seven_day.utilization` が週次です。

---

## サービスが増えても壊れない構造：UsageProvider プロトコル

将来的に他のツールに対応することも考えて、Provider をプロトコルで抽象化しました。

```swift
protocol UsageProvider {
    var service: ServiceKind { get }
    func fetchUsage() async throws -> UsageSnapshot
}
```

`UsageStore` はこのプロトコルにしか依存しません。Codex 用・Claude Code 用はそれぞれ独立して実装し、`UsageStore` から見ると同じインターフェースです。

```swift
// UsageStore はプロトコルの配列を持つだけ
let providers: [any UsageProvider] = [
    CodexUsageProvider(),
    ClaudeCodeUsageProvider(),
]
```

新しいサービスを追加したいときは、`UsageProvider` を実装したプロバイダーを1つ作って配列に追加するだけです。

---

## 並列フェッチ＋賢いリトライ

複数サービスを順番に取得していたら遅いので、`TaskGroup` で並列化しています。ただしリトライのロジックには工夫があります。

```swift
await withTaskGroup(of: Result<UsageSnapshot, Error>.self) { group in
    for provider in activeProviders {
        group.addTask {
            for attempt in 0..<3 {
                do {
                    return .success(try await provider.fetchUsage())
                } catch let error as UsageProviderError {
                    // 認証エラーはリトライしても無駄なので即返す
                    return .failure(error)
                } catch {
                    // ネットワークエラーは 1秒・2秒 待ってリトライ
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 * (attempt + 1)))
                    }
                }
            }
            return .failure(lastError!)
        }
    }
}
```

`UsageProviderError`（セッションが見つからない、認証失敗など）はリトライしても解決しないので即失敗扱い。ネットワーク系のエラーだけ最大3回リトライします。型で区別するのがポイントです。

---

## フローティングウィジェットの実装：NSPanel の使いどころ

SwiftUI だけでは常時前面表示のウィンドウを作るのが難しいので、`NSPanel` を使いました。

```swift
// 常時前面表示の設定
panel.level = settings.widgetAlwaysOnTop ? .floating : .normal

// 全スペース・フルスクリーン時も表示
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

// タイトルバーなしでもドラッグで移動できる
panel.isMovableByWindowBackground = true
```

`NSPanel` に SwiftUI の View を `NSHostingController` でホストする構成です。ウィジェットのサイズや表示内容が変わったとき、パネルのサイズだけ更新してビューは `@ObservedObject` で自動更新されるようにしています。

---

## Combine でメニューバーをリアクティブに更新

メニューバーのアイコン横に出るテキスト（使用率の数値）は Combine で管理しています。

```swift
Publishers.CombineLatest3(
    usageStore.$snapshots,
    settings.$codexConnected,
    settings.$claudeConnected
)
.map { snapshots, _, _ in
    AppModel.makeMenuBarTitle(snapshots: snapshots)
}
.sink { [weak self] title in
    self?.menuBarTitle = title
}
```

`UsageStore` がデータを取得するたびに自動でタイトルが更新されます。手動で同期するコードは一切不要です。

---

## まとめ

このアプリを作るうえで学びになった点を並べると：

- **非公開エンドポイントを使う**：公式 API がなければブラウザが使っているエンドポイントをそのまま使う。Cookie や Bearer トークンの取得経路を複数用意するとユーザーに優しい。
- **プロトコルで抽象化する**：サービスごとの実装の差異を Provider に押し込め、`UsageStore` はクリーンに保てる。
- **エラーを型で区別する**：リトライすべきエラーとそうでないエラーを型で分けると、余分なリトライが消えてシンプルになる。
- **NSPanel × SwiftUI**：常時前面・全スペース表示が必要な場面では AppKit の力を借りる。SwiftUI と組み合わせて使えば UI の記述はスッキリ保てる。

LimitBar はオープンソースで公開しています。Claude Code や Codex をよく使う方の参考になれば。

👉 [GitHub リポジトリ]()

---

*macOS 14 以降、Swift 6.2、Swift Package Manager ベース*
