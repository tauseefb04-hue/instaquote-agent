#!/usr/bin/env python3
"""
InstaQuote / GSA order -> Airtable sync.

Uses only the Python standard library (no pip install needed).

Commands:
  python3 sync.py setup                      Create the Orders table in your base (if missing)
  python3 sync.py import PO_2026....csv ...  Upload GSA order files to Airtable (safe to re-run)
  python3 sync.py status                     Count orders by fulfillment status
  python3 sync.py export-shipments out.csv   Build the GSA shipment CSV (carrier/tracking filled)
                                             from orders marked Shipped/Delivered in Airtable

Add --dry-run to `import` or `export-shipments` to see what would happen without writing to Airtable.
Add --costs ~/Downloads/instaquote-work/results.tsv to `import` to prefill supplier and cost.
"""

import argparse
import csv
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
API = "https://api.airtable.com/v0"

# Fulfillment pipeline. New orders start at "New".
STATUSES = [
    "New",
    "Sourcing",
    "Ordered from Supplier",
    "Shipped",
    "Delivered",
    "Invoiced",
    "Paid",
    "Back Ordered",
    "Cancelled",
]

# Columns of the GSA PO export, in order (headers are trimmed of spaces).
GSA_COLUMNS = [
    "Action", "AckQty", "BackOrderDate", "Carrier", "TrackingNo", "ActualShipmentDate",
    "Order Number", "Date of Order", "Order Status", "Reporting Office", "Administration By",
    "Inspection/Acceptance", "Modification Number", "FOB", "Deliver/Ship", "By Date",
    "Ship To Address", "Mark For", "Consignee", "PROJ", "PRI", "RDD", "TCN", "TAC",
    "To Contractor", "Remittance Address Differs", "Contract Number", "Discount Terms",
    "Quantity Variation Allowed", "Grand Totals", "GSA Accounts Payable Branch",
    "Payment Inquiry Contact", "Other Info Contact", "Signature", "DPAS Rating",
    "MSDS Required", "POP", "Line No", "Requisition Number", "Item/Stock Number",
    "Item Description", "Supplier Item ID", "Line Status", "ActualShipmentDateDup",
    "Quantity", "Quantity Shipped", "Unit", "Unit Price", "Charges", "Taxes", "Amount",
    "Total Weight", "Total Cube", "Ultimate Consignee", "Line Mark For",
    "Authorized Representative", "Information Contact", "Notes/Instructions",
]

# Airtable schema for the Orders table. First field is the primary (unique key).
DATE = {"dateFormat": {"name": "us"}}
MONEY = {"precision": 2, "symbol": "$"}
ORDERS_FIELDS = [
    {"name": "Line Key", "type": "singleLineText"},  # "<Order Number>-<Line No>"
    # --- from GSA file (refreshed on every import) ---
    {"name": "Order Number", "type": "singleLineText"},
    {"name": "Line No", "type": "number", "options": {"precision": 0}},
    {"name": "Order Date", "type": "date", "options": DATE},
    {"name": "Required By", "type": "date", "options": DATE},
    {"name": "GSA Order Status", "type": "singleLineText"},
    {"name": "GSA Line Status", "type": "singleLineText"},
    {"name": "NSN", "type": "singleLineText"},
    {"name": "Description", "type": "singleLineText"},
    {"name": "Quantity", "type": "number", "options": {"precision": 0}},
    {"name": "Unit", "type": "singleLineText"},
    {"name": "Unit Price", "type": "currency", "options": MONEY},
    {"name": "Amount", "type": "currency", "options": MONEY},
    {"name": "Ship To Address", "type": "multilineText"},
    {"name": "Consignee", "type": "singleLineText"},
    {"name": "Requisition Number", "type": "singleLineText"},
    {"name": "TCN", "type": "singleLineText"},
    {"name": "Priority", "type": "singleLineText"},
    {"name": "Contract Number", "type": "singleLineText"},
    {"name": "Ordering Office", "type": "singleLineText"},
    {"name": "Contact", "type": "singleLineText"},
    {"name": "Weight (lb)", "type": "number", "options": {"precision": 2}},
    {"name": "Notes from GSA", "type": "multilineText"},
    {"name": "Source File", "type": "singleLineText"},
    {"name": "Raw Row", "type": "multilineText"},  # original row, used for the export
    # --- fulfillment (yours; never overwritten by import) ---
    {"name": "Status", "type": "singleSelect",
     "options": {"choices": [{"name": s} for s in STATUSES]}},
    {"name": "Supplier", "type": "singleLineText"},
    {"name": "Supplier Cost (each)", "type": "currency", "options": MONEY},
    {"name": "Supplier PO", "type": "singleLineText"},
    {"name": "Ack Qty", "type": "number", "options": {"precision": 0}},
    {"name": "Back Order Date", "type": "date", "options": DATE},
    {"name": "Carrier", "type": "singleLineText"},
    {"name": "Tracking No", "type": "singleLineText"},
    {"name": "Ship Date", "type": "date", "options": DATE},
    {"name": "Delivered Date", "type": "date", "options": DATE},
    {"name": "Invoice No", "type": "singleLineText"},
    {"name": "Paid Date", "type": "date", "options": DATE},
    {"name": "Reported to GSA", "type": "checkbox",
     "options": {"icon": "check", "color": "greenBright"}},
    {"name": "Internal Notes", "type": "multilineText"},
]


