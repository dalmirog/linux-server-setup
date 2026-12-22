#!/usr/bin/env bash
# First-boot setup for a fresh Ubuntu Server (24.04 LTS) home server.
# Safe to run more than once. Contains nothing private: your GitHub username is
# passed as an argument and only used to fetch your *public* SSH keys.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/dalmirog/linux-server-setup/main/setup.sh \
#     | bash -s -- --github-user <you> [--hostname homeserver] [--timezone Area/City] [--tailscale] [--yes]
set -euo pipefail

GITHUB_USER=""
NEW_HOSTNAME="homeserver"
TIMEZONE="America/Argentina/Buenos_Aires"
ASSUME_YES=0
WITH_TAILSCALE=0

usage() {
  sed -n '2,9p' "$0" 2>/dev/null || true
  echo "Options: --github-user USER (required) --hostname NAME --timezone TZ --tailscale --yes"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --github-user) GITHUB_USER="${2:?}"; shift 2 ;;
    --hostname)    NEW_HOSTNAME="${2:?}"; shift 2 ;;
    --timezone)    TIMEZONE="${2:?}"; shift 2 ;;
    --yes|-y)      ASSUME_YES=1; shift ;;
    --tailscale)   WITH_TAILSCALE=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
done
[[ -n "$GITHUB_USER" ]] || { echo "--github-user is required"; usage; exit 1; }

