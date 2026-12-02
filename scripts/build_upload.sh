#!/bin/bash
# Turn researched results into the quote upload CSV.
#
# Usage: build_upload.sh <results.tsv> <output_dir>
#
# results.tsv columns (tab-separated, header row first):
#   NSN  Description  UoM  CAGE  Part number  Manufacturer  Supplier cost  Package qty  MOT qty  COO
#   Supplier  Supplier URL  Notes
# Rows with an empty "Supplier cost" are left out of the upload and listed in the review file.
# Last price paid and Brand Name or Equal come from matches.tsv in the same folder as results.tsv.
#
# Writes to <output_dir>:
#   quote_upload_abilityone_<date>.csv  ready to upload
#   quote_review_abilityone_<date>.csv  every row with supplier, link, cost and markup, for checking and buying

set -euo pipefail

# Company defaults. Change them here.
OM_OR_MAS="OM"              # Open Market
DARO="30"
VALID_DAYS=30
VENDOR_NAME=""              # your company name as registered; not set yet
CONTRACT_NUMBER=""          # blank for Open Market
FOB=""                      # e.g. Destination or Origin; not set yet
EQUAL_DOCS="N"              # documentation provided when quoting an equal
MARKUP=1.20                 # 20% over the cheapest reliable supplier cost

results="${1:?usage: build_upload.sh <results.tsv> <output_dir>}"
out="${2:?usage: build_upload.sh <results.tsv> <output_dir>}"
matches="$(dirname "$results")/matches.tsv"
[ -s "$matches" ] || { echo "Missing $matches (run match_abilityone.sh first)" >&2; exit 1; }
mkdir -p "$out"
stamp=$(date +%Y-%m-%d)
today=$(date +%m/%d/%Y)
valid_until=$(date -v+${VALID_DAYS}d +%m/%d/%Y 2>/dev/null || date -d "+${VALID_DAYS} days" +%m/%d/%Y)
upload="$out/quote_upload_abilityone_$stamp.csv"
review="$out/quote_review_abilityone_$stamp.csv"

header='"NSN","Unit of Issue","Package Quantity","Unit Price","OM or MAS","DARO","Minimum Order Threshold (MOT, in $)","Date quote valid to (Enter date in xx/xx/xxxx format)","Manufacturer Quoted","Part Number Quoted","COO","Quote Date (Date that the Quote was Input)","Vendor Name","Contract Number","FOB","BNOE","If NSN IPD calls for Brand Name or Equal, are you quoting the Brand Name Part Number?","If Quoting an Equal Part Number for an Item in Column J, did you provide documentation?","For BNOE where other than brand referenced, substitute found acceptable? (Y/N)","LPP"'

tr -d '\r' < "$matches" > "$out/.matches.$$"
tr -d '\r' < "$results" | awk -F'\t' -v OFS=',' \
  -v omas="$OM_OR_MAS" -v daro="$DARO" -v valid="$valid_until" -v today="$today" \
  -v vendor="$VENDOR_NAME" -v contract="$CONTRACT_NUMBER" -v fob="$FOB" -v eqdocs="$EQUAL_DOCS" \
  -v markup="$MARKUP" -v header="$header" -v upload="$upload" -v review="$review" '
  function q(s) { gsub(/"/, "\"\"", s); return "\"" s "\"" }
  NR == FNR { if (FNR > 1) { lpp[$1] = $3; equal[$1] = toupper($8) } next }
  FNR == 1 {
    print header > upload
    print "\"NSN\",\"Status\",\"Description\",\"Part number\",\"Manufacturer\",\"CAGE\",\"Supplier\",\"Supplier URL\",\"Supplier cost\",\"Quote price (+markup)\",\"LPP\",\"COO\",\"Notes\"" > review
    next
  }
  {
    nsn = $1; gsub(/[^0-9]/, "", nsn); cost = $7; gsub(/[$, ]/, "", cost)
    pkg = ($8 == "" ? 1 : $8); mot = ($9 == "" ? 1 : $9)
    if (cost == "" || cost + 0 <= 0) {
      print q(nsn), q("NEEDS REVIEW - not quoted"), q($2), q($5), q($6), q($4), q($11), q($12), q(""), q(""), q(lpp[nsn]), q($10), q($13) > review
      skipped++; next
    }
    price = sprintf("%.2f", cost * markup)
    bnoe = (equal[nsn] == "Y" ? "Y" : (equal[nsn] == "N" ? "N" : ""))
    brand = (bnoe == "Y" ? "Y" : "")
    docs = (bnoe == "Y" ? eqdocs : "")
    print q(nsn), q($3), q(pkg), q(price), q(omas), q(daro), q(sprintf("%.2f", price * mot)), q(valid), \
          q($6), q($5), q($10), q(today), q(vendor), q(contract), q(fob), \
          q(bnoe), q(brand), q(docs), q(""), q(lpp[nsn]) > upload
    print q(nsn), q("Quoted"), q($2), q($5), q($6), q($4), q($11), q($12), q(sprintf("%.2f", cost)), q(price), q(lpp[nsn]), q($10), q($13) > review
    quoted++
  }
  END { printf "Quoted: %d   Needs review: %d\n", quoted, skipped }
' "$out/.matches.$$" -
rm -f "$out/.matches.$$"
echo "Upload file: $upload"
echo "Review file: $review"
[ -z "$VENDOR_NAME" ] && echo "Note: Vendor Name is blank. Set VENDOR_NAME at the top of this script."
[ -z "$FOB" ] && echo "Note: FOB is blank. Set FOB at the top of this script."
exit 0
