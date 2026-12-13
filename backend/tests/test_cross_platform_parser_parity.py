"""跨端解析一致性契约测试：Python 规则解析器必须与 iOS Swift 解析器在 shared/parser_cases.json 上产出完全一致的结果。"""
import json
from pathlib import Path

import pytest

from app.adapters.analysis.base import DocumentReference
from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter, observation_flag

CASES_PATH = Path(__file__).resolve().parents[2] / "shared" / "parser_cases.json"


def _load_cases() -> list[dict]:
    return json.loads(CASES_PATH.read_text(encoding="utf-8"))["cases"]


def _norm_amount(raw: str | None) -> str | None:
    """跨端金额统一按分比较：Swift Decimal 加总省略末尾 .00('300')，Python 保留两位小数('300.00')。"""
    if raw is None:
        return None
    from decimal import Decimal

    cents = (Decimal(str(raw).replace(",", "").strip()) * 100).quantize(Decimal("1"))
    return str(int(cents))


@pytest.mark.parametrize("case", _load_cases(), ids=lambda c: c["id"])
def test_python_parser_matches_shared_cross_platform_contract(case: dict):
    adapter = RuleBasedMedicalAnalysisAdapter()
    result = adapter.analyze_document(DocumentReference(document_id="parity", ocr_text=case["text"]))
    assert result.status == "success"

    by_kind: dict[str, list[dict]] = {}
    for cand in result.candidates:
        by_kind.setdefault(cand.kind, []).append(cand.value)

    doc_type = by_kind.get("document_type", [{}])[0].get("document_type")
    date_iso = by_kind.get("date", [{}])[0].get("date")
    hospital = by_kind.get("hospital", [{}])[0].get("hospital")
    assert doc_type == case["expected_document_type"]
    assert date_iso == case["expected_date"]
    assert hospital == case["expected_hospital"]

    exp_list = by_kind.get("expense", [])
    if case["expected_expense"] is None:
        assert not exp_list
    else:
        exp = exp_list[0]
        expected_exp = case["expected_expense"]
        assert {
            "total_yuan": _norm_amount(exp.get("amount_yuan")),
            "self_pay_yuan": _norm_amount(exp.get("self_pay_yuan")),
            "insurance_paid_yuan": _norm_amount(exp.get("insurance_paid_yuan")),
        } == {
            "total_yuan": _norm_amount(expected_exp["total_yuan"]),
            "self_pay_yuan": _norm_amount(expected_exp["self_pay_yuan"]),
            "insurance_paid_yuan": _norm_amount(expected_exp["insurance_paid_yuan"]),
        }

    conditions = [c["name"] for c in by_kind.get("condition_link", [])]
    assert conditions == case["expected_conditions"]

    actual_obs = []
    for v in by_kind.get("observation", []):
        vnum = v.get("value_numeric")
        vtext = v.get("value_text")
        lo = v.get("reference_low")
        hi = v.get("reference_high")
        actual_obs.append({
            "name": v.get("canonical_name") or v.get("name"),
            "value_numeric": vnum,
            "value_text": vtext,
            "unit": v.get("unit"),
            "reference_low": lo,
            "reference_high": hi,
            "is_abnormal": observation_flag(vnum, vtext, lo, hi, v.get("flag")) is not None,
        })
    assert actual_obs == case["expected_observations"]


def test_parse_dt_preserves_local_medical_date_across_timezones(monkeypatch):
    """iOS 在中国时区导出的 2026-11-20 00:00+08:00（UTC 2026-11-19T16:00Z）导入桌面端后必须仍是 11-20。"""
    import time
    from app.services.portable_backup import _date, _parse_dt

    monkeypatch.setenv("TZ", "Asia/Shanghai")
    if hasattr(time, "tzset"):
        time.tzset()
    try:
        utc_dt = _parse_dt("2026-11-19T16:00:00.000Z")
        assert utc_dt is not None and utc_dt.tzinfo is None
        assert _date(utc_dt) == "2026-11-20"
        offset_dt = _parse_dt("2026-11-20T00:00:00+08:00")
        assert offset_dt is not None and _date(offset_dt) == "2026-11-20"
        naive_dt = _parse_dt("2026-11-20T00:00:00")
        assert naive_dt is not None and _date(naive_dt) == "2026-11-20"
    finally:
        monkeypatch.delenv("TZ", raising=False)
        if hasattr(time, "tzset"):
            time.tzset()
