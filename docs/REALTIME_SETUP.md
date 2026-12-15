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

Order creation records payment as pending. Staff can record cash, UPI or card after collection. No gateway keys, online capture, or gateway callbacks are configured.

## Deployment

`.github/workflows/pages.yml` publishes the repository root to GitHub Pages after a push to `main`. The custom domain is intentionally deferred until it is purchased.
