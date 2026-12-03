#!/usr/bin/env bash
# Produce the shared, fingerprinted firmware payload from pinned Git sources.
set -euo pipefail
umask 022
export LC_ALL=C

output="${1:?usage: $0 OUTPUT}"
: "${FIRMWARE_REPOSITORY:?}" "${FIRMWARE_COMMIT:?}" "${FIRMWARE_AUX_REPOSITORY:?}" \
  "${FIRMWARE_AUX_COMMIT:?}" "${FIRMWARE_SHA256:?}"

[[ "$FIRMWARE_COMMIT" =~ ^[0-9a-f]{40}$ && "$FIRMWARE_AUX_COMMIT" =~ ^[0-9a-f]{40}$ &&
   "$FIRMWARE_SHA256" =~ ^[0-9a-f]{64}$ ]] || { echo "Invalid X810 firmware source lock." >&2; exit 1; }

hash_file() { sha256sum -- "$1" | cut -d' ' -f1; }
if [[ -f "$output" && ! -L "$output" && "$(hash_file "$output")" == "$FIRMWARE_SHA256" ]]; then
  echo "Verified cached X810 firmware payload."
  exit 0
fi

mkdir -p -- "$(dirname -- "$output")"
tmp="$(mktemp -d "$(dirname -- "$output")/.x810-firmware.XXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p -- "$tmp/stage/usr/lib/firmware"

fetch_commit() {
  local destination="$1" repository="$2" commit="$3"
  git init -q "$destination"
  git -C "$destination" -c protocol.version=2 fetch --quiet --depth=1 --no-tags "$repository" "$commit"
  [[ "$(git -C "$destination" rev-parse FETCH_HEAD^{commit})" == "$commit" ]] || {
    echo "Unexpected X810 firmware commit from $repository." >&2
    return 1
  }
}

fetch_commit "$tmp/firmware" "$FIRMWARE_REPOSITORY" "$FIRMWARE_COMMIT"
git -C "$tmp/firmware" -c tar.umask=0022 archive "$FIRMWARE_COMMIT" cirrus qca qca6490 qcom \
  | tar -xf - -C "$tmp/stage/usr/lib/firmware"

# The retired archive also carried these runtime files. Retain only these
# exact copies, already shipped by X810 Arch. Device-local ADSP images/maps
# and sensor calibration must instead come from Android at runtime.
fetch_commit "$tmp/aux" "$FIRMWARE_AUX_REPOSITORY" "$FIRMWARE_AUX_COMMIT"
aux=packages/x810-device-support/files
retain=(
  usr/share/qcom/sm8550/Samsung/gts9wifi/dsp/adsp/libsns_device_mode_skel.so
  usr/share/qcom/sm8550/Samsung/gts9wifi/dsp/adsp/libsns_direct_channel_skel.so
  usr/share/qcom/sm8550/Samsung/gts9wifi/dsp/adsp/libsns_dynamic_loader_skel.so
  usr/share/qcom/sm8550/Samsung/gts9wifi/dsp/adsp/libsns_remote_proc_state_skel.so
  usr/share/qcom/sm8550/Samsung/gts9wifi/dsp/adsp/sns_tppe.so
)
for path in "${retain[@]}"; do
  mkdir -p -- "$tmp/stage/${path%/*}"
  git -C "$tmp/aux" show "$FIRMWARE_AUX_COMMIT:$aux/$path" > "$tmp/stage/$path"
  [[ -s "$tmp/stage/$path" ]]
done

# Recreate the exact AudioReach topology using the Arch port's locked source
# and staging recipe rather than redistributing another copy of the blob.
mkdir -p -- "$tmp/topology/tools"
git -C "$tmp/aux" show "$FIRMWARE_AUX_COMMIT:tools/stage-x810-audioreach-topology.sh" \
  > "$tmp/topology/tools/stage-x810-audioreach-topology.sh"
bash "$tmp/topology/tools/stage-x810-audioreach-topology.sh"
topology=usr/lib/firmware/qcom/sm8550/Samsung-Galaxy-Tab-S9-tplg.bin
install -D -m 0644 -- "$tmp/topology/$aux/$topology" "$tmp/stage/$topology"

tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu \
  -C "$tmp/stage" -cf - usr | gzip -n -6 > "$tmp/firmware.tar.gz"
actual="$(hash_file "$tmp/firmware.tar.gz")"
[[ "$actual" == "$FIRMWARE_SHA256" ]] || {
  printf 'X810 firmware SHA-256 mismatch: expected %s, got %s\n' "$FIRMWARE_SHA256" "$actual" >&2
  exit 1
}
mv -fT -- "$tmp/firmware.tar.gz" "$output"
echo "Verified X810 firmware payload from $FIRMWARE_COMMIT and $FIRMWARE_AUX_COMMIT."
