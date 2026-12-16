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
- Customer checkout supports Razorpay online payment for food orders, catering balances and subscription quotes. Customers can also pay at pickup or delivery, and staff can still record cash, UPI or card receipts.
- Razorpay credentials stay in Supabase Edge Function secrets. See `docs/REALTIME_SETUP.md` for test-mode setup and the webhook URL.
- Add the hotel's real menu and prices after deployment. The menu begins empty to avoid publishing invented prices.
- A custom domain can be added after purchase.

See [docs/IMPLEMENTATION_NOTES.md](docs/IMPLEMENTATION_NOTES.md) and [docs/REALTIME_SETUP.md](docs/REALTIME_SETUP.md) for setup notes.
