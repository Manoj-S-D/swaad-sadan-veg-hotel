-- Staff identity, daily business numbers, point of sale and service catalogues.
-- Incremental and non-destructive for the live Swaad Sadan schema.

alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (
  role = any(array['owner','manager','cashier','packing','kitchen','inventory','catering','subscriptions','delivery','customer']::text[])
);

create sequence if not exists private.staff_employee_id_seq start 1;
alter table public.profiles add column if not exists employee_id text;
update public.profiles set employee_id='SS-EMP-'||lpad(nextval('private.staff_employee_id_seq')::text,5,'0')
where role <> 'customer' and employee_id is null;
create unique index if not exists profiles_employee_id_unique on public.profiles(employee_id) where employee_id is not null;
create or replace function private.assign_staff_employee_id()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.role <> 'customer' and new.employee_id is null then
    new.employee_id := 'SS-EMP-'||lpad(nextval('private.staff_employee_id_seq')::text,5,'0');
  end if;
  return new;
end $$;
drop trigger if exists profiles_employee_id on public.profiles;
create trigger profiles_employee_id before insert or update of role on public.profiles
for each row execute function private.assign_staff_employee_id();

-- A separate daily counter per workflow, updated atomically for concurrent registers.
create table if not exists private.daily_business_sequences(
  business_date date not null, prefix text not null, last_value integer not null default 0,
  primary key(business_date,prefix)
);
create or replace function private.next_business_number(p_prefix text)
returns text language plpgsql security definer set search_path = '' as $$
declare d date := (clock_timestamp() at time zone 'Asia/Kolkata')::date; n integer; prefix_value text := upper(regexp_replace(p_prefix,'[^A-Z]','','g'));
begin
  if prefix_value not in ('WEB','POS','CAT','SUB') then raise exception 'Invalid business number type'; end if;
  insert into private.daily_business_sequences(business_date,prefix,last_value) values(d,prefix_value,1)
  on conflict(business_date,prefix) do update set last_value=private.daily_business_sequences.last_value+1
  returning last_value into n;
  return prefix_value||'-'||to_char(d,'YYYYMMDD')||'-'||lpad(n::text,3,'0');
end $$;
revoke all on function private.next_business_number(text) from public,anon,authenticated;

alter table public.orders add column if not exists sales_channel text not null default 'WEB' check(sales_channel in ('WEB','POS'));
alter table public.orders add column if not exists created_by uuid references public.profiles(id) on delete set null;
create index if not exists orders_sales_date_idx on public.orders(created_at,sales_channel,payment_status);
grant select(sales_channel) on public.orders to authenticated;
revoke select on public.orders from authenticated;
revoke select(customer_name,phone,notes,delivery_address,delivery_instructions) on public.orders from authenticated;
grant select(id,order_number,customer_id,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,delivery_fee,created_at,updated_at,sales_channel) on public.orders to authenticated;

create table if not exists public.service_catalog(
  id uuid primary key default gen_random_uuid(),
  service_type text not null check(service_type in ('CATERING','SUBSCRIPTION')),
  name text not null check(length(trim(name)) between 2 and 120),
  description text,
  pricing_label text not null default 'per order',
  unit_price numeric(12,2) not null default 0 check(unit_price>=0),
  active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique(service_type,name)
);
create index if not exists service_catalog_active_type_idx on public.service_catalog(service_type,active,name);

