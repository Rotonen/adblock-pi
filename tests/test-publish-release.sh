#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'find "$WORK" -depth -delete' EXIT
mkdir -p "$WORK/bin" "$WORK/assets" "$WORK/state"
export PATH="$WORK/bin:$PATH" STATE="$WORK/state" GITHUB_OUTPUT="$WORK/state/output"
export GITHUB_REPOSITORY=example/project GITHUB_SHA=0123456789abcdef
export GH_TOKEN=test FAKE_RELEASES="" FAKE_TAGS="" FAIL_API=0 FAIL_UPLOAD=0 FAIL_EDIT=0 BAD_DIGEST=0

cat > "$WORK/bin/date" <<'EOF'
#!/bin/sh
echo 2026.12.16
EOF
cat > "$WORK/bin/gh" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "$*" >> "$STATE/calls"
case "$1" in
  api)
    [ "$FAIL_API" = 0 ] || exit 1
    case "$3" in
      */releases?*) printf '%s\n' "$FAKE_RELEASES" ;;
      */git/matching-refs/*) printf '%s\n' "$FAKE_TAGS" ;;
      *) exit 1 ;;
    esac
    ;;
  release)
    case "$2" in
      create) echo "$3" > "$STATE/created" ;;
      upload)
        [ "$FAIL_UPLOAD" = 0 ] || exit 1
        tag="$3"
        shift 5
        for file in "$@"; do
          digest="$(sha256sum "$file" | cut -d ' ' -f1)"
          [ "$BAD_DIGEST" = 0 ] || digest=bad
          jq -n --arg name "$file" --arg digest "sha256:$digest" \
            --argjson size "$(stat -c %s "$file")" \
            '{name: $name, digest: $digest, size: $size, state: "uploaded"}'
        done | jq -s --arg tag "$tag" --arg sha "$GITHUB_SHA" \
          '{isDraft: true, tagName: $tag, targetCommitish: $sha, assets: .}' > "$STATE/release.json"
        ;;
      view) cat "$STATE/release.json" ;;
      edit)
        [ "$FAIL_EDIT" = 0 ] || exit 1
        [[ " $* " == *" --draft=false "* ]] || exit 1
        [[ " $* " == *" --latest=true "* ]] || exit 1
        echo "$3" > "$STATE/ready"
        ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$WORK/bin/date" "$WORK/bin/gh"
cd "$WORK/assets"
image=example.img.xz
for file in "$image" "$image.spdx.json" "$image.sources.tar.xz" "$image.licenses.json" "$image.notices.tar.xz"; do
  echo "test $file" > "$file"
  sha256sum "$file" > "$file.sha256"
done

run() { bash "$ROOT/publish-release.sh" "$WORK/assets"; }
reset_state() { rm -f "$STATE/calls" "$STATE/created" "$STATE/ready" "$STATE/release.json" "$STATE/output"; }

run
[ "$(cat "$STATE/ready")" = 2026.12.16.0 ]
[ "$(cat "$STATE/output")" = tag=2026.12.16.0 ]
reset_state

FAKE_RELEASES=$'2026.12.16.4\n2026.12.15.99' FAKE_TAGS=$'2026.12.16.0\n2026.12.16.2' run
[ "$(cat "$STATE/ready")" = 2026.12.16.5 ]
reset_state

FAIL_UPLOAD=1 run && { echo "upload failure was ignored" >&2; exit 1; }
[ "$(cat "$STATE/created")" = 2026.12.16.0 ]
[ ! -e "$STATE/ready" ]
reset_state

BAD_DIGEST=1 run && { echo "asset mismatch was ignored" >&2; exit 1; }
[ -e "$STATE/created" ] && [ ! -e "$STATE/ready" ]
reset_state

FAIL_EDIT=1 run && { echo "publication failure was ignored" >&2; exit 1; }
[ -e "$STATE/created" ] && [ ! -e "$STATE/output" ]
reset_state

FAIL_API=1 run && { echo "API failure was ignored" >&2; exit 1; }
[ ! -e "$STATE/created" ]
reset_state

truncate -s 2147483648 "$image.sources.tar.xz"
run && { echo "oversized asset was ignored" >&2; exit 1; }
[ ! -e "$STATE/calls" ]
reset_state

rm "$image.spdx.json"
run && { echo "missing asset was ignored" >&2; exit 1; }
[ ! -e "$STATE/calls" ]
echo "Release publication tests passed"
