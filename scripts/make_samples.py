#!/usr/bin/env python3
"""生成 M0 合成样本集:门诊病历、检验报告、处方、发票 PDF 及低质量图像样本。

全部为虚构演示数据,每页带"虚构演示"水印;不基于任何真实病历。
用法: python scripts/make_samples.py [输出目录]   默认 samples/generated/
"""
from __future__ import annotations

import io
import math
import random
import sys
from pathlib import Path

from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.cidfonts import UnicodeCIDFont
from reportlab.pdfgen import canvas

WATERMARK = "虚构演示数据 · 不构成医疗建议 · SYNTHETIC DEMO"
FONT = "STSong-Light"


def _register_font() -> str:
    """优先使用嵌入式 TTF(文本层可被 pdf-extract 等工具提取,更接近真实医院 PDF);
    找不到时回退到 reportlab 内置 CID 字体(不嵌入,部分提取器不支持)。"""
    from reportlab.pdfbase.ttfonts import TTFont

    for name, path in [
        ("EmbeddedCJK", "/System/Library/Fonts/STHeiti Light.ttc"),
        ("EmbeddedCJK", "/System/Library/Fonts/Hiragino Sans GB.ttc"),
        ("EmbeddedCJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"),
        ("EmbeddedCJK", "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc"),
    ]:
        if Path(path).exists():
            try:
                pdfmetrics.registerFont(TTFont(name, path, subfontIndex=0))
                return name
            except Exception:
                continue
    pdfmetrics.registerFont(UnicodeCIDFont(FONT))
    return FONT


FONT = _register_font()


def _watermark(c: canvas.Canvas):
    c.saveState()
    c.setFont(FONT, 40)
    c.setFillGray(0.88)
    c.translate(105 * mm, 148 * mm)
    c.rotate(30)
    c.drawCentredString(0, 0, "虚构演示")
    c.restoreState()
    c.setFont(FONT, 8)
    c.setFillGray(0.5)
    c.drawCentredString(105 * mm, 8 * mm, WATERMARK)
    c.setFillGray(0)


def _doc(title: str, lines: list[str]) -> bytes:
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=A4)
    c.setTitle(title)
    _watermark(c)
    c.setFont(FONT, 16)
    c.drawCentredString(105 * mm, 275 * mm, title)
    c.setFont(FONT, 11)
    y = 260 * mm
    for line in lines:
        if line == "__PAGEBREAK__":
            c.showPage()
            _watermark(c)
            c.setFont(FONT, 11)
            y = 280 * mm
            continue
        c.drawString(20 * mm, y, line)
        y -= 8 * mm
        if y < 20 * mm:
            c.showPage()
            _watermark(c)
            c.setFont(FONT, 11)
            y = 280 * mm
    c.showPage()
    c.save()
    return buf.getvalue()


OUTPATIENT_RECORD = _doc(
    "门诊病历(虚构演示)",
    [
        "虚构市第一人民医院  门诊病历",
        "",
        "姓名:测试甲    性别:男    出生年份:1980(虚构)",
        "就诊日期:2026年11月1日    科室:肾内科",
        "主诉:体检发现血肌酐升高 3 月。",
        "现病史:3 月前体检发现肌酐升高,无水肿,无夜尿增多。",
        "既往史:高血压 5 年,规律服药。",
        "诊断:1. 慢性肾脏病 2 期(虚构诊断);2. 高血压",
        "处理:1. 低盐优质蛋白饮食;2. 继续当前降压方案;",
        "      3. 3 个月后复查肾功能、尿常规。",
        "医嘱:如血压超过 140/90 或出现水肿,及时复诊。",
        "",
        "医师:虚构医生甲    (本病历为虚构演示数据)",
    ],
)

LAB_REPORT = _doc(
    "检验报告单(虚构演示)",
    [
        "虚构市第一人民医院 检验报告单",
        "",
        "姓名:测试甲    科室:肾内科    样本类型:血清",
        "报告日期:2026年11月1日",
        "",
        "项目                结果      单位        参考区间",
        "肌酐 Cr              87       umol/L      57-97",
        "尿素氮 BUN           5.2      mmol/L      2.6-7.5",
        "尿酸 UA              356      umol/L      208-428",
        "估算肾小球滤过率 eGFR 78.5     ml/min/1.73m2 >90",
        "血红蛋白 Hb          138      g/L         130-175",
        "",
        "检验者:虚构检验师    审核者:虚构审核师",
        "(本报告为虚构演示数据,数值无医学意义)",
    ],
)

