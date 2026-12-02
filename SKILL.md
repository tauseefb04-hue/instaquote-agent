---
name: abilityone-instaquote
description: Quote GSA InstaQuote demands for AbilityOne products. Takes the InstaQuote_Demands.csv export, finds which NSNs are on the AbilityOne Procurement List, looks up the real manufacturer part number and CAGE on nsn-now.com, finds the cheapest reliable supplier price online, and fills in the InstaQuote quote_upload_template CSV (all starred fields) with a 20% markup. Use this whenever the user mentions InstaQuote, InstaQuote demands, the quote upload template, AbilityOne or SKILCRAFT items, NSN part number lookups, or wants to quote, price or source a list of NSNs, even if they don't name the skill.
---

# AbilityOne InstaQuote quoting

The user is a GSA InstaQuote vendor. GSA sends a demand export (`InstaQuote_Demands.csv`) of ~7,000 NSNs with no descriptions or part numbers. Their focus is the **AbilityOne** items in it: products on the AbilityOne Procurement List. For each of those, they need a filled-in row in InstaQuote's quote upload template, priced at the cheapest *reliable* source plus 20%.

The work has four stages. The two scripts in `scripts/` handle the mechanical parts (they use only bash, curl and awk, because this Mac has no Python). Your judgment is needed for the research in between.

## Fast path: the official AbilityOne price list

If the user has the official AbilityOne price list (`*AbilityOne Price Lists FOB Origin-and-Destination*.xlsx`, published quarterly; the newest one is usually in ~/Downloads), use it as the main source. It lists every priced AbilityOne NSN with its unit, minimum order quantity and FOB Origin and Destination prices, so no web price search is needed:

```bash
S=~/.claude/skills/abilityone-instaquote/scripts
$S/price_from_list.sh "<price list .xlsx>" ~/Downloads/InstaQuote_Demands.csv ~/Downloads/instaquote-work "<LCI wholesale price list .xlsx>"
$S/build_upload.sh ~/Downloads/instaquote-work/results.tsv ~/Downloads
perl $S/fill_template.pl "$HOME/Downloads/NSN Template_Field names_Instructions.xlsx" ~/Downloads/instaquote-work ~/Downloads/InstaQuote_Upload_AbilityOne_$(date +%Y-%m-%d).xlsx
```

