#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 3 ]]; then
  echo 'Usage: verify_android_release.sh APK VERSION BUILD_NUMBER' >&2
  exit 2
fi

apk=$1
version=$2
build=$3
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
: "${sdk:?Set ANDROID_HOME to the Android SDK directory.}"
tools="$sdk/build-tools/36.0.0"
apksigner="$tools/apksigner"
aapt="$tools/aapt2"
if [[ -f $apksigner.bat ]]; then apksigner+=.bat; fi
if [[ -f $aapt.exe ]]; then aapt+=.exe; fi

apk_certificate=99167af34c5994925f657e7578d4be859fd19d31c14defcb516e99bc3b002f30
signers=$("$apksigner" verify --print-certs "$apk" |
  tr -d '\r' |
  sed -nE 's/^Signer #[0-9]+ certificate SHA-256 digest: ([[:xdigit:]]+)$/\1/p')
if [[ $signers != "$apk_certificate" ]]; then
  echo 'APK must have exactly the original OxwaldIBook Android signer.' >&2
  exit 1
fi

badging=$("$aapt" dump badging "$apk" | tr -d '\r')
package="package: name='ru.oxwald.oxwaldibook' versionCode='$build' versionName='$version'"
apk_package=$(sed -n '/^package: /p' <<< "$badging")
if [[ $apk_package != "$package" && $apk_package != "$package "* ]]; then
  echo 'APK package and version must match the release source.' >&2
  exit 1
fi

abis=$(sed -n 's/^native-code: //p' <<< "$badging")
for abi in arm64-v8a armeabi-v7a x86_64; do
  if [[ $abis != *"'$abi'"* ]]; then
    echo "Universal APK is missing Android ABI $abi." >&2
    exit 1
  fi
done