main() {
SUDO=""
[[ $EUID -eq 0 ]] || SUDO="sudo"
TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
apt_get() { $SUDO env DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Options::=--force-confold "$@" </dev/null; }
NEEDS_REBOOT=0

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
confirm() {
  (( ASSUME_YES )) && return 0
  local answer
  read -r -p "$1 [y/N] " answer </dev/tty
  [[ "$answer" == "y" || "$answer" == "Y" ]]
}

# 1. Base system ---------------------------------------------------------------
step "1/5 Base system: updates, tools, timezone"
apt_get update -q
apt_get upgrade -y -q
apt_get install -y -q \
  git curl ca-certificates gnupg htop tmux jq vim \
  openssh-server ufw avahi-daemon unattended-upgrades
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
  | $SUDO tee /etc/apt/apt.conf.d/20auto-upgrades >/dev/null
$SUDO timedatectl set-timezone "$TIMEZONE"
echo "  timezone: $TIMEZONE, automatic security updates: on"

# 2. SSH and firewall -----------------------------------------------------------
step "2/5 SSH keys from github.com/$GITHUB_USER.keys and firewall"
KEYS="$(curl -fsSL "https://github.com/$GITHUB_USER.keys" || true)"
AUTH_KEYS="$TARGET_HOME/.ssh/authorized_keys"
if [[ -z "$KEYS" ]]; then
  echo "  No public keys found for '$GITHUB_USER': skipping keys and keeping password login."
else
  $SUDO install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.ssh"
  $SUDO touch "$AUTH_KEYS"
  added=0
  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    if ! $SUDO grep -qxF "$key" "$AUTH_KEYS"; then
      echo "$key" | $SUDO tee -a "$AUTH_KEYS" >/dev/null
      added=$((added + 1))
    fi
  done <<< "$KEYS"
  $SUDO chown "$TARGET_USER:$TARGET_USER" "$AUTH_KEYS"
  $SUDO chmod 600 "$AUTH_KEYS"
  echo "  keys added: $added"

  if [[ -f /etc/ssh/sshd_config.d/10-no-password.conf ]]; then
    echo "  password login: already disabled"
  elif confirm "  Disable SSH password login? Only say yes after 'ssh $TARGET_USER@<this-server>' works with your key from another machine."; then
    printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
      | $SUDO tee /etc/ssh/sshd_config.d/10-no-password.conf >/dev/null
    # Ubuntu 24.04 starts sshd on demand (ssh.socket): ssh.service may be inactive.
    $SUDO systemctl try-reload-or-restart ssh
    echo "  password login: disabled"
  else
    echo "  password login: kept (re-run this script to disable it later)"
  fi
fi
$SUDO systemctl enable --now ssh >/dev/null 2>&1 || true

$SUDO ufw allow OpenSSH >/dev/null
$SUDO ufw allow 8123/tcp comment 'Home Assistant' >/dev/null
$SUDO ufw allow 5353/udp comment 'mDNS device discovery' >/dev/null
$SUDO ufw --force enable >/dev/null
echo "  firewall: on (SSH, 8123/tcp, 5353/udp)"

# 3. Docker ---------------------------------------------------------------------
step "3/5 Docker"
if command -v docker >/dev/null 2>&1; then
  echo "  already installed: $(docker --version)"
else
  curl -fsSL https://get.docker.com | $SUDO sh
fi
$SUDO usermod -aG docker "$TARGET_USER"
if [[ ! -f /etc/docker/daemon.json ]]; then
  $SUDO install -d /etc/docker
  printf '{\n  "log-driver": "json-file",\n  "log-opts": { "max-size": "10m", "max-file": "3" }\n}\n' \
    | $SUDO tee /etc/docker/daemon.json >/dev/null
  $SUDO systemctl restart docker
  echo "  log rotation: 10 MB x 3 per container"
else
  echo "  /etc/docker/daemon.json exists: left untouched"
fi

# 4. Laptop ---------------------------------------------------------------------
step "4/5 Laptop power settings"
if ls /sys/class/power_supply/BAT* >/dev/null 2>&1; then
  $SUDO install -d /etc/systemd/logind.conf.d
  printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
    | $SUDO tee /etc/systemd/logind.conf.d/10-server.conf >/dev/null
  $SUDO systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null
  $SUDO systemctl restart systemd-logind
  if [[ ! -f /etc/default/grub.d/10-consoleblank.cfg ]]; then
    $SUDO install -d /etc/default/grub.d
    # shellcheck disable=SC2016  # expanded by grub, not here
    echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=60"' \
      | $SUDO tee /etc/default/grub.d/10-consoleblank.cfg >/dev/null
    $SUDO update-grub >/dev/null 2>&1 && NEEDS_REBOOT=1
  fi
  echo "  lid close / suspend: ignored, screen off after 60 s"
else
  echo "  no battery found: not a laptop, skipping"
fi

# 5. Network name and GitHub CLI ---------------------------------------------------
step "5/5 Hostname, mDNS, GitHub CLI and 1Password CLI"
if [[ "$(hostname)" != "$NEW_HOSTNAME" ]]; then
  $SUDO hostnamectl set-hostname "$NEW_HOSTNAME"
  if grep -q '^127\.0\.1\.1' /etc/hosts; then
    hosts="$(sed "s/^127\.0\.1\.1.*/127.0.1.1 $NEW_HOSTNAME/" /etc/hosts)"
    echo "$hosts" | $SUDO tee /etc/hosts >/dev/null
  else
    echo "127.0.1.1 $NEW_HOSTNAME" | $SUDO tee -a /etc/hosts >/dev/null
  fi
fi
$SUDO systemctl enable --now avahi-daemon >/dev/null 2>&1 || true
echo "  reachable as: $NEW_HOSTNAME.local"

if ! command -v gh >/dev/null 2>&1; then
  $SUDO install -d -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | $SUDO tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  $SUDO chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | $SUDO tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  apt_get update -q
  apt_get install -y -q gh
fi
echo "  gh: $(gh --version | head -1)"

# 1Password CLI, from 1Password's official apt repo (signature-checked).
# Installs the tool only: signing in (op account add / op signin) is up to you.
if ! command -v op >/dev/null 2>&1; then
  ARCH="$(dpkg --print-architecture)"
  curl -fsSL https://downloads.1password.com/linux/keys/1password.asc \
    | $SUDO gpg --dearmor --yes --output /usr/share/keyrings/1password-archive-keyring.gpg
  echo "deb [arch=$ARCH signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$ARCH stable main" \
    | $SUDO tee /etc/apt/sources.list.d/1password.list >/dev/null
  $SUDO install -d /etc/debsig/policies/AC2D62742012EA22 /usr/share/debsig/keyrings/AC2D62742012EA22
  curl -fsSL https://downloads.1password.com/linux/debian/debsig/1password.pol \
    | $SUDO tee /etc/debsig/policies/AC2D62742012EA22/1password.pol >/dev/null
  curl -fsSL https://downloads.1password.com/linux/keys/1password.asc \
    | $SUDO gpg --dearmor --yes --output /usr/share/debsig/keyrings/AC2D62742012EA22/debsig.gpg
  apt_get update -q
  apt_get install -y -q 1password-cli
fi
echo "  op: $(op --version)"

# Tailscale (optional): private network to reach this server from outside home.
# Installs and starts the daemon only: 'sudo tailscale up' (browser login) is up to you.
if (( WITH_TAILSCALE )); then
  if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | $SUDO sh
  fi
  $SUDO systemctl enable --now tailscaled >/dev/null 2>&1 || true
  $SUDO ufw allow in on tailscale0 comment 'Tailscale' >/dev/null
  echo "  tailscale: $(tailscale version | head -1) (firewall open on tailscale0)"
fi

[[ -f /var/run/reboot-required ]] && NEEDS_REBOOT=1

cat <<EOF

Done. Next:
  1. Log out and back in (or reboot) so '$TARGET_USER' can use docker without sudo.
  2. gh auth login        # to clone private repos
  3. op account add       # sign in to 1Password (optional)
$( (( WITH_TAILSCALE )) && echo "  -  sudo tailscale up --ssh   # Tailscale login (opens a URL)" )
$( (( NEEDS_REBOOT )) && echo "  4. sudo reboot          # kernel or boot settings changed" )
EOF
}

main "$@"