**Cost comes from the user's LC Industries wholesale price list** (`Q* 20** LCI WHOLESALE PRICELIST*.xlsx` in Downloads; use the newest one), which holds their real cost prices. An LCI price is used only when the NSN and the demand's unit match: sheet 1 "SELLING UNIT" first, then sheet 2 "UOM". COO comes from LCI sheet 1. Package quantity stays 1, because the price is per selling unit (LCI's pack qty is only noted). Items LCI doesn't cover fall back to the AbilityOne list price and are flagged in the notes. Quote = cost + 20%.

**The finished product is the Excel file from `fill_template.pl`.** It's the user's "NSN Template_Field names" sheet, filled per the template's instructions sheet: Action N, Demand type NSN, NSN type B, COO as a 2-letter code (US), Contract type OM, Additional docs N, Hazmat N, DARO 30, MOT (column K) 1 for every item (no minimum, the user chose this), valid for 30 days. Descriptions have special characters removed and fractions turned into decimals. **Only the starred (*) columns are filled. Every column without an asterisk stays blank** (the user asked for this). Rows with no price, no 2-letter COO, or a unit that isn't 2 letters are left out and listed in `template_skipped.tsv`. Settings are at the top of the script. **Only items on the LCI cost list are quoted.** Items priced from anything else are left out and listed in template_skipped.tsv (the user asked for this; `lci_only => 0` instead includes them, highlighted yellow).

`price_from_list.sh` writes `matches.tsv` and a priced `results.tsv` for every match. Manufacturer defaults to the agency (NIB or SourceAmerica), part number defaults to the NSN, and COO defaults to USA. Rows in `research.tsv` (nsn-now findings, same columns as results.tsv) override those defaults. Unit mismatches the script can't safely convert go to "needs review". Then use the browser steps below only for the follow-up work: SourceAmerica items (the real producer comes from nsn-now), brand-name items whose COO may not be USA, and unit conversions. Record those findings in `research.tsv` and rerun both scripts.

Use the step-by-step research below when there's no price list, or for NSNs that aren't on it.

## 1. Find the AbilityOne items

Input is normally the newest `InstaQuote_Demands*.csv` in `~/Downloads`; ask if there's more than one candidate. Keep all working files in a folder named for the run, e.g. `~/Downloads/instaquote-work/`, so a run can be resumed.

```bash
~/.claude/skills/abilityone-instaquote/scripts/match_abilityone.sh ~/Downloads/InstaQuote_Demands.csv ~/Downloads/instaquote-work
```

This downloads the official AbilityOne Products List from plims.abilityone.gov (cached for 7 days) and writes `matches.tsv`: one row per AbilityOne demand, highest Total Sales first, with UoM, last price paid, demand quantities and the AbilityOne name/description. Tell the user how many matched.

Work through `matches.tsv` from the top, because the highest-sales items matter most. With ~600 items this takes many sessions, so process a batch (25 by default, or what the user asks for), save progress, and report.

## 2. Find the real part number on nsn-now.com

Use the built-in browser pane, where the user is logged in to nsn-now. You can't complete its Cloudflare "verify you are human" check or log in for the user. If either appears, stop and ask them to do it in the browser pane, at https://www.nsn-now.com/login.aspx. Sessions time out after 30 idle minutes.

For each NSN:
1. Go to `https://www.nsn-now.com/search/search.aspx`, enter the 13-digit NSN in the **NSN/NIIN** box, and click **Search**. Element refs on this page shift between loads. Setting the field with JavaScript is reliable: `document.getElementById('ctl00_BodyContent_tboxNSN').value = '<NSN>'`, then click the input whose value is "Search".
2. The result opens on the **Summary** page, which already has everything you need. Read it as page text rather than clicking tabs: the header row (description, Proc. Price, Management Price), the **Manufacturers** table, the "U/I CONTAINS" phrase (e.g. BX = 125 EA) and the **Procurement** history (recent government award prices and contracts).
3. Pick the real part number:
   - Use rows that name an actual company. Skip specification references such as ASTM, A-A-xxxx, PPP-…, MIL-…, or "Federal specifications promulgated by GSA". Those are standards, not parts you can buy.
   - Skip rows whose Item Status says Superseded, Obsolete, Cancelled or Discontinued.
   - If several companies qualify, prefer the one whose part you can actually price in step 3. For AbilityOne items, that's often the nonprofit producer or the SKILCRAFT/AbilityOne brand number.
   - Record the part number, manufacturer name and CAGE.
4. Note the **Proc. Price** and **Management Price** in the header, and the award prices in the Procurement history. They're a sanity check for the price you find next.
5. If no current manufacturer is listed (only specs or obsolete parts), use the SKILCRAFT/AbilityOne item number from the supplier listing as the part number. Leave CAGE blank and say so in Notes. Don't invent a CAGE.

Go at a normal browsing pace, one NSN at a time. This is the user's paid account, and hammering it risks a block. For big batches, the user can try nsn-now's **Multi NSN/NIIN** search or **Batch Export** to pull many at once; offer that if they want speed.

## 3. Find the cheapest reliable source

Search by part number, NSN and AbilityOne name. Only these count as reliable sources (the user's rules):
- **AbilityOne authorized distributors**. The current list is at https://plims.abilityone.gov/reports/ under "Distributors Reports".
- **The manufacturer directly**, which for AbilityOne items is usually the nonprofit agency (NIB or SourceAmerica affiliate).
- **Established NSN or government-supply dealers**, and GSA Advantage as a price reference.
- **Authorized commercial distributors** with real stock and pricing.

Leave out eBay, Amazon or Walmart third-party sellers, and unknown brokers, even when they're cheaper. A price you can't trust is worse than no price.

Watch the unit of measure. The demand UoM (EA, BX, PK, DZ, RL…) is what you quote, so convert supplier prices to that unit. A box of 12 at $24 is $24 for a BX demand and $2 for an EA demand. Record the package quantity the supplier sells in.

Take the country of origin from the supplier's listing. If the listing doesn't say, write "USA" only when it's an AbilityOne/SKILCRAFT product (those are US-made by law), and mention that in Notes.

Many AbilityOne distributors show a "Government price" and say they sell only to federal customers. Record that price, but add "federal customers only" to Notes, because the user may not be able to buy at that price.

Check competitiveness: if cost × 1.20 is above the demand's Last Price Paid, note "Quote $X is above last price paid $Y" so the user can decide whether to cut the markup or skip the item. This was common in testing, since AbilityOne retail prices often exceed what GSA pays.

If no reliable source has a price, leave the cost blank. The row then goes to "needs review" instead of being guessed. Compare against Last Price Paid and the nsn-now prices too. If your cost is wildly off, such as 10× higher, recheck the UoM before accepting it.

## 4. Record results and build the upload file

Append one line per researched NSN to `results.tsv` in the work folder. The file is tab-separated with this header (create it if it doesn't exist):

```
NSN	Description	UoM	CAGE	Part number	Manufacturer	Supplier cost	Package qty	MOT qty	COO	Supplier	Supplier URL	Notes
```

- **Description:** a short, clear item description. The AbilityOne name is a good base. Keep it under ~150 characters.
- **Supplier cost:** the per-UoM cost you found, number only, with no markup. The script adds the markup.
- **MOT qty:** the supplier's minimum order in demand units. Use 1 if there's none.
- **Notes:** anything the user should check, e.g. "UoM converted from BX/12", "COO assumed USA (AbilityOne)", "only one source found".

Write each line as soon as an NSN is done, so a stopped run loses nothing. When resuming, skip NSNs already in `results.tsv`.

Then build the files:

```bash
~/.claude/skills/abilityone-instaquote/scripts/build_upload.sh ~/Downloads/instaquote-work/results.tsv ~/Downloads
```

This writes two files to Downloads:
- `quote_upload_abilityone_<date>.csv`: the user's 20-column upload format (NSN, Unit of Issue, Package Quantity, Unit Price, OM or MAS, DARO, MOT in $, valid-to date, Manufacturer, Part Number, COO, Quote Date, Vendor Name, Contract Number, FOB, BNOE, the three Brand Name or Equal questions, LPP). The company defaults are set at the top of the script: OM, DARO 30, valid for 30 days, 20% markup. MOT in $ is the supplier's minimum quantity × unit price. LPP and BNOE come from the demand file (BNOE = the demand's "accepting equal" flag). When BNOE is Y, the agent answers "quoting the Brand Name part" with Y, since it quotes the AbilityOne item itself. "Substitute found acceptable" is left blank.
- `quote_review_abilityone_<date>.csv`: every item with supplier, link, cost and quote price, plus the ones that need review. This is what the user checks and buys from.

**Vendor Name** and **FOB** stay blank until the user gives you the values. Then set `VENDOR_NAME` and `FOB` at the top of `build_upload.sh`.

Warn the user not to open the upload CSV in Excel and save it. Excel turns 13-digit NSNs into scientific notation (7.49002E+12) and saving writes that back, which corrupts the NSNs.

Hazmat defaults to "No" per the user. If nsn-now or a supplier marks an item as hazardous (SDS required, flammable, aerosol, etc.), say so in Notes so the user can change that row.

## 5. Report and save

Tell the user how many items were quoted and how many need review, and give the file paths. Also list the top few quotes as a small table: NSN, item, part number, supplier, cost, quote price.

If the Microsoft 365 connector is available, offer to upload both CSVs to their OneDrive Documents folder.

Never submit anything to InstaQuote, buy from a supplier, or contact a vendor. The user reviews the files and uploads them.
