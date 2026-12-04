#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 ]]; then
  echo 'Usage: publish_github_release.sh DIRECTORY' >&2
  exit 2
fi

dist=$1
repo=DesCaldnd/OxwaldIBook
assets=(OxwaldIBook-android.apk SHA256SUMS OxwaldIBook-android.apk.sig)
release=$(bash tools/android_release_version.sh)
read -r version build <<< "$release"
tag="v$version"
source_commit=$(git rev-parse --verify HEAD)

if [[ $(cat "$dist/SOURCE_COMMIT") != "$source_commit" ]]; then
  echo 'Release artifact must have been built from the checked-out commit.' >&2
  exit 1
fi
bash tools/verify_android_release.sh "$dist/${assets[0]}" "$version" "$build"
dart run tools/release.dart verify "$dist"

if [[ $(gh api "repos/$repo" --jq '.private == false and .permissions.push == true') != true ]]; then
  echo 'The release requires Contents write access to the public OxwaldIBook repo.' >&2
  exit 1
fi

tag_sha=$(gh api --paginate "repos/$repo/git/matching-refs/tags/$tag" \
  --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")
if [[ -z $tag_sha ]]; then
  if [[ $(gh api "repos/$repo/commits/main" --jq .sha) != "$source_commit" ]]; then
    echo 'Only the current reviewed main can start a release.' >&2
    exit 1
  fi
  gh api "repos/$repo/git/refs" -f ref="refs/tags/$tag" -f sha="$source_commit" >/dev/null
fi
if [[ $(gh api "repos/$repo/commits/$tag" --jq .sha) != "$source_commit" ]]; then
  echo "$tag belongs to a different commit." >&2
  exit 1
fi

release_state=$(gh api --paginate "repos/$repo/releases?per_page=100" \
  --jq ".[] | select(.tag_name == \"$tag\") | if .prerelease then \"prerelease\" elif .draft then \"draft\" else \"public\" end")
if [[ -z $release_state ]]; then
  gh release create "$tag" --repo "$repo" --title "OxwaldIBook $tag" \
    --draft --verify-tag --generate-notes
  release_state=draft
elif [[ $release_state != draft && $release_state != public ]]; then
  echo "$tag already has a conflicting release." >&2
  exit 1
fi

checked=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/oxwaldibook-release.XXXXXX")
trap 'rm -rf -- "$checked"' EXIT
existing=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name')
while IFS= read -r asset; do
  case "$asset" in
    ''|OxwaldIBook-android.apk|SHA256SUMS|OxwaldIBook-android.apk.sig) ;;
    *) echo "Existing $tag has an unexpected release asset." >&2; exit 1 ;;
  esac
done <<< "$existing"
missing=()
for asset in "${assets[@]}"; do
  if grep -Fxq "$asset" <<< "$existing"; then
    gh release download "$tag" --repo "$repo" --pattern "$asset" --dir "$checked"
    if ! cmp -s -- "$dist/$asset" "$checked/$asset"; then
      echo "Existing $tag asset $asset differs. Preserve the existing release." >&2
      exit 1
    fi
  elif [[ $release_state == draft ]]; then
    missing+=("$dist/$asset")
  else
    echo "Public $tag is missing $asset. Preserve the existing release." >&2
    exit 1
  fi
done

if [[ $release_state == draft ]]; then
  if (( ${#missing[@]} )); then
    gh release upload "$tag" --repo "$repo" "${missing[@]}"
  fi
  gh release edit "$tag" --repo "$repo" --draft=false --latest
fi

# Check the same unauthenticated URL that the Android client downloads.
curl --silent --show-error --fail --location --retry 3 --max-time 300 \
  --output "$checked/public.apk" \
  "https://github.com/$repo/releases/download/$tag/${assets[0]}"
cmp -- "$dist/${assets[0]}" "$checked/public.apk"
