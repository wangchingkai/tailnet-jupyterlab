#!/bin/bash
# Set (or change) the JupyterLab login password, then restart the service.
#   sudo ./set-password.sh
# Only a salted hash is stored, in a root-owned file the `jupyter` user can
# read but not change. Changing the password logs out every browser.
set -euo pipefail

JUSER=jupyter
JHOME=/Users/$JUSER
HASH_FILE=$JHOME/.jupyter/password_hash
LABEL=com.wangchingkai.jupyterlab

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0"; exit 1; }
[[ -x $JHOME/venv/bin/python ]] || { echo "Run setup.sh first"; exit 1; }

while true; do
  read -r -s -p "New JupyterLab password: " p1; echo
  read -r -s -p "Repeat password: " p2; echo
  if [[ -z $p1 ]]; then echo "Password can't be empty."; continue; fi
  if [[ ${#p1} -lt 8 ]]; then echo "Use at least 8 characters."; continue; fi
  if [[ $p1 != "$p2" ]]; then echo "Passwords don't match, try again."; continue; fi
  break
done

# Hash as the jupyter user (never run jupyter-owned code as root); the
# password goes over stdin so it never appears in the process list.
hash=$(printf '%s\n' "$p1" | (cd / && sudo -u "$JUSER" -H "$JHOME/venv/bin/python" -c \
  'import sys; from jupyter_server.auth import passwd; print(passwd(sys.stdin.readline().rstrip("\n")))'))
unset p1 p2

install -d -o root -g wheel -m 755 "$JHOME/.jupyter"
umask 077
printf '%s\n' "$hash" > "$HASH_FILE.tmp"
chown "root:$(id -gn "$JUSER")" "$HASH_FILE.tmp"
chmod 640 "$HASH_FILE.tmp"
mv "$HASH_FILE.tmp" "$HASH_FILE"
echo "==> Password saved"

if [[ -z ${NO_RESTART:-} ]] && launchctl print "system/$LABEL" >/dev/null 2>&1; then
  launchctl kickstart -k "system/$LABEL"
  echo "==> JupyterLab restarted (all browsers must log in again)"
fi
