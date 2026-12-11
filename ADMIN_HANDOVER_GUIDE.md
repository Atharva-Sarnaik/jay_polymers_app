# Jay Polymers — Admin & Accountant Self-Service Guide

Everything in the Jay Polymers app is configurable directly from the **Admin** and **Accountant** workspaces without needing developer assistance.

---

## 1. Business & Workflow Settings (`Settings`)

Open **Settings** from the left sidebar (`/admin/settings` or `/accountant/settings`):

1. **Company & GST Profile**
   - Update **Company / Legal Name**, **Seller GSTIN**, **Seller Address**, **Phone**, **Email**, **Invoice Prefix** (e.g. `JP`), and **Invoice Footer Terms**.
   - These values automatically appear on generated PDF invoices and Tally voucher exports.
2. **Tax & Pricing Rules**
   - **Default GST Rate (%)**: Fallback GST rate if a variant does not specify one.
   - **Max Accountant Extra Disc (%)**: Caps the maximum additional discount an Accountant can apply to an order.
   - **Round Off Invoice Totals**: Rounds grand totals to the nearest ₹1.
   - **Allow Discount Stacking**: Choose whether flat order-level discounts stack with per-line additional discounts or replace them.
3. **Order & Portal Workflow**
   - **Require Warehouse Chit Before Invoice**: If disabled, Accountants can skip chit generation and move straight to Discount / Invoice.
   - **Enforce Customer Credit Limit on Checkout**: Blocks online checkout when a customer's unpaid balance + new order exceeds their configured **Credit Limit (₹)**.
   - **Enable Customer Self-Service Ordering**: Temporarily pause or enable direct customer portal orders.

---

## 2. Bulk Discount, GST Slab & HSN Manager

From **Settings → Bulk Discount, GST & HSN Manager**:

1. Select **Brand**, **Series**, and/or **Category** (`All`, `Pipes`, `Fittings`).
2. Check **Matching Active SKUs** count.
3. Apply either:
   - **Bulk Standard Discount %** (automatically records an entry in `discount_rate_history` for every matching SKU), or
   - **Bulk GST Slab (0%, 5%, 12%, 18%, 28%) & HSN Code**.

---

## 3. Team, Customers & Credit Limits

- **Team (`/admin/team`)**:
  - Approve pending staff signups under **Pending Requests**.
  - On any active staff card, click the `⋮` menu to **Set Role** (`Sales Rep`, `Accountant`, `Admin`) or **Deactivate Account**.
- **Customers (`/admin/customers`)**:
  - Edit any customer to set their **GSTIN**, **Address**, and **Credit Limit (₹)**.
  - Click the **Assign Sales Rep** icon to link or unlink Sales Representatives.

---

## 4. TallyPrime Single-Invoice Integration (`Tally`)

1. In TallyPrime: **F1 (Help) → Settings → Connectivity → Client/Server Configuration → Port `9000`**.
2. Open **Tally** (`/admin/tally-settings` or `/accountant/tally-settings`):
   - Keep **Single-Invoice Tally Mode** enabled so only **one** official GST invoice is created (in Tally) and synced back to the app.
   - Click **Test Connection** and **Verify / Create System Ledgers**.
3. Open **Master Data Sync**:
   - Run **Auto-Match** and **Push Unmapped to Tally** for Customers and Variants.
   - Click **Sync Stock Qty** to pull closing stock quantities from Tally into the app.
   - Click **Sync Payments** (or in **Overview**) to update `PAID` / `PARTIAL` status from Tally's `Bills Receivable`.

---

## 5. Deployment & Test Commands (For Technical Rollout)

```powershell
# 1. Apply all database migrations (001 through 011)
supabase db push

# 2. Run static analysis and all unit tests
cd jay_polymers_app
flutter pub get
flutter analyze
flutter test
```
