#!/bin/zsh
# Takes App Store-style screenshots of a Debug build in the iOS Simulator.
#
# Runs a throwaway, unprivileged sshd on 127.0.0.1:2222 (its own host key, its own
# authorized_keys, a sandboxed demo shell) so the terminal shots show a real session.
# Nothing is installed and nothing outside $WORK is touched; the sshd is stopped at the end.
#
# Usage: tools/screenshots/take-screenshots.sh [output-dir]
#   TERN_NEW_ONLY=1 takes only the newest shots (file browser, connection settings).
#   TERN_SCREENS="files-host files" takes just those demo screens on the phone, as check-<screen>.png.
set -euo pipefail

REPO=${0:A:h:h:h}
OUT=${1:-$REPO/screenshots}
WORK=/tmp/terndemo
PORT=2222
BUNDLE=uk.nettek.Tern
PHONE=${TERN_PHONE:-"iPhone 18 Pro Max"}
PREFIX=${TERN_PREFIX:-iphone}   # e.g. TERN_PHONE="iPhone Duo" TERN_PREFIX=duo TERN_SKIP_PAD=1
PAD=${TERN_PAD:-"iPad Pro 13-inch (M5)"}

mkdir -p "$OUT"
pkill -f "sshd -f $WORK/sshd_config" 2>/dev/null || true   # a leftover demo server would answer with an old host key
rm -rf "$WORK"; mkdir -p "$WORK/bin" "$WORK/home"
ln -s "$REPO" "$WORK/home/tern"

# --- demo SSH server -------------------------------------------------------
# Keep the demo keys between runs: the app syncs known hosts, so a new host key each
# run would (correctly) trigger Tern's "host key changed" warning in the shots.
KEYS=/tmp/terndemo-keys
mkdir -p "$KEYS"
[[ -f $KEYS/host_ed25519 ]] || ssh-keygen -q -t ed25519 -N "" -C "tern-demo-host" -f "$KEYS/host_ed25519"
[[ -f $KEYS/client_ed25519 ]] || ssh-keygen -q -t ed25519 -N "" -C "tern-demo-client" -f "$KEYS/client_ed25519"
cp "$KEYS"/* "$WORK/"
cp "$WORK/client_ed25519.pub" "$WORK/authorized_keys"
# A throwaway passphrase-protected key for the Import Key screenshot.
ssh-keygen -q -t ed25519 -N "demo passphrase" -C "steve@macbook" -f "$WORK/import_ed25519"

cat > "$WORK/sshd_config" <<CFG
Port $PORT
ListenAddress 127.0.0.1
HostKey $WORK/host_ed25519
AuthorizedKeysFile $WORK/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
PidFile $WORK/sshd.pid
ForceCommand $WORK/shell.sh
Subsystem sftp /usr/libexec/sftp-server
AcceptEnv LANG COLORTERM TERM_PROGRAM
CFG

cat > "$WORK/shell.sh" <<'SH'
#!/bin/bash
# SFTP (the file browser shots) starts in the repo, so no personal files appear.
[[ $SSH_ORIGINAL_COMMAND == */sftp-server* ]] && exec /usr/libexec/sftp-server -d /tmp/terndemo/home/tern
export HOME=/tmp/terndemo/home PATH=/tmp/terndemo/bin:/usr/bin:/bin:/usr/sbin:/sbin
export LANG=en_GB.UTF-8 CLICOLOR=1 CLICOLOR_FORCE=1 BASH_SILENCE_DEPRECATION_WARNING=1
exec /bin/bash --noprofile --rcfile /tmp/terndemo/bashrc -i
SH

cat > "$WORK/bashrc" <<'RC'
PS1='\[\e[1;32m\]steve@build\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\] \[\e[35m\]$(git branch --show-current 2>/dev/null)\[\e[0m\] \$ '
cd ~/tern
RC

cat > "$WORK/bin/demo-welcome" <<'SH'
#!/bin/bash
clear
printf '\e[1;36m▌\e[0m \e[1mbuild\e[0m · %s\n' "$(uname -sm)"
printf '\e[1;36m▌\e[0m shell bash %s · repo ~/tern\n' "${BASH_VERSION%%(*}"
printf '  truecolor '
for i in $(seq 0 23); do r=$((255 - i*10)); g=$((i*10)); printf '\e[48;2;%d;%d;200m \e[0m' $r $g; done; echo; echo
git --no-pager log --graph --oneline --decorate --color=always -6
echo
git -c color.status=always status -sb -- . ':!screenshots' | head -4
ls -G
SH

