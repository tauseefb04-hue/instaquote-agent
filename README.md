# InstaQuote Agent — AI quoting for GSA / AbilityOne procurement

A Claude agent skill that turns a raw GSA InstaQuote demand export (about 7,000 NSNs with
no descriptions or part numbers) into an upload-ready quote sheet.

```
InstaQuote_Demands.csv ─► match against AbilityOne Procurement List
                       ─► price from official price list / wholesale cost list
                       ─► research gaps (manufacturer part number, CAGE, cheapest reliable seller)
                       ─► margin + eligibility checks ─► filled quote upload template (.xlsx / .csv)
```

## What it does

- **Matches demand to the AbilityOne Procurement List** and keeps only quotable NSNs.
- **Prices each line** from the quarterly AbilityOne price list and a wholesale cost list,
  matching on NSN *and* unit of issue so a per-box cost is never quoted against a per-each demand.
- **Researches what the lists don't cover**: real manufacturer part number, CAGE code and the
  lowest-cost reliable seller, using a browser.
- **Protects margin**: flags purchase exceptions, supplier stock problems, unit mismatches and
  price-list eligibility, and routes anything uncertain to a "needs review" sheet instead of guessing.
- **Fills the InstaQuote upload template** with every required field.
- **Tracks awarded orders** (`airtable-sync/`): imports GSA purchase orders into Airtable, follows each
  line through fulfillment and builds the shipment file to upload back to GSA.

## Layout

| Path | Purpose |
|---|---|
| `SKILL.md` | The agent's instructions: stages, judgment rules, edge cases |
| `scripts/match_abilityone.sh` | Match demand NSNs to the Procurement List |
| `scripts/price_from_list.sh` | Price matches from the price lists |
| `scripts/xlsx_to_tsv.pl` | Dependency-free .xlsx reader |
| `scripts/fill_template.pl` | Write the finished upload workbook |
| `scripts/build_upload.sh` | Build the upload and review CSVs |
| `airtable-sync/sync.py` | Order tracking and shipment export |

The scripts use only bash, curl, awk and perl, so they run on a stock Mac with nothing installed.

No price lists, demand files, supplier costs or customer data are included in this repository.
