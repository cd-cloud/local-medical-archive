"""共享校验工具。"""
from datetime import datetime

from fastapi import HTTPException


def parse_date(value: str | None, field: str = "日期") -> datetime | None:
    """ISO 日期解析;非法输入返回 400 而非 500。"""
    if not value:
        return None
    try:
        return datetime.fromisoformat(value)
    except ValueError:
        raise HTTPException(status_code=400, detail=f"{field}格式非法: {value}") from None
