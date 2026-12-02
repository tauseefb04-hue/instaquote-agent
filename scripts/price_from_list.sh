#!/bin/bash
# Price every AbilityOne demand from the official AbilityOne price list.
#
# Usage: price_from_list.sh <AbilityOne price list .xlsx> <InstaQuote_Demands.csv> <work_dir> [LCI wholesale price list .xlsx]
#
# With the LCI wholesale price list (the user's real cost), cost comes from LCI where the NSN and
# unit match: sheet 1 "SELLING UNIT" first, then sheet 2 "UOM". COO and pack quantity come from
# LCI sheet 1. Anything LCI doesn't cover falls back to the AbilityOne list price and is flagged.
#
# Writes to <work_dir>:
#   a1_pricefile.tsv  the price list as text
#   matches.tsv       one row per demand NSN on the price list, highest Total Sales first
#   results.tsv       one row per match, ready for build_upload.sh
# If <work_dir>/research.tsv exists (same columns as results.tsv), its description, part number,
# manufacturer and COO override the defaults for those NSNs. That is where nsn-now findings go.

set -euo pipefail

FOB_BASIS="Destination"     # Destination or Origin: which list price to use as cost

pricelist="${1:?usage: price_from_list.sh <pricelist.xlsx> <demands.csv> <work_dir>}"
demands="${2:?usage: price_from_list.sh <pricelist.xlsx> <demands.csv> <work_dir>}"
work="${3:?usage: price_from_list.sh <pricelist.xlsx> <demands.csv> <work_dir>}"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$work"

perl "$here/xlsx_to_tsv.pl" "$pricelist" > "$work/a1_pricefile.tsv"
head -1 "$work/a1_pricefile.tsv" | grep -q "FOB Destination" || { echo "Unexpected price list layout" >&2; exit 1; }

# Demand CSV -> NSN \t UoM \t last price \t avg annual qty \t total demand qty \t total sales \t other brands \t equal items
# Columns are read from the end of each line so a comma inside the description cannot shift them.
tail -n +2 "$demands" | tr -d '\r' | awk -F',' '
  function t(s) { gsub(/^[ "\x27]+|[ "\x27]+$/, "", s); return s }
  NF >= 15 { nsn = t($1); gsub(/[^0-9]/, "", nsn)
             print nsn "\t" t($(NF-12)) "\t" t($(NF-9)) "\t" t($(NF-8)) "\t" t($(NF-7)) "\t" t($(NF-6)) "\t" t($(NF-4)) "\t" t($(NF-3)) }
' > "$work/demands.tsv"

research="$work/research.tsv"
[ -f "$research" ] || : > "$research"

# LCI wholesale -> lci1.tsv: NSN \t selling unit \t Q4 price \t COO \t pack qty \t TAA
#                  lci2.tsv: NSN \t UOM \t price
: > "$work/lci1.tsv"; : > "$work/lci2.tsv"
if [ -n "${4:-}" ]; then
  perl "$here/xlsx_to_tsv.pl" "$4" 1 | awk -F'\t' -v OFS='\t' '
    /SELLING UNIT/ { for (i = 1; i <= NF; i++) { h = $i; gsub(/^ +| +$/, "", h); c[h] = i } next }
    ("SELLING UNIT" in c) && $c["PART NUMBER / NSN"] ~ /^[0-9]{13}$/ {
      print $c["PART NUMBER / NSN"], $c["SELLING UNIT"], $(c["SELLING UNIT"] + 2), $c["COO"], $c["PACK QTY"], $c["TAA COMPLIANT"] }
  ' > "$work/lci1.tsv"
  perl "$here/xlsx_to_tsv.pl" "$4" 2 | awk -F'\t' -v OFS='\t' '
    NR == 1 { for (i = 1; i <= NF; i++) c[$i] = i; next }
    $c["NSN"] ~ /^[0-9]{13}$/ { print $c["NSN"], $c["UOM"], $c["NEW PRICE"] }
  ' > "$work/lci2.tsv"
  [ -s "$work/lci1.tsv" ] || { echo "Unexpected LCI price list layout" >&2; exit 1; }
fi

