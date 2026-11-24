import os

import pytest

# 测试一律使用临时 SQLite 且默认关闭 AI,不受本机 .env 影响
os.environ.setdefault("APP_DATABASE_URL", "sqlite:///:memory:")
os.environ.setdefault("APP_SECRET_KEY", "test-secret")
os.environ.setdefault("AI_ENABLED", "false")
os.environ.setdefault("AI_PROVIDER", "none")
os.environ.setdefault("AI_ALLOW_REMOTE", "false")

from app.db import Base  # noqa: E402


@pytest.fixture()
def db_session():
    from app.db import make_engine
    from sqlalchemy.orm import sessionmaker
    from sqlalchemy.pool import StaticPool

    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    session = sessionmaker(bind=engine)()
    yield session
    session.close()
