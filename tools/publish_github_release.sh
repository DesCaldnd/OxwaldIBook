#!/usr/bin/env bash
set -euo pipefail

tag="$RELEASE_TAG"
repo="$GITHUB_REPOSITORY"
assets=(OxwaldIBook-android.apk SHA256SUMS OxwaldIBook-android.apk.sig)

dart run tools/release.dart verify dist

tag_ref="repos/$repo/git/ref/tags/$tag"
if ! gh api "$tag_ref" >/dev/null 2>&1; then
  gh api "repos/$repo/git/refs" -f ref="refs/tags/$tag" -f sha="$GITHUB_SHA" >/dev/null
fi
if [[ $(gh api "repos/$repo/commits/$tag" --jq .sha) != "$GITHUB_SHA" ]]; then
  echo "::error::$tag belongs to a different commit."
  exit 1
fi

draft=$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft 2>/dev/null || true)
if [[ "$draft" == false ]]; then
  # A retry checks the existing public files and uses them for registration.
  published=$(mktemp -d "$RUNNER_TEMP/oxwaldibook-published.XXXXXX")
  trap 'rm -rf -- "$published"' EXIT
  for asset in "${assets[@]}"; do
    gh release download "$tag" --repo "$repo" --pattern "$asset" --dir "$published"
  done
  dart run tools/release.dart verify "$published"
  for asset in "${assets[@]}"; do
    cp -- "$published/$asset" "dist/$asset"
  done
  exit 0
fi

if [[ -z "$draft" ]]; then
  gh release create "$tag" --repo "$repo" --title "OxwaldIBook $tag" \
    --draft --verify-tag --generate-notes
fi
gh release upload "$tag" --repo "$repo" --clobber \
  "dist/${assets[0]}" "dist/${assets[1]}" "dist/${assets[2]}"
gh release edit "$tag" --repo "$repo" --draft=false --latest
