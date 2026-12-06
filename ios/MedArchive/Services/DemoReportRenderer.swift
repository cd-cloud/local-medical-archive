import UIKit

/// 在设备本地即时绘制明确标注「虚构演示」的化验单图片,用于新手演示模式,无需在仓库中存放二进制图片。
enum DemoReportRenderer {
    struct Item {
        let name: String
        let value: String
        let unit: String
        let reference: String
        let abnormal: Bool
    }

    static func renderPNG(
        date: String,
        department: String,
        items: [Item]
    ) -> Data? {
        let size = CGSize(width: 1000, height: 1320)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            let titleFont = UIFont.boldSystemFont(ofSize: 38)
            let subFont = UIFont.systemFont(ofSize: 24)
            let headerFont = UIFont.boldSystemFont(ofSize: 25)
            let bodyFont = UIFont.systemFont(ofSize: 27)
            let boldBody = UIFont.boldSystemFont(ofSize: 27)
            let ink = UIColor(red: 0.12, green: 0.14, blue: 0.16, alpha: 1)
            let secondary = UIColor(red: 0.42, green: 0.46, blue: 0.50, alpha: 1)
            let teal = UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 1)
            let red = UIColor(red: 0.82, green: 0.20, blue: 0.20, alpha: 1)

            // 斜向虚构演示水印
            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.cgContext.rotate(by: -.pi / 5)
            let watermark = NSAttributedString(
                string: "虚构演示数据",
                attributes: [
                    .font: UIFont.boldSystemFont(ofSize: 88),
                    .foregroundColor: UIColor.black.withAlphaComponent(0.055),
                ]
            )
            watermark.draw(at: CGPoint(x: -watermark.size().width / 2, y: -watermark.size().height / 2))
            ctx.cgContext.restoreGState()

            func draw(_ text: String, x: CGFloat, y: CGFloat, font: UIFont, color: UIColor = ink) {
                (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                    .font: font, .foregroundColor: color,
                ])
            }

            let hospital = "虚构市协和第一医院"
            let hw = (hospital as NSString).size(withAttributes: [.font: titleFont]).width
            draw(hospital, x: (size.width - hw) / 2, y: 64, font: titleFont)
            let title2 = "检验报告单（虚构演示）"
            let tw = (title2 as NSString).size(withAttributes: [.font: headerFont]).width
            draw(title2, x: (size.width - tw) / 2, y: 122, font: headerFont, color: teal)

            teal.setFill()
            ctx.fill(CGRect(x: 60, y: 178, width: size.width - 120, height: 3))

            draw("姓名：妈妈(演示)    性别：女    年龄：68岁", x: 70, y: 208, font: subFont, color: secondary)
            draw("科室：\(department)    样本类型：血清    报告日期：\(date)", x: 70, y: 248, font: subFont, color: secondary)

            let tableTop: CGFloat = 310
            UIColor(red: 0.94, green: 0.97, blue: 0.96, alpha: 1).setFill()
            ctx.fill(CGRect(x: 60, y: tableTop, width: size.width - 120, height: 58))
            let cols: [CGFloat] = [80, 420, 600, 780]
            for (i, h) in ["项目", "结果", "单位", "参考范围"].enumerated() {
                draw(h, x: cols[i], y: tableTop + 14, font: headerFont)
            }

            for (idx, item) in items.enumerated() {
                let y = tableTop + 74 + CGFloat(idx) * 68
                if idx % 2 == 1 {
                    UIColor(red: 0.97, green: 0.98, blue: 0.98, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 60, y: y - 10, width: size.width - 120, height: 60))
                }
                let color = item.abnormal ? red : ink
                let font = item.abnormal ? boldBody : bodyFont
                draw(item.name, x: cols[0], y: y, font: bodyFont)
                draw(item.abnormal ? "\(item.value) ↑" : item.value, x: cols[1], y: y, font: font, color: color)
                draw(item.unit, x: cols[2], y: y, font: bodyFont, color: secondary)
                draw(item.reference, x: cols[3], y: y, font: bodyFont, color: secondary)
            }

            let lineY = tableTop + 80 + CGFloat(items.count) * 68
            UIColor.lightGray.withAlphaComponent(0.5).setFill()
            ctx.fill(CGRect(x: 60, y: lineY, width: size.width - 120, height: 1))

            draw("送检医生：演示医生    检验者：演示检验师    审核者：演示审核师", x: 70, y: lineY + 34, font: subFont, color: secondary)
            draw("本报告为虚构演示数据，仅用于功能体验，不构成任何医疗建议。", x: 70, y: lineY + 78, font: subFont, color: secondary)
        }
        return image.pngData()
    }
}
