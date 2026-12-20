# linux-server-setup

First-boot setup for a fresh **Ubuntu Server 24.04 LTS** home server (works on an old laptop).

```bash
curl -fsSL https://raw.githubusercontent.com/dalmirog/linux-server-setup/main/setup.sh \
  | bash -s -- --github-user <your-github-user>
```

Options: `--hostname NAME` (default `homeserver`), `--timezone Area/City`
(default `America/Argentina/Buenos_Aires`), `--tailscale` (install Tailscale),
`--yes` (no prompts).

Safe to run more than once. It contains nothing private: the GitHub username is
only used to download your **public** SSH keys from `github.com/<user>.keys`.

## What it does

1. **Base system:** full upgrade, automatic security updates, timezone, and
   `git curl htop tmux jq vim`.
2. **SSH and firewall:** adds your GitHub public keys to `authorized_keys`;
   offers to disable password login (only once key login works); enables `ufw`
   allowing SSH, `8123/tcp` (Home Assistant) and `5353/udp` (mDNS).
3. **Docker:** Docker Engine + Compose, your user in the `docker` group,
   log rotation (10 MB x 3 per container).
4. **Laptop** (only if a battery is found): ignores lid close, disables suspend,
   turns the console screen off after 60 s.
5. **Network name:** sets the hostname and enables Avahi, so the server is
   `homeserver.local` even if its IP changes; installs the GitHub CLI (`gh`)
   and the 1Password CLI (`op`) from their official repos. You sign in to both
   yourself; the script never handles tokens or passwords.
6. **Tailscale** (only with `--tailscale`): installs Tailscale and opens the
   firewall on its interface, so you can reach the server from outside home.
   You log in with `sudo tailscale up --ssh`.

## After running

```bash
exit                      # log back in so docker works without sudo
gh auth login
op account add             # optional: 1Password CLI sign-in
sudo tailscale up --ssh    # only with --tailscale
sudo reboot               # only if the script asks for it
```
