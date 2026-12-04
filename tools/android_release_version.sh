#!/usr/bin/env bash
set -euo pipefail

version=$(sed -nE 's/^version: *(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+([1-9][0-9]{0,9}) *\r?$/\1.\2.\3 \4/p' pubspec.yaml)
if [[ $version != *' '* || $version == *$'\n'* ]]; then
  echo 'Set one stable version and explicit Android build number in pubspec.yaml.' >&2
  exit 1
fi
build=${version#* }
if (( build <= 3 || build > 2100000000 )); then
  echo 'Android build number must exceed the existing build 3 and be at most 2100000000.' >&2
  exit 1
fi
printf '%s\n' "$version"
