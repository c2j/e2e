#!/bin/sh
# Builds one executable file that carries the e2e runner: an sh header, then a
# tar.gz of a Node binary, the runner's dependencies, and the cases.
#
# The artifact depends on neither the registry nor the repository's build: the
# header unpacks itself once under $EVOQA_HOME and execs the bundled node.
# `e2e/runner` runs the suite in-process (a config passed by value never
# crosses a process boundary), so no worker is forked and no config loader is
# registered.
#
# Usage: build-singlefile-runner.sh [outfile]
# Build on the architecture the artifact is for: npm only installs the optional
# native addons of the platform it runs on, and the addon check below refuses a
# tree without them. For another Linux arch use `docker run --platform linux/arm64`.
# Settable: E2E_VERSION WEB_VERSION NODE_VERSION TARGET_OS TARGET_ARCH LIBC
#           BROWSERS_DIR APP_DIR ID
set -eu

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
E2E_VERSION="${E2E_VERSION:-0.27.0-nightly-20261226030550}"
WEB_VERSION="${WEB_VERSION:-0.18.0-nightly-20261226030550}"
NODE_VERSION="${NODE_VERSION:-24.21.0}"
TARGET_OS="${TARGET_OS:-linux}"
TARGET_ARCH="${TARGET_ARCH:-x64}"
LIBC="${LIBC:-glibc}"
BROWSERS_DIR="${BROWSERS_DIR:-}"
APP_DIR="${APP_DIR:-$HERE/app}"
OUT="${1:-./evoqa-e2e-runner}"
ID="${ID:-e2e-$E2E_VERSION}"

BUILD=$(mktemp -d "${TMPDIR:-/tmp}/evoqa-build.XXXXXX")
PAYLOAD="$BUILD/payload"
trap 'rm -rf -- "$BUILD"' EXIT HUP INT TERM

test -f "$APP_DIR/runner.mjs" || { echo "no $APP_DIR/runner.mjs" >&2; exit 1; }
mkdir -p "$PAYLOAD/app"

case "$TARGET_OS" in
  darwin) NODE_ARCHIVE=tar.gz ;;
  *) NODE_ARCHIVE=tar.xz ;;
esac
NODE_DIR="node-v${NODE_VERSION#v}-${TARGET_OS}-${TARGET_ARCH}"
# A truncated tarball is the common failure here, so retry with resume and give
# up on a stalled connection instead of waiting out the job timeout.
curl -fSL --retry 5 --retry-all-errors --continue-at - \
  --speed-limit 2048 --speed-time 180 \
  -o "$BUILD/node.$NODE_ARCHIVE" \
  "https://nodejs.org/dist/v${NODE_VERSION#v}/$NODE_DIR.$NODE_ARCHIVE"
mkdir -p "$BUILD/n"
tar xf "$BUILD/node.$NODE_ARCHIVE" -C "$BUILD/n"
cp "$BUILD/n/$NODE_DIR/bin/node" "$PAYLOAD/node"
chmod +x "$PAYLOAD/node"

printf '{"name":"evoqa-e2e-runtime","private":true,"type":"module"}\n' > "$PAYLOAD/package.json"
# npm picks platform-specific optional dependencies (oxc-parser, oxc-transform,
# @napi-rs/image) from the host by default, so a cross build names the target.
set -- --no-audit --no-fund --loglevel=error
if [ "$TARGET_OS/$TARGET_ARCH" != "$(node -p 'process.platform + "/" + process.arch')" ]; then
  set -- "$@" "--os=$TARGET_OS" "--cpu=$TARGET_ARCH"
  if [ "$TARGET_OS" = linux ] && [ "$LIBC" = musl ]; then
    set -- "$@" --libc=musl
  fi
fi
(cd "$PAYLOAD" && npm install "$@" "e2e@$E2E_VERSION" "@e2e-dev/web@$WEB_VERSION")

# npm's --os/--cpu skip the platform bindings of optional dependencies, so a
# cross tree can arrive with no native addon at all. Build on the target
# architecture instead, for example `docker run --platform linux/arm64`.
if [ -z "$(find "$PAYLOAD/node_modules" -name '*.node' -print -quit)" ]; then
  printf 'no native addon was installed for %s/%s; build on that platform\n' \
    "$TARGET_OS" "$TARGET_ARCH" >&2
  exit 1
fi

cp -R "$APP_DIR/." "$PAYLOAD/app/"
set -- node node_modules app package.json
if [ -n "$BROWSERS_DIR" ]; then
  test -d "$BROWSERS_DIR" || { echo "no such BROWSERS_DIR: $BROWSERS_DIR" >&2; exit 1; }
  cp -R "$BROWSERS_DIR" "$PAYLOAD/browsers"
  set -- "$@" browsers
fi
tar czf "$BUILD/payload.tgz" -C "$PAYLOAD" "$@"

cat > "$BUILD/head" <<'HEADER'
#!/bin/sh
# e2e runner, single file: node + e2e/runner + @e2e-dev/web + cases.
# Browsers come from the unpacked browsers/ when bundled, else from
# E2E_BROWSERS_PATH (~/.cache/e2e/browsers by default).
ID=__ID__
OFFSET=____________
DIR="${EVOQA_HOME:-$HOME/.cache/evoqa/e2e-runner/$ID}"
if [ ! -f "$DIR/.ready" ]; then
  printf '[evoqa] unpacking runner runtime into %s\n' "$DIR" >&2
  rm -rf -- "$DIR"
  mkdir -p "$DIR"
  tail -c +"$(expr "$OFFSET" + 0)" "$0" | tar xz -C "$DIR" || { printf '[evoqa] unpack failed\n' >&2; exit 70; }
  : > "$DIR/.ready"
fi
E2E_TELEMETRY_DISABLED=1
export E2E_TELEMETRY_DISABLED
if [ -d "$DIR/browsers" ]; then
  E2E_BROWSERS_PATH="$DIR/browsers"
  export E2E_BROWSERS_PATH
fi
exec "$DIR/node" "$DIR/app/runner.mjs" "$@"
printf '[evoqa] exec failed: %s\n' "$DIR/node" >&2
exit 127
HEADER

sed "s/__ID__/$ID/" "$BUILD/head" > "$BUILD/head.id"
SIZE=$(wc -c < "$BUILD/head.id" | tr -d ' ')
awk -v n="$((SIZE + 1))" '{ sub(/____________/, sprintf("%012d", n)); print }' "$BUILD/head.id" > "$BUILD/head.final"
# awk could shift the size while substituting; the offset is only correct if it
# did not, and a wrong offset surfaces as a corrupt payload instead.
[ "$(wc -c < "$BUILD/head.final" | tr -d ' ')" -eq "$SIZE" ] || {
  echo "the header changed size while the offset was written" >&2
  exit 1
}

mkdir -p "$(dirname -- "$OUT")"
cat "$BUILD/head.final" "$BUILD/payload.tgz" > "$OUT"
chmod +x "$OUT"
FINGERPRINT=$(printf 'node=%s, target=%s/%s' "$NODE_VERSION" "$TARGET_OS" "$TARGET_ARCH")
if [ "$TARGET_OS" = linux ]; then FINGERPRINT="$FINGERPRINT/$LIBC"; fi
printf 'built %s (%s bytes, id=%s, %s)\n' \
  "$OUT" "$(wc -c < "$OUT" | tr -d ' ')" "$ID" "$FINGERPRINT"
