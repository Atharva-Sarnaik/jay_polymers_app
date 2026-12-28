# Jay Polymers — Admin & Accountant Self-Service Guide

Use the [installation and rollout runbook](PHASE_10.md) and [operations recovery guide](PHASE_9.md). Keep live posting disabled until the staging checks and accounting approval are recorded.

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

## 4. Billing precautions

If the application is live, designate one authorized billing operator. Check the environment label, company and open financial period with the accountant. Confirm the actual Tally voucher and party before retrying a timeout. Hold uncertain transactions and continue with drafts and verified reprints only. Keep all offline data, including work on older installs.

Pause scheduled payment updates, manual **Sync Payments**, destructive imports, auto-matching and bulk pushes until reviewed. A missing bill or a successful connection message cannot prove payment or company identity. The existing buttons are still present. These precautions require operational confirmation.

Use the [isolated test company checklist](PHASE_0.md#tally-rehearsal) for rehearsals. Use the [developer setup](README.md#running-the-app) for builds. Review open cases under Operations Overview before resuming billing.
