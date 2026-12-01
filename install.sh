#!/usr/bin/env bash
# Install the UCTRONICS rack LCD display service (SKU_RM0004 software) on a Raspberry Pi 4 or 5.
# For the UCTRONICS Pi 5 Rack Pro (0.96" color LCD) and the Pi 4 rack with the same LCD.
#
#   curl -fsSL https://raw.githubusercontent.com/bbhagan/uctronics-display/main/install.sh | sudo bash
#
# Options, as environment variables (put them after sudo):
#   UCD_TEMP=C|F           temperature unit on the display [F]
#   UCD_IP=eth0|wlan0      which interface's IP address to show [eth0]
#   UCD_REF=<git ref>      UCTRONICS/SKU_RM0004 commit to build [the tested commit below]
#
# What it changes:
#   - installs git, gcc and make
#   - builds SKU_RM0004 in /opt/uctronics-display/SKU_RM0004
#   - turns on I2C (400 kHz) and the rack's safe-shutdown button in config.txt
#   - installs and starts uctronics-display.service (replacing the old U6143_ssd1306 one)
set -euo pipefail

# The whole script is one { ... } block, so bash reads all of it before running any of it.
# With `curl ... | sudo bash`, a cut-off download is then a syntax error, not half an install.
{

UPSTREAM=https://github.com/UCTRONICS/SKU_RM0004.git
TESTED_REF=a9cfa2345f83d4e2f0ea8013d3634eee42105bb0
UCD_REF="${UCD_REF:-$TESTED_REF}"
UCD_TEMP="${UCD_TEMP:-F}"
UCD_IP="${UCD_IP:-eth0}"
SRC_DIR=/opt/uctronics-display/SKU_RM0004
SERVICE=/etc/systemd/system/uctronics-display.service

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run as root: curl -fsSL <url> | sudo bash"
case "$UCD_TEMP" in C|c) temp_type=CELSIUS ;; F|f) temp_type=FAHRENHEIT ;; *) die "UCD_TEMP must be C or F" ;; esac
case "$UCD_IP" in eth0) ip_type=ETH0_ADDRESS ;; wlan0) ip_type=WLAN0_ADDRESS ;; *) die "UCD_IP must be eth0 or wlan0" ;; esac

# ---------------------------------------------------------------------------
log "Checking this machine"
model=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || echo unknown)
echo "    $model"
case "$model" in
  *"Raspberry Pi 5"*) shutdown_overlay="dtoverlay=gpio-shutdown,gpio_pin=4,active_low=1,gpio_pull=up,debounce=1000" ;;
  *"Raspberry Pi 4"*) shutdown_overlay="dtoverlay=gpio-shutdown,gpio_pin=4,active_low=1,gpio_pull=up" ;;
  *) die "This rack display needs a Raspberry Pi 4 or 5." ;;
esac
if [ -f /boot/firmware/config.txt ]; then BOOT_CONFIG=/boot/firmware/config.txt; else BOOT_CONFIG=/boot/config.txt; fi
[ -f "$BOOT_CONFIG" ] || die "Can't find config.txt in /boot/firmware or /boot."

# ---------------------------------------------------------------------------
log "Installing build tools"
DEBIAN_FRONTEND=noninteractive apt-get update -qq </dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends git gcc make libc6-dev i2c-tools </dev/null >/dev/null

# ---------------------------------------------------------------------------
log "Getting UCTRONICS SKU_RM0004 ($UCD_REF)"
if [ -d "$SRC_DIR/.git" ]; then
  git -C "$SRC_DIR" fetch -q origin
  git -C "$SRC_DIR" reset -q --hard  # drop the previous run's option edits
else
  mkdir -p "$(dirname "$SRC_DIR")"
  git clone -q "$UPSTREAM" "$SRC_DIR"
fi
# A branch name means its latest upstream commit; anything else (a commit or tag) as given.
git -C "$SRC_DIR" checkout -q --detach "origin/$UCD_REF" 2>/dev/null || git -C "$SRC_DIR" checkout -q --detach "$UCD_REF"

log "Building the display program"
header="$SRC_DIR/hardware/rpiInfo/rpiInfo.h"
sed -i "s/^#define TEMPERATURE_TYPE .*/#define TEMPERATURE_TYPE  $temp_type/" "$header"
sed -i "s/^#define IPADDRESS_TYPE .*/#define IPADDRESS_TYPE  $ip_type/" "$header"
# Upstream only reads the disk size from /dev/sda, so a Pi booting from NVMe or an SD card shows
# 0 GB. Report the root filesystem instead, whatever device it is on.
info="$SRC_DIR/hardware/rpiInfo/rpiInfo.c"
if grep -q 'df -l | grep /dev/sda' "$info"; then
  sed -i 's#df -l | grep /dev/sda#df -l / | grep /dev/#g' "$info"
else
  warn "Couldn't patch the disk readout in rpiInfo.c; it may show 0 GB."
fi
make -C "$SRC_DIR" clean >/dev/null
make -C "$SRC_DIR" >/dev/null
[ -x "$SRC_DIR/display" ] || die "The build didn't produce $SRC_DIR/display."
echo "    built $SRC_DIR/display (temperature in $UCD_TEMP, IP of $UCD_IP)"

