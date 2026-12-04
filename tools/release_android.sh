#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ( $1 != preflight && $1 != publish ) ]]; then
  echo 'Usage: release_android.sh preflight|publish DIRECTORY' >&2
  exit 2
fi

stage=$1
dist=$2
release=$(bash tools/android_release_version.sh)
read -r version build <<< "$release"
url="https://github.com/DesCaldnd/OxwaldIBook/releases/download/v$version/OxwaldIBook-android.apk"

dart run tools/release.dart "$stage" "$dist" "$version" "$build" "$url"
