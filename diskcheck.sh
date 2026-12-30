#!/usr/bin/env bash
set -euo pipefail

DEV="${1:-}"
if [[ -z "${DEV}" ]]; then
  echo "Usage: $0 /dev/sdX|/dev/nvmeXnY"
  echo "Tip: lsblk to find the disk device."
  exit 2
fi

if [[ ! -b "${DEV}" ]]; then
  echo "Error: ${DEV} is not a block device."
  exit 2
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing '$1'. Install: sudo apt install smartmontools"; exit 2; }; }
need smartctl
need awk
need sed
need grep

# Try to enable SMART where supported (safe no-op on many devices)
smartctl -s on "${DEV}" >/dev/null 2>&1 || true

status=0
OUT="$(smartctl -a "${DEV}" 2>/dev/null)" || status=$?
if (( status & 3 )); then
  echo "Error: smartctl could not read ${DEV}. Try: sudo smartctl -a ${DEV}"
  exit 1
fi

# Helper to extract the *raw value* from ATA SMART attribute table if present.
ata_attr_raw() {
  local name="$1"
  # Match lines like: "  5 Reallocated_Sector_Ct ... RAW_VALUE"
  awk -v n="$name" '
    $0 ~ ("[[:space:]]" n "[[:space:]]") {
      print $10
      found=1
    }
    END { if (!found) exit 1 }
  ' <<< "${OUT}" 2>/dev/null || true
}

# Helper to extract "Key: value" style fields (common in NVMe section and general info)
kv_field() {
  local key="$1"
  awk -v k="$key" -F: '
    $0 ~ ("^" k ":") {
      gsub(/^[[:space:]]+/, "", $2)
      print $2
      found=1
    }
    END { if (!found) exit 1 }
  ' <<< "${OUT}" 2>/dev/null || true
}

model="$(kv_field "Device Model" || true)"
[[ -z "${model}" ]] && model="$(kv_field "Model Number" || true)"
serial="$(kv_field "Serial Number" || true)"

health="$(kv_field "SMART overall-health self-assessment test result" || true)"
[[ -z "${health}" ]] && health="$(kv_field "SMART Health Status" || true)" # some NVMe outputs

# Power-on hours: ATA usually in attribute table; NVMe often as a key/value.
poh="$(ata_attr_raw "Power_On_Hours" || true)"
[[ -z "${poh}" ]] && poh="$(kv_field "Power On Hours" || true)"
poh_years=""
if [[ -n "${poh}" ]]; then
  poh_num="$(awk 'match($0, /[0-9][0-9,]*/) {v=substr($0,RSTART,RLENGTH); gsub(/,/, "", v); print v; exit}' <<< "${poh}")"
  if [[ -n "${poh_num}" ]]; then
    poh_years="$(awk -v h="${poh_num}" 'BEGIN { printf "%.1f", h/24/365 }')"
  fi
fi

# Bad sector indicators (best quick CLI signals)
realloc="$(ata_attr_raw "Reallocated_Sector_Ct" || true)"
pending="$(ata_attr_raw "Current_Pending_Sector" || true)"
offline_unc="$(ata_attr_raw "Offline_Uncorrectable" || true)"
reported="$(ata_attr_raw "Reported_Uncorrect" || true)"
temperature="$(ata_attr_raw "Temperature_Celsius" || true)"

# NVMe “Percentage Used” (closest to lifetime consumed, if provided by device)
nvme_pct_used="$(kv_field "Percentage Used" || true)"

# Common SATA SSD “lifetime/wear” attributes (vendor-dependent; may be blank)
# We try a few common names and print the first one found.
ssd_wear=""
for cand in "Percent_Lifetime_Remain" "Percent_Lifetime_Remaining" "Media_Wearout_Indicator" "Wear_Leveling_Count" "SSD_Life_Left" "Life_Left"; do
  val="$(ata_attr_raw "${cand}" || true)"
  if [[ -n "${val}" ]]; then
    ssd_wear="${cand}=${val}"
    break
  fi
done

echo "=== Disk summary for ${DEV} ==="
[[ -n "${model}" ]]  && echo "Model:   ${model}"
[[ -n "${serial}" ]] && echo "Serial:  ${serial}"
[[ -n "${health}" ]] && echo "SMART:   ${health}" || echo "SMART:   (no overall health line found)"

if [[ -n "${poh}" ]]; then
  if [[ -n "${poh_years}" ]]; then
    echo "Power-on hours: ${poh} (${poh_years} years old)"
  else
    echo "Power-on hours: ${poh}"
  fi
else
  echo "Power-on hours: (not reported)"
fi

echo
echo "Bad sector indicators (SMART):"
echo "  Reallocated sectors:      ${realloc:-"(not reported)"}"
echo "  Current pending sectors:  ${pending:-"(not reported)"}"
echo "  Offline uncorrectable:    ${offline_unc:-"(not reported)"}"
echo "  Past read errors:         ${reported:-"(not reported)"}"

echo
echo "Temperature: ${temperature:-"(not reported)"}${temperature:+ C}"

echo
echo "Lifetime / wear (if the drive reports it):"
if [[ -n "${nvme_pct_used}" ]]; then
  echo "  NVMe Percentage Used: ${nvme_pct_used}"
  echo "  (0% = new, 100% = reached rated wear per NVMe SMART/Health log)"
elif [[ -n "${ssd_wear}" ]]; then
  echo "  SATA SSD wear attribute: ${ssd_wear}"
  echo "  (Interpretation is vendor-specific; SMART does not standardize one 'life left' field across all SATA SSDs.)"
else
  echo "  No standardized lifetime/wear metric reported by this drive."
  echo "  (HDDs typically do not provide 'lifetime remaining' via SMART.)"
fi

echo
echo "Notes:"
echo "  - If pending/offline-uncorrectable/reallocated are non-zero or increasing, backup and plan replacement."
echo "  - This script does NOT do a full surface scan; it summarizes SMART indicators."