awk -F'\t' -v OFS='\t' -v basis="$FOB_BASIS" -v matches="$work/matches.unsorted" -v results="$work/results.unsorted" '
  function unit(u) { u = toupper(u); return (u in syn) ? syn[u] : u }
  function better(cat) { return cat == "Normal" ? 2 : (cat ~ /CONUS/ ? 1 : 0) }
  BEGIN {
    # Unit of issue codes that mean the same thing
    syn["PG"] = "PK"; syn["RO"] = "RL"; syn["SE"] = "ST"; syn["HD"] = "HU"; syn["MX"] = "TH"
    agency["NIB"] = "National Industries for the Blind"
    agency["SourceAmerica"] = "SourceAmerica"
  }
  FILENAME ~ /a1_pricefile/ {
    if (FNR == 1) { for (i = 1; i <= NF; i++) { if ($i ~ /FOB Origin/ && !o) o = i; if ($i ~ /FOB Destination/ && !d) d = i } next }
    n = $2; gsub(/-/, "", n); rows[n]++
    if (!(n in cna) || better($4) > better(cat[n])) {
      cna[n] = $1; dash[n] = $2; desc[n] = $3; cat[n] = $4; lu[n] = $5; moq[n] = $6
      price[n] = (basis == "Origin" ? $o : $d)
    }
    next
  }
  FILENAME ~ /research/ { if ($1 != "NSN") { r_desc[$1] = $2; r_part[$1] = $5; r_mfr[$1] = $6; r_coo[$1] = $10 } next }
  FILENAME ~ /lci1/ {
    k = $1 SUBSEP unit($2); inlci[$1] = 1; lci_coo[$1] = $4; lci_taa[$1] = $6
    if (!(k in lp)) { lp[k] = $3; lpack[k] = $5; lsrc[k] = "sheet 1" }
    next
  }
  FILENAME ~ /lci2/ { k = $1 SUBSEP unit($2); inlci[$1] = 1; if (!(k in lp)) { lp[k] = $3; lsrc[k] = "sheet 2" } next }
  !($1 in cna) || ($1 in done) { next }
  {
    n = $1; done[n] = 1
    print n, $2, $3, $4, $5, $6, $7, $8, cna[n], desc[n], desc[n], "" > matches
    d0 = (n in r_desc) ? r_desc[n] : desc[n]
    part = (n in r_part && r_part[n] != "") ? r_part[n] : dash[n]
    mfr = (n in r_mfr && r_mfr[n] != "") ? r_mfr[n] : agency[cna[n]]
    coo = (n in r_coo) ? r_coo[n] : "USA"
    note = "AbilityOne price list 2026-10, FOB " basis "."
    if (!(n in r_coo)) note = note " COO assumed USA (AbilityOne) - verify for brand-name items."
    if (cna[n] == "SourceAmerica" && !(n in r_mfr)) note = note " SourceAmerica is the central agency, not the producing nonprofit - look up the producer on nsn-now."
    if (rows[n] > 1) note = note " List has " rows[n] " price rows (" cat[n] " used)."
    else if (cat[n] != "Normal") note = note " Price category: " cat[n] "."
    cost = sprintf("%.2f", price[n]); supplier = "AbilityOne price list"; pack = 1
    k = n SUBSEP unit($2)
    if (k in lp) {
      cost = sprintf("%.2f", lp[k]); supplier = "LC Industries wholesale"; lnote = (k in lpack && lpack[k] + 0 > 1) ? " LCI pack qty " lpack[k] " per " $2 "." : ""
      note = "LCI wholesale cost Q4 2026 (" lsrc[k] ", " $2 ")." lnote
      if (n in lci_coo && lci_coo[n] != "") coo = lci_coo[n]
      if (n in lci_taa && lci_taa[n] != "Y") note = note " LCI says NOT TAA compliant."
    } else if (unit(lu[n]) != unit($2)) {
      note = note " Unit mismatch: demand " $2 ", list " lu[n] " ($" cost "/" lu[n] ") - convert before quoting."
      if (n in inlci) note = note " LCI has this NSN but not in unit " $2 "."
      cost = ""
    } else if (n in inlci) {
      note = note " LCI has this NSN but not in unit " $2 " - priced from AbilityOne list."
    } else if (lcifile) {
      note = note " Not on the LCI price list - priced from AbilityOne list."
    }
    if (cost != "" && $3 + 0 > 0 && cost * 1.2 > $3 + 0)
      note = note sprintf(" Quote $%.2f is above last price paid $%.2f.", cost * 1.2, $3)
    print n, d0, $2, "", part, mfr, cost, pack, (moq[n] == "" ? 1 : moq[n]), coo, supplier, "", note > results
  }
' lcifile="${4:-}" "$work/a1_pricefile.tsv" "$research" "$work/lci1.tsv" "$work/lci2.tsv" "$work/demands.tsv"

{
  printf 'NSN\tUoM\tLast price paid\tAvg annual qty\tTotal demand qty\tTotal sales\tAccepting other brands\tAccepting equal\tAbilityOne CNA\tAbilityOne name\tAbilityOne description\tMandatory for\n'
  sort -t$'\t' -k6,6 -g -r "$work/matches.unsorted"
} > "$work/matches.tsv"
{
  printf 'NSN\tDescription\tUoM\tCAGE\tPart number\tManufacturer\tSupplier cost\tPackage qty\tMOT qty\tCOO\tSupplier\tSupplier URL\tNotes\n'
  awk -F'\t' 'NR == FNR { s[$1] = $6; next } { print s[$1] "\t" $0 }' "$work/matches.unsorted" "$work/results.unsorted" \
    | sort -t$'\t' -k1,1 -g -r | cut -f2-
} > "$work/results.tsv"
rm -f "$work/matches.unsorted" "$work/results.unsorted"

echo "Demand NSNs: $(wc -l < "$work/demands.tsv" | tr -d ' ')"
echo "On the AbilityOne price list: $(( $(wc -l < "$work/matches.tsv") - 1 ))"
echo "Wrote $work/matches.tsv and $work/results.tsv"
