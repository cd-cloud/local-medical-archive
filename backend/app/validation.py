"""共享校验与时区工具。"""
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import HTTPException

from .config import get_settings


def parse_date(value: str | None, field: str = "日期") -> datetime | None:
    """ISO 日期解析;非法输入返回 400 而非 500。"""
    if not value:
        return None
    try:
        return datetime.fromisoformat(value)
    except ValueError:
        raise HTTPException(status_code=400, detail=f"{field}格式非法: {value}") from None


def get_local_tz():
    try:
        return ZoneInfo(get_settings().app_timezone or "Asia/Shanghai")
    except (ZoneInfoNotFoundError, ValueError):
        return timezone.utc


def local_now() -> datetime:
    return datetime.now(get_local_tz())


def local_today() -> date:
    return local_now().date()


def inclusive_end(dt: datetime | None) -> datetime | None:
    """前端日期筛选传 YYYY-MM-DD(零点),结束日期需覆盖当天全天。"""
    return dt + timedelta(days=1) if dt is not None else None