# ---------------------------------------------------------------- config

def load_env():
    env_file = HERE / ".env"
    if env_file.exists():
        for line in env_file.read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))
    cfg = {
        "token": os.environ.get("AIRTABLE_TOKEN", ""),
        "base": os.environ.get("AIRTABLE_BASE_ID", ""),
        "table": os.environ.get("AIRTABLE_ORDERS_TABLE", "Orders"),
        "gsa_action": os.environ.get("GSA_ACTION", ""),
    }
    return cfg


def require_airtable(cfg):
    if not cfg["token"].startswith("pat") or not cfg["base"].startswith("app"):
        sys.exit("Missing AIRTABLE_TOKEN / AIRTABLE_BASE_ID. Copy .env.example to .env and fill it in.")


# ---------------------------------------------------------------- Airtable client

class Airtable:
    def __init__(self, token, base):
        self.token = token
        self.base = base
        self._last = 0.0

    def _request(self, method, url, body=None):
        # Airtable allows 5 requests/second per base.
        wait = 0.22 - (time.time() - self._last)
        if wait > 0:
            time.sleep(wait)
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(5):
            req = urllib.request.Request(url, data=data, method=method, headers={
                "Authorization": f"Bearer {self.token}",
                "Content-Type": "application/json",
            })
            self._last = time.time()
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    return json.loads(r.read() or b"{}")
            except urllib.error.HTTPError as e:
                msg = e.read().decode(errors="replace")
                if e.code == 429 or e.code >= 500:
                    time.sleep(30 if e.code == 429 else 5 * (attempt + 1))
                    continue
                raise SystemExit(f"Airtable error {e.code} on {method} {url}\n{msg}")
            except urllib.error.URLError as e:
                time.sleep(5 * (attempt + 1))
                last = e
        raise SystemExit(f"Airtable request failed after retries: {method} {url}")

    def table_url(self, table):
        return f"{API}/{self.base}/{urllib.parse.quote(table, safe='')}"

    def list_tables(self):
        return self._request("GET", f"{API}/meta/bases/{self.base}/tables")["tables"]

    def create_table(self, name, fields):
        return self._request("POST", f"{API}/meta/bases/{self.base}/tables",
                             {"name": name, "fields": fields})

    def create_field(self, table_id, field):
        return self._request("POST", f"{API}/meta/bases/{self.base}/tables/{table_id}/fields", field)

    def list_records(self, table, formula=None, fields=None):
        out, offset = [], None
        while True:
            q = [("pageSize", "100")]
            if formula:
                q.append(("filterByFormula", formula))
            for f in fields or []:
                q.append(("fields[]", f))
            if offset:
                q.append(("offset", offset))
            res = self._request("GET", self.table_url(table) + "?" + urllib.parse.urlencode(q))
            out.extend(res.get("records", []))
            offset = res.get("offset")
            if not offset:
                return out

    def upsert(self, table, records, key):
        """records: list of field dicts. Batches of 10 (Airtable limit)."""
        n = 0
        for i in range(0, len(records), 10):
            chunk = records[i:i + 10]
            self._request("PATCH", self.table_url(table), {
                "performUpsert": {"fieldsToMergeOn": [key]},
                "typecast": True,
                "records": [{"fields": r} for r in chunk],
            })
            n += len(chunk)
            print(f"  uploaded {n}/{len(records)}", end="\r")
        print()

    def update(self, table, updates):
        """updates: list of (record_id, fields)."""
        for i in range(0, len(updates), 10):
            self._request("PATCH", self.table_url(table), {
                "typecast": True,
                "records": [{"id": rid, "fields": f} for rid, f in updates[i:i + 10]],
            })


# ---------------------------------------------------------------- parsing helpers

def money(v):
    v = (v or "").replace("$", "").replace(",", "").strip()
    try:
        return round(float(v), 2) if v else None
    except ValueError:
        return None


def num(v):
    v = (v or "").replace(",", "").strip()
    try:
        return float(v) if v else None
    except ValueError:
        return None


def us_date_to_iso(v):
    v = (v or "").strip()
    for fmt in ("%m/%d/%Y", "%m/%d/%y", "%Y-%m-%d"):
        try:
            return datetime.strptime(v, fmt).date().isoformat()
        except ValueError:
            pass
    return None


