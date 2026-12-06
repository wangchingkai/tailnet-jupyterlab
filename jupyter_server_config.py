# JupyterLab config for the dedicated `jupyter` macOS user.
# Installed root-owned to /Users/jupyter/.jupyter/jupyter_server_config.py by setup.sh.
#
# Access model (both checks must pass):
#   1. Tailscale identity: Jupyter listens on 127.0.0.1 only and is reached via
#      `tailscale serve` (tailnet only, never Funnel), which adds a
#      `Tailscale-User-Login` header. Only logins in JUPYTER_ALLOWED_LOGINS get
#      in; anything else (other tailnet users, shared devices, direct local
#      connections without the header) gets 403.
#   2. Password: a single password (no username), stored as a hash in a
#      root-owned file set by set-password.sh. After MAX_FAILURES wrong
#      passwords in a row the whole site locks — including already logged-in
#      browsers — until the service is restarted on the Mac:
#         sudo launchctl kickstart -k system/com.wangchingkai.jupyterlab
#      A correct password resets the counter. The lock lives only in memory,
#      so restarting (or rebooting) is what unlocks it.
import os

from jupyter_server.auth.identity import PasswordIdentityProvider
from jupyter_server.auth.login import LoginFormHandler
from jupyter_server.auth.decorator import allow_unauthenticated
from tornado import web

MAX_FAILURES = int(os.environ.get("JUPYTER_MAX_FAILURES", "5"))
ALLOWED_LOGINS = {
    login.strip()
    for login in os.environ.get("JUPYTER_ALLOWED_LOGINS", "").split(",")
    if login.strip()
}
PASSWORD_FILE = os.environ.get("JUPYTER_PASSWORD_FILE", "")

LOCKED_MSG = (
    f"密碼錯誤超過 {MAX_FAILURES} 次，網站已鎖定。"
    "請在 Mac mini 上重新啟動服務才能解鎖。"
)


def _read_password_hash():
    if not PASSWORD_FILE or not os.path.exists(PASSWORD_FILE):
        return ""
    with open(PASSWORD_FILE) as f:
        return f.read().strip()


class LockoutLoginHandler(LoginFormHandler):
    def _deny(self, status, text):
        self.set_status(status)
        self._render(message={"error": text})

    @allow_unauthenticated
    def get(self):
        idp = self.identity_provider
        if not idp.tailscale_allowed(self):
            raise web.HTTPError(403)
        if idp.locked:
            return self._deny(403, LOCKED_MSG)
        super().get()

    @allow_unauthenticated
    def post(self):
        idp = self.identity_provider
        if not idp.tailscale_allowed(self):
            raise web.HTTPError(403)
        if idp.locked:
            return self._deny(403, LOCKED_MSG)
        typed = self.get_argument("password", default="")
        if typed and idp.passwd_check(typed):
            idp.failures = 0
            user = self.current_user = idp.generate_anonymous_user(self)
            self.log.info("Password login succeeded")
            idp.set_login_cookie(self, user)
            return self._redirect_safe(self.get_argument("next", default=self.base_url))
        idp.failures += 1
        self.log.warning("Wrong password (%d/%d)", idp.failures, MAX_FAILURES)
        if idp.locked:
            self.log.error("Too many wrong passwords: site LOCKED until restart")
            return self._deny(403, LOCKED_MSG)
        left = MAX_FAILURES - idp.failures
        self._deny(401, f"密碼錯誤，還剩 {left} 次機會。")


class TailscalePasswordIdentityProvider(PasswordIdentityProvider):
    failures = 0

    @property
    def locked(self):
        return self.failures >= MAX_FAILURES

    def tailscale_allowed(self, handler):
        login = handler.request.headers.get("Tailscale-User-Login", "")
        if login in ALLOWED_LOGINS:
            return True
        self.log.warning("Rejected request with Tailscale login %r", login)
        return False

    async def get_user(self, handler):
        if not self.tailscale_allowed(handler) or self.locked:
            return None
        return await super().get_user(handler)


c = get_config()  # noqa: F821

c.ServerApp.identity_provider_class = TailscalePasswordIdentityProvider
c.PasswordIdentityProvider.hashed_password = _read_password_hash()
c.PasswordIdentityProvider.password_required = True  # refuse to start without one
c.PasswordIdentityProvider.allow_password_change = False
c.IdentityProvider.token = ""  # password only, no token login
c.IdentityProvider.login_handler_class = LockoutLoginHandler

c.ServerApp.ip = "127.0.0.1"
c.ServerApp.port = int(os.environ.get("JUPYTER_PORT", "8888"))
c.ServerApp.port_retries = 0
c.ServerApp.open_browser = False
c.ServerApp.root_dir = os.path.expanduser("~/notebooks")
# Requests arrive via the proxy with Host: <machine>.ts.net:8443
c.ServerApp.allow_remote_access = True
c.ServerApp.trust_xheaders = True
if os.environ.get("JUPYTER_PUBLIC_ORIGIN"):
    c.ServerApp.allow_origin = os.environ["JUPYTER_PUBLIC_ORIGIN"]
# Browser terminal (runs as the `jupyter` user, same rights as notebooks).
c.ServerApp.terminals_enabled = True
