"""认证路由:首次设置、登录、登出、会话状态。"""
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import (
    admin_exists,
    audit,
    create_admin,
    create_session,
    get_current_session,
    login_locked_out,
    request_is_https,
    require_auth,
    revoke_session,
    set_session_cookie,
    verify_password,
    SESSION_COOKIE,
)
from ..db import get_db
from ..models import AdminUser

router = APIRouter(prefix="/api/auth", tags=["auth"])


class PasswordBody(BaseModel):
    password: str = Field(min_length=8, max_length=200)


@router.get("/status")
def auth_status(request: Request, db: Session = Depends(get_db)):
    session = get_current_session(request, db)
    return {
        "initialized": admin_exists(db),
        "authenticated": session is not None,
        # 会话有效时返回 CSRF Token,供页面刷新后恢复(不泄露给未登录方)
        "csrf_token": session.csrf_token if session else None,
    }


@router.post("/setup")
def setup(body: PasswordBody, request: Request, response: Response,
          db: Session = Depends(get_db)):
    if admin_exists(db):
        raise HTTPException(status_code=409, detail="管理员已存在")
    admin = create_admin(db, body.password)
    audit(db, "admin_setup", "admin", admin.id)
    session = create_session(db)
    set_session_cookie(response, session.id, secure=request_is_https(request))
    return {"ok": True, "csrf_token": session.csrf_token}


@router.post("/login")
def login(body: PasswordBody, request: Request, response: Response,
          db: Session = Depends(get_db)):
    if login_locked_out(db):
        raise HTTPException(status_code=429, detail="失败次数过多,请 10 分钟后再试")
    admin = db.query(AdminUser).first()
    if admin is None or not verify_password(admin.password_hash, body.password):
        audit(db, "login_failed")
        raise HTTPException(status_code=401, detail="密码错误")
    session = create_session(db)
    audit(db, "login_success")
    set_session_cookie(response, session.id, secure=request_is_https(request))
    return {"ok": True, "csrf_token": session.csrf_token}


class ChangePasswordBody(BaseModel):
    old_password: str
    new_password: str = Field(min_length=8, max_length=200)


@router.post("/change-password")
def change_password(body: ChangePasswordBody, request: Request,
                    db: Session = Depends(get_db), _=Depends(require_auth)):
    from ..auth import hash_password

    admin = db.query(AdminUser).first()
    if admin is None or not verify_password(admin.password_hash, body.old_password):
        raise HTTPException(status_code=400, detail="原密码错误")
    admin.password_hash = hash_password(body.new_password)
    # 吊销除当前会话外的所有会话
    from ..auth import SESSION_COOKIE
    from ..models import AuthSession

    current_id = request.cookies.get(SESSION_COOKIE)
    db.query(AuthSession).filter(
        AuthSession.id != current_id, AuthSession.revoked_at.is_(None)
    ).update({"revoked_at": datetime.now(timezone.utc)})
    db.commit()
    audit(db, "password_change", "admin", admin.id)
    return {"ok": True}


@router.post("/logout")
def logout(request: Request, response: Response, db: Session = Depends(get_db)):
    sid = request.cookies.get(SESSION_COOKIE)
    if sid:
        revoke_session(db, sid)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return {"ok": True}