PRESCRIPTION = _doc(
    "处方笺(虚构演示)",
    [
        "虚构市第一人民医院 处方笺",
        "",
        "姓名:测试甲    就诊日期:2026年11月1日    科室:肾内科",
        "临床诊断:慢性肾脏病 2 期;高血压(虚构诊断)",
        "",
        "Rp:",
        "1. 苯磺酸氨氯地平片 5mg × 28 片",
        "   用法:每次 5mg,每日一次,口服。",
        "2. 碳酸氢钠片 0.5g × 42 片",
        "   用法:每次 1g,每日三次,口服。",
        "",
        "医师:虚构医生甲    药师:虚构药师甲",
        "(本处方为虚构演示数据,不构成用药建议)",
    ],
)

INVOICE = _doc(
    "门诊收费票据(虚构演示)",
    [
        "虚构市医疗门诊收费票据(电子)",
        "",
        "姓名:测试甲    就诊日期:2026年11月1日",
        "票据代码: fict20261101    票据号码:00012345(虚构)",
        "",
        "项目类别          金额(元)",
        "诊察费            25.00",
        "检验费            186.00",
        "西药费            92.40",
        "材料费            6.60",
        "",
        "总费用:310.00 元",
        "医保统筹支付:180.00 元",
        "个人自付:130.00 元",
        "",
        "(本票据为虚构演示数据)",
    ],
)


def _find_cjk_font() -> str | None:
    candidates = [
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/STHeiti Light.ttc",
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    ]
    for path in candidates:
        if Path(path).exists():
            return path
    return None


def lab_report_photo() -> bytes | None:
    """低质量图像样本:模拟手机拍摄的中文检验报告(噪声/模糊/轻微倾斜)。"""
    font_path = _find_cjk_font()
    if font_path is None:
        return None
    from PIL import Image, ImageDraw, ImageFilter, ImageFont

    img = Image.new("RGB", (900, 1200), (245, 243, 235))
    draw = ImageDraw.Draw(img)
    font = ImageFont.truetype(font_path, 30)
    small = ImageFont.truetype(font_path, 24)
    draw.text((60, 40), "虚构市第一人民医院 检验报告单", font=font, fill=(20, 20, 20))
    draw.text((60, 90), "姓名:测试甲  报告日期:2026年11月1日", font=small, fill=(40, 40, 40))
    rows = [
        ("肌酐 Cr", "87", "umol/L", "57-97"),
        ("尿素氮 BUN", "5.2", "mmol/L", "2.6-7.5"),
        ("尿酸 UA", "356", "umol/L", "208-428"),
    ]
    y = 170
    draw.text((60, 130), "项目          结果     单位       参考区间", font=small, fill=(40, 40, 40))
    for name, value, unit, ref in rows:
        draw.text((60, y), f"{name:<10}{value:<8}{unit:<10}{ref}", font=small, fill=(30, 30, 30))
        y += 50
    draw.text((60, y + 30), "虚构演示数据 · 不构成医疗建议", font=small, fill=(120, 120, 120))

    # 降质:轻微倾斜 + 高斯噪声 + 模糊 + 压缩
    img = img.rotate(1.5, expand=True, fillcolor=(230, 228, 220))
    random.seed(42)
    px = img.load()
    for _ in range(60000):
        x = random.randrange(img.width)
        yy = random.randrange(img.height)
        n = random.randint(-40, 40)
        r, g, b = px[x, yy]
        px[x, yy] = (max(0, min(255, r + n)), max(0, min(255, g + n)), max(0, min(255, b + n)))
    img = img.filter(ImageFilter.GaussianBlur(0.8))
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=45)
    return buf.getvalue()


SAMPLES: dict[str, bytes] = {
    "门诊病历-虚构演示.pdf": OUTPATIENT_RECORD,
    "检验报告-虚构演示.pdf": LAB_REPORT,
    "处方-虚构演示.pdf": PRESCRIPTION,
    "发票-虚构演示.pdf": INVOICE,
}


def main() -> None:
    out_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "samples/generated")
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, data in SAMPLES.items():
        (out_dir / name).write_bytes(data)
        print(f"生成 {name} ({len(data)} 字节)")
    photo = lab_report_photo()
    if photo is not None:
        (out_dir / "检验报告照片-低质量-虚构演示.jpg").write_bytes(photo)
        print(f"生成 检验报告照片-低质量-虚构演示.jpg ({len(photo)} 字节)")
    else:
        print("未找到中文字体,跳过图像样本", file=sys.stderr)


if __name__ == "__main__":
    main()