def iso_to_us_date(v):
    if not v:
        return ""
    try:
        return datetime.strptime(v[:10], "%Y-%m-%d").strftime("%m/%d/%Y")
    except ValueError:
        return v


def clean_nsn(v):
    digits = "".join(ch for ch in (v or "") if ch.isdigit())
    return digits if len(digits) == 13 else (v or "").strip()


def read_gsa_file(path):
    # utf-8-sig strips the BOM Excel sometimes adds.
    with open(path, newline="", encoding="utf-8-sig", errors="replace") as f:
        reader = csv.reader(f)
        header = [h.strip() for h in next(reader)]
        missing = {"Order Number", "Line No", "Item/Stock Number"} - set(header)
        if missing:
            raise SystemExit(f"{path}: doesn't look like a GSA PO export (missing {', '.join(sorted(missing))})")
        rows = []
        for raw in reader:
            if not any(c.strip() for c in raw):
                continue
            rows.append(dict(zip(header, raw)))
        return rows


def load_costs(path):
    """NSN -> (supplier, cost) from the InstaQuote skill's results.tsv."""
    costs = {}
    if not path:
        return costs
    with open(Path(path).expanduser(), newline="", encoding="utf-8", errors="replace") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            nsn = clean_nsn(r.get("NSN", ""))
            cost = money(r.get("Supplier cost", ""))
            if nsn and cost is not None:
                costs[nsn] = (r.get("Supplier", "") or r.get("Manufacturer", ""), cost)
    return costs


def row_to_fields(row, source):
    key = f"{row['Order Number'].strip()}-{row['Line No'].strip()}"
    contact = row.get("Information Contact", "").strip() or row.get("Other Info Contact", "").strip()
    fields = {
        "Line Key": key,
        "Order Number": row["Order Number"].strip(),
        "Line No": num(row.get("Line No")),
        "Order Date": us_date_to_iso(row.get("Date of Order")),
        "Required By": us_date_to_iso(row.get("By Date")),
        "GSA Order Status": row.get("Order Status", "").strip(),
        "GSA Line Status": row.get("Line Status", "").strip(),
        "NSN": clean_nsn(row.get("Item/Stock Number")),
        "Description": row.get("Item Description", "").strip(),
        "Quantity": num(row.get("Quantity")),
        "Unit": row.get("Unit", "").strip(),
        "Unit Price": money(row.get("Unit Price")),
        "Amount": money(row.get("Amount")),
        "Ship To Address": row.get("Ship To Address", "").strip(),
        "Consignee": row.get("Consignee", "").strip(),
        "Requisition Number": row.get("Requisition Number", "").strip(),
        "TCN": row.get("TCN", "").strip(),
        "Priority": row.get("PRI", "").strip(),
        "Contract Number": row.get("Contract Number", "").strip(),
        "Ordering Office": row.get("Reporting Office", "").strip(),
        "Contact": contact,
        "Weight (lb)": num(row.get("Total Weight")),
        "Notes from GSA": row.get("Notes/Instructions", "").strip(),
        "Source File": Path(source).name,
        "Raw Row": json.dumps(row, ensure_ascii=False),
    }
    return {k: v for k, v in fields.items() if v not in (None, "")}


# ---------------------------------------------------------------- commands

def cmd_setup(cfg, args):
    require_airtable(cfg)
    at = Airtable(cfg["token"], cfg["base"])
    tables = {t["name"]: t for t in at.list_tables()}
    if cfg["table"] not in tables:
        at.create_table(cfg["table"], ORDERS_FIELDS)
        print(f"Created table '{cfg['table']}' with {len(ORDERS_FIELDS)} fields.")
        return
    t = tables[cfg["table"]]
    have = {f["name"] for f in t["fields"]}
    if "Line Key" not in have:
        print(f"Note: table '{cfg['table']}' exists but has no 'Line Key' field. It will be added, "
              "but import matches on it, so consider using a fresh table.")
    added = 0
    for f in ORDERS_FIELDS:
        if f["name"] not in have:
            at.create_field(t["id"], f)
            added += 1
    print(f"Table '{cfg['table']}' exists; added {added} missing field(s).")
    print("Tip: add a formula field 'Margin' = ({Unit Price} - {Supplier Cost (each)}) * {Quantity} in Airtable.")


