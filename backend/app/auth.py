"""本地管理员认证:Argon2 密码哈希、服务端会话、CSRF 防护。

- 首次启动无管理员时开放 /api/auth/setup,创建后关闭;
- 会话 ID 为 256bit 随机值,存 HttpOnly + SameSite=Strict Cookie;
- 所有状态修改请求必须携带与会话绑定的 X-CSRF-Token 头;
- 登录成功/失败写入审计日志(不记录密码)。
"""
from __future__ import annotations

import secrets
from datetime import datetime, timedelta, timezone

from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError
from fastapi import Depends, HTTPException, Request, Response
from sqlalchemy.orm import Session

from .db import get_db
from .models import AdminUser, AuditEvent, AuthSession

SESSION_COOKIE = "lma_session"
SESSION_TTL = timedelta(days=7)
LOGIN_MAX_FAILURES = 5
LOGIN_LOCKOUT = timedelta(minutes=10)

_hasher = PasswordHasher()


def hash_password(password: str) -> str:
    return _hasher.hash(password)


def verify_password(password_hash: str, password: str) -> bool:
    try:
        return _hasher.verify(password_hash, password)
    except (VerifyMismatchError, VerificationError, InvalidHashError):
        return False


def admin_exists(db: Session) -> bool:
    return db.query(AdminUser).count() > 0


def create_admin(db: Session, password: str) -> AdminUser:
    admin = AdminUser(password_hash=hash_password(password))
    db.add(admin)
    db.commit()
    return admin


def prune_expired_sessions(db: Session) -> int:
    """清理过期或已吊销的旧会话,避免 auth_sessions 长期膨胀。"""
    now = datetime.now(timezone.utc)
    cutoff = now - timedelta(days=1)
    deleted = (
        db.query(AuthSession)
        .filter((AuthSession.expires_at < now) | (AuthSession.revoked_at < cutoff))
        .delete(synchronize_session=False)
    )
    if deleted:
        db.commit()
    return deleted


def create_session(db: Session) -> AuthSession:
    prune_expired_sessions(db)
    session = AuthSession(
        id=secrets.token_hex(32),
        csrf_token=secrets.token_hex(32),
        expires_at=datetime.now(timezone.utc) + SESSION_TTL,
    )
    db.add(session)
    db.commit()
    return session


def revoke_session(db: Session, session_id: str) -> None:
    s = db.get(AuthSession, session_id)
    if s:
        s.revoked_at = datetime.now(timezone.utc)
        db.commit()


def audit(db: Session, event_type: str, target_type: str | None = None,
          target_id: str | None = None, detail: dict | None = None) -> None:
    db.add(AuditEvent(event_type=event_type, target_type=target_type,
                      target_id=target_id, detail_json=detail))
    db.commit()


def login_locked_out(db: Session) -> bool:
    """登录防暴力破解:最近 10 分钟内失败 >=5 次则锁定。"""
    since = datetime.now(timezone.utc) - LOGIN_LOCKOUT
    count = (
        db.query(AuditEvent)
        .filter(AuditEvent.event_type == "login_failed", AuditEvent.created_at >= since)
        .count()
    )
    return count >= LOGIN_MAX_FAILURES


def request_is_https(request: Request) -> bool:
    proto = (request.headers.get("x-forwarded-proto") or "").split(",")[0].strip().lower()
    return proto == "https" or request.url.scheme == "https"


def set_session_cookie(response: Response, session_id: str, secure: bool = False) -> None:
    response.set_cookie(
        SESSION_COOKIE,
        session_id,
        httponly=True,
        samesite="strict",
        secure=secure,
        max_age=int(SESSION_TTL.total_seconds()),
        path="/",
    )


def get_current_session(request: Request, db: Session) -> AuthSession | None:
    sid = request.cookies.get(SESSION_COOKIE)
    if not sid:
        return None
    s = db.get(AuthSession, sid)
    if s is None or s.revoked_at is not None:
        return None
    expires = s.expires_at
    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=timezone.utc)
    if expires < datetime.now(timezone.utc):
        return None
    return s


def require_auth(request: Request, db: Session = Depends(get_db)) -> AuthSession:
    """API 依赖:要求已登录;状态修改请求还要求 CSRF 头匹配。"""
    session = get_current_session(request, db)
    if session is None:
        raise HTTPException(status_code=401, detail="未登录或会话已过期")
    if request.method not in ("GET", "HEAD", "OPTIONS"):
        if request.headers.get("X-CSRF-Token") != session.csrf_token:
            raise HTTPException(status_code=403, detail="CSRF 校验失败")
    return session
