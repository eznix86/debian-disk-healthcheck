#!/usr/bin/env bash
set -euo pipefail

DEV="${1:-}"
[[ -z "$DEV" ]] && { echo "Usage: $0 /dev/sdX|/dev/nvmeXnY"; exit 2; }
[[ ! -b "$DEV" ]] && { echo "Error: $DEV is not a block device"; exit 2; }

command -v smartctl >/dev/null || {
  echo "smartctl not found. Install with: sudo apt install smartmontools"
  exit 2
}

status=0
OUT="$(smartctl -a "$DEV" 2>/dev/null)" || status=$?
if (( status & 3 )); then
  echo "Error: smartctl could not read $DEV. Try: sudo smartctl -a $DEV"
  exit 1
fi

# Helpers
ata_raw() {
  awk -v n="$1" '$2==n{print $10; exit}' <<<"$OUT"
}
past_limit() {
  awk '$2~/^(Airflow_Temperature_Cel|Temperature_Celsius)$/ && $9!="-"{print $9; exit}' <<<"$OUT"
}
kv() {
  awk -F: -v k="$1" '$1~k{gsub(/^[ \t]+/,"",$2);print $2}' <<<"$OUT"
}

model="$(kv "Device Model|Model Number")"
hours="$(ata_raw "Power_On_Hours")"
[[ -z "$hours" ]] && hours="$(kv "Power On Hours")"
hours_years=""
if [[ -n "$hours" ]]; then
  hours_num="$(awk 'match($0, /[0-9][0-9,]*/) {v=substr($0,RSTART,RLENGTH); gsub(/,/, "", v); print v; exit}' <<< "$hours")"
  if [[ -n "$hours_num" ]]; then
    hours_years="$(awk -v h="$hours_num" 'BEGIN { printf "%.1f", h/24/365 }')"
  fi
fi
realloc="$(ata_raw "Reallocated_Sector_Ct")"
pending="$(ata_raw "Current_Pending_Sector")"
offline="$(ata_raw "Offline_Uncorrectable")"
reported="$(ata_raw "Reported_Uncorrect")"
temperature="$(ata_raw "Temperature_Celsius")"
overheated="$(past_limit)"
nvme_used="$(kv "Percentage Used")"

realloc="${realloc:-0}"
pending="${pending:-0}"
offline="${offline:-0}"
reported="${reported:-0}"

# Verdict logic (conservative, documented behavior)
verdict="OK"
reason="No SMART error indicators detected"

if [[ -n "$overheated" ]]; then
  verdict="WATCH"
  reason="Temperature limit reached, improve the airflow"
fi

if (( reported > 0 )); then
  verdict="WATCH"
  reason="Read errors in the past${overheated:+, and temperature limit reached}"
fi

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
if [[ -n "$hours" ]]; then
  if [[ -n "$hours_years" ]]; then
    echo "Age:      $hours power-on hours ($hours_years years old)"
  else
    echo "Age:      $hours power-on hours"
  fi
fi

echo
echo "SMART indicators:"
echo "  Reallocated sectors: $realloc"
echo "  Pending sectors:     $pending"
echo "  Uncorrectable:       $offline"
echo "  Past read errors:    $reported"
[[ -n "$temperature" ]] && echo "  Temperature:         $temperature C${overheated:+ (limit reached)}"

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
