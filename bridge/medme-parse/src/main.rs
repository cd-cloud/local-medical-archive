//! medme-parse-bridge:对单个文件执行 MedMe 确定性解析,JSON 输出到 stdout。
//!
//! 用法: medme-parse-bridge <文件路径(pdf/txt)>
//!
//! 设计约束(PRD §9.4):
//! - 只输出分析结果,不创建/打开 MedMe 保险箱(vault),不写任何文件;
//! - 输出为"候选",上游必须经人工确认后才写入正式记录。
//! 本桥接链接 AGPL-3.0 的 MedMe parser,因此以 AGPL-3.0 发布;
//! 就诊助手主程序不链接本桥接,仅以子进程调用。

use anyhow::Context;
use std::path::Path;

fn main() -> anyhow::Result<()> {
    let arg = std::env::args().nth(1).context("用法: medme-parse-bridge <文件>")?;
    let path = Path::new(&arg);
    let extracted = parser::extract(path)?;
    let text = &extracted.text;

    let labs: Vec<_> = parser::extract_labs(text)
        .iter()
        .map(|l| {
            serde_json::json!({
                "raw_name": l.raw_name,
                "analyte_key": l.analyte_key,
                "canonical_name": l.canonical_name,
                "loinc": l.loinc,
                "value_num": l.value_num,
                "value_canonical": l.value_canonical,
                "unit_raw": l.unit_raw,
                "unit_canonical": l.unit_canonical,
                "ref_low": l.ref_low,
                "ref_high": l.ref_high,
                "flag": l.flag,
                "confidence": l.confidence,
            })
        })
        .collect();
    let meds: Vec<_> = parser::extract_meds(text)
        .iter()
        .map(|m| {
            serde_json::json!({
                "raw_name": m.raw_name,
                "canonical_name": m.canonical_name,
                "ingredient": m.ingredient,
                "dose_num": m.dose_num,
                "dose_unit": m.dose_unit,
                "frequency": m.frequency,
                "frequency_raw": m.frequency_raw,
                "confidence": m.confidence,
            })
        })
        .collect();
    let conditions: Vec<_> = parser::extract_conditions(text)
        .iter()
        .map(|c| {
            serde_json::json!({
                "raw_text": c.raw_text,
                "section": c.section,
                "icd_code": c.icd_code,
            })
        })
        .collect();

    let out = serde_json::json!({
        "provider": "medme-parser",
        "doc_type": extracted.doc_type.as_str(),
        "doc_date": extracted.doc_date.map(|d| d.to_rfc3339()),
        "doc_date_end": extracted.doc_date_end.map(|d| d.to_rfc3339()),
        "language": extracted.language,
        "labs": labs,
        "meds": meds,
        "conditions": conditions,
        "text_chars": text.chars().count(),
    });
    println!("{}", serde_json::to_string(&out)?);
    Ok(())
}
