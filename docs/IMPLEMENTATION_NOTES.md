# Swaad Sadan operations application

This deliverable contains the restaurant dashboard preview, a customer ordering portal, a sign-in/registration/password reset page, and a Supabase schema for the complete role-based system.

## Included workflows

- Customer accounts, sign-in, sign-up, password recovery, live menu, cart, delivery/pickup/dine-in orders, status tracking, subscription enquiry and catering quote requests.
- Owner and manager oversight, order management, catering, inventory, kitchen requests, expenses, salary records and date-range reporting views in the operations dashboard.
- Staff roles for cashier, packing, kitchen, inventory and delivery. `staff.html` is intended to use authenticated role membership and row-level security.
- Supabase row-level security and server-side order pricing / status transition functions in `schema.sql`.

## Before production use

The connected Supabase project (`swaad-sadan-hotel`, ref `rwobtvjbovznpiujarfk`) currently reports **INACTIVE**. Its database cannot be inspected or queried. I did not restore it because that can incur project usage charges and the required cost approval is not present. Therefore, migrations and live login/payment flows could not be deployed or verified against that database.

The SQL file is a fresh-install schema, not an incremental migration for an existing database. Do not apply it over the older tables without first preparing a reviewed migration. Create/restore an active project, inspect its current schema, prepare and apply an incremental migration, configure Auth email/phone providers, and add an owner membership before connecting the live portal. The existing GitHub Pages repository uses the publishable key only; no service-role secret is placed in the browser.

The current dashboard at `index.html` is a presentation prototype and its actions are simulated. The customer portal and sign-in page use the Supabase client and require the schema and active project. Payment capture is intentionally not enabled: provider secrets, signed server callbacks, refunds and reconciliation need a server-side payment integration.

For safer public deployment, host these pages on the configured GitHub Pages domain, add that exact domain to Supabase Auth redirect allowlists, enable email confirmation, use strong password and rate-limit settings, restrict anonymous signups to customers, and invite staff accounts through trusted server-side administration. Configure backups, monitoring and retention before storing real payroll or customer data.
