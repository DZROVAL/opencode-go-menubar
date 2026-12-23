import AppKit
import Combine
import Foundation
import SwiftUI

private func isExecutable(_ path: String) -> Bool {
    FileManager.default.isExecutableFile(atPath: path)
}

private func resolveNodeExecutable() -> String {
    var candidates: [String] = []
    if let override = ProcessInfo.processInfo.environment["OPENCODE_GO_NODE"],
       !override.isEmpty {
        candidates.append(override)
    }
    candidates.append(contentsOf: [
        "/opt/homebrew/bin/node",
        "/usr/local/bin/node",
        "/usr/bin/node",
        homeDirectory().appendingPathComponent(".local/bin/node").path
    ])
    if let match = candidates.first(where: isExecutable) {
        return match
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", "command -v node"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = Pipe()
    do {
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0,
           let text = String(data: data, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.hasPrefix("/"), isExecutable(candidate) {
                    return candidate
                }
            }
        }
    } catch {
        // Fall through to the conventional Homebrew path.
    }
    return "/opt/homebrew/bin/node"
}

private let nodePath = resolveNodeExecutable()

private func homeDirectory() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
}

private func statusScriptURL() -> URL {
    homeDirectory()
        .appendingPathComponent("Library/Application Support/OpenCodeGoMenuBar", isDirectory: true)
        .appendingPathComponent("status.mjs")
}

private func logLine(_ text: String) {
    let formatter = ISO8601DateFormatter()
    let line = "\(formatter.string(from: Date())) \(text)\n"
    if let data = line.data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

private struct UsageWindow: Decodable, Identifiable {
    let key: String
    let label: String
    let percent: Double?
    let status: String
    let statusLabel: String
    let resetsAtLabel: String

    var id: String { key }
}

private struct GoUsage: Decodable {
    let ok: Bool
    let workspace: String?
    let usageURL: String?
    let windows: [UsageWindow]?
    let error: String?
}

private struct TokenStats: Decodable {
    let date: String
    let requests: Int
    let turns: Int
    let inputTokens: Int64
    let cachedInputTokens: Int64
    let cacheWriteInputTokens: Int64
    let outputTokens: Int64
    let reasoningOutputTokens: Int64
    let totalTokens: Int64
}

private struct StatusSnapshot: Decodable {
    let updatedAt: String
    let updatedAtLabel: String
    let go: GoUsage
    let tokensToday: TokenStats?
}

private enum StatusScriptError: LocalizedError {
    case exit(Int32, String)
    case invalidOutput(String)

    var errorDescription: String? {
        switch self {
        case .exit(let code, let message):
            return message.isEmpty ? "状态脚本退出失败（\(code)）" : message
        case .invalidOutput(let message):
            return message
        }
    }
}

private enum StatusScriptRunner {
    static func load() -> Result<StatusSnapshot, Error> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: nodePath)
        process.arguments = [statusScriptURL().path]
        var environment = ProcessInfo.processInfo.environment
        let nodeDirectory = URL(fileURLWithPath: nodePath)
            .deletingLastPathComponent().path
        environment["PATH"] =
            "\(nodeDirectory):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        do {
            try process.run()
        } catch {
            return .failure(error)
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard process.terminationStatus == 0 else {
            return .failure(
                StatusScriptError.exit(process.terminationStatus, text)
            )
        }
        do {
            let snapshot = try JSONDecoder().decode(StatusSnapshot.self, from: data)
            return .success(snapshot)
        } catch {
            return .failure(
                StatusScriptError.invalidOutput(
                    "无法解析用量数据：\(error.localizedDescription)"
                )
            )
        }
    }
}

private final class UsageModel: ObservableObject {
    @Published var snapshot: StatusSnapshot?
    @Published var error: String?
    @Published var isRefreshing = false

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = StatusScriptRunner.load()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRefreshing = false
                switch result {
                case .success(let snapshot):
                    self.snapshot = snapshot
                    self.error = nil
                    logLine("updated title=[icon only] tooltip=[\(snapshot.tooltipText)]")
                case .failure(let error):
                    self.error = error.localizedDescription
                    logLine("refresh failed: \(error.localizedDescription)")
                }
            }
        }
    }
}

