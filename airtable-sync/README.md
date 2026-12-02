# InstaQuote orders → Airtable

Moves GSA order downloads (`PO_*.csv`) into Airtable, tracks each order line through
fulfillment, and builds the shipment file (carrier + tracking) to upload back to GSA.

## One-time setup

1. Install Python: run `xcode-select --install` in Terminal and click Install.
2. Make an Airtable token at https://airtable.com/create/tokens with scopes
   `data.records:read`, `data.records:write`, `schema.bases:read`, `schema.bases:write`,
   and give it access to your base.
3. Copy `.env.example` to `.env` and fill in the token and base ID.
4. `python3 sync.py setup` creates the **Orders** table (or adds missing fields).

## Daily flow

| Step | You do | Command |
|---|---|---|
| 1. New orders | Download the PO file from GSA | `python3 sync.py import ~/Downloads/PO_*.csv --costs ~/Downloads/instaquote-work/results.tsv` |
| 2. Buy | In Airtable set Status → Sourcing / Ordered from Supplier, fill Supplier, Supplier Cost, Supplier PO | — |
| 3. Ship | Fill Carrier, Tracking No, Ship Date; Status → Shipped | — |
| 4. Tell GSA | Build the upload file, upload it to GSA | `python3 sync.py export-shipments ~/Downloads/GSA_Shipments.csv --mark` |
| 5. Get paid | Status → Delivered → Invoiced → Paid | `python3 sync.py status` |

- Re-importing the same file is safe: each line is matched on Order Number + Line No.
  GSA fields refresh, and your fulfillment fields are never overwritten.
- `--dry-run` shows what would happen without writing anything.
- Don't open and re-save the export CSV in Excel, because it corrupts 13-digit NSNs.
