import AppKit
import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var engine: RestTickEngine

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: engine.menuBarSymbol)
            Text(engine.menuBarText)
                .monospacedDigit()
        }
    }
}

struct MenuBarView: View {
    @ObservedObject var engine: RestTickEngine
    @ObservedObject private var loginItem = LoginItemManager.shared
    @State private var isHelpExpanded = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                header
                countdown
                settings
                actions
                footer
            }
            .padding(16)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: PanelContentHeightKey.self, value: proxy.size.height)
                }
            )
        }
        .frame(width: 306, height: panelHeight)
        .background(PanelSizeSync(height: panelHeight))
        .onPreferenceChange(PanelContentHeightKey.self) { contentHeight = $0 }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    /// 面板高度跟随内容；超过屏幕可用高度时封顶，展开的帮助内容由 ScrollView 承接。
    private var panelHeight: CGFloat {
        let maxHeight = max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 24)
        guard contentHeight > 0 else { return min(420, maxHeight) }
        return min(contentHeight, maxHeight)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .center) {
            Text("RestTick")
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
            Spacer()
            Text(engine.statusBadge)
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                .foregroundStyle(Color.accentColor)
        }
        .frame(height: 22)
    }

    // MARK: - 倒计时

    private var countdown: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(engine.clockText)
                .font(.system(size: 41, weight: .light))
                .monospacedDigit()
                .tracking(-1)
                .lineLimit(1)

            ProgressView(value: engine.progress)
                .progressViewStyle(.linear)
                .tint(.accentColor)

            Text(engine.statusText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 设置

    private var settings: some View {
        VStack(spacing: 0) {
            settingRow(
                title: L10n.t("定时时长"),
                binding: $engine.focusMinutes,
                range: 5...180,
                step: 5,
                unit: L10n.t("分钟")
            )
            Divider().opacity(0.6)
            settingRow(
                title: L10n.t("休息时长"),
                binding: $engine.breakMinutes,
                range: 1...30,
                step: 1,
                unit: L10n.t("分钟")
            )
            Divider().opacity(0.6)
            loginRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
    }

    private func settingRow(
        title: String,
        binding: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        unit: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            HStack(spacing: 5) {
                compactStepper(binding, range: range, step: step, label: title)
                Text(unit)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 30)
    }

    private func compactStepper(
        _ binding: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        label: String
    ) -> some View {
        HStack(spacing: 0) {
            stepperButton("minus", label: L10n.t("减少%@", label)) {
                adjust(binding, by: -step, in: range)
            }
            Text("\(Int(binding.wrappedValue))")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .frame(width: 26)
            stepperButton("plus", label: L10n.t("增加%@", label)) {
                adjust(binding, by: step, in: range)
            }
        }
        .frame(height: 20)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.5)
        )
    }

    private func stepperButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
                .frame(width: 18, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel(label)
    }

    private func adjust(_ binding: Binding<Double>, by delta: Double, in range: ClosedRange<Double>) {
        binding.wrappedValue = min(range.upperBound, max(range.lowerBound, binding.wrappedValue + delta))
    }

    private var loginRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(L10n.t("开机自动启动"))
                    .font(.system(size: 12))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { loginItem.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .frame(height: 30)

            if let message = loginItem.errorMessage {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if loginItem.needsApproval {
                HStack(spacing: 4) {
                    Text(L10n.t("需在系统设置的「登录项」中允许"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Button(L10n.t("去设置")) { loginItem.openSystemSettings() }
                        .buttonStyle(.link)
                        .font(.system(size: 10.5))
                }
            }
        }
        .padding(.vertical, 1)
    }

    // MARK: - 操作

    private var actions: some View {
        VStack(spacing: 8) {
            Button {
                engine.startBreakNow()
            } label: {
                Label(L10n.t("现在休息"), systemImage: "cup.and.saucer.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(engine.isResting)

            if engine.isPaused {
                Button {
                    engine.resumeNow()
                } label: {
                    Text(L10n.t("继续计时")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    Button {
                        engine.pause(minutes: 30)
                    } label: {
                        Text(L10n.t("暂停 30 分钟")).frame(maxWidth: .infinity)
                    }
                    Button {
                        engine.pauseToday()
                    } label: {
                        Text(L10n.t("今天不再提醒")).frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                NSWorkspace.shared.open(WallpaperStore.shared.folderURL)
            } label: {
                Label(L10n.t("打开图库"), systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.t("把喜欢的图片放进打开的文件夹，下次休息自动使用"))
        }
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let note = engine.noteText {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(L10n.t("重新计时")) { engine.restart() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Spacer()
                Button(L10n.t("退出 RestTick")) { NSApp.terminate(nil) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("空闲 90 秒自动暂停计时（播放媒体时除外）"))
                    Text(L10n.t("到点弹出休息遮罩 · 已完成 %d 次休息", engine.completedBreaks))
                }
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                helpToggle
            }
            if isHelpExpanded {
                helpSection
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 帮助

    private var helpToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { isHelpExpanded.toggle() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "questionmark.circle")
                Text(L10n.t("帮助"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .rotationEffect(.degrees(isHelpExpanded ? 180 : 0))
            }
            .font(.system(size: 10.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .help(L10n.t("查看使用帮助与版本信息"))
        .accessibilityLabel(L10n.t("帮助"))
        .accessibilityHint(L10n.t("展开或收起使用帮助"))
    }

    private var helpItems: [String] {
        [
            L10n.t("到点自动弹出全屏休息遮罩，在遮罩上按住 3 秒可提前结束"),
            L10n.t("键鼠空闲 90 秒、锁屏或系统休眠时自动暂停计时"),
            L10n.t("播放视频等媒体期间不会因空闲暂停"),
            L10n.t("把图片放进「打开图库」的文件夹，下次休息自动使用")
        ]
    }

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.t("使用帮助"))
                .font(.system(size: 11, weight: .semibold))

            VStack(alignment: .leading, spacing: 4) {
                ForEach(helpItems, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("•")
                            .font(.system(size: 9))
                        Text(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                }
            }

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 3) {
                Text(AppInfo.versionText)
                    .foregroundStyle(.primary)
                Text(L10n.t("需要 macOS 13 或更高版本"))
                HStack(spacing: 4) {
                    Text(L10n.t("项目主页"))
                    Button(L10n.t("GitHub")) {
                        NSWorkspace.shared.open(AppInfo.projectURL)
                    }
                    .buttonStyle(.link)
                    .help(AppInfo.projectURL.absoluteString)
                    .accessibilityLabel(L10n.t("在浏览器中打开项目主页"))
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
    }
}

/// App Bundle 里的常规信息；版本号直接读取 Info.plist，避免与打包配置脱节。
@MainActor
private enum AppInfo {
    static let projectURL = URL(string: "https://github.com/ZiqianStars/RestTick")!

    private static var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static var build: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// 直接用 `swift run` 运行可执行文件时没有 Bundle 版本信息，回退为未知。
    static var versionText: String {
        switch (version, build) {
        case let (version?, build?):
            return L10n.t("版本 %@（构建 %@）", version, build)
        case let (version?, nil):
            return L10n.t("版本 %@", version)
        default:
            return L10n.t("版本未知")
        }
    }
}

private struct PanelContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// `MenuBarExtra(.window)` 的面板只在首次显示时测量高度，之后内容变高会被裁掉；
/// 这里把内容真实高度同步给面板窗口，保持上边缘不动，向下撑高。
private struct PanelSizeSync: NSViewRepresentable {
    let height: CGFloat

    final class SyncView: NSView {
        var targetHeight: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleSync()
        }

        func scheduleSync() {
            DispatchQueue.main.async { [weak self] in
                self?.applyTargetHeight()
            }
        }

        private func applyTargetHeight() {
            guard let window, targetHeight > 0 else { return }
            var frame = window.frame
            guard abs(frame.height - targetHeight) > 0.5 else { return }
            // 菜单栏面板顶部固定，改高度时同步调整原点，避免顶部超出屏幕。
            frame.origin.y += frame.height - targetHeight
            frame.size.height = targetHeight
            window.setFrame(frame, display: true)
        }
    }

    func makeNSView(context: Context) -> SyncView {
        SyncView()
    }

    func updateNSView(_ view: SyncView, context: Context) {
        view.targetHeight = height
        view.scheduleSync()
    }
}
