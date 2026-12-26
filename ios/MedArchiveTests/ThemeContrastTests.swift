import Foundation
import SwiftUI
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct ThemeContrastTests {
    private func rgba(_ color: UIColor, trait: UITraitCollection) -> (r: Double, g: Double, b: Double, a: Double) {
        let resolved = color.resolvedColor(with: trait)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (Double(r), Double(g), Double(b), Double(a))
        }
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = resolved.cgColor.converted(to: space, intent: .defaultIntent, options: nil),
           let comps = converted.components, comps.count >= 4 {
            return (Double(comps[0]), Double(comps[1]), Double(comps[2]), Double(comps[3]))
        }
        return (0, 0, 0, Double(resolved.cgColor.alpha))
    }

    /// 先把前景与底色按各自 trait resolve，再把含 alpha 的前景 RGBA 合成到不透明背景上，得到真实视觉上的不透明 RGB。
    private func resolveSolid(_ color: UIColor, on background: UIColor, trait: UITraitCollection) -> UIColor {
        let fg = rgba(color, trait: trait)
        let bg = rgba(background, trait: trait)
        let bgAlpha = bg.a
        let compositeAlpha = fg.a + bgAlpha * (1 - fg.a)
        guard compositeAlpha > 0 else { return UIColor(white: 1, alpha: 1) }
        let outR = (fg.r * fg.a + bg.r * bgAlpha * (1 - fg.a)) / compositeAlpha
        let outG = (fg.g * fg.a + bg.g * bgAlpha * (1 - fg.a)) / compositeAlpha
        let outB = (fg.b * fg.a + bg.b * bgAlpha * (1 - fg.a)) / compositeAlpha
        return UIColor(
            red: min(max(outR, 0), 1),
            green: min(max(outG, 0), 1),
            blue: min(max(outB, 0), 1),
            alpha: 1
        )
    }

    private func ratioOnBackground(_ fg: UIColor, on bg: UIColor, style: UIUserInterfaceStyle) -> Double {
        let trait = UITraitCollection(userInterfaceStyle: style)
        let bgResolved = bg.resolvedColor(with: trait)
        let fgSolid = resolveSolid(fg, on: bgResolved, trait: trait)
        return AppTheme.contrastRatio(fgSolid, bgResolved)
    }

    private func launchBackgroundUIColor() -> UIColor? {
        if let c = UIColor(named: "LaunchBackground") { return c }
        if let c = UIColor(named: "LaunchBackground", in: Bundle.main, compatibleWith: nil) { return c }
        if let hostBundle = Bundle(identifier: "com.cdcloud.localmedicalarchive"),
           let c = UIColor(named: "LaunchBackground", in: hostBundle, compatibleWith: nil) {
            return c
        }
        let moduleBundle = Bundle(for: PrivacyOverlayWindowController.self)
        if let c = UIColor(named: "LaunchBackground", in: moduleBundle, compatibleWith: nil) { return c }
        if let pathBundle = Bundle(path: Bundle.main.bundlePath),
           let c = UIColor(named: "LaunchBackground", in: pathBundle, compatibleWith: nil) {
            return c
        }
        return nil
    }

    @Test func contrastRatioFormulaSelfCalibration() {
        let black = UIColor(red: 0, green: 0, blue: 0, alpha: 1)
        let white = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        let blackOnWhite = AppTheme.contrastRatio(black, white)
        let whiteOnBlack = AppTheme.contrastRatio(white, black)
        let whiteOnWhite = AppTheme.contrastRatio(white, white)
        let blackOnBlack = AppTheme.contrastRatio(black, black)
        #expect(abs(blackOnWhite - 21.0) <= 0.05, "纯黑对白 WCAG 对比度应为 21，实际 \(blackOnWhite)")
        #expect(abs(whiteOnBlack - 21.0) <= 0.05, "对比度公式应满足交换对称性，实际 \(whiteOnBlack)")
        #expect(abs(whiteOnWhite - 1.0) <= 0.01, "白色与自身对比度应为 1.0，实际 \(whiteOnWhite)")
        #expect(abs(blackOnBlack - 1.0) <= 0.01, "黑色与自身对比度应为 1.0，实际 \(blackOnBlack)")
    }

    @Test func primarySoftOpaqueInDarkAndTextContrastPasses() {
        let darkTrait = UITraitCollection(userInterfaceStyle: .dark)
        let primarySoftUIColor = UIColor(AppTheme.primarySoft)
        let alphaDark = rgba(primarySoftUIColor, trait: darkTrait).a
        #expect(alphaDark >= 0.999, "深色模式 primarySoft 必须是不透明实色（alpha >= 0.999），实际 alpha=\(alphaDark)")

        for style in [UIUserInterfaceStyle.light, .dark] {
            let trait = UITraitCollection(userInterfaceStyle: style)
            let psResolved = primarySoftUIColor.resolvedColor(with: trait)
            let ratio = ratioOnBackground(UIColor(AppTheme.primary), on: psResolved, style: style)
            print("[CONTRAST] primary on primarySoft scheme=\(style == .dark ? "dark" : "light") ratio=\(ratio)")
            #expect(ratio >= 4.5, "primary 文字在 primarySoft 底色上对比度必须 >= 4.5（scheme=\(style == .dark ? "dark" : "light")），实际 \(ratio)")
        }

        let overBg = resolveSolid(primarySoftUIColor, on: UIColor(AppTheme.bg), trait: darkTrait)
        let overSurface = resolveSolid(primarySoftUIColor, on: UIColor(AppTheme.surface), trait: darkTrait)
        let cBg = rgba(overBg, trait: darkTrait)
        let cSurface = rgba(overSurface, trait: darkTrait)
        #expect(abs(cBg.r - cSurface.r) < 0.02, "深色 primarySoft 叠在 bg 与 surface 上 R 分量差应 < 0.02（bg=\(cBg.r), surface=\(cSurface.r)）")
        #expect(abs(cBg.g - cSurface.g) < 0.02, "深色 primarySoft 叠在 bg 与 surface 上 G 分量差应 < 0.02（bg=\(cBg.g), surface=\(cSurface.g)）")
        #expect(abs(cBg.b - cSurface.b) < 0.02, "深色 primarySoft 叠在 bg 与 surface 上 B 分量差应 < 0.02（bg=\(cBg.b), surface=\(cSurface.b)）")
    }

    @Test func coreTextTokensContrastAtLeast45OnBackgrounds() {
        let tokens: [(UIColor, String)] = [
            (UIColor(AppTheme.ink), "ink"),
            (UIColor(AppTheme.secondary), "secondary"),
            (UIColor(AppTheme.primary), "primary"),
            (UIColor(AppTheme.warning), "warning"),
            (UIColor(AppTheme.abnormal), "abnormal"),
            (UIColor(AppTheme.positive), "positive"),
            (UIColor(AppTheme.info), "info"),
        ]
        let backgrounds: [(UIColor, String)] = [
            (UIColor(AppTheme.bg), "bg"),
            (UIColor(AppTheme.surface), "surface"),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let schemeName = style == .dark ? "dark" : "light"
            for (bgColor, bgName) in backgrounds {
                for (fgColor, fgName) in tokens {
                    let ratio = ratioOnBackground(fgColor, on: bgColor, style: style)
                    print("[CONTRAST] \(fgName) on \(bgName) scheme=\(schemeName) ratio=\(ratio)")
                    #expect(ratio >= 4.5, "\(fgName) 在 \(bgName) 上 \(schemeName) 对比度应 >= 4.5，实际 \(ratio)")
                }
            }
            let onPrimaryRatio = ratioOnBackground(UIColor(AppTheme.onPrimary), on: UIColor(AppTheme.primary), style: style)
            print("[CONTRAST] onPrimary on primary scheme=\(schemeName) ratio=\(onPrimaryRatio)")
            #expect(onPrimaryRatio >= 4.5, "onPrimary 在 primary 实心按钮底上 \(schemeName) 对比度应 >= 4.5，实际 \(onPrimaryRatio)")
        }
    }

    @Test func badgeForegroundHighContrastOnBadgeBackground() {
        // 同时锁定 BadgeView 初始化器签名契约
        let _ = BadgeView(text: "门诊")
        let _ = BadgeView(text: "异常", tint: .orange)

        let tints: [(Color, String)] = [
            (AppTheme.primary, "AppTheme.primary"),
            (.orange, ".orange"),
            (.green, ".green"),
            (.blue, ".blue"),
            (AppTheme.secondary, "AppTheme.secondary"),
            (AppTheme.abnormal, "AppTheme.abnormal"),
            (AppTheme.warning, "AppTheme.warning"),
            (AppTheme.info, "AppTheme.info"),
            (AppTheme.positive, "AppTheme.positive"),
        ]

        for scheme in [ColorScheme.light, .dark] {
            let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
            let trait = UITraitCollection(userInterfaceStyle: style)
            let surfaceColor = UIColor(AppTheme.surface).resolvedColor(with: trait)
            let s = rgba(surfaceColor, trait: trait)
            for (tint, tintName) in tints {
                let tintUIColor = UIColor(tint).resolvedColor(with: trait)
                let t = rgba(tintUIColor, trait: trait)
                // BadgeView 内 tint.opacity(0.15) 叠在 surface 卡片上：源色 alpha 乘以 0.15 后与 surface 合成
                let effectiveAlpha = min(max(0.15 * t.a, 0), 1)
                let badgeBg = UIColor(
                    red: t.r * effectiveAlpha + s.r * (1 - effectiveAlpha),
                    green: t.g * effectiveAlpha + s.g * (1 - effectiveAlpha),
                    blue: t.b * effectiveAlpha + s.b * (1 - effectiveAlpha),
                    alpha: 1
                )
                let fg = AppTheme.badgeForeground(for: tint, colorScheme: scheme)
                let fgSolid = resolveSolid(UIColor(fg), on: badgeBg, trait: trait)
                let ratio = AppTheme.contrastRatio(fgSolid, badgeBg)
                print("[CONTRAST] badge fg for \(tintName) scheme=\(scheme == .dark ? "dark" : "light") ratio=\(ratio)")
                #expect(ratio >= 4.5, "徽标 \(tintName) 的 badgeForeground 在 tint.opacity(0.15)+surface 底色上 \(scheme == .dark ? "dark" : "light") 对比度应 >= 4.5，实际 \(ratio)")
            }
        }
    }

    @Test func launchBackgroundColorSetMatchesGroupedBackground() throws {
        let launchColor = try #require(launchBackgroundUIColor(), "必须能找到 LaunchBackground colorset")
        let systemBg = UIColor.systemGroupedBackground
        for style in [UIUserInterfaceStyle.light, .dark] {
            let trait = UITraitCollection(userInterfaceStyle: style)
            let schemeName = style == .dark ? "dark" : "light"
            let l = rgba(launchColor, trait: trait)
            let s = rgba(systemBg, trait: trait)
            #expect(abs(l.r - s.r) < 0.01, "LaunchBackground R 分量应与 AppTheme.bg(systemGroupedBackground) 一致（\(schemeName)）：launch=\(l.r), bg=\(s.r)")
            #expect(abs(l.g - s.g) < 0.01, "LaunchBackground G 分量应与 AppTheme.bg(systemGroupedBackground) 一致（\(schemeName)）：launch=\(l.g), bg=\(s.g)")
            #expect(abs(l.b - s.b) < 0.01, "LaunchBackground B 分量应与 AppTheme.bg(systemGroupedBackground) 一致（\(schemeName)）：launch=\(l.b), bg=\(s.b)")
        }
    }

    @Test func appSourceColorBaselineScan() throws {
        let iosRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let dir = iosRoot.appendingPathComponent("MedArchive")
        let enumerator = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        let forbidden = [
            "primarySoft.opacity(",
            ".background(Color.white",
            ".background(.white",
            ".background(Color.black",
        ]
        var scanned = 0
        var violations: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            let raw = try String(contentsOf: url, encoding: .utf8)
            let source = raw
                .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
            for token in forbidden where source.contains(token) {
                violations.append("\(url.lastPathComponent): \(token)")
            }
        }
        #expect(scanned > 40, "源码扫描必须覆盖 MedArchive 目录全部 .swift 文件（实际 \(scanned)）")
        #expect(violations.isEmpty, "发现破坏深色模式/二次透明叠加的颜色写法：\(violations.joined(separator: "; "))")

        let launchURL = dir.appendingPathComponent("Views/LaunchLoadingView.swift")
        let launchRaw = try String(contentsOf: launchURL, encoding: .utf8)
        let launchSource = launchRaw
            .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
        #expect(launchSource.contains("AppTheme.bg"), "LaunchLoadingView.swift 必须使用 AppTheme.bg 作为底色")
        #expect(!launchSource.uppercased().contains("#F6F7F8"), "LaunchLoadingView.swift 不得再硬编码 #F6F7F8")
        #expect(!launchSource.uppercased().contains("#121417"), "LaunchLoadingView.swift 不得再硬编码 #121417")
    }
}