alter table public.catering_requests add column if not exists business_number text;
alter table public.catering_requests add column if not exists address text;
alter table public.catering_requests add column if not exists catalog_item_id uuid references public.service_catalog(id) on delete set null;
alter table public.catering_requests add column if not exists selected_items jsonb not null default '[]'::jsonb;
alter table public.catering_requests add column if not exists paid_amount numeric(12,2) not null default 0 check(paid_amount>=0);
create unique index if not exists catering_requests_business_number_unique on public.catering_requests(business_number) where business_number is not null;
alter table public.subscription_requests add column if not exists business_number text;
alter table public.subscription_requests add column if not exists catalog_item_id uuid references public.service_catalog(id) on delete set null;
alter table public.subscription_requests add column if not exists selected_items jsonb not null default '[]'::jsonb;
alter table public.subscription_requests add column if not exists quoted_amount numeric(12,2) check(quoted_amount>=0);
alter table public.subscription_requests add column if not exists paid_amount numeric(12,2) not null default 0 check(paid_amount>=0);
create unique index if not exists subscription_requests_business_number_unique on public.subscription_requests(business_number) where business_number is not null;
alter table public.meal_subscriptions add column if not exists request_id uuid references public.subscription_requests(id) on delete set null;
alter table public.meal_subscriptions add column if not exists business_number text;
create unique index if not exists meal_subscriptions_business_number_unique on public.meal_subscriptions(business_number) where business_number is not null;

create or replace function private.assign_service_business_number()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.business_number is null then
    new.business_number := private.next_business_number(case when tg_table_name='catering_requests' then 'CAT' else 'SUB' end);
  end if;
  return new;
end $$;
drop trigger if exists catering_business_number on public.catering_requests;
create trigger catering_business_number before insert on public.catering_requests for each row execute function private.assign_service_business_number();
drop trigger if exists subscription_business_number on public.subscription_requests;
create trigger subscription_business_number before insert on public.subscription_requests for each row execute function private.assign_service_business_number();
drop trigger if exists meal_subscription_business_number on public.meal_subscriptions;
create trigger meal_subscription_business_number before insert on public.meal_subscriptions for each row execute function private.assign_service_business_number();

-- Give legacy requests and active plans human-readable IDs too.
do $$ declare r record; begin
  for r in select id from public.catering_requests where business_number is null order by created_at,id loop
    update public.catering_requests set business_number=private.next_business_number('CAT') where id=r.id;
  end loop;
  for r in select id from public.subscription_requests where business_number is null order by created_at,id loop
    update public.subscription_requests set business_number=private.next_business_number('SUB') where id=r.id;
  end loop;
  for r in select id from public.meal_subscriptions where business_number is null order by created_at,id loop
    update public.meal_subscriptions set business_number=private.next_business_number('SUB') where id=r.id;
  end loop;
end $$;

create table if not exists public.service_messages(
  id uuid primary key default gen_random_uuid(),
  catering_request_id uuid references public.catering_requests(id) on delete cascade,
  subscription_request_id uuid references public.subscription_requests(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check(length(trim(body)) between 1 and 2000), created_at timestamptz not null default now(),
  check((catering_request_id is not null) <> (subscription_request_id is not null))
);
create index if not exists service_messages_catering_idx on public.service_messages(catering_request_id,created_at);
create index if not exists service_messages_subscription_idx on public.service_messages(subscription_request_id,created_at);

create table if not exists public.service_payments(
  id uuid primary key default gen_random_uuid(),
  catering_request_id uuid references public.catering_requests(id) on delete cascade,
  subscription_request_id uuid references public.subscription_requests(id) on delete cascade,
  amount numeric(12,2) not null check(amount>0), method text not null check(method in ('CASH','UPI','CARD')),
  reference text, paid_at timestamptz not null default now(), created_by uuid not null references public.profiles(id),
  check((catering_request_id is not null) <> (subscription_request_id is not null))
);
create index if not exists service_payments_paid_at_idx on public.service_payments(paid_at);

alter table public.service_catalog enable row level security;
alter table public.service_messages enable row level security;
alter table public.service_payments enable row level security;
create policy service_catalog_public_read on public.service_catalog for select to anon using(active);
create policy service_catalog_auth_read on public.service_catalog for select to authenticated using(active or private.has_staff_role(array['owner','manager']));
create policy service_catalog_manage on public.service_catalog for all to authenticated using(private.has_staff_role(array['owner','manager'])) with check(private.has_staff_role(array['owner','manager']));
grant select on public.service_catalog to anon,authenticated;
grant insert,update,delete on public.service_catalog to authenticated;

-- Replace broad legacy access with category-scoped service and order visibility.
drop policy if exists profiles_self_select on public.profiles;
create policy profiles_role_scoped_read on public.profiles for select to authenticated using(
  id=(select auth.uid()) or private.has_staff_role(array['owner','manager'])
  or (private.has_staff_role(array['packing']) and role='delivery' and active)
);
grant select(id,full_name,phone,role,active,created_at,updated_at,employee_id) on public.profiles to authenticated;

drop policy if exists orders_select on public.orders;
create policy orders_role_scoped_read on public.orders for select to authenticated using(
  customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing','kitchen']) or private.is_assigned_delivery(id)
);
drop policy if exists order_items_select on public.order_items;
create policy order_items_role_scoped_read on public.order_items for select to authenticated using(
  exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing','kitchen']) or private.is_assigned_delivery(o.id)
  ))
);
drop policy if exists order_messages_read on public.order_messages;
drop policy if exists order_messages_send on public.order_messages;
create policy order_messages_role_read on public.order_messages for select to authenticated using(
  exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing','kitchen']) or private.is_assigned_delivery(o.id)
  ))
);
create policy order_messages_role_send on public.order_messages for insert to authenticated with check(
  sender_id=(select auth.uid()) and exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','cashier','packing','kitchen']) or private.is_assigned_delivery(o.id)
  ))
);

