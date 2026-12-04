#!/bin/sh
# Installs a Budokan Today build read from stdin: a tar of worker.js, public/ and workerd.version.
# deploy.sh --setup installs this as /usr/local/bin/budokan-install, the forced command of the CI deploy key.
# It accepts nothing that runs outside workerd: the workerd config and systemd units are only installed
# by deploy.sh --setup over an admin login.
set -eu
APP="$HOME/budokan"
fail() { echo "budokan-install: $*" >&2; exit 1; }

NEXT=$(mktemp -d "$APP/next.XXXXXX")
trap 'rm -rf "$NEXT"' EXIT
# Cap the upload so a bad payload can't fill the disk.
head -c 50000000 | tar -x -C "$NEXT" --no-same-owner --no-same-permissions -f -
cd "$NEXT"
# Symlinks or devices in public/ could expose files outside it through the static file service.
[ -z "$(find . ! -type f ! -type d)" ] || fail "payload may only contain regular files"
for entry in $(find . -mindepth 1 -maxdepth 1); do
  case "$entry" in ./worker.js | ./public | ./workerd.version) ;; *) fail "unexpected entry $entry" ;; esac
done
[ -f worker.js ] && [ -d public ] && [ -f workerd.version ] || fail "payload is incomplete"
VERSION=$(cat workerd.version)
case "$VERSION" in '' | *[!0-9.]*) fail "invalid workerd version" ;; esac

if [ "$(cat "$APP/workerd.version" 2>/dev/null)" != "$VERSION" ]; then
  ARCH=$(uname -m | sed 's/aarch64/arm64/; s/x86_64/64/')
  curl -fsSL "https://registry.npmjs.org/@cloudflare/workerd-linux-$ARCH/-/workerd-linux-$ARCH-$VERSION.tgz" |
    tar -xz -C "$NEXT" package/bin/workerd
  install -m 755 "$NEXT/package/bin/workerd" "$APP/workerd.new"
  mv "$APP/workerd.new" "$APP/workerd"
  echo "$VERSION" > "$APP/workerd.version"
fi

rm -rf "$APP/public.old"
[ ! -d "$APP/public" ] || mv "$APP/public" "$APP/public.old"
chmod -R u=rwX,go=rX public worker.js
mv public "$APP/public"
mv worker.js "$APP/worker.js"
rm -rf "$APP/public.old"
sudo systemctl restart budokan.service

sleep 1
# 503 means a data source is failing, which a deploy doesn't change; anything else means workerd is down.
STATUS=$(curl -sS -o /dev/null -w '%{http_code}' -H "Host: budokan.hewig.dev" http://127.0.0.1:8790/health || true)
case "$STATUS" in 200 | 503) echo "deployed (workerd $VERSION, health $STATUS)" ;; *) fail "health check returned $STATUS" ;; esac
