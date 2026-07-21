# Codex NAS SSH

Run one small, always-on SSH container on a NAS and open its projects from the
Codex desktop app on a Mac.

The image supports Linux AMD64 and ARM64, installs OpenAI's managed standalone
Codex package, accepts SSH keys only, and keeps both Codex state and the SSH
host identity in explicit persistent NAS directories. It does not mount the NAS Docker
socket and does not expose the Codex app server to the network.

## Quick start

### 1. Create a dedicated key on the Mac

```bash
ssh-keygen -t ed25519 -f ~/.ssh/codex_nas -C codex-nas
```

Copy `~/.ssh/codex_nas.pub` to a persistent file on the NAS. For example:

```bash
ssh nas 'mkdir -p /volume1/docker/codex-nas/home /volume1/docker/codex-nas/ssh'
scp ~/.ssh/codex_nas.pub nas:/volume1/docker/codex-nas/authorized_keys
```

### 2. Configure the stack on the NAS

Copy `compose.yaml` and `.env.example` to the NAS, rename `.env.example` to
`.env`, and adjust these values:

```dotenv
AUTHORIZED_KEYS_PATH=/volume1/docker/codex-nas/authorized_keys
CODEX_DATA_PATH=/volume1/docker/codex-nas
WORKSPACE_PATH=/volume1/projects
PUID=1000
PGID=1000
SSH_PORT=2222
```

Use the numeric owner of `WORKSPACE_PATH` for `PUID` and `PGID`. Check it on the
NAS with:

```bash
stat -c 'PUID=%u PGID=%g' /volume1/projects
```

Start the service:

```bash
docker compose up -d
docker compose ps
```

### 3. Add the container to the Mac SSH config

Add a concrete host alias to `~/.ssh/config`:

```sshconfig
Host codex-nas
  HostName 192.168.1.50
  User codex
  Port 2222
  IdentityFile ~/.ssh/codex_nas
  IdentitiesOnly yes
  ServerAliveInterval 30
```

Replace the address and port, then test the same path the desktop app uses:

```bash
ssh codex-nas 'command -v codex && codex --version'
```

### 4. Authenticate Codex once

```bash
ssh -t codex-nas 'codex login --device-auth'
```

The login, configuration, sessions, and managed app-server state live under
`CODEX_DATA_PATH/home` and survive container or stack replacement. The stable
SSH host key lives under `CODEX_DATA_PATH/ssh`.

### 5. Connect the desktop app

Open **Settings > Connections**, add or enable `codex-nas`, and choose a folder
under `/workspace`.

## Security model

- SSH permits the `codex` user with public-key authentication only. Root,
  passwords, agent forwarding, TCP forwarding, and X11 forwarding are disabled.
- The active `authorized_keys` copy and SSH host key are root-owned outside the
  writable home directory; the mounted public-key source remains read-only.
- The container never receives the NAS Docker socket. Only the public key,
  workspace, and two explicit state directories are mounted.
- Docker is the outer sandbox. The initial Codex configuration uses
  `sandbox_mode = "danger-full-access"` because Docker's default seccomp policy
  blocks the nested Bubblewrap sandbox. This means Codex can access everything
  mounted inside this container, so never mount the NAS root or unrelated data.
- Keep the SSH port on a trusted LAN or VPN such as Tailscale. Do not forward it
  directly from the public internet.
- The app starts and manages the app-server over SSH. Do not publish an
  app-server socket or port.

To experiment with Codex's inner Linux sandbox, change `sandbox_mode` in
`~/.codex/config.toml`. Bubblewrap then needs a deliberately reviewed Docker
seccomp configuration; `seccomp=unconfined` works but weakens the outer boundary
and is intentionally not the default here.

## Operations

Update the image without losing state:

```bash
docker compose pull
docker compose up -d
```

Print the persistent SSH host fingerprint before accepting it on the Mac:

```bash
docker compose exec codex \
  ssh-keygen -lf /var/lib/codex-ssh/ssh_host_ed25519_key.pub
```

Follow logs:

```bash
docker compose logs -f codex
```

Run the local smoke test (it creates and removes isolated test volumes):

```bash
./tests/smoke.sh
```

## Build details

The initial Codex package baked into the image is pinned to `0.145.0`. The
Dockerfile verifies the official AMD64 or ARM64 release archive against a
pinned SHA-256 digest and recreates the standalone install path required by the
desktop-managed Codex daemon. That managed daemon can install official Codex
updates under `CODEX_DATA_PATH/home`; those updates persist across restarts.

To change Codex versions, update `CODEX_VERSION` and both architecture digests
in the Dockerfile together. Pushes to `main` publish provenance, SBOM-enabled
multi-architecture images to this repository's GitHub Container Registry path.
