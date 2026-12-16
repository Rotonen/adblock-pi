#!/bin/bash
# Publish a verified image release using an incomplete-marked draft.
set -euo pipefail

ASSETS="$(realpath "${1:?usage: create-release-draft.sh <artifact-dir>}")"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
: "${GITHUB_SHA:?GITHUB_SHA is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
cd "$ASSETS"

shopt -s nullglob
images=(*.img.xz)
[ "${#images[@]}" -eq 1 ] || { echo "error: expected one image" >&2; exit 1; }
image="${images[0]}"
files=(
  "$image" "$image.sha256"
  "$image.spdx.json" "$image.spdx.json.sha256"
  "$image.sources.tar.xz" "$image.sources.tar.xz.sha256"
  "$image.licenses.json" "$image.licenses.json.sha256"
  "$image.notices.tar.xz" "$image.notices.tar.xz.sha256"
)
for file in "${files[@]}"; do
  [ -s "$file" ] || { echo "error: missing or empty $file" >&2; exit 1; }
  [ "$(stat -c %s "$file")" -lt 2147483648 ] || {
    echo "error: $file exceeds GitHub's release asset size limit" >&2
    exit 1
  }
done
sha256sum --check "$image.sha256" "$image.spdx.json.sha256" \
  "$image.sources.tar.xz.sha256" "$image.licenses.json.sha256" "$image.notices.tar.xz.sha256"

day="$(date -u +%Y.%m.%d)"
releases="$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq '.[].tag_name')"
tags="$(gh api --paginate "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$day." \
  --jq '.[].ref | ltrimstr("refs/tags/")')"
next=0
while IFS= read -r tag; do
  case "$tag" in
    "$day".*)
      suffix="${tag#"$day".}"
      if [[ "$suffix" =~ ^[0-9]+$ ]]; then
        [ "${#suffix}" -le 18 ] || { echo "error: release sequence is too large" >&2; exit 1; }
        if (( 10#$suffix >= next )); then next=$((10#$suffix + 1)); fi
      fi
      ;;
  esac
done <<< "$releases"$'\n'"$tags"
version="$day.$next"

gh release create "$version" --repo "$GITHUB_REPOSITORY" --draft --target "$GITHUB_SHA" \
  --title "$version (incomplete)" --notes 'Incomplete upload: do not publish.'
gh release upload "$version" --repo "$GITHUB_REPOSITORY" "${files[@]}"

expected="$(
  for file in "${files[@]}"; do
    printf '%s\t%s\tsha256:%s\n' "$file" "$(stat -c %s "$file")" "$(sha256sum "$file" | cut -d ' ' -f1)"
  done | LC_ALL=C sort
)"
actual="$(gh release view "$version" --repo "$GITHUB_REPOSITORY" --json isDraft,tagName,targetCommitish,assets |
  jq -er --arg version "$version" --arg sha "$GITHUB_SHA" '
    if .isDraft and .tagName == $version and .targetCommitish == $sha and
       all(.assets[]; .state == "uploaded")
    then .assets[] | [.name, (.size | tostring), .digest] | @tsv
    else error("invalid draft metadata")
    end' | LC_ALL=C sort)"
[ "$actual" = "$expected" ] || { echo "error: uploaded assets do not match" >&2; exit 1; }

notes="Built from $GITHUB_SHA. Third-party components have their own licenses;"
notes="$notes corresponding sources and notices are attached."
gh release edit "$version" --repo "$GITHUB_REPOSITORY" --draft=false --latest=true --title "$version" \
  --notes "$notes"
echo "tag=$version" >> "$GITHUB_OUTPUT"
echo "==> Published $version"
