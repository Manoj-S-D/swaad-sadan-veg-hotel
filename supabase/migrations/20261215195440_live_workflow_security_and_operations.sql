-- Incremental hardening and restaurant workflows for the existing Swaad Sadan DB.
-- Non-destructive: preserves existing tables and rows. Apply once via Supabase migration.

-- Add the staff roles needed by packing and delivery; preserve every existing role.
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role = any (array['owner','manager','cashier','packing','kitchen','inventory','catering','delivery','customer']::text[]));

-- Prevent users from granting themselves privileges through their own profile row.
drop policy if exists profiles_self_update on public.profiles;
create policy profiles_self_update on public.profiles for update to authenticated
  using (id=(select auth.uid())) with check (id=(select auth.uid()));
revoke update on public.profiles from public, anon, authenticated;
grant update (full_name,phone) on public.profiles to authenticated;

-- The first verified account matching the owner contact may claim the one-time owner role.
create or replace function public.claim_owner_once()
returns boolean language plpgsql security definer set search_path = '' as $$
declare caller uuid := (select auth.uid()); claimed boolean := false;
begin
  if caller is null then raise exception 'Sign in required'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('swaad-sadan:owner-bootstrap')::bigint);
  if exists(select 1 from public.profiles where role <> 'customer' and active) then return false; end if;
  if not exists(select 1 from auth.users u where u.id=caller and (
    (lower(coalesce(u.email,''))='manojsdmanu365@gmail.com' and u.email_confirmed_at is not null)
    or (right(regexp_replace(coalesce(u.phone,''),'[^0-9]','','g'),10)='6362131603' and u.phone_confirmed_at is not null)
  )) then raise exception 'Use the verified business owner account'; end if;
  update public.profiles set role='owner',active=true,updated_at=now() where id=caller;
  claimed := found;
  if not claimed then raise exception 'Customer profile not found'; end if;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details)
    values(caller,'OWNER_BOOTSTRAP','profile',caller,'{}'::jsonb);
  return claimed;
end $$;
revoke all on function public.claim_owner_once() from public, anon;
grant execute on function public.claim_owner_once() to authenticated;
revoke all on function private.bootstrap_owner() from public, anon, authenticated;

