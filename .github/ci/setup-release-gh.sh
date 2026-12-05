#!/usr/bin/env bash
set -euo pipefail

version=2.93.0
archive="gh_${version}_linux_amd64.tar.gz"
digest=02d1290eba130e0b896f3709ffff22e1c75a51475ddb70476a85abc6b5807af0
directory=$(mktemp -d "${RUNNER_TEMP:?}/oxibook-gh.XXXXXXXX")
curl --silent --show-error --fail --location --proto '=https' --proto-redir '=https' \
  --retry 3 --max-time 120 \
  "https://github.com/cli/cli/releases/download/v$version/$archive" --output "$directory/$archive"
(cd "$directory" && printf '%s  %s\n' "$digest" "$archive" | sha256sum --check)
tar -xzf "$directory/$archive" -C "$directory" "gh_${version}_linux_amd64/bin/gh"
printf '%s/gh_%s_linux_amd64/bin\n' "$directory" "$version" >> "$GITHUB_PATH"