# ---------------------------------------------------------------------------
log "Configuring I2C and the shutdown button in $BOOT_CONFIG"
reboot_needed=0
i2c_line="dtparam=i2c_arm=on,i2c_arm_baudrate=400000"
if ! grep -q "^$i2c_line" "$BOOT_CONFIG"; then
  cp -a "$BOOT_CONFIG" "$BOOT_CONFIG.bak-uctronics"
  if grep -qE '^#?dtparam=i2c_arm=on' "$BOOT_CONFIG"; then
    sed -i -E "s/^#?dtparam=i2c_arm=on.*/$i2c_line/" "$BOOT_CONFIG"
  else
    printf '\n%s\n' "$i2c_line" >> "$BOOT_CONFIG"
  fi
  reboot_needed=1
  echo "    I2C turned on at 400 kHz (backup: $BOOT_CONFIG.bak-uctronics)"
fi
if ! grep -q "^dtoverlay=gpio-shutdown,gpio_pin=4" "$BOOT_CONFIG"; then
  printf '%s\n' "$shutdown_overlay" >> "$BOOT_CONFIG"
  reboot_needed=1
  echo "    safe-shutdown button added (GPIO 4)"
fi
# /dev/i2c-1 also needs the i2c-dev driver loaded.
echo i2c-dev > /etc/modules-load.d/uctronics-display.conf
modprobe i2c-dev 2>/dev/null || true

# ---------------------------------------------------------------------------
log "Looking for an old U6143_ssd1306 install (it drives a different, monochrome display)"
# It got there through an earlier version of this repo (a clone in the current directory, a
# copy in /usr/local/bin, uctronics-display.service) or UCTRONICS' own scripts and README
# (a clone in a home directory, a systemd unit, an /etc/rc.local block, or a cron @reboot).
found=0
removed() { found=1; echo "    removed $*"; }

systemctl stop uctronics-display 2>/dev/null || true
for unit in /etc/systemd/system/*.service; do
  [ -f "$unit" ] && [ "$unit" != "$SERVICE" ] || continue
  if grep -q 'U6143_ssd1306' "$unit"; then
    systemctl disable --now "$(basename "$unit")" >/dev/null 2>&1 || true
    rm -f "$unit"
    removed "systemd unit $unit"
  fi
done

if [ -f /etc/rc.local ] && grep -qE 'UCTRONICS C Display|U6143_ssd1306|^[[:space:]]*(sudo[[:space:]]+)?\./display[[:space:]]*&' /etc/rc.local; then
  cp -a /etc/rc.local /etc/rc.local.bak-uctronics
  sed -i -E \
    -e '/^# --- Start UCTRONICS C Display ---/,/^# --- End UCTRONICS C Display ---/d' \
    -e '/U6143_ssd1306/d' \
    -e '/^[[:space:]]*(sudo[[:space:]]+)?\.\/display[[:space:]]*&[[:space:]]*$/d' \
    /etc/rc.local
  removed "the display lines in /etc/rc.local (backup: /etc/rc.local.bak-uctronics)"
fi

if command -v crontab >/dev/null; then
  while IFS=: read -r user _; do
    tab=$(crontab -l -u "$user" 2>/dev/null || true)
    if [[ "$tab" == *U6143_ssd1306* ]]; then
      # grep -v exits 1 when no lines are left; that still means "write an empty crontab".
      { printf '%s\n' "$tab" | grep -v 'U6143_ssd1306' || true; } | crontab -u "$user" -
      removed "the U6143_ssd1306 line(s) in $user's crontab"
    fi
  done < /etc/passwd
fi

# Running copies, matched by the program's path so nothing else called "display" is touched.
# Also stops a hand-started SKU_RM0004 display outside $SRC_DIR: two programs drawing on one
# screen garble it.
for pid in $(pgrep -x display || true); do
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null || true)
  case "$exe" in
    *U6143_ssd1306*|*SKU_RM0004/display)
      [ "$exe" = "$SRC_DIR/display" ] && continue
      kill "$pid" 2>/dev/null && removed "running process $pid ($exe)" ;;
  esac
done

if [ -e /usr/local/bin/U6143_ssd1306 ]; then
  rm -rf /usr/local/bin/U6143_ssd1306
  removed "/usr/local/bin/U6143_ssd1306"
fi
# Source clones: only git checkouts of the old repos, so no other folder is ever deleted.
for dir in /root/U6143_ssd1306 /home/*/U6143_ssd1306 /root/uctronics-display /home/*/uctronics-display; do
  [ -d "$dir/.git" ] || continue
  origin=$(git -C "$dir" config --get remote.origin.url 2>/dev/null || true)
  case "$origin" in
    *UCTRONICS/U6143_ssd1306*|*bbhagan/uctronics-display*)
      rm -rf "$dir"
      removed "old clone $dir" ;;
  esac
done
[ "$found" -eq 1 ] || echo "    none found"

# ---------------------------------------------------------------------------
log "Installing uctronics-display.service"
cat > "$SERVICE" <<EOF
[Unit]
Description=UCTRONICS rack LCD display
After=local-fs.target

[Service]
ExecStart=$SRC_DIR/display
# The program exits (with status 0) if /dev/i2c-1 isn't ready yet, so always retry.
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable uctronics-display >/dev/null 2>&1

if [ "$reboot_needed" -eq 1 ]; then
  echo
  echo "Done. Reboot to turn on I2C and the shutdown button; the display starts by itself after that:"
  echo "  sudo reboot"
else
  systemctl restart uctronics-display
  sleep 3
  if systemctl is-active --quiet uctronics-display; then
    echo "    service running"
  else
    warn "The service isn't running. Check: journalctl -u uctronics-display"
  fi
  echo "    I2C devices on bus 1:"
  i2cdetect -y 1 2>/dev/null | sed 's/^/      /' || warn "Can't read I2C bus 1."
  echo
  echo "Done. Logs: journalctl -u uctronics-display -f"
fi

exit 0
}