cat > "$WORK/bin/demo-editor" <<'SH'
#!/bin/bash
exec vim -n -u NONE -N -c 'filetype on' -c 'syntax on' -c 'set number nowrap t_Co=256 laststatus=2' \
  -c 'colorscheme habamax' -c 'set ft=swift' +'/func start' -c 'normal zt' \
  iOS/TernKit/Sources/TernKit/SSHShellSession.swift
SH
cat > "$WORK/bin/demo-video" <<'SH'
#!/bin/bash
# App Store preview: types a few commands at a natural pace.
P=$'\e[1;32msteve@build\e[0m:\e[1;34m~/tern\e[0m \e[35mmain\e[0m $ '
t() { printf '%s' "$P"; sleep 0.6; local s=$1 i; for ((i=0; i<${#s}; i++)); do printf '%s' "${s:i:1}"; sleep 0.05; done; sleep 0.35; echo; }
clear; sleep 1.2
t "git log --oneline --graph -5"; git --no-pager log --graph --oneline --decorate --color=always -5
t "ls"; ls -G
t "uptime"; uptime
t "wc -l iOS/TernKit/Sources/TernKit/*.swift | tail -5"; wc -l iOS/TernKit/Sources/TernKit/*.swift | tail -5
t "git status -sb"; git -c color.status=always status -sb -- . ':!screenshots' | head -4
SH

chmod +x "$WORK/shell.sh" "$WORK/bin/"*

/usr/sbin/sshd -f "$WORK/sshd_config" -E "$WORK/sshd.log"
[[ -n ${TERN_KEEP_SERVER:-} ]] || trap 'kill $(cat $WORK/sshd.pid) 2>/dev/null || true' EXIT
HOSTKEY=$(cut -d' ' -f1-2 "$WORK/host_ed25519.pub")

# --- build -------------------------------------------------------------------
xcodebuild -project "$REPO/iOS/Tern.xcodeproj" -scheme Tern -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/TernShotsDD \
  -skipPackagePluginValidation -skipMacroValidation build -quiet
APP=$(ls -d /tmp/TernShotsDD/Build/Products/Debug-iphonesimulator/Tern.app)

shoot() { # device screen file [settle-seconds]
  local dev=$1 screen=$2 file=$3 wait=${4:-6}
  SIMCTL_CHILD_TERN_DEMO=$screen SIMCTL_CHILD_TERN_DEMO_KEY=$WORK/client_ed25519 \
  SIMCTL_CHILD_TERN_DEMO_HOSTKEY="$HOSTKEY" SIMCTL_CHILD_TERN_DEMO_USER=$(whoami) \
  SIMCTL_CHILD_TERN_DEMO_PORT=$PORT SIMCTL_CHILD_TERN_DEMO_KEYBOARD=${KEEPKB:-} \
  SIMCTL_CHILD_TERN_DEMO_IMPORT=$WORK/import_ed25519 \
    xcrun simctl launch --terminate-running-process "$dev" $BUNDLE >/dev/null
  sleep $wait
  # iPhone Duo has two displays: pass TERN_DISPLAY (see `xcrun simctl io <udid> screenshot x.png`)
  xcrun simctl io "$dev" screenshot --type=png ${TERN_DISPLAY:+--display=$TERN_DISPLAY} "$OUT/$file" >/dev/null 2>&1
  echo "  $file"
}

prepare() { # device-name → udid on stdout
  local udid=$1   # a device name or a UDID
  [[ $udid =~ '^[0-9A-F-]{36}$' ]] || udid=$(xcrun simctl list devices available | grep -F "$1 (" | head -1 | grep -oE '[0-9A-F-]{36}' || true)
  if [[ -z $udid ]]; then
    echo "No simulator called \"$1\". Set TERN_PHONE / TERN_PAD to one of:" >&2
    xcrun simctl list devices available | grep -E 'iPhone|iPad' >&2
    return 1
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 \
    --cellularMode active --cellularBars 4 --wifiBars 3 >/dev/null
  xcrun simctl uninstall "$udid" $BUNDLE 2>/dev/null || true
  xcrun simctl install "$udid" "$APP"
  echo "$udid"
}

# --- App Store previews (TERN_VIDEO=1) ------------------------------------------
record() { # device file.mov seconds
  local dev=$1 mov=$2 secs=${3:-30}
  xcrun simctl terminate "$dev" $BUNDLE 2>/dev/null || true
  xcrun simctl io "$dev" recordVideo --codec=h264 --force "$mov" >/dev/null 2>&1 &
  local rec=$!
  sleep 1.5
  SIMCTL_CHILD_TERN_DEMO=video SIMCTL_CHILD_TERN_DEMO_KEY=$WORK/client_ed25519 \
  SIMCTL_CHILD_TERN_DEMO_HOSTKEY="$HOSTKEY" SIMCTL_CHILD_TERN_DEMO_USER=$(whoami) \
  SIMCTL_CHILD_TERN_DEMO_PORT=$PORT xcrun simctl launch "$dev" $BUNDLE >/dev/null
  sleep $secs
  kill -INT $rec; wait $rec 2>/dev/null || true
}
if [[ -n ${TERN_VIDEO:-} ]]; then
  ENC=$REPO/tools/preview/encode-preview.sh
  echo "iPhone preview ($PHONE):"
  P=$(prepare "$PHONE")
  shoot $P terminal _warmup.png 6; rm -f "$OUT/_warmup.png"
  record $P /tmp/tern-iphone.mov 28
  $ENC /tmp/tern-iphone.mov "$OUT/Tern-preview-iPhone-886x1920.mp4" 886x1920 3.6 19
  if [[ -z ${TERN_SKIP_PAD:-} ]]; then
    echo "iPad preview ($PAD):"
    D=$(prepare "$PAD")
    shoot $D terminal _warmup.png 6; rm -f "$OUT/_warmup.png"
    record $D /tmp/tern-ipad.mov 28
    $ENC /tmp/tern-ipad.mov "$OUT/Tern-preview-iPad-1200x1600.mp4" 1200x1600 3.6 19
  fi
  exit 0
fi

echo "iPhone ($PHONE):"
P=$(prepare "$PHONE")
shoot $P terminal  _warmup.png 6; rm -f "$OUT/_warmup.png"   # first keyboard shows an iOS tip
if [[ -n ${TERN_SCREENS:-} ]]; then   # TERN_SCREENS="files-host files": quick checks on the phone only
  for screen in ${=TERN_SCREENS}; do shoot $P $screen check-$screen.png 9; done
  echo "Saved to $OUT"; exit 0
fi
if [[ -z ${TERN_NEW_ONLY:-} ]]; then   # TERN_NEW_ONLY=1: just the 1.2 (8) shots below
shoot $P terminal  $PREFIX-1-terminal.png 9
shoot $P sidebar   $PREFIX-2-sessions.png 7
KEEPKB=1 shoot $P split $PREFIX-3-split.png 9
shoot $P keys      $PREFIX-4-keys.png 4
shoot $P settings  $PREFIX-5-settings.png 4
shoot $P editor    $PREFIX-6-host-editor.png 4
shoot $P hostkey   $PREFIX-7-host-key.png 6
shoot $P import    $PREFIX-8-import-key.png 6
fi
shoot $P files     $PREFIX-9-files.png 9
shoot $P host-advanced $PREFIX-10-connection.png 6

if [[ -z ${TERN_SKIP_PAD:-} ]]; then
echo "iPad ($PAD):"
D=$(prepare "$PAD")
shoot $D terminal  _warmup.png 6; rm -f "$OUT/_warmup.png"
if [[ -z ${TERN_NEW_ONLY:-} ]]; then
shoot $D split     ipad-1-split.png 10
shoot $D terminal  ipad-2-terminal.png 9
shoot $D settings  ipad-3-settings.png 4
shoot $D keys      ipad-4-keys.png 4
fi
shoot $D files     ipad-5-files.png 9
shoot $D host-advanced ipad-6-connection.png 6
fi

echo "Saved to $OUT"