private extension StatusSnapshot {
    var windows: [UsageWindow] {
        go.ok ? (go.windows ?? []) : []
    }

    var tooltipText: String {
        var parts: [String] = []
        if go.ok {
            let items = windows.map { "\($0.label) \(formatPercent($0.percent))" }
            if !items.isEmpty {
                parts.append(items.joined(separator: "，"))
            }
        } else if let error = go.error {
            parts.append("额度读取失败：\(error)")
        }
        if let tokens = tokensToday {
            parts.append(
                "今日 Tokens \(compactTokens(tokens.totalTokens))（缓存输入占比 \(cacheSharePercent(tokens))）"
            )
        }
        return parts.isEmpty ? "OpenCode Go 用量" : parts.joined(separator: "｜")
    }
}

private func trimFraction(_ text: String) -> String {
    guard text.contains(".") else { return text }
    var result = text
    while result.last == "0" {
        result.removeLast()
    }
    if result.last == "." {
        result.removeLast()
    }
    return result
}

private func compactTokens(_ value: Int64) -> String {
    let number = Double(value)
    if number >= 1_000_000_000 {
        return trimFraction(String(format: "%.2f", number / 1_000_000_000)) + "B"
    }
    if number >= 1_000_000 {
        return trimFraction(String(format: "%.2f", number / 1_000_000)) + "M"
    }
    if number >= 1_000 {
        return trimFraction(String(format: "%.1f", number / 1_000)) + "K"
    }
    return String(format: "%.0f", number)
}

private func formatPercent(_ value: Double?) -> String {
    guard let value else { return "—" }
    return trimFraction(String(format: "%.1f", value)) + "%"
}

private func cacheSharePercent(_ tokens: TokenStats) -> String {
    guard tokens.inputTokens > 0 else { return "—" }
    let share = Double(tokens.cachedInputTokens) / Double(tokens.inputTokens) * 100
    return formatPercent(min(max(share, 0), 100))
}

private struct Theme {
    let colorScheme: ColorScheme

    var accent: Color {
        Color(red: 0.05, green: 0.66, blue: 0.60)
    }

    var accentBright: Color {
        Color(red: 0.10, green: 0.80, blue: 0.67)
    }

    var secondaryAccent: Color {
        Color(red: 0.16, green: 0.55, blue: 0.86)
    }

    var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accentBright, accent, secondaryAccent.opacity(0.9)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var barGradient: LinearGradient {
        LinearGradient(
            colors: [accentBright, accent],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    var cardFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.white.opacity(0.72)
    }

    var cardStroke: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.055)
    }

    var secondaryText: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.58)
            : Color.black.opacity(0.52)
    }

    var faintFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.black.opacity(0.035)
    }

    var trackFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.07)
    }

    var background: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                colors: [
                    accent.opacity(colorScheme == .dark ? 0.10 : 0.075),
                    Color.clear,
                    secondaryAccent.opacity(colorScheme == .dark ? 0.055 : 0.035)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    func statusColor(_ status: String) -> Color {
        if status == "ok" {
            return colorScheme == .dark
                ? Color(red: 0.30, green: 0.88, blue: 0.69)
                : Color(red: 0.04, green: 0.58, blue: 0.45)
        }
        return colorScheme == .dark
            ? Color(red: 1.0, green: 0.56, blue: 0.38)
            : Color(red: 0.80, green: 0.28, blue: 0.10)
    }
}

private struct CardBackground: ViewModifier {
    let theme: Theme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.cardStroke, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.055),
                radius: 9,
                x: 0,
                y: 3
            )
    }
}

private extension View {
    func cardStyle(_ theme: Theme) -> some View {
        modifier(CardBackground(theme: theme))
    }
}

private struct ProgressBar: View {
    let percent: Double?
    let gradient: LinearGradient
    let track: Color

    var body: some View {
        GeometryReader { proxy in
            let value = min(max((percent ?? 0) / 100, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                if value > 0 {
                    Capsule()
                        .fill(gradient)
                        .frame(width: max(5, proxy.size.width * value))
                }
            }
        }
        .frame(height: 6)
    }
}

private struct StatusBadge: View {
    let window: UsageWindow
    let theme: Theme