def cmd_import(cfg, args):
    costs = load_costs(args.costs)
    by_key = {}
    for path in args.files:
        rows = read_gsa_file(path)
        for row in rows:
            f = row_to_fields(row, path)
            by_key[f["Line Key"]] = f  # later files win (newer download)
        print(f"{Path(path).name}: {len(rows)} order lines")
    records = list(by_key.values())
    print(f"{len(records)} unique order lines total")

    if args.dry_run:
        for r in records[:5]:
            print(json.dumps({k: v for k, v in r.items() if k != "Raw Row"}, indent=1))
        print("(dry run: nothing written)")
        return

    require_airtable(cfg)
    at = Airtable(cfg["token"], cfg["base"])
    existing = {r["fields"].get("Line Key") for r in at.list_records(cfg["table"], fields=["Line Key"])}
    new = 0
    for r in records:
        if r["Line Key"] not in existing:
            new += 1
            r["Status"] = "New"
            if r.get("NSN") in costs:
                r["Supplier"], r["Supplier Cost (each)"] = costs[r["NSN"]]
    at.upsert(cfg["table"], records, "Line Key")
    print(f"Done: {new} new, {len(records) - new} updated (your fulfillment fields were left as they were).")


def cmd_status(cfg, args):
    require_airtable(cfg)
    at = Airtable(cfg["token"], cfg["base"])
    recs = at.list_records(cfg["table"], fields=["Status", "Amount", "Required By"])
    today = datetime.now().date().isoformat()
    counts, totals, late = {}, {}, 0
    for r in recs:
        f = r["fields"]
        s = f.get("Status", "(none)")
        counts[s] = counts.get(s, 0) + 1
        totals[s] = totals.get(s, 0) + (f.get("Amount") or 0)
        if s in ("New", "Sourcing", "Ordered from Supplier", "Back Ordered") \
                and f.get("Required By") and f["Required By"] < today:
            late += 1
    print(f"{'Status':24}{'Lines':>7}{'Amount':>14}")
    for s in STATUSES + ["(none)"]:
        if s in counts:
            print(f"{s:24}{counts[s]:>7}{totals[s]:>14,.2f}")
    print(f"\n{len(recs)} lines total; {late} not yet shipped and past their required-by date.")


def cmd_export(cfg, args):
    require_airtable(cfg)
    at = Airtable(cfg["token"], cfg["base"])
    formula = ("AND(OR({Status}='Shipped',{Status}='Delivered'),"
               "{Tracking No}!='',NOT({Reported to GSA}))")
    if args.all:
        formula = "OR({Status}='Shipped',{Status}='Delivered')"
    recs = at.list_records(cfg["table"], formula=formula)
    if not recs:
        print("No shipped orders waiting to be reported.")
        return
    out = Path(args.out).expanduser()
    with open(out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=GSA_COLUMNS, extrasaction="ignore")
        w.writeheader()
        for r in recs:
            fl = r["fields"]
            try:
                row = json.loads(fl.get("Raw Row", "{}"))
            except json.JSONDecodeError:
                row = {}
            row.update({
                "Action": cfg["gsa_action"] or row.get("Action", ""),
                "AckQty": str(int(fl.get("Ack Qty") or fl.get("Quantity") or 0) or ""),
                "BackOrderDate": iso_to_us_date(fl.get("Back Order Date")),
                "Carrier": fl.get("Carrier", ""),
                "TrackingNo": fl.get("Tracking No", ""),
                "ActualShipmentDate": iso_to_us_date(fl.get("Ship Date")),
            })
            # Keep the full 13-digit NSN (the export's Supplier Item ID is often in 7.51E+12 form).
            if fl.get("NSN"):
                row["Item/Stock Number"] = fl["NSN"]
            w.writerow(row)
    print(f"Wrote {len(recs)} shipment line(s) to {out}")
    print("Don't open and re-save it in Excel: Excel rewrites long numbers in scientific notation.")
    if args.mark and not args.dry_run:
        at.update(cfg["table"], [(r["id"], {"Reported to GSA": True}) for r in recs])
        print("Marked them 'Reported to GSA' in Airtable.")


def main():
    p = argparse.ArgumentParser(description="Sync GSA InstaQuote orders with Airtable")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("setup", help="create the Orders table / missing fields")
    pi = sub.add_parser("import", help="upload GSA PO export CSV(s)")
    pi.add_argument("files", nargs="+")
    pi.add_argument("--costs", help="results.tsv from the InstaQuote quoting work, to prefill cost")
    pi.add_argument("--dry-run", action="store_true")
    sub.add_parser("status", help="summary of orders by status")
    pe = sub.add_parser("export-shipments", help="write GSA shipment CSV for upload")
    pe.add_argument("out")
    pe.add_argument("--mark", action="store_true", help="tick 'Reported to GSA' after exporting")
    pe.add_argument("--all", action="store_true", help="include lines already reported")
    pe.add_argument("--dry-run", action="store_true")
    args = p.parse_args()
    cfg = load_env()
    {"setup": cmd_setup, "import": cmd_import, "status": cmd_status,
     "export-shipments": cmd_export}[args.cmd](cfg, args)


if __name__ == "__main__":
    main()
