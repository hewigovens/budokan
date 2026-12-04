#!/bin/sh
# Deploy Budokan Today under workerd into ~/budokan for the SSH user.
# Usage: host/workerd/deploy.sh [--setup] <ssh-host> (or set BUDOKAN_HOST)
#   --setup  also installs the workerd config, systemd units and install.sh. Needs an admin login with sudo;
#            run it the first time and whenever those files change. CI deploys only the app bundle.
set -eu
SETUP=
if [ "${1:-}" = --setup ]; then SETUP=1; shift; fi
HOST=${1:-${BUDOKAN_HOST:?usage: deploy.sh [--setup] <ssh-host>}}
cd "$(dirname "$0")/../.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

if [ "$SETUP" ]; then
  mkdir "$OUT/setup"
  cp host/workerd/workerd.capnp host/workerd/install.sh host/workerd/*.service host/workerd/*.timer "$OUT/setup/"
  ssh "$HOST" 'rm -rf ~/budokan/setup ~/budokan/next; mkdir -p ~/budokan/data'
  scp -rq "$OUT/setup" "$HOST:budokan/"
  ssh "$HOST" "bash -s" <<'REMOTE'
set -euo pipefail
cd ~/budokan
sudo install -o root -g root -m 755 setup/install.sh /usr/local/bin/budokan-install
mv setup/workerd.capnp .
for u in budokan.service budokan-refresh.service budokan-refresh.timer; do
  sed "s#@DIR@#$PWD#g; s#@USER@#$(id -un)#g" setup/$u | sudo tee /etc/systemd/system/$u >/dev/null
done
rm -rf setup
sudo systemctl daemon-reload
sudo systemctl enable --now budokan-refresh.timer >/dev/null
sudo systemctl enable budokan.service >/dev/null
REMOTE
fi

mkdir "$OUT/app"
bun build host/workerd/worker.ts --target=browser --format=esm --outfile "$OUT/app/worker.js" >/dev/null
cp -R public "$OUT/app/public"
# Pin workerd to the version wrangler already uses locally, so dev and production run the same runtime.
sed -n 's/.*"version": "\(.*\)".*/\1/p' node_modules/workerd/package.json > "$OUT/app/workerd.version"
# The CI key's forced command runs budokan-install whatever command is sent.
COPYFILE_DISABLE=1 tar --no-xattrs -c -C "$OUT/app" -f - worker.js public workerd.version | ssh "$HOST" /usr/local/bin/budokan-install
