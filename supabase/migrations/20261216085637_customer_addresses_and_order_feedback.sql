-- Customer-owned delivery locations and order feedback.
create table if not exists public.customer_addresses (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles(id) on delete cascade,
  label text not null default 'Home' check (char_length(trim(label)) between 1 and 60),
  address_line text not null check (char_length(trim(address_line)) between 8 and 500),
  instructions text check (instructions is null or char_length(instructions) <= 300),
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.customer_addresses enable row level security;
revoke all privileges on table public.customer_addresses from public, anon, authenticated;
grant select, insert, update, delete on table public.customer_addresses to authenticated;
drop policy if exists customer_addresses_select_own on public.customer_addresses;
create policy customer_addresses_select_own on public.customer_addresses
  for select to authenticated using (customer_id = (select auth.uid()));
drop policy if exists customer_addresses_insert_own on public.customer_addresses;
create policy customer_addresses_insert_own on public.customer_addresses
  for insert to authenticated with check (customer_id = (select auth.uid()));
drop policy if exists customer_addresses_update_own on public.customer_addresses;
create policy customer_addresses_update_own on public.customer_addresses
  for update to authenticated using (customer_id = (select auth.uid()))
  with check (customer_id = (select auth.uid()));
drop policy if exists customer_addresses_delete_own on public.customer_addresses;
create policy customer_addresses_delete_own on public.customer_addresses
  for delete to authenticated using (customer_id = (select auth.uid()));

create table if not exists public.order_feedback (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders(id) on delete cascade,
  customer_id uuid not null references public.profiles(id) on delete cascade,
  rating smallint not null check (rating between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.order_feedback enable row level security;
revoke all privileges on table public.order_feedback from public, anon, authenticated;
grant select, insert, update on table public.order_feedback to authenticated;
drop policy if exists order_feedback_read_visible_order on public.order_feedback;
create policy order_feedback_read_visible_order on public.order_feedback
  for select to authenticated using (
    customer_id = (select auth.uid())
    or private.has_staff_role(ARRAY['owner'::text,'manager'::text,'cashier'::text,'packing'::text,'kitchen'::text])
    or private.is_assigned_delivery(order_id)
  );
drop policy if exists order_feedback_insert_completed_own on public.order_feedback;
create policy order_feedback_insert_completed_own on public.order_feedback
  for insert to authenticated with check (
    customer_id = (select auth.uid())
    and exists (
      select 1 from public.orders o
      where o.id = order_feedback.order_id
        and o.customer_id = (select auth.uid())
        and o.status = 'COMPLETED'
    )
  );
drop policy if exists order_feedback_update_completed_own on public.order_feedback;
create policy order_feedback_update_completed_own on public.order_feedback
  for update to authenticated using (
    customer_id = (select auth.uid())
    and exists (
      select 1 from public.orders o
      where o.id = order_feedback.order_id
        and o.customer_id = (select auth.uid())
        and o.status = 'COMPLETED'
    )
  ) with check (
    customer_id = (select auth.uid())
    and exists (
      select 1 from public.orders o
      where o.id = order_feedback.order_id
        and o.customer_id = (select auth.uid())
        and o.status = 'COMPLETED'
    )
  );
do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='customer_addresses') then
    execute 'alter publication supabase_realtime add table public.customer_addresses';
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='order_feedback') then
    execute 'alter publication supabase_realtime add table public.order_feedback';
  end if;
end $$;