    var body: some View {
        let color = theme.statusColor(window.status)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(window.statusLabel)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
    }
}

private struct RollingWindowView: View {
    let window: UsageWindow
    let theme: Theme

    var body: some View {
        let progress = min(max((window.percent ?? 0) / 100, 0), 1)
        HStack(alignment: .center, spacing: 13) {
            ZStack {
                Circle()
                    .stroke(theme.trackFill, lineWidth: 7.5)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        AngularGradient(
                            colors: [theme.accentBright, theme.accent, theme.secondaryAccent],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 7.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Text(formatPercent(window.percent))
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(width: 64, height: 64)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(window.label)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("5 小时")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                }
                StatusBadge(window: window, theme: theme)
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 10, weight: .medium))
                    Text("\(window.resetsAtLabel) 重置")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct CompactWindowRow: View {
    let window: UsageWindow
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.label)
                    .font(.system(size: 12, weight: .semibold))
                Text(window.statusLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(theme.statusColor(window.status))
                Spacer(minLength: 0)
                Text(formatPercent(window.percent))
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            ProgressBar(
                percent: window.percent,
                gradient: theme.barGradient,
                track: theme.trackFill
            )
            HStack {
                Spacer(minLength: 0)
                Text("\(window.resetsAtLabel) 重置")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
            }
        }
    }
}

private struct QuotaCard: View {
    let snapshot: StatusSnapshot
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("额度用量")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                if snapshot.go.ok, let workspace = snapshot.go.workspace {
                    HStack(spacing: 4) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 10, weight: .medium))
                        Text(workspace)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.accent.opacity(0.12), in: Capsule())
                }
            }

            if snapshot.go.ok {
                if let rolling = snapshot.windows.first(where: { $0.key == "rolling" }) {
                    RollingWindowView(window: rolling, theme: theme)
                }
                Divider().opacity(0.55)
                VStack(spacing: 9) {
                    ForEach(snapshot.windows.filter { $0.key != "rolling" }) { window in
                        CompactWindowRow(window: window, theme: theme)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("额度信息暂不可用")
                            .font(.system(size: 13, weight: .semibold))
                        Text(snapshot.go.error ?? "未知错误")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(3)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 238, maxHeight: 238, alignment: .topLeading)
        .cardStyle(theme)
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let detail: String
    let icon: String
    let tint: Color
    let theme: Theme
    let badge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
                Spacer(minLength: 2)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(theme.accent.opacity(0.12), in: Capsule())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            Text(value)
                .font(.system(size: 16.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(detail)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.faintFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct TokensCard: View {
    let tokens: TokenStats?
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text("今日 Tokens")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                if let tokens {
                    Text("\(tokens.requests) 次请求 · \(tokens.turns) 轮")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.faintFill, in: Capsule())
                }
            }

            if let tokens {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(compactTokens(tokens.totalTokens))
                        .font(.system(size: 33, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(
                            LinearGradient(
                                colors: [theme.accentBright, theme.accent, theme.secondaryAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    Text("tokens")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                    Spacer(minLength: 0)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ],
                    spacing: 8
                ) {
                    StatTile(
                        title: "输入",
                        value: compactTokens(tokens.inputTokens),
                        detail: "缓存输入 \(compactTokens(tokens.cachedInputTokens))",
                        icon: "arrow.down.left.circle.fill",
                        tint: theme.accent,
                        theme: theme,
                        badge: "缓存占比 \(cacheSharePercent(tokens))"
                    )
                    StatTile(
                        title: "输出",
                        value: compactTokens(tokens.outputTokens),
                        detail: "推理输出 \(compactTokens(tokens.reasoningOutputTokens))",
                        icon: "arrow.up.right.circle.fill",
                        tint: theme.secondaryAccent,
                        theme: theme,
                        badge: nil
                    )
                }
            } else {
                Spacer(minLength: 0)
                Text("暂无今日 Tokens 数据")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryText)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 190, maxHeight: 190, alignment: .topLeading)
        .cardStyle(theme)
    }
}

private struct UsagePopoverView: View {
    @ObservedObject var model: UsageModel
    @Environment(\.colorScheme) private var colorScheme

    private var theme: Theme {
        Theme(colorScheme: colorScheme)
    }

    var body: some View {
        ZStack {
            theme.background

            if let snapshot = model.snapshot {
                loadedContent(snapshot)
            } else if let error = model.error {
                failureContent(error)
            } else {
                loadingContent
            }
        }
        .frame(width: 380, height: 568)
    }

    private func loadedContent(_ snapshot: StatusSnapshot) -> some View {
        VStack(spacing: 13) {
            header
            QuotaCard(snapshot: snapshot, theme: theme)
            TokensCard(tokens: snapshot.tokensToday, theme: theme)
            footer(snapshot)
        }
        .padding(16)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(theme.accentGradient)
                    .frame(width: 36, height: 36)
                    .shadow(color: theme.accent.opacity(0.28), radius: 6, x: 0, y: 3)
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("OpenCode Go")
                    .font(.system(size: 15.5, weight: .semibold))
                Text("额度与今日 Tokens")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button(action: { model.refresh() }) {
                ZStack {
                    Circle()
                        .fill(theme.faintFill)
                        .frame(width: 29, height: 29)
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.8))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(model.isRefreshing)
            .help("刷新用量")
        }
        .frame(height: 38)
    }

    private func footer(_ snapshot: StatusSnapshot) -> some View {
        HStack(spacing: 8) {
            if let error = model.error {
                Label("刷新失败，显示上次数据", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .help(error)
            } else {
                Label("更新于 \(snapshot.updatedAtLabel)", systemImage: "clock")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button(action: openConsole) {
                HStack(spacing: 4) {
                    Text("打开 Console")
                        .font(.system(size: 11.5, weight: .semibold))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(theme.accentGradient, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.go.usageURL == nil)
            .opacity(snapshot.go.usageURL == nil ? 0.45 : 1)
        }
        .frame(height: 28)
    }

    private var loadingContent: some View {
        VStack(spacing: 12) {
            header
            Spacer(minLength: 0)
            ProgressView()
                .controlSize(.regular)
            Text("正在读取 OpenCode Go 用量…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func failureContent(_ error: String) -> some View {
        VStack(spacing: 12) {
            header
            Spacer(minLength: 0)
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Color.orange)
            Text("无法读取 OpenCode Go 用量")
                .font(.system(size: 14, weight: .semibold))
            Text(error)
                .font(.system(size: 11))
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 22)
            Button("重试") {
                model.refresh()
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func openConsole() {
        guard let urlString = model.snapshot?.go.usageURL,
              let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = UsageModel()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        logLine("started pid=\(ProcessInfo.processInfo.processIdentifier)")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            let image =
                NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "OpenCode Go 用量")?
                    .withSymbolConfiguration(config)
                ?? NSImage(systemSymbolName: "gauge", accessibilityDescription: "OpenCode Go 用量")?
                    .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "OpenCode Go 用量 · 点击查看详情"
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp])
        }

        let hostingController = NSHostingController(
            rootView: UsagePopoverView(model: model)
        )
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 380, height: 568)
        popover.contentViewController = hostingController

        model.refresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.model.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            model.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@MainActor
private func renderPreviewIfRequested() -> Bool {
    guard let index = CommandLine.arguments.firstIndex(of: "--render-preview"),
          index + 1 < CommandLine.arguments.count else {
        return false
    }
    let outputPath = CommandLine.arguments[index + 1]
    let model = UsageModel()
    guard case .success(let snapshot) = StatusScriptRunner.load() else {
        return false
    }
    model.snapshot = snapshot
    let scheme: ColorScheme = CommandLine.arguments.contains("--light") ? .light : .dark
    let renderer = ImageRenderer(
        content: UsagePopoverView(model: model)
            .environment(\.colorScheme, scheme)
    )
    renderer.scale = 2
    guard let image = renderer.nsImage,
          let tiff = image.tiffRepresentation,
          let representation = NSBitmapImageRep(data: tiff),
          let png = representation.representation(using: .png, properties: [:]) else {
        return false
    }
    do {
        try png.write(to: URL(fileURLWithPath: outputPath))
        return true
    } catch {
        return false
    }
}

@MainActor
private func runApplication() {
    let app = NSApplication.shared
    if !renderPreviewIfRequested() {
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

MainActor.assumeIsolated {
    runApplication()
}
