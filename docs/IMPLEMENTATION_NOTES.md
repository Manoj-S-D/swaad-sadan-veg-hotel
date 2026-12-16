# Swaad Sadan Veg Hotel

The live GitHub Pages site connects to the Swaad Sadan Supabase project for customer ordering and restaurant operations.

## Included

- Customer registration, sign-in and password recovery; menu, cart, dine-in, takeaway and delivery orders.
- Live order tracking and customer/staff chat.
- Catering enquiries and quotations; meal plan requests and active subscriptions.
- Staff queues for owner, manager, cashier, packing, kitchen, inventory, catering and delivery roles.
- Menu management, inventory adjustments and kitchen stock requests.
- Expenses, payroll records and date range reports.
- Supabase RLS, database-calculated order totals, secure workflow functions and staff administration Edge Function.

## Live setup

- Supabase project: `rwobtvjbovznpiujarfk` (active).
- GitHub Pages: `https://manoj-s-d.github.io/swaad-sadan-veg-hotel/` (deploys from `main`).
- The project uses the browser-safe publishable key only. The service role key is held by the Edge Function runtime.
- Razorpay Standard Checkout supports customer order, catering balance and subscription quote payments. Server-created orders, signature verification, captured-payment lookup and webhook reconciliation update sales only after a confirmed capture.
- Manual cash, UPI and card recording remains available to staff. Gateway credentials are never stored in the browser.
- Add the hotel's real menu and prices after deployment. The menu begins empty to avoid publishing invented prices.
- A custom domain can be added after purchase.

See [docs/IMPLEMENTATION_NOTES.md](docs/IMPLEMENTATION_NOTES.md) and [docs/REALTIME_SETUP.md](docs/REALTIME_SETUP.md) for setup notes.
