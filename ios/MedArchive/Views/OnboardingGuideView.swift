import SwiftUI

enum OnboardingGuideStore {
    private static let coachSeenKey = "medarchive.onboarding.homeCoachSeen"

    static var hasSeenHomeCoach: Bool {
        get { UserDefaults.standard.bool(forKey: coachSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: coachSeenKey) }
    }
}

/// 首次欢迎引导的前两页图文介绍(第 3 页为创建家庭成员,内嵌在 OnboardingSheet 中)。
struct OnboardingIntroPager: View {
    var finishTitle: String = "开始建立我的档案"
    let onFinish: () -> Void
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcomePage.tag(0)
                captureGuidePage.tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { idx in
                    Capsule()
                        .fill(idx == page ? AppTheme.primary : AppTheme.line)
                        .frame(width: idx == page ? 18 : 6, height: 6)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: page)
            .padding(.bottom, 14)

            Button {
                if page == 0 {
                    withAnimation { page = 1 }
                } else {
                    onFinish()
                }
            } label: {
                Text(page == 0 ? "下一步" : finishTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_next")
            .padding(.horizontal, 24)

            if page == 1 {
                Button("返回上一页") {
                    withAnimation { page = 0 }
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .padding(.top, 12)
            } else {
                Text("无需注册账号 · 本软件不做诊断或用药建议")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .padding(.top, 12)
            }
        }
        .padding(.bottom, 20)
    }

    private var welcomePage: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(AppTheme.primarySoft)
                        .frame(width: 108, height: 108)
                    Image(systemName: "doc.viewfinder")
                        .font(.system(size: 50, weight: .medium))
                        .foregroundStyle(AppTheme.primary)
                }
                .padding(.top, 16)

                VStack(spacing: 8) {
                    Text("拍一张，自动整理病历")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                    Text("化验单、门诊病历、发票拍照即存\n自动提取指标、费用和复诊待办")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    featureRow(
                        icon: "checkmark.shield.fill",
                        title: "100% 开源 · 零数据收集",
                        detail: "不注册账号、无广告统计，代码公开可审查"
                    )
                    featureRow(
                        icon: "iphone",
                        title: "默认仅存本机 · 离线可用",
                        detail: "原件与数据只存本机；主动用外部 AI 时才发送你确认的文本"
                    )
                    featureRow(
                        icon: "faceid",
                        title: "面容锁与加密备份",
                        detail: "切回 App 自动锁定，换机可导出加密备份包"
                    )
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
            }
            .padding(.bottom, 16)
        }
    }

    private var captureGuidePage: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("四种方式，把单据放进来")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.ink)
                    .padding(.top, 20)

                VStack(spacing: 12) {
                    guideStep(
                        number: "1", icon: "camera.fill",
                        title: "拍照扫描（推荐）",
                        detail: "点底部「+」连拍多页，自动拉直去阴影"
                    )
                    guideStep(
                        number: "2", icon: "arrowshape.turn.up.right.fill",
                        title: "微信报告直接转发",
                        detail: "小程序/聊天报告 → 转发 → 其他应用打开 → 就诊档案"
                    )
                    guideStep(
                        number: "3", icon: "camera.viewfinder",
                        title: "截图自动感知",
                        detail: "截取报告后切回 App，自动询问是否导入"
                    )
                    guideStep(
                        number: "4", icon: "doc.fill",
                        title: "相册选图 / 导入 PDF",
                        detail: "体检中心 PDF 或相册照片，批量导入识别"
                    )
                }
                .padding(.horizontal, 24)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(.orange)
                    Text("识别后核对一遍 → 点「没问题，确认保存」→ 选择「记为一次新看病」即完成归档")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                .padding(12)
                .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 16)
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                Text(detail).font(.caption).foregroundStyle(AppTheme.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func guideStep(number: String, icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(AppTheme.primarySoft).frame(width: 38, height: 38)
                Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(number). \(title)").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                Text(detail).font(.caption).foregroundStyle(AppTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 建档完成后首次进入首页,悬浮在底部「+」上方的情境气泡指引(不遮挡页面主按钮,点按即关闭)。
struct HomeCoachMark: View {
    let memberName: String
    let onTryNow: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "hand.point.up.left.fill")
                    .foregroundStyle(AppTheme.primary)
                Text("下一步：添加第一张单据")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.secondary)
                }
                .accessibilityLabel("关闭指引")
            }
            Text("点底部中间的「+」，拍照或从微信转发报告给「\(memberName)」；识别核对后就能自动生成指标趋势与看病时间线。")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
            HStack {
                Spacer()
                Button("知道了", action: onDismiss)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                Button("去添加", action: onTryNow)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(AppTheme.primary, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .padding(14)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppTheme.primary.opacity(0.25)))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 64)
        .overlay(alignment: .bottom) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.surface)
                .offset(y: 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_coach_mark")
    }
}

/// 「我的 → 新手指引与隐私说明」常驻图文指南,可随时重看操作流程或重播欢迎引导。
struct AppGuideView: View {
    var onReplayWelcome: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("日常使用三步走") {
                    guideRow("1. 添加单据", "点底部「+」拍照扫描、相册选图、导入 PDF，或在微信报告里点「转发 → 其他应用打开 → 就诊档案」。")
                    guideRow("2. 核对与归档", "确认识别出的指标、费用与日期 → 点「没问题，确认保存」→ 选择「记为一次新看病」或并入已有就诊。")
                    guideRow("3. 查看与跟进", "在「病历 → 指标」查看趋势，在「我的 → 待办事项 / 费用与报销 / 疾病档案」查看汇总。")
                }
                Section("输入小技巧") {
                    guideRow("智能联想", "在医院、科室、疾病输入框点一下，即可选择最近或高频选项；输入「北」「北京大学」或拼音首字母「bysy」都能联想「北京大学第三医院」。")
                    guideRow("多成员切换", "点左上角成员胶囊，可为父母、孩子分别建立独立档案。")
                }
                Section("隐私与安全") {
                    guideRow("100% 开源 · 零数据收集", "不注册账号、无广告与统计 SDK，所有原件与数据仅保存在本机，断网也能正常使用。")
                    guideRow("面容锁与截图感知", "在「设置与备份 → 隐私锁与提醒」中可开关面容/密码锁定、微信截图感知与锁屏通知隐藏病情。")
                    guideRow("备份与换机", "在「设置与备份 → 备份与换机」中导出带密码的 .lma-backup 加密备份包，通过 AirDrop 或文件传到新手机。")
                }
                if let onReplayWelcome {
                    Section {
                        Button("重新播放欢迎引导", action: onReplayWelcome)
                    }
                }
            }
            .appListBackground()
            .navigationTitle("新手指引与隐私说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func guideRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(AppTheme.secondary)
        }
        .padding(.vertical, 3)
    }
}
