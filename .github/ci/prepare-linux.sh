#!/usr/bin/env bash
set -euo pipefail

mode=${1:?expected flutter, golden, or web}
runtime=$(mktemp -d "${RUNNER_TEMP:?}/oxibook-ci.XXXXXXXX")
mkdir -p "$runtime"/{lists,archives}/partial

# APT checks Ubuntu's signed indexes. Download and unpack packages only in the
# runner's private directory, without modifying packages on the host image.
. /etc/os-release
case "$ID:$VERSION_CODENAME" in
  ubuntu:jammy|ubuntu:noble) ;;
  *) echo "Unsupported CI distribution: $ID:$VERSION_CODENAME" >&2; exit 1 ;;
esac
if [[ "$(dpkg --print-architecture)" != amd64 ]]; then
  echo "CI dependencies require Ubuntu amd64." >&2
  exit 1
fi
keyring=/usr/share/keyrings/ubuntu-archive-keyring.gpg
for suite in "$VERSION_CODENAME" "$VERSION_CODENAME-updates" "$VERSION_CODENAME-security"; do
  printf 'deb [signed-by=%s] https://archive.ubuntu.com/ubuntu %s main\n' "$keyring" "$suite"
done > "$runtime/sources.list"
cat > "$runtime/apt.conf" <<'EOF'
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Success;
#clear DPkg::Post-Invoke;
EOF
apt_options=(
  -c "$runtime/apt.conf"
  -o Debug::NoLocking=true
  -o "Dir::State::lists=$runtime/lists"
  -o "Dir::Cache::archives=$runtime/archives"
  -o "Dir::Cache::pkgcache=$runtime/pkgcache.bin"
  -o "Dir::Cache::srcpkgcache=$runtime/srcpkgcache.bin"
  -o "Dir::Etc::sourcelist=$runtime/sources.list"
  -o Dir::Etc::sourceparts=-
)
case "$mode" in
  flutter|golden)
    packages=(libfontconfig1 libglu1-mesa unzip xz-utils)
    ;;
  web)
    suffix=
    if [[ "$VERSION_CODENAME" == noble ]]; then suffix=t64; fi
    packages=(
      "libasound2$suffix" "libatk-bridge2.0-0$suffix" "libatk1.0-0$suffix"
      "libcups2$suffix" "libglib2.0-0$suffix" libcairo2 libdbus-1-3 libexpat1
      libfontconfig1 libgbm1 libnspr4 libnss3 libpango-1.0-0 libxcomposite1
      libxdamage1 libxfixes3 libxkbcommon0 libxrandr2 unzip
    )
    ;;
  *) echo "Unknown CI mode: $mode" >&2; exit 1 ;;
esac
apt-get "${apt_options[@]}" update -qq
apt-get "${apt_options[@]}" install --download-only --yes --no-install-recommends "${packages[@]}"
shopt -s nullglob
for archive in "$runtime"/archives/*.deb; do
  dpkg-deb --extract "$archive" "$runtime/root"
done
printf 'LD_LIBRARY_PATH=%s/root/usr/lib/x86_64-linux-gnu:%s/root/lib/x86_64-linux-gnu%s\n' \
  "$runtime" "$runtime" "${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" >> "$GITHUB_ENV"
printf '%s/root/usr/bin\n' "$runtime" >> "$GITHUB_PATH"

if [[ "$mode" == golden || "$mode" == web ]]; then
  # Rendering uses these exact fonts even on minimal runner images.
  download_font_package() {
    local package=$1 digest=$2 archive="$runtime/$1.deb"
    curl --fail --silent --show-error --location \
      "https://archive.ubuntu.com/ubuntu/pool/main/f/fonts-dejavu/${package}_2.37-2build1_all.deb" \
      --output "$archive"
    printf '%s  %s\n' "$digest" "$archive" | sha256sum --check
    dpkg-deb --extract "$archive" "$runtime/fonts-package"
  }
  download_font_package fonts-dejavu-core c33fe8bf33b50d99d6448804a090123b1bbba37d7a8703c630695676d110a47d
  download_font_package fonts-dejavu-extra 82ac55cdab01af5c2d21b0af9abf8c9fc638f989a1ff3eddd1490b294bd9be6b
  mkdir -p "$runtime/font-data/fonts" "$runtime/font-cache"
  cp "$runtime/fonts-package/usr/share/fonts/truetype/dejavu"/{DejaVuSans,DejaVuSans-Bold,DejaVuSans-Oblique,DejaVuSans-BoldOblique,DejaVuSerif,DejaVuSerif-Bold,DejaVuSansMono,DejaVuSansMono-Bold}.ttf "$runtime/font-data/fonts/"
  {
    printf 'FONTCONFIG_FILE=%s\n' "$GITHUB_WORKSPACE/.github/ci/golden-fonts.conf"
    printf 'XDG_DATA_HOME=%s/font-data\n' "$runtime"
    printf 'XDG_CACHE_HOME=%s/font-cache\n' "$runtime"
  } >> "$GITHUB_ENV"
fi
