import SwiftUI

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
                ForEach(0..<2, id: \.self) { idx in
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
                    .foregroundStyle(AppTheme.onPrimary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_next")
            .padding(.horizontal, 24)

            ZStack {
                if page == 1 {
                    Button("返回上一页") {
                        withAnimation { page = 0 }
                    }
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                } else {
                    Text("无需注册账号 · 本软件不做诊断或用药建议")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.top, 4)
        }
        .padding(.bottom, 20)
    }

    private var welcomePage: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    Text("拍一张，自动整理病历")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                    Text("化验单、门诊病历、发票拍照即存\n一眼看清指标变化与每次看病记录")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 14)

                welcomePreviewCard
                    .padding(.horizontal, 24)

                VStack(spacing: 10) {
                    featureRow(
                        icon: "checkmark.shield.fill",
                        title: "代码公开 · 零数据收集",
                        detail: "不注册账号、无广告统计，代码公开可审查"
                    )
                    featureRow(
                        icon: "iphone",
                        title: "默认仅存本机 · 离线可用",
                        detail: LaunchCapabilities.externalAIEnabled
                            ? "原件与数据只存本机；主动用外部 AI 时才发送你确认的文本"
                            : "原件、识别与数据只存本机，不自动上传云端"
                    )
                    featureRow(
                        icon: "faceid",
                        title: "面容锁与后台防偷窥",
                        detail: "可开启面容锁，切出 App 自动遮挡，保护家人隐私"
                    )
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 16)
        }
    }

    /// 首屏价值预览：左边一张化验单，右边自动生成清晰的指标趋势卡，3 秒讲清「整理后能得到什么」
    private var welcomePreviewCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text.fill")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.primary)
                    Text("检验报告单")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.secondary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("糖化血红蛋白")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.ink)
                    HStack(spacing: 4) {
                        Text("7.4 % ↑")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.abnormal)
                        Text("参考 4–6")
                            .font(.system(size: 9))
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                Divider().opacity(0.5)
                HStack {
                    Text("总胆固醇").font(.caption2).foregroundStyle(AppTheme.ink)
                    Spacer()
                    Text("4.9").font(.caption2.weight(.medium)).monospacedDigit().foregroundStyle(AppTheme.ink)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.4)))

            Image(systemName: "arrow.right.circle.fill")
                .font(.title3)
                .foregroundStyle(AppTheme.primary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("糖化血红蛋白")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                    Spacer()
                    Text("↓ 1.0")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.secondary)
                }
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let pts = [
                        CGPoint(x: w * 0.08, y: h * 0.18),
                        CGPoint(x: w * 0.50, y: h * 0.38),
                        CGPoint(x: w * 0.92, y: h * 0.66),
                    ]
                    ZStack {
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: h * 0.86))
                            p.addLine(to: CGPoint(x: w, y: h * 0.86))
                        }
                        .stroke(AppTheme.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        Path { p in
                            p.move(to: pts[0])
                            p.addLine(to: pts[1])
                            p.addLine(to: pts[2])
                        }
                        .stroke(AppTheme.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        ForEach(0..<pts.count, id: \.self) { i in
                            Circle()
                                .fill(i == pts.count - 1 ? AppTheme.abnormal : AppTheme.primary)
                                .frame(width: 6, height: 6)
                                .position(pts[i])
                        }
                    }
                }
                .frame(height: 38)
                HStack {
                    Text("5月 8.4").font(.system(size: 9)).foregroundStyle(AppTheme.secondary)
                    Spacer()
                    Text("11月 7.4 ↑").font(.system(size: 9, weight: .medium)).monospacedDigit().foregroundStyle(AppTheme.abnormal)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.primary.opacity(0.28)))
        }
        .padding(8)
        .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var captureGuidePage: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("三步，把单据变成健康档案")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.ink)
                    .padding(.top, 20)

                VStack(spacing: 12) {
                    guideStep(
                        number: "1", icon: "camera.fill",
                        title: "拍或传",
                        detail: "点底部「+」拍照扫描，或从相册、PDF、微信转发导入"
                    )
                    guideStep(
                        number: "2", icon: "calendar.badge.plus",
                        title: "归到对应就诊",
                        detail: "拍完可直接加到已有就诊，也可稍后在「待整理」里归档"
                    )
                    guideStep(
                        number: "3", icon: "checkmark.circle.fill",
                        title: "需要时再核对指标",
                        detail: "核对会确认识别出的指标数值，并按底部去向归到就诊；只想先存原件就选「留在待整理」"
                    )
                }
                .padding(.horizontal, 24)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(AppTheme.warning)
                    Text("微信里的报告：在聊天里点「… → 用其他应用打开」，选择「存入就诊档案」即可导入（部分位置显示「就诊档案」）。")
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

/// 「我的 → 新手指引与隐私说明」常驻图文指南,可随时重看操作流程或重播欢迎引导。
struct AppGuideView: View {
    var onReplayWelcome: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("日常使用三步走") {
                    guideRow("1. 拍照或导入", "点底部「+」拍照扫描、相册选图或「从文件导入」。微信文件可在聊天里「用其他应用打开」选「存入就诊档案」（部分位置显示「就诊档案」）。存好即可退出。")
                    guideRow("2. 随时找到原件", "点首页搜索框输入医院、日期或指标（如「3月 市一医院 血常规」）组合查找原件，点结果即可查看并分享；有未归类文件时首页显示「未归类文件」入口。")
                    guideRow("3. 添加到就诊与核对", "打开就诊点「加文件」可补拍或选已有文件；「待整理」和搜索结果里的未归档文件也可添加到就诊。核对会确认识别出的指标并按所选去向归档；只想存原件可选「留在待整理」。未确认的指标不计入趋势。")
                }
                Section("输入小技巧") {
                    guideRow("智能联想", "在医院、科室、诊断或检查项目输入框点一下，即可选择最近或高频选项，也支持输入拼音首字母联想。")
                    guideRow("多成员切换", "点「病历」左上角或「我的」右上角的成员名称，可为父母、孩子分别建立独立档案；点「我的」顶部成员卡片可编辑资料。")
                }
                Section("隐私与安全") {
                    guideRow("代码公开 · 零数据收集", "不注册账号、无广告与统计 SDK，源代码在 GitHub 公开可审查，所有原件与数据仅保存在本机。")
                    guideRow("面容锁与隐私保护", "在「设置 → 隐私锁」中可开关面容/密码锁定；不申请通知或完整相册权限，选图使用系统选择器。")
                    guideRow("数据仅存本机与备份", "所有档案仅保存在当前 iPhone，不会自动上传云端；卸载 App 会删除本机档案，建议定期在「设置 → 备份与恢复」导出加密备份包保存到「文件」或 iCloud 云盘。")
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
