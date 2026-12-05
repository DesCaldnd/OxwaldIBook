#!/usr/bin/env bash
set -euo pipefail

# The trusted runner gives this job its own Gradle home under RUNNER_TEMP.
runner_temp=$(realpath -e -- "$RUNNER_TEMP")
if [[ $GRADLE_USER_HOME != "$RUNNER_TEMP/ibook-gradle" ]]; then
  echo 'The Gradle retry requires the isolated CI Gradle home.' >&2
  exit 1
fi
mkdir -p -- "$GRADLE_USER_HOME"
gradle_home=$(realpath -e -- "$GRADLE_USER_HOME")
if [[ $gradle_home != "$runner_temp/ibook-gradle" ]]; then
  echo 'The Gradle retry requires the isolated CI Gradle home.' >&2
  exit 1
fi

properties=android/gradle/wrapper/gradle-wrapper.properties
archive=$(sed -nE 's#^distributionUrl=.*\/((gradle-[0-9.]+)-bin\.zip)\r?$#\1#p' "$properties")
digest=$(sed -nE 's/^distributionSha256Sum=([a-f0-9]{64})\r?$/\1/p' "$properties")
if [[ -z $archive || -z $digest ]]; then
  echo 'Expected a pinned binary Gradle distribution.' >&2
  exit 1
fi

output=$(mktemp "$runner_temp/ibook-gradle-download.XXXXXX")
trap 'rm -f -- "$output"' EXIT
for delay in 0 5 15; do
  if (( delay > 0 )); then sleep "$delay"; fi
  if (cd android && bash ./gradlew --version) > "$output" 2>&1; then
    cat "$output"
    exit 0
  fi
  cat "$output"
  if ! grep -Eq 'ZipException|Could not unzip|Verification of Gradle distribution failed|SocketTimeoutException|Connection reset|premature EOF' "$output"; then
    exit 1
  fi

  distribution="$gradle_home/wrapper/dists/${archive%.zip}"
  if [[ -d $distribution && $(realpath -e -- "$distribution") == "$distribution" ]]; then
    while IFS= read -r -d '' candidate; do
      if [[ ${candidate##*/} == "$archive.part" ]] ||
        ! printf '%s  %s\n' "$digest" "$candidate" | sha256sum --check --status; then
        rm -f -- "$candidate"
      fi
    done < <(find "$distribution" -mindepth 2 -maxdepth 2 -type f \
      \( -name "$archive" -o -name "$archive.part" \) -print0)
  fi
done
exit 1
