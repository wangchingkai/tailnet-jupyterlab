#!/bin/bash
# One-time (and re-runnable) installer for JupyterLab on this Mac mini.
# Creates a hidden, non-admin macOS user `jupyter`, installs JupyterLab into
# its home, and registers a LaunchDaemon that runs it as that user at boot.
#
#   sudo ./setup.sh
#
# Re-running is safe: it keeps the user, notebooks and venv, and refreshes
# packages, config and the LaunchDaemon.
set -euo pipefail

JUSER=jupyter
JHOME=/Users/$JUSER
PORT=8888
ALLOWED_LOGINS="you@example.com"
PUBLIC_ORIGIN="https://<machine>.<tailnet>.ts.net:8443"
LABEL=com.wangchingkai.jupyterlab
PLIST=/Library/LaunchDaemons/$LABEL.plist
LOGDIR=/Library/Logs/jupyterlab
UV=/opt/homebrew/bin/uv
HERE="$(cd "$(dirname "$0")" && pwd)"

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0"; exit 1; }
[[ -x $UV ]] || { echo "uv not found at $UV (brew install uv)"; exit 1; }

free_id() {  # first id >= 600 unused as both UID and GID
  local id=600
  while dscl . -search /Users UniqueID $id | grep -q . || dscl . -search /Groups PrimaryGroupID $id | grep -q .; do
    id=$((id + 1))
  done
  echo $id
}

if ! id "$JUSER" >/dev/null 2>&1; then
  ID=$(free_id)
  echo "==> Creating group and user '$JUSER' (id $ID)"
  dseditgroup -o create -i "$ID" -r "JupyterLab" "$JUSER"
  # Random password nobody knows: the account can't be used to log in.
  sysadminctl -addUser "$JUSER" -fullName "JupyterLab" -UID "$ID" \
    -password "$(openssl rand -base64 32)" -home "$JHOME" 2>&1 | grep -v -i "securetoken" || true
  # Own primary group instead of staff, so it can't read other users' homes.
  dscl . -create "/Users/$JUSER" PrimaryGroupID "$ID"
  dscl . -create "/Users/$JUSER" IsHidden 1
  (cd / && createhomedir -c -u "$JUSER" >/dev/null)
fi
JGROUP=$(id -gn "$JUSER")
chown "$JUSER:$JGROUP" "$JHOME"
chmod 700 "$JHOME"

if dsmemberutil checkmembership -U "$JUSER" -G staff | grep -q "is a member"; then
  echo "WARNING: $JUSER is still in group staff" >&2
fi

echo "==> Installing JupyterLab into $JHOME/venv"
as_j() { cd / && sudo -u "$JUSER" -H env -i HOME="$JHOME" PATH="/opt/homebrew/bin:/usr/bin:/bin" bash -c "cd ~ && $*"; }
as_j "mkdir -p ~/notebooks"
as_j "[ -x ~/venv/bin/python ] || $UV venv -q --seed --python 3.12 ~/venv"
# pip is included so notebooks can use `%pip install`.
as_j "$UV pip install -q --python ~/venv/bin/python -U pip jupyterlab ipywidgets numpy pandas matplotlib"
if [[ ! -e $JHOME/notebooks/Welcome.ipynb ]]; then
  install -o "$JUSER" -g "$JGROUP" -m 644 "$HERE/Welcome.ipynb" "$JHOME/notebooks/Welcome.ipynb"
fi

echo "==> Installing config (root-owned, read-only for $JUSER)"
install -d -o root -g wheel -m 755 "$JHOME/.jupyter"
install -o root -g wheel -m 644 "$HERE/jupyter_server_config.py" "$JHOME/.jupyter/jupyter_server_config.py"
# jupyter_core writes this marker on startup once ~/.ipython exists; pre-create
# it since the directory isn't writable by the jupyter user.
install -o root -g wheel -m 644 /dev/null "$JHOME/.jupyter/migrated"
# JupyterLab keeps user settings and workspaces under ~/.jupyter/lab.
install -d -o "$JUSER" -g "$JGROUP" -m 700 "$JHOME/.jupyter/lab"

install -d -o "$JUSER" -g admin -m 750 "$LOGDIR"
# Pre-create so admins can read it despite the daemon's 077 umask.
touch "$LOGDIR/server.log"
chown "$JUSER:admin" "$LOGDIR/server.log"
chmod 640 "$LOGDIR/server.log"

if [[ ! -s $JHOME/.jupyter/password_hash ]]; then
  echo "==> No login password yet — set one now"
  NO_RESTART=1 "$HERE/set-password.sh"
fi

echo "==> Writing $PLIST"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>UserName</key><string>$JUSER</string>
  <key>GroupName</key><string>$JGROUP</string>
  <key>ProgramArguments</key>
  <array>
    <string>$JHOME/venv/bin/jupyter</string>
    <string>lab</string>
  </array>
  <key>WorkingDirectory</key><string>$JHOME</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>$JHOME</string>
    <key>USER</key><string>$JUSER</string>
    <key>PATH</key><string>$JHOME/venv/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>JUPYTER_CONFIG_DIR</key><string>$JHOME/.jupyter</string>
    <key>JUPYTER_PORT</key><string>$PORT</string>
    <key>JUPYTER_ALLOWED_LOGINS</key><string>$ALLOWED_LOGINS</string>
    <key>JUPYTER_PUBLIC_ORIGIN</key><string>$PUBLIC_ORIGIN</string>
    <key>JUPYTER_PASSWORD_FILE</key><string>$JHOME/.jupyter/password_hash</string>
    <key>JUPYTER_MAX_FAILURES</key><string>5</string>
    <key>LANG</key><string>en_US.UTF-8</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>Umask</key><integer>63</integer>
  <key>StandardOutPath</key><string>$LOGDIR/server.log</string>
  <key>StandardErrorPath</key><string>$LOGDIR/server.log</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"
chmod 644 "$PLIST"

echo "==> (Re)starting LaunchDaemon"
launchctl bootout "system/$LABEL" 2>/dev/null || true
# bootout returns before the job is fully gone; bootstrapping too early fails
# with "5: Input/output error".
for _ in $(seq 1 20); do
  launchctl print "system/$LABEL" >/dev/null 2>&1 || break
  sleep 0.5
done
launchctl bootstrap system "$PLIST"

for _ in $(seq 1 30); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "Tailscale-User-Login: ${ALLOWED_LOGINS%%,*}" "http://127.0.0.1:$PORT/login" || true)
  [[ $code == 200 ]] && break
  sleep 1
done
if [[ ${code:-} == 200 ]]; then
  echo "==> JupyterLab is up on 127.0.0.1:$PORT"
else
  echo "JupyterLab did not come up; see $LOGDIR/server.log" >&2
  tail -20 "$LOGDIR/server.log" >&2 || true
  exit 1
fi
