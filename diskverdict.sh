#!/usr/bin/env bash
set -euo pipefail

DEV="${1:-}"
[[ -z "$DEV" ]] && { echo "Usage: $0 /dev/sdX|/dev/nvmeXnY"; exit 2; }
[[ ! -b "$DEV" ]] && { echo "Error: $DEV is not a block device"; exit 2; }

command -v smartctl >/dev/null || {
  echo "smartctl not found. Install with: sudo apt install smartmontools"
  exit 2
}

OUT="$(smartctl -a "$DEV" 2>/dev/null)"

# Helpers
ata_raw() {
  awk -v n="$1" '$0~n{print $NF}' <<<"$OUT" | head -n1
}
kv() {
  awk -F: -v k="$1" '$1~k{gsub(/^[ \t]+/,"",$2);print $2}' <<<"$OUT"
}

model="$(kv "Device Model|Model Number")"
hours="$(ata_raw "Power_On_Hours" || kv "Power On Hours")"
realloc="$(ata_raw "Reallocated_Sector_Ct")"
pending="$(ata_raw "Current_Pending_Sector")"
offline="$(ata_raw "Offline_Uncorrectable")"
nvme_used="$(kv "Percentage Used")"

realloc="${realloc:-0}"
pending="${pending:-0}"
offline="${offline:-0}"

# Verdict logic (conservative, documented behavior)
verdict="OK"
reason="No SMART error indicators detected"

if (( realloc > 0 )); then
  verdict="DEGRADED"
  reason="Physical sectors already reallocated"
fi

if (( pending > 0 || offline > 0 || realloc >= 1000 )); then
  verdict="FAILING"
  reason="High risk SMART indicators present"
fi

echo "=== DISK VERDICT ==="
echo "Device:   $DEV"
[[ -n "$model" ]] && echo "Model:    $model"
[[ -n "$hours" ]] && echo "Age:      $hours power-on hours"

echo
echo "SMART indicators:"
echo "  Reallocated sectors: $realloc"
echo "  Pending sectors:     $pending"
echo "  Uncorrectable:       $offline"

echo
echo "Lifetime / wear:"
if [[ -n "$nvme_used" ]]; then
  echo "  NVMe Percentage Used: $nvme_used"
else
  echo "  Not reported (normal for HDDs)"
fi

echo
echo "VERDICT:  $verdict"
echo "REASON:   $reason"
