import Foundation
import Security

struct ClaudeCodeUsageProvider: UsageProvider {
    let service: ServiceKind = .claudeCode

    func fetchUsage() async throws -> UsageSnapshot {
        guard let token = LocalAccountSessionDetector.claudeOAuthToken() else {
            // Keychain にトークンがない = Claude Code CLI 未インストール
            throw UsageProviderError.missingLocalSession(service)
        }

        // 1. OAuth API 経由で取得を試みる
        if let snapshot = try? await fetchFromAPI(token: token) {
            return snapshot
        }

        // 2. statusline.py が書いたキャッシュファイルを読む（Claude Code 利用中に更新される）
        if let snapshot = loadFromCache() {
            return snapshot
        }

        // API 失敗かつキャッシュなし → 0% を返す（接続は維持、次のリフレッシュで再試行）
        return UsageSnapshot(
            service: service,
            usedPercent: 0,
            status: .normal,
            lastUpdated: .now,
            details: nil,
            weeklyPercent: nil,
            resetAt: nil,
            weeklyResetAt: nil
        )
    }

    // MARK: - API

    private func fetchFromAPI(token: String) async throws -> UsageSnapshot {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.limitBar.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw UsageProviderError.invalidResponse(service)
        }
        guard http.statusCode == 200 else {
            throw UsageProviderError.invalidResponse(service)
        }

        let payload = try JSONDecoder().decode(ClaudeOAuthUsage.self, from: data)
        let fiveHourPct = (payload.fiveHour?.utilization ?? 0.0) * 100.0
        let sevenDayPct = payload.sevenDay?.utilization.map { $0 * 100.0 }

        return UsageSnapshot(
            service: service,
            usedPercent: fiveHourPct,
            status: UsageSnapshot.status(for: fiveHourPct),
            lastUpdated: .now,
            details: apiDetails(from: payload),
            weeklyPercent: sevenDayPct,
            resetAt: payload.fiveHour?.resetDate,
            weeklyResetAt: payload.sevenDay?.resetDate
        )
    }

    private func apiDetails(from payload: ClaudeOAuthUsage) -> String? {
        var pieces: [String] = []
        if let resetDate = payload.fiveHour?.resetDate {
            let remaining = max(0, Int(resetDate.timeIntervalSinceNow))
            if remaining > 0 {
                pieces.append("resets in \(UsageSnapshot.resetDescription(after: remaining))")
            }
        }
        if let weeklyUtil = payload.sevenDay?.utilization {
            pieces.append("weekly \(Int(weeklyUtil * 100))%")
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: " • ")
    }

    // MARK: - Cache (statusline.py が書く ~/.claude/limitbar-cache.json)

    private func loadFromCache() -> UsageSnapshot? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".claude")
            .appending(path: "limitbar-cache.json")

        guard
            let data = try? Data(contentsOf: url),
            let cache = try? JSONDecoder().decode(StatuslineCache.self, from: data)
        else { return nil }

        // キャッシュが古すぎる場合（2時間以上）は無視
        let age = Date().timeIntervalSince1970 - cache.timestamp
        guard age < 7200 else { return nil }

        let fiveHourPct = cache.fiveHourPct ?? 0.0
        let sevenDayPct = cache.sevenDayPct

        return UsageSnapshot(
            service: service,
            usedPercent: fiveHourPct,
            status: UsageSnapshot.status(for: fiveHourPct),
            lastUpdated: Date(timeIntervalSince1970: cache.timestamp),
            details: nil,
            weeklyPercent: sevenDayPct,
            resetAt: nil,
            weeklyResetAt: nil
        )
    }
}

// MARK: - Models

private struct ClaudeOAuthUsage: Decodable {
    let fiveHour: ClaudeOAuthWindow?
    let sevenDay: ClaudeOAuthWindow?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }
}

private struct ClaudeOAuthWindow: Decodable {
    let utilization: Double?
    let resetAt: String?
    let resetsAt: String?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetAt = "reset_at"
        case resetsAt = "resets_at"
    }

    var resetDate: Date? {
        guard let str = resetAt ?? resetsAt else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: str) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: str)
    }
}

private struct StatuslineCache: Decodable {
    let timestamp: Double
    let fiveHourPct: Double?
    let sevenDayPct: Double?

    enum CodingKeys: String, CodingKey {
        case timestamp
        case fiveHourPct = "five_hour_pct"
        case sevenDayPct = "seven_day_pct"
    }
}
