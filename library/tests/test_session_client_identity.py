"""Sessions record the browser's address and user agent, not the proxy's.

bd Audiobook-Manager-6mhy. The API sits behind proxy_server.py, which relays
every request over loopback with its own urllib client, so ``remote_addr`` was
always 127.0.0.1 and the user agent always ``Python-urllib/x``. The proxy now
forwards the browser's User-Agent, and the session address comes from
``effective_client_address()`` (forwarding headers honoured only for a loopback
peer, i.e. our own proxy).
"""

import os
import sys
import tempfile
from pathlib import Path

import pytest
from auth.database import AuthDatabase
from auth.models import AuthType, Session, SessionRepository, User

LIBRARY_DIR = Path(__file__).parent.parent
WEB_V2_DIR = LIBRARY_DIR / "web-v2"


def _proxy():
    if str(WEB_V2_DIR) not in sys.path:
        sys.path.insert(0, str(WEB_V2_DIR))
    import proxy_server as ps  # type: ignore[import-not-found]

    return ps


@pytest.fixture
def temp_db():
    with tempfile.TemporaryDirectory() as tmpdir:
        db = AuthDatabase(
            db_path=os.path.join(tmpdir, "t.db"),
            key_path=os.path.join(tmpdir, "t.key"),
            is_dev=True,
        )
        db.initialize()
        yield db


def _user(db, name="user1"):
    u = User(username=name, auth_type=AuthType.TOTP, auth_credential=b"x")
    u.save(db)
    return u


class TestProxyForwardsBrowserUserAgent:
    def test_user_agent_is_forwarded(self):
        ps = _proxy()
        environ = {"REMOTE_ADDR": "203.0.113.50", "HTTP_USER_AGENT": "Mozilla/5.0 Test"}
        forwarded = ps.app._collect_proxy_headers(environ, ps.EnvironHeaders(environ))
        assert forwarded["User-Agent"] == "Mozilla/5.0 Test"


class TestSessionClientInfo:
    def test_proxied_request_records_browser_address_and_agent(self, auth_app):
        from backend.api_modular.auth_shared import session_client_info

        with auth_app.test_request_context(
            "/x",
            environ_base={"REMOTE_ADDR": "127.0.0.1"},
            headers={"X-Real-IP": "203.0.113.50", "User-Agent": "Mozilla/5.0 Test"},
        ):
            assert session_client_info() == ("Mozilla/5.0 Test", "203.0.113.50")

    def test_spoofed_forwarding_headers_from_outside_are_ignored(self, auth_app):
        from backend.api_modular.auth_shared import session_client_info

        with auth_app.test_request_context(
            "/x",
            environ_base={"REMOTE_ADDR": "10.0.0.5"},
            headers={"X-Real-IP": "198.51.100.9", "X-Forwarded-For": "198.51.100.9"},
        ):
            assert session_client_info()[1] == "10.0.0.5"

    def test_user_agent_is_length_capped(self, auth_app):
        from backend.api_modular.auth_shared import session_client_info

        with auth_app.test_request_context(
            "/x", environ_base={"REMOTE_ADDR": "10.0.0.5"}, headers={"User-Agent": "A" * 5000}
        ):
            assert len(session_client_info()[0] or "") <= 512


class TestSessionListing:
    def test_list_is_newest_last_seen_first_and_get_returns_newest(self, temp_db):
        u = _user(temp_db)
        for i, seen in enumerate(
            ["2026-03-30 10:00:00", "2026-05-10 10:00:00", "2026-12-01 10:00:00"]
        ):
            Session.create_for_user(
                temp_db,
                u.ensured_id,
                user_agent=f"ua{i}",
                ip_address=f"192.0.2.{i}",
                allow_multi=True,
            )
        with temp_db.connection() as conn:
            rows = conn.execute("SELECT id FROM sessions ORDER BY id").fetchall()
            # last_seen order deliberately differs from id order
            for (sid,), seen in zip(
                rows, ["2026-05-10 10:00:00", "2026-12-01 10:00:00", "2026-03-30 10:00:00"]
            ):
                conn.execute("UPDATE sessions SET last_seen = ? WHERE id = ?", (seen, sid))
        repo = SessionRepository(temp_db)
        listed = repo.list_by_user_id(u.ensured_id)
        assert [s.user_agent for s in listed] == ["ua1", "ua0", "ua2"]
        newest = repo.get_by_user_id(u.ensured_id)
        assert newest is not None and newest.user_agent == "ua1"