drop policy if exists catering_customer_select on public.catering_requests;
drop policy if exists catering_public_insert on public.catering_requests;
drop policy if exists catering_staff_update on public.catering_requests;
create policy catering_customer_read on public.catering_requests for select to authenticated using(customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','catering']));
create policy catering_customer_create on public.catering_requests for insert to authenticated with check(customer_id=(select auth.uid()) and status='NEW' and paid_amount=0);
create policy catering_ops_update on public.catering_requests for update to authenticated using(private.has_staff_role(array['owner','manager','catering','cashier'])) with check(private.has_staff_role(array['owner','manager','catering','cashier']));
revoke insert,update on public.catering_requests from authenticated;
grant select on public.catering_requests to authenticated;
grant insert(customer_id,customer_name,phone,event_date,guests,event_type,address,notes,catalog_item_id,selected_items) on public.catering_requests to authenticated;
grant update(status,quoted_amount,updated_at) on public.catering_requests to authenticated;
revoke insert,update,delete on public.catering_requests from anon;

drop policy if exists subscription_request_staff_read on public.subscription_requests;
drop policy if exists subscription_request_staff_update on public.subscription_requests;
create policy subscription_request_staff_read on public.subscription_requests for select to authenticated using(private.has_staff_role(array['owner','manager','cashier','subscriptions']));
create policy subscription_request_staff_update on public.subscription_requests for update to authenticated using(private.has_staff_role(array['owner','manager','cashier','subscriptions'])) with check(private.has_staff_role(array['owner','manager','cashier','subscriptions']));
revoke insert,update on public.subscription_requests from authenticated;
grant select on public.subscription_requests to authenticated;
grant insert(customer_id,plan_name,preferences,delivery_address,preferred_schedule,catalog_item_id,selected_items) on public.subscription_requests to authenticated;
grant update(status,quoted_amount,updated_at) on public.subscription_requests to authenticated;
drop policy if exists meal_subscription_staff_read on public.meal_subscriptions;
drop policy if exists meal_subscription_staff_insert on public.meal_subscriptions;
drop policy if exists meal_subscription_staff_update on public.meal_subscriptions;
drop policy if exists meal_subscription_staff_delete on public.meal_subscriptions;
create policy meal_subscription_staff_read on public.meal_subscriptions for select to authenticated using(private.has_staff_role(array['owner','manager','cashier','subscriptions']));
create policy meal_subscription_staff_insert on public.meal_subscriptions for insert to authenticated with check(private.has_staff_role(array['owner','manager','cashier','subscriptions']));
create policy meal_subscription_staff_update on public.meal_subscriptions for update to authenticated using(private.has_staff_role(array['owner','manager','cashier','subscriptions'])) with check(private.has_staff_role(array['owner','manager','cashier','subscriptions']));
create policy meal_subscription_staff_delete on public.meal_subscriptions for delete to authenticated using(private.has_staff_role(array['owner','manager']));

create policy service_messages_read on public.service_messages for select to authenticated using(
  (catering_request_id is not null and exists(select 1 from public.catering_requests c where c.id=catering_request_id and
    (c.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','catering']))))
  or (subscription_request_id is not null and exists(select 1 from public.subscription_requests s where s.id=subscription_request_id and
    (s.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','subscriptions','cashier']))))
);
create policy service_messages_send on public.service_messages for insert to authenticated with check(
  sender_id=(select auth.uid()) and ((catering_request_id is not null and exists(select 1 from public.catering_requests c where c.id=catering_request_id and
    (c.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','catering']))))
  or (subscription_request_id is not null and exists(select 1 from public.subscription_requests s where s.id=subscription_request_id and
    (s.customer_id=(select auth.uid()) or private.has_staff_role(array['owner','manager','subscriptions','cashier'])))) )
);
grant select,insert on public.service_messages to authenticated;
create policy service_payments_read on public.service_payments for select to authenticated using(
  private.has_staff_role(array['owner','manager','cashier','catering','subscriptions'])
  or (catering_request_id is not null and exists(select 1 from public.catering_requests c where c.id=catering_request_id and c.customer_id=(select auth.uid())))
  or (subscription_request_id is not null and exists(select 1 from public.subscription_requests s where s.id=subscription_request_id and s.customer_id=(select auth.uid())))
);
grant select on public.service_payments to authenticated;
revoke insert,update,delete on public.service_payments from public,anon,authenticated;

-- Cashier records POS tickets in the same orders ledger as online orders.
create or replace function public.create_pos_order(
  p_customer_name text, p_phone text, p_order_mode text, p_items jsonb,
  p_payment_method text, p_table_number text default null, p_notes text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare caller uuid := (select auth.uid()); item jsonb; m public.menu_items; q integer; sub numeric(12,2):=0; order_row public.orders; order_no text;
begin
  if not private.has_staff_role(array['owner','manager','cashier']) then raise exception 'Cashier POS access required'; end if;
  if length(trim(coalesce(p_customer_name,'')))<2 or length(regexp_replace(coalesce(p_phone,''),'[^0-9]','','g'))<10 then raise exception 'Enter customer name and a valid phone number'; end if;
  if p_order_mode not in ('DINE_IN','TAKEAWAY') then raise exception 'POS supports dine-in or takeaway'; end if;
  if p_payment_method not in ('CASH','UPI','CARD','PENDING') then raise exception 'Choose a valid payment method'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 60 then raise exception 'Add at least one item'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    q := (item->>'quantity')::integer;
    if q not between 1 and 100 then raise exception 'Invalid quantity'; end if;
    select * into m from public.menu_items where id=(item->>'menu_item_id')::uuid and available;
    if not found then raise exception 'A selected dish is unavailable'; end if;
    sub := sub + m.price*q;
  end loop;
  order_no := private.next_business_number('POS');
  insert into public.orders(order_number,customer_id,customer_name,phone,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,notes,delivery_fee,sales_channel,created_by)
  values(order_no,null,trim(p_customer_name),regexp_replace(p_phone,'[^0-9+]','','g'),p_order_mode,nullif(trim(coalesce(p_table_number,'')),''),'NEW',nullif(p_payment_method,'PENDING'),case when p_payment_method='PENDING' then 'PENDING' else 'PAID' end,sub,0,0,sub,nullif(trim(coalesce(p_notes,'')),''),0,'POS',caller)
  returning * into order_row;
  for item in select value from jsonb_array_elements(p_items) loop
    select * into m from public.menu_items where id=(item->>'menu_item_id')::uuid and available;
    insert into public.order_items(order_id,menu_item_id,item_name,quantity,unit_price) values(order_row.id,m.id,m.name,(item->>'quantity')::integer,m.price);
  end loop;
  if p_payment_method<>'PENDING' then
    insert into public.payments(order_id,amount,method,status,created_by) values(order_row.id,sub,p_payment_method,'PAID',caller);
  end if;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(caller,'POS_ORDER_CREATED','order',order_row.id,jsonb_build_object('order_number',order_no,'paid',p_payment_method<>'PENDING'));
  return jsonb_build_object('id',order_row.id,'order_number',order_no,'total',sub,'payment_status',order_row.payment_status);
end $$;
revoke all on function public.create_pos_order(text,text,text,jsonb,text,text,text) from public,anon;
grant execute on function public.create_pos_order(text,text,text,jsonb,text,text,text) to authenticated;

-- Online tickets use the same daily sequence but cannot set prices or payment status.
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
  if not found or profile.role<>'customer' then raise exception 'Active customer profile required'; end if;
  customer_phone := coalesce(nullif(profile.phone,''),(select u.phone from auth.users u where u.id=caller));
  if length(regexp_replace(coalesce(customer_phone,''),'[^0-9]','','g'))<10 then raise exception 'Add a valid phone number to your account'; end if;
  if p_order_mode not in ('DINE_IN','TAKEAWAY','DELIVERY') then raise exception 'Invalid order type'; end if;
  if p_order_mode='DELIVERY' and length(trim(coalesce(p_delivery_address,'')))<5 then raise exception 'Delivery address required'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 40 then raise exception 'Invalid order items'; end if;
  if p_order_mode='DINE_IN' and nullif(trim(coalesce(p_table_number,'')),'') is not null and not exists(select 1 from public.restaurant_tables t where t.table_number=trim(p_table_number) and t.active and t.status='AVAILABLE') then raise exception 'Selected table is unavailable'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    qty := (item->>'quantity')::integer; if qty not between 1 and 100 then raise exception 'Invalid item quantity'; end if;
    select * into menu_row from public.menu_items m where m.id=(item->>'menu_item_id')::uuid and m.available;
    if not found then raise exception 'A selected item is unavailable'; end if; subtotal := subtotal + menu_row.price*qty; item_count := item_count+1;
  end loop;
  order_no := private.next_business_number('WEB');
  insert into public.orders(order_number,customer_id,customer_name,phone,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,notes,delivery_address,delivery_instructions,delivery_fee,sales_channel)
  values(order_no,caller,coalesce(nullif(trim(profile.full_name),''),'Customer'),customer_phone,p_order_mode,nullif(trim(coalesce(p_table_number,'')),''),'NEW','PENDING','PENDING',subtotal,0,0,subtotal,nullif(trim(coalesce(p_notes,'')),''),nullif(trim(coalesce(p_delivery_address,'')),''),nullif(trim(coalesce(p_delivery_instructions,'')),''),0,'WEB') returning * into order_row;
  for item in select value from jsonb_array_elements(p_items) loop
    select * into menu_row from public.menu_items m where m.id=(item->>'menu_item_id')::uuid and m.available;
    insert into public.order_items(order_id,menu_item_id,item_name,quantity,unit_price) values(order_row.id,menu_row.id,menu_row.name,(item->>'quantity')::integer,menu_row.price);
  end loop;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(caller,'ORDER_CREATED','order',order_row.id,jsonb_build_object('order_number',order_no,'items',item_count));
  return jsonb_build_object('id',order_row.id,'order_number',order_no,'order_mode',order_row.order_mode,'status',order_row.status,'total',order_row.total,'payment_status',order_row.payment_status);
end $$;
revoke all on function public.create_customer_order(text,jsonb,text,text,text,text) from public,anon;
grant execute on function public.create_customer_order(text,jsonb,text,text,text,text) to authenticated;

create or replace function public.record_service_payment(p_service_type text,p_request uuid,p_amount numeric,p_method text,p_reference text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare caller uuid := (select auth.uid()); due numeric(12,2); paid numeric(12,2); result_id uuid;
begin
  if p_amount is null or p_amount<=0 or p_method not in ('CASH','UPI','CARD') then raise exception 'Enter a positive amount and a valid method'; end if;
  if p_service_type='CATERING' then
    if not private.has_staff_role(array['owner','manager','cashier','catering']) then raise exception 'Catering payment access required'; end if;
    select coalesce(quoted_amount,0),paid_amount into due,paid from public.catering_requests where id=p_request and status not in ('CANCELLED') for update;
    if not found then raise exception 'Catering request not found'; end if;
    if due<=0 or paid+p_amount>due then raise exception 'Payment exceeds the confirmed catering quote'; end if;
    insert into public.service_payments(catering_request_id,amount,method,reference,created_by) values(p_request,p_amount,p_method,nullif(trim(coalesce(p_reference,'')),''),caller) returning id into result_id;
    update public.catering_requests set paid_amount=paid+p_amount,updated_at=now() where id=p_request;
  elsif p_service_type='SUBSCRIPTION' then
    if not private.has_staff_role(array['owner','manager','cashier','subscriptions']) then raise exception 'Subscription payment access required'; end if;
    select coalesce(quoted_amount,0),paid_amount into due,paid from public.subscription_requests where id=p_request and status not in ('DECLINED') for update;
    if not found then raise exception 'Subscription request not found'; end if;
    if due<=0 or paid+p_amount>due then raise exception 'Payment exceeds the confirmed subscription quote'; end if;
    insert into public.service_payments(subscription_request_id,amount,method,reference,created_by) values(p_request,p_amount,p_method,nullif(trim(coalesce(p_reference,'')),''),caller) returning id into result_id;
    update public.subscription_requests set paid_amount=paid+p_amount,updated_at=now() where id=p_request;
  else raise exception 'Choose catering or subscription'; end if;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(caller,'SERVICE_PAYMENT',lower(p_service_type),p_request,jsonb_build_object('amount',p_amount,'method',p_method));
  return result_id;
end $$;
revoke all on function public.record_service_payment(text,uuid,numeric,text,text) from public,anon;
grant execute on function public.record_service_payment(text,uuid,numeric,text,text) to authenticated;

-- Only staff paid orders count as order sales; service completion alone never creates revenue.
create or replace function public.staff_sales_summary(p_from date,p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare orders_total numeric(12,2); services_total numeric(12,2);
begin
  if not private.has_staff_role(array['owner','manager']) then raise exception 'Owner or manager access required'; end if;
  if p_from is null or p_to is null or p_from>p_to then raise exception 'Choose a valid date range'; end if;
  select coalesce(sum(p.amount),0) into orders_total from public.payments p where p.status='PAID' and (p.paid_at at time zone 'Asia/Kolkata')::date between p_from and p_to;
  select coalesce(sum(sp.amount),0) into services_total from public.service_payments sp where (sp.paid_at at time zone 'Asia/Kolkata')::date between p_from and p_to;
  return jsonb_build_object('orders',orders_total,'services',services_total,'total',orders_total+services_total);
end $$;
revoke all on function public.staff_sales_summary(date,date) from public,anon;
grant execute on function public.staff_sales_summary(date,date) to authenticated;

-- Starter offerings are quote-only until the owner sets prices.
insert into public.service_catalog(service_type,name,description,pricing_label,unit_price) values
  ('CATERING','South Indian Catering','Vegetarian menus for family, office and community events.','quote',0),
  ('CATERING','Custom Event Menu','Share your guest count, location and menu preferences for a custom quote.','quote',0),
  ('SUBSCRIPTION','Daily Meal Plan','Fresh vegetarian meals on a daily schedule.','per day',0),
  ('SUBSCRIPTION','Weekly Meal Plan','A flexible weekday or full-week meal plan.','per week',0),
  ('SUBSCRIPTION','Diet Meal Plan','A meal plan tailored to your dietary preferences.','per day',0)
on conflict(service_type,name) do nothing;

-- Service conversation access follows the owning category. Never expose another customer's requests.
notify pgrst, 'reload schema';
