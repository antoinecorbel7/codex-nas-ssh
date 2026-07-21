#!/usr/bin/env bash

set -Eeuo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="${1:-codex-nas-ssh:smoke}"
suffix="$(date +%s)-$$"
container="codex-nas-smoke-${suffix}"
home_volume="codex-nas-smoke-home-${suffix}"
host_key_volume="codex-nas-smoke-host-key-${suffix}"
temp_dir="$(mktemp -d)"

cleanup() {
  status=$?
  trap - EXIT
  if [[ "${status}" -ne 0 ]] && docker inspect "${container}" >/dev/null 2>&1; then
    docker logs "${container}" >&2 || true
    docker inspect --format 'state={{json .State}}' "${container}" >&2 || true
  fi
  docker rm --force "${container}" >/dev/null 2>&1 || true
  docker volume rm "${home_volume}" "${host_key_volume}" >/dev/null 2>&1 || true
  rm -rf "${temp_dir}"
  exit "${status}"
}
trap cleanup EXIT

if [[ $# -eq 0 ]]; then
  docker build --tag "${image}" "${repo_dir}"
fi

ssh-keygen -q -t ed25519 -N '' -f "${temp_dir}/id_ed25519"
touch "${temp_dir}/known_hosts"
docker volume create "${home_volume}" >/dev/null
docker volume create "${host_key_volume}" >/dev/null

docker run --detach \
  --name "${container}" \
  --publish 127.0.0.1::22 \
  --security-opt no-new-privileges:true \
  --env PUID=12345 \
  --env PGID=12345 \
  --volume "${temp_dir}/id_ed25519.pub:/run/secrets/codex_authorized_keys:ro" \
  --volume "${home_volume}:/home/codex" \
  --volume "${host_key_volume}:/var/lib/codex-ssh" \
  "${image}" >/dev/null

set_ssh_options() {
  port="$(docker port "${container}" 22/tcp | awk -F: 'NR == 1 { print $NF }')"
  ssh_options=(
    -o BatchMode=yes
    -o ConnectTimeout=3
    -o IdentitiesOnly=yes
    -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${temp_dir}/known_hosts"
    -i "${temp_dir}/id_ed25519"
    -p "${port}"
  )
}
set_ssh_options

for _ in {1..30}; do
  if ssh "${ssh_options[@]}" codex@127.0.0.1 true 2>/dev/null; then
    break
  fi
  sleep 1
done

ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'test "$(id -u)" = 12345 && test "$(id -g)" = 12345'
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'command -v codex && codex --version && test -x ~/.codex/packages/standalone/current/codex'
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'codex app-server daemon bootstrap'
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'touch ~/.codex/smoke-persistence-marker'
fingerprint_before="$(docker exec "${container}" \
  ssh-keygen -lf /var/lib/codex-ssh/ssh_host_ed25519_key.pub)"

if ssh "${ssh_options[@]}" root@127.0.0.1 true 2>/dev/null; then
  echo 'Root SSH login unexpectedly succeeded.' >&2
  exit 1
fi

docker exec "${container}" sh -c \
  '/usr/sbin/sshd -T -f /etc/ssh/sshd_config | grep -qx "passwordauthentication no"'

docker restart "${container}" >/dev/null
set_ssh_options
for _ in {1..30}; do
  if ssh "${ssh_options[@]}" codex@127.0.0.1 \
    'test -f ~/.codex/smoke-persistence-marker' 2>/dev/null; then
    break
  fi
  sleep 1
done
fingerprint_after="$(docker exec "${container}" \
  ssh-keygen -lf /var/lib/codex-ssh/ssh_host_ed25519_key.pub)"
[[ "${fingerprint_before}" == "${fingerprint_after}" ]]
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'test -f ~/.codex/smoke-persistence-marker && codex app-server daemon bootstrap'

docker exec "${container}" sh -c \
  'test "$(stat -c "%U:%G %a" /run/sshd/codex_authorized_keys)" = "root:root 644"'
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'test ! -w /run/sshd && test ! -w /run/sshd/codex_authorized_keys'

# A user-controlled state volume must not make the root startup path follow a
# symlink on the next restart.
ssh "${ssh_options[@]}" codex@127.0.0.1 \
  'rm ~/.codex/config.toml && ln -s /usr/local/sbin/container-entrypoint ~/.codex/config.toml'
docker restart "${container}" >/dev/null
for _ in {1..30}; do
  container_status="$(docker inspect --format '{{.State.Status}}' "${container}")"
  if [[ "${container_status}" == exited ]]; then
    break
  fi
  sleep 1
done
[[ "${container_status}" == exited ]]
docker logs "${container}" 2>&1 | grep --fixed-strings \
  '/home/codex/.codex/config.toml must not be a symbolic link' >/dev/null

duplicate_uid_status=0
duplicate_uid_output="$(docker run --rm --env PUID=100 --env PGID=100 \
  "${image}" 2>&1)" || duplicate_uid_status=$?
[[ "${duplicate_uid_status}" -ne 0 ]]
grep --fixed-strings 'PUID 100 is already assigned to image user' \
  <<<"${duplicate_uid_output}" >/dev/null

printf 'Smoke test passed for %s on port %s.\n' "${image}" "${port}"
