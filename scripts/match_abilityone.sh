#!/bin/bash
# Find which NSNs in an InstaQuote demand export are on the AbilityOne Procurement List.
#
# Usage: match_abilityone.sh <InstaQuote_Demands.csv> <work_dir>
#
# Writes to <work_dir>:
#   abilityone_products.json  official AbilityOne Products List (re-downloaded if older than 7 days)
#   matches.tsv               one row per AbilityOne demand, highest Total Sales first
#
# Uses only bash, curl, awk and sort, so it runs on a stock Mac without Python.

set -euo pipefail

demands="${1:?usage: match_abilityone.sh <demands.csv> <work_dir>}"
work="${2:?usage: match_abilityone.sh <demands.csv> <work_dir>}"
mkdir -p "$work"
products="$work/abilityone_products.json"

if [ ! -s "$products" ] || [ -n "$(find "$products" -mtime +7 2>/dev/null)" ]; then
  echo "Downloading AbilityOne Products List (can take up to 3 minutes)..." >&2
  curl -sSL -m 300 -A "Mozilla/5.0" -o "$products.tmp" \
    "https://plims.abilityone.gov/dynamic-fetch/?type=products"
  grep -q '"NSN"' "$products.tmp" || { echo "Download failed: no NSNs in response" >&2; exit 1; }
  mv "$products.tmp" "$products"
fi

# AbilityOne list -> NSN(13 digits) \t CNA \t Name \t Description \t Mandatory for
awk '
  function val(line) { sub(/^[^:]*: *"/, "", line); sub(/"[,[:space:]]*$/, "", line); gsub(/\t/, " ", line); return line }
  /"CNA":/         { cna = val($0) }
  /"NSN":/         { nsn = val($0); gsub(/-/, "", nsn) }
  /"Name":/        { name = val($0) }
  /"Description":/ { desc = val($0) }
  /"Mandatory for Contracting Activity":/ { mand = val($0) }
  /^ *}/ { if (nsn != "" && !(nsn in seen)) { seen[nsn] = 1; print nsn "\t" cna "\t" name "\t" desc "\t" mand }
           nsn = cna = name = desc = mand = "" }
' "$products" > "$work/a1_list.tsv"

# Demand CSV -> NSN \t UoM \t last price \t avg annual qty \t total demand qty \t total sales \t other brands \t equal items
# Columns are read from the end of each line so a comma inside the description cannot shift them.
tail -n +2 "$demands" | tr -d '\r' | awk -F',' '
  function t(s) { gsub(/^[ "\x27]+|[ "\x27]+$/, "", s); return s }
  NF >= 15 { nsn = t($1); gsub(/[^0-9]/, "", nsn)
             print nsn "\t" t($(NF-12)) "\t" t($(NF-9)) "\t" t($(NF-8)) "\t" t($(NF-7)) "\t" t($(NF-6)) "\t" t($(NF-4)) "\t" t($(NF-3)) }
' > "$work/demands.tsv"

{
  printf 'NSN\tUoM\tLast price paid\tAvg annual qty\tTotal demand qty\tTotal sales\tAccepting other brands\tAccepting equal\tAbilityOne CNA\tAbilityOne name\tAbilityOne description\tMandatory for\n'
  awk -F'\t' 'NR == FNR { a1[$1] = $2 "\t" $3 "\t" $4 "\t" $5; next }
              ($1 in a1) && !($1 in done) { done[$1] = 1; print $0 "\t" a1[$1] }' \
    "$work/a1_list.tsv" "$work/demands.tsv" | sort -t$'\t' -k6,6 -g -r
} > "$work/matches.tsv"

total=$(wc -l < "$work/demands.tsv" | tr -d ' ')
found=$(( $(wc -l < "$work/matches.tsv") - 1 ))
echo "Demand NSNs: $total"
echo "AbilityOne matches: $found"
echo "Wrote $work/matches.tsv"
