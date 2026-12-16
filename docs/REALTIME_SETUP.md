# Supabase-backed workflows

The GitHub Pages frontend talks to Supabase using the publishable key in `assets/supabase.js`. Database row-level security limits each authenticated role, while order totals, staff transitions, manual payment recording, inventory ledger updates and staff administration run through trusted database functions or the Edge Function.

The current production project is `rwobtvjbovznpiujarfk`. Its incremental schema migrations live in `supabase/migrations/`; they follow the existing base migrations and are not a fresh-install schema. All 27 public tables currently have RLS enabled.

## Auth and access

- Customer accounts use email and password. Email confirmation and password recovery are enabled.
- The GitHub Pages URL and redirect path are configured in Supabase Auth.
- The owner claims the owner role once using the verified business email. Staff accounts are invited by the owner via `admin-users` and cannot self-assign roles.
- Phone OTP is disabled in the Supabase project. Customers provide a contact number at checkout; staff phone verification is not a prerequisite for email/password sign-in.
- Enable leaked-password protection when the project plan supports it. The current project plan does not expose that control.

## Payment behavior

Customer checkout can use Razorpay Standard Checkout for online orders, catering quotes and subscription quotes. The payment Edge Function creates Razorpay orders from server-verified database totals, validates the checkout signature and confirms capture with Razorpay before recording sales. A signed webhook reconciles `payment.captured` events. The client never receives the key secret.

To enable payments, add these Supabase Edge Function secrets in the project dashboard: `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, and `RAZORPAY_WEBHOOK_SECRET`. Use Razorpay **Test Mode** keys first. Configure the Razorpay webhook URL as `https://rwobtvjbovznpiujarfk.supabase.co/functions/v1/razorpay-webhook` and subscribe to `payment.captured`; use a long random webhook secret and store the same value in `RAZORPAY_WEBHOOK_SECRET`. Customers can choose pay at pickup/delivery if the gateway is not configured. Never put the key secret or webhook secret in GitHub or frontend files.

## Deployment

`.github/workflows/pages.yml` publishes the repository root to GitHub Pages after a push to `main`. The custom domain is intentionally deferred until it is purchased.