-- Trusted role checks for RLS. Authorization comes only from the protected profiles table.
create or replace function private.has_staff_role(allowed text[])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.active and p.role=any(allowed));
$$;
grant execute on function private.has_staff_role(text[]) to authenticated;
create or replace function private.is_assigned_delivery(target_order uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  return exists(select 1 from public.delivery_assignments d where d.order_id=target_order and d.partner_id=(select auth.uid()));
end
$$;
grant execute on function private.is_assigned_delivery(uuid) to authenticated;

-- Supporting data for the live workflows.
alter table public.orders add column if not exists delivery_address text;
alter table public.orders add column if not exists delivery_instructions text;
alter table public.orders add column if not exists delivery_fee numeric(10,2) not null default 0 check(delivery_fee>=0);
alter table public.orders drop constraint if exists orders_status_check;
alter table public.orders add constraint orders_status_check
  check(status=any(array['NEW','ACCEPTED','PREPARING','READY','OUT_FOR_DELIVERY','COMPLETED','CANCELLED']::text[]));

create table if not exists public.delivery_assignments (
  order_id uuid primary key references public.orders(id) on delete cascade,
  partner_id uuid not null references public.profiles(id) on delete restrict,
  assigned_by uuid references public.profiles(id) on delete set null,
  assigned_at timestamptz not null default now(), picked_up_at timestamptz, delivered_at timestamptz,
  status text not null default 'ASSIGNED' check(status in ('ASSIGNED','PICKED_UP','DELIVERED')),
  notes text
);
create index if not exists delivery_assignments_partner_idx on public.delivery_assignments(partner_id,status);

create table if not exists public.order_messages (
  id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check(length(trim(body)) between 1 and 2000), created_at timestamptz not null default now()
);
create index if not exists order_messages_order_created_idx on public.order_messages(order_id,created_at);

create table if not exists public.kitchen_requests (
  id uuid primary key default gen_random_uuid(), requested_by uuid not null references public.profiles(id) on delete restrict,
  ingredient text not null, quantity numeric(12,3) not null check(quantity>0), unit text not null,
  note text, status text not null default 'PENDING' check(status in ('PENDING','APPROVED','REJECTED','FULFILLED')),
  created_at timestamptz not null default now(), reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz
);

create table if not exists public.subscription_requests (
  id uuid primary key default gen_random_uuid(), customer_id uuid not null references public.profiles(id) on delete cascade,
  plan_name text not null, preferences text, delivery_address text, preferred_schedule text,
  status text not null default 'NEW' check(status in ('NEW','CONTACTED','QUOTED','ACCEPTED','DECLINED')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.meal_subscriptions (
  id uuid primary key default gen_random_uuid(), customer_id uuid not null references public.profiles(id) on delete cascade,
  plan_name text not null, meal_details text, price numeric(10,2) not null check(price>0),
  starts_on date not null, ends_on date, delivery_address text not null, schedule text not null,
  status text not null default 'ACTIVE' check(status in ('ACTIVE','PAUSED','CANCELLED','EXPIRED')),
  next_renewal date, created_at timestamptz not null default now()
);
create table if not exists public.salary_records (
  id uuid primary key default gen_random_uuid(), staff_id uuid not null references public.profiles(id) on delete restrict,
  period_month date not null, amount numeric(12,2) not null check(amount>0), status text not null default 'DUE' check(status in ('DUE','PAID')),
  paid_on date, reference text, notes text, created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(), unique(staff_id,period_month)
);

alter table public.delivery_assignments enable row level security;
alter table public.order_messages enable row level security;
alter table public.kitchen_requests enable row level security;
alter table public.subscription_requests enable row level security;
alter table public.meal_subscriptions enable row level security;
alter table public.salary_records enable row level security;

-- A verified customer submits item IDs and quantities only. Prices and totals are read from the DB.
create or replace function public.create_customer_order(
  p_order_mode text, p_items jsonb, p_notes text default null, p_table_number text default null,
  p_delivery_address text default null, p_delivery_instructions text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := (select auth.uid()); profile public.profiles; order_row public.orders;
  item jsonb; menu_row public.menu_items; qty integer; subtotal numeric(10,2):=0;
  order_no text; item_count integer:=0; customer_phone text;
begin
  if caller is null then raise exception 'Sign in required'; end if;
  select * into profile from public.profiles where id=caller and active;
  if not found then raise exception 'Active profile required'; end if;
  customer_phone := coalesce(nullif(profile.phone,''),(select u.phone from auth.users u where u.id=caller));
  if length(trim(coalesce(customer_phone,''))) < 8 then raise exception 'Add a valid phone number to your account'; end if;
  if p_order_mode not in ('DINE_IN','TAKEAWAY','DELIVERY') then raise exception 'Invalid order type'; end if;
  if p_order_mode='DELIVERY' and length(trim(coalesce(p_delivery_address,'')))<5 then raise exception 'Delivery address required'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 40 then raise exception 'Invalid order items'; end if;
  if p_order_mode='DINE_IN' and nullif(trim(coalesce(p_table_number,'')),'') is not null and not exists(
    select 1 from public.restaurant_tables t where t.table_number=trim(p_table_number) and t.active and t.status='AVAILABLE'
  ) then raise exception 'Selected table is unavailable'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    qty := (item->>'quantity')::integer;
    if qty not between 1 and 100 then raise exception 'Invalid item quantity'; end if;
    select * into menu_row from public.menu_items m where m.id=(item->>'menu_item_id')::uuid and m.available;
    if not found then raise exception 'A selected item is unavailable'; end if;
    subtotal := subtotal + menu_row.price*qty;
    item_count := item_count+1;
  end loop;
  order_no := 'SS-'||to_char(clock_timestamp() at time zone 'Asia/Kolkata','YYMMDDHH24MISS')||'-'||upper(substr(md5(random()::text||clock_timestamp()::text),1,6));
  insert into public.orders(order_number,customer_id,customer_name,phone,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,notes,delivery_address,delivery_instructions,delivery_fee)
  values(order_no,caller,coalesce(nullif(trim(profile.full_name),''),'Customer'),customer_phone,p_order_mode,nullif(trim(coalesce(p_table_number,'')),''),'NEW','PENDING','PENDING',subtotal,0,0,subtotal,nullif(trim(coalesce(p_notes,'')),''),nullif(trim(coalesce(p_delivery_address,'')),''),nullif(trim(coalesce(p_delivery_instructions,'')),''),0)
  returning * into order_row;
  for item in select value from jsonb_array_elements(p_items) loop
    select * into menu_row from public.menu_items m where m.id=(item->>'menu_item_id')::uuid and m.available;
    insert into public.order_items(order_id,menu_item_id,item_name,quantity,unit_price)
      values(order_row.id,menu_row.id,menu_row.name,(item->>'quantity')::integer,menu_row.price);
  end loop;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details)
    values(caller,'ORDER_CREATED','order',order_row.id,jsonb_build_object('order_number',order_row.order_number,'items',item_count));
  return jsonb_build_object('id',order_row.id,'order_number',order_row.order_number,'order_mode',order_row.order_mode,'status',order_row.status,'total',order_row.total,'payment_status',order_row.payment_status);
end $$;
revoke all on function public.create_customer_order(text,jsonb,text,text,text,text) from public,anon;
grant execute on function public.create_customer_order(text,jsonb,text,text,text,text) to authenticated;

-- Staff status changes are role-checked and sequential. Keep the security-definer helper private.
create or replace function private.advance_order(p_order uuid,p_status text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare old_status text; staff_role_value text; order_mode text;
begin
  if (select auth.uid()) is null then raise exception 'Sign in required'; end if;
  staff_role_value := private.staff_role();
  select o.status,o.order_mode into old_status,order_mode from public.orders o where o.id=p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if not exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.active and p.role<>'customer') then raise exception 'Staff access required'; end if;
  if p_status not in ('ACCEPTED','PREPARING','READY','OUT_FOR_DELIVERY','COMPLETED','CANCELLED') then raise exception 'Invalid status'; end if;
  if not (
    (old_status='NEW' and p_status='ACCEPTED' and staff_role_value in ('owner','manager','cashier','packing')) or
    (old_status='ACCEPTED' and p_status='PREPARING' and staff_role_value in ('owner','manager','packing','kitchen')) or
    (old_status='PREPARING' and p_status='READY' and staff_role_value in ('owner','manager','packing','kitchen')) or
    (old_status='READY' and p_status='OUT_FOR_DELIVERY' and order_mode='DELIVERY' and staff_role_value in ('owner','manager','packing')) or
    (old_status='READY' and p_status='COMPLETED' and order_mode<>'DELIVERY' and staff_role_value in ('owner','manager','cashier','packing')) or
    (old_status='OUT_FOR_DELIVERY' and p_status='COMPLETED' and staff_role_value in ('owner','manager')) or
    (old_status='OUT_FOR_DELIVERY' and p_status='COMPLETED' and staff_role_value='delivery' and private.is_assigned_delivery(p_order)) or
    (old_status in ('NEW','ACCEPTED','PREPARING') and p_status='CANCELLED' and staff_role_value in ('owner','manager','cashier'))
  ) then raise exception 'This status change is not permitted for your role'; end if;
  if p_status='OUT_FOR_DELIVERY' and not exists(select 1 from public.delivery_assignments d where d.order_id=p_order) then
    raise exception 'Assign a delivery partner before dispatch';
  end if;
  update public.orders set status=p_status,updated_at=now() where id=p_order;
  if p_status='OUT_FOR_DELIVERY' then update public.delivery_assignments set status='PICKED_UP',picked_up_at=coalesce(picked_up_at,now()) where order_id=p_order; end if;
  if p_status='COMPLETED' and order_mode='DELIVERY' then update public.delivery_assignments set status='DELIVERED',delivered_at=now() where order_id=p_order; end if;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details)
    values((select auth.uid()),'ORDER_STATUS','order',p_order,jsonb_build_object('from',old_status,'to',p_status));
  return true;
end $$;
revoke all on function private.advance_order(uuid,text) from public,anon,authenticated;
create or replace function public.staff_advance_order(p_order uuid,p_status text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin return private.advance_order(p_order,p_status); end $$;
revoke all on function public.staff_advance_order(uuid,text) from public,anon;
grant execute on function public.staff_advance_order(uuid,text) to authenticated;
revoke all on function private.process_order_payment(uuid,numeric,text,text) from public,anon,authenticated;

create or replace function public.assign_delivery_partner(p_order uuid,p_partner uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not private.has_staff_role(array['owner','manager','packing']) then raise exception 'Owner, manager or packing access required'; end if;
  if not exists(select 1 from public.orders o where o.id=p_order and o.order_mode='DELIVERY' and o.status in ('ACCEPTED','PREPARING','READY')) then raise exception 'Order is not ready for delivery assignment'; end if;
  if not exists(select 1 from public.profiles p where p.id=p_partner and p.role='delivery' and p.active) then raise exception 'Active delivery account required'; end if;
  insert into public.delivery_assignments(order_id,partner_id,assigned_by,status) values(p_order,p_partner,(select auth.uid()),'ASSIGNED')
  on conflict(order_id) do update set partner_id=excluded.partner_id,assigned_by=excluded.assigned_by,assigned_at=now(),status='ASSIGNED',picked_up_at=null,delivered_at=null;
  return true;
end $$;
revoke all on function public.assign_delivery_partner(uuid,uuid) from public,anon;
grant execute on function public.assign_delivery_partner(uuid,uuid) to authenticated;

create or replace function public.get_order_contact(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare o public.orders;
begin
  select * into o from public.orders where id=p_order;
  if not found then raise exception 'Order not found'; end if;
  if not (o.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing']) or private.is_assigned_delivery(p_order)) then raise exception 'Not authorized'; end if;
  return jsonb_build_object('name',o.customer_name,'phone',o.phone,'address',o.delivery_address,'instructions',o.delivery_instructions,'table_number',o.table_number);
end $$;
revoke all on function public.get_order_contact(uuid) from public,anon;
grant execute on function public.get_order_contact(uuid) to authenticated;

-- Replace overly broad legacy write policies. Orders and line items are mutated only by RPCs.
drop policy if exists orders_customer_insert on public.orders;
drop policy if exists orders_staff_insert on public.orders;
drop policy if exists orders_staff_update on public.orders;
drop policy if exists orders_customer_select on public.orders;
create policy orders_select on public.orders for select to authenticated using(
  customer_id=(select auth.uid())
  or private.has_staff_role(array['owner','manager','cashier','packing','kitchen','catering'])
  or private.is_assigned_delivery(id)
);
revoke insert,update,delete on public.orders from public,anon,authenticated;
grant select(id,order_number,customer_id,customer_name,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,notes,delivery_fee,created_at,updated_at) on public.orders to authenticated;
revoke select on public.orders from anon;
drop policy if exists order_items_insert on public.order_items;
drop policy if exists order_items_staff_write on public.order_items;
drop policy if exists order_items_customer_select on public.order_items;
create policy order_items_select on public.order_items for select to authenticated using(
  exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing','kitchen','catering']) or private.is_assigned_delivery(o.id)
  ))
);
revoke insert,update,delete on public.order_items from public,anon,authenticated;
grant select on public.order_items to authenticated;

-- Staff see only their assigned delivery jobs; owner/manager/packing assign them.
create policy delivery_assignment_read on public.delivery_assignments for select to authenticated using(
  partner_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','packing'])
);
create policy delivery_assignment_manage on public.delivery_assignments for all to authenticated
using(private.has_staff_role(array['owner','manager','packing']))
with check(private.has_staff_role(array['owner','manager','packing']));
revoke insert,update,delete on public.delivery_assignments from public,anon,authenticated;
grant select on public.delivery_assignments to authenticated;

create policy order_messages_read on public.order_messages for select to authenticated using(
  exists(select 1 from public.orders o where o.id=order_id and (o.customer_id=(select auth.uid())
    or private.has_staff_role(array['owner','manager','cashier','packing','kitchen','catering']) or private.is_assigned_delivery(o.id)))
);
create policy order_messages_send on public.order_messages for insert to authenticated with check(
  sender_id=(select auth.uid()) and exists(select 1 from public.orders o where o.id=order_id and (o.customer_id=(select auth.uid())
    or private.has_staff_role(array['owner','manager','cashier','packing','kitchen','catering']) or private.is_assigned_delivery(o.id)))
);
grant select,insert on public.order_messages to authenticated;
revoke update,delete on public.order_messages from public,anon,authenticated;

create policy kitchen_requests_read on public.kitchen_requests for select to authenticated using(
  requested_by=(select auth.uid()) or private.has_staff_role(array['owner','manager','inventory'])
);
create policy kitchen_requests_insert on public.kitchen_requests for insert to authenticated with check(
  requested_by=(select auth.uid()) and private.has_staff_role(array['owner','manager','kitchen'])
);
create policy kitchen_requests_review on public.kitchen_requests for update to authenticated
using(private.has_staff_role(array['owner','manager','inventory'])) with check(private.has_staff_role(array['owner','manager','inventory']));
grant select,insert,update on public.kitchen_requests to authenticated;

create policy subscription_request_customer_read on public.subscription_requests for select to authenticated using(customer_id=(select auth.uid()));
create policy subscription_request_customer_insert on public.subscription_requests for insert to authenticated with check(customer_id=(select auth.uid()) and status='NEW');
create policy subscription_request_staff_read on public.subscription_requests for select to authenticated using(private.has_staff_role(array['owner','manager','cashier']));
create policy subscription_request_staff_update on public.subscription_requests for update to authenticated
using(private.has_staff_role(array['owner','manager','cashier'])) with check(private.has_staff_role(array['owner','manager','cashier']));
grant select,insert,update on public.subscription_requests to authenticated;
create policy meal_subscription_customer_read on public.meal_subscriptions for select to authenticated using(customer_id=(select auth.uid()));
create policy meal_subscription_staff_read on public.meal_subscriptions for select to authenticated using(private.has_staff_role(array['owner','manager','cashier','packing']));
create policy meal_subscription_staff_insert on public.meal_subscriptions for insert to authenticated with check(private.has_staff_role(array['owner','manager','cashier']));
create policy meal_subscription_staff_update on public.meal_subscriptions for update to authenticated using(private.has_staff_role(array['owner','manager','cashier'])) with check(private.has_staff_role(array['owner','manager','cashier']));
create policy meal_subscription_staff_delete on public.meal_subscriptions for delete to authenticated using(private.has_staff_role(array['owner','manager']));
grant select,insert,update,delete on public.meal_subscriptions to authenticated;

create policy salary_records_owner_read on public.salary_records for select to authenticated using(private.has_staff_role(array['owner']));
create policy salary_records_owner_manage on public.salary_records for all to authenticated
using(private.has_staff_role(array['owner'])) with check(created_by=(select auth.uid()) and private.has_staff_role(array['owner']));
grant select,insert,update,delete on public.salary_records to authenticated;

-- Restrict financial and menu edits by staff role; preserve the public available-menu view.
drop policy if exists expenses_staff on public.expenses;
create policy expenses_finance_read on public.expenses for select to authenticated using(private.has_staff_role(array['owner','manager']));
create policy expenses_finance_write on public.expenses for all to authenticated
using(private.has_staff_role(array['owner','manager'])) with check(private.has_staff_role(array['owner','manager']));
drop policy if exists closings_staff on public.daily_closings;
create policy closings_read on public.daily_closings for select to authenticated using(private.has_staff_role(array['owner','manager','cashier']));
create policy closings_write on public.daily_closings for all to authenticated using(private.has_staff_role(array['owner','manager','cashier'])) with check(private.has_staff_role(array['owner','manager','cashier']));
drop policy if exists payments_staff on public.payments;
create policy payments_finance on public.payments for select to authenticated using(private.has_staff_role(array['owner','manager','cashier']));
revoke insert,update,delete on public.payments from public,anon,authenticated;
drop policy if exists menu_staff_write on public.menu_items;
create policy menu_manage_insert on public.menu_items for insert to authenticated with check(private.has_staff_role(array['owner','manager']));
create policy menu_manage_update on public.menu_items for update to authenticated using(private.has_staff_role(array['owner','manager'])) with check(private.has_staff_role(array['owner','manager']));
create policy menu_manage_delete on public.menu_items for delete to authenticated using(private.has_staff_role(array['owner','manager']));
drop policy if exists inventory_staff on public.inventory_items;
create policy inventory_staff_roles on public.inventory_items for all to authenticated
using(private.has_staff_role(array['owner','manager','inventory'])) with check(private.has_staff_role(array['owner','manager','inventory']));

-- Realtime for order progress, chat, inventory requests and delivery assignments.
do $$ declare t text; begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    foreach t in array array['orders','order_items','inventory_items','order_messages','kitchen_requests','delivery_assignments','catering_requests'] loop
      if to_regclass('public.'||t) is not null and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then
        execute format('alter publication supabase_realtime add table public.%I',t);
      end if;
    end loop;
  end if;
end $$;
