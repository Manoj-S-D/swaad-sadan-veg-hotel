-- Razorpay Standard Checkout attempts for customer orders and service balances.
-- Secrets stay in Supabase Edge Function secrets; clients receive only the public key id.

create table if not exists public.gateway_payment_attempts (
  id uuid primary key default gen_random_uuid(),
  payment_type text not null check (payment_type in ('ORDER','CATERING','SUBSCRIPTION')),
  order_id uuid references public.orders(id) on delete cascade,
  catering_request_id uuid references public.catering_requests(id) on delete cascade,
  subscription_request_id uuid references public.subscription_requests(id) on delete cascade,
  customer_id uuid not null references public.profiles(id) on delete cascade,
  created_by uuid not null references public.profiles(id),
  amount_paise bigint not null check (amount_paise >= 100),
  currency text not null default 'INR' check (currency='INR'),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  status text not null default 'CREATING' check (status in ('CREATING','CREATED','PAID','FAILED','EXPIRED')),
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    (payment_type='ORDER' and order_id is not null and catering_request_id is null and subscription_request_id is null)
    or (payment_type='CATERING' and order_id is null and catering_request_id is not null and subscription_request_id is null)
    or (payment_type='SUBSCRIPTION' and order_id is null and catering_request_id is null and subscription_request_id is not null)
  )
);

create index if not exists gateway_payment_attempts_customer_created_idx
  on public.gateway_payment_attempts(customer_id,created_at desc);
create unique index if not exists gateway_payment_attempts_open_order_idx
  on public.gateway_payment_attempts(order_id) where order_id is not null and status in ('CREATING','CREATED');
create unique index if not exists gateway_payment_attempts_open_catering_idx
  on public.gateway_payment_attempts(catering_request_id) where catering_request_id is not null and status in ('CREATING','CREATED');
create unique index if not exists gateway_payment_attempts_open_subscription_idx
  on public.gateway_payment_attempts(subscription_request_id) where subscription_request_id is not null and status in ('CREATING','CREATED');

alter table public.gateway_payment_attempts enable row level security;
create policy gateway_payments_customer_read on public.gateway_payment_attempts for select to authenticated using (
  customer_id=(select auth.uid())
  or (payment_type='ORDER' and private.has_staff_role(array['owner','manager','cashier']))
  or (payment_type='CATERING' and private.has_staff_role(array['owner','manager','catering','cashier']))
  or (payment_type='SUBSCRIPTION' and private.has_staff_role(array['owner','manager','subscriptions','cashier']))
);
revoke all on public.gateway_payment_attempts from public,anon,authenticated;
grant select on public.gateway_payment_attempts to authenticated;

alter table public.service_payments drop constraint if exists service_payments_method_check;
alter table public.service_payments add constraint service_payments_method_check
  check (method in ('CASH','UPI','CARD','ONLINE'));

-- Apply verified gateway payments exactly once. Called only by the Edge Function service role.
create or replace function public.record_razorpay_payment(
  p_attempt_id uuid, p_payment_id text, p_method text default 'ONLINE'
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a public.gateway_payment_attempts; o public.orders; due numeric(12,2); amount numeric(12,2);
begin
  if p_method<>'ONLINE' or nullif(trim(coalesce(p_payment_id,'')),'') is null then raise exception 'Invalid gateway payment'; end if;
  select * into a from public.gateway_payment_attempts where id=p_attempt_id for update;
  if not found then raise exception 'Payment attempt not found'; end if;
  if a.status='PAID' then
    if a.razorpay_payment_id=p_payment_id then return jsonb_build_object('paid',true,'duplicate',true,'payment_type',a.payment_type); end if;
    raise exception 'Payment attempt already completed';
  end if;
  if a.status<>'CREATED' then raise exception 'Payment attempt is not active'; end if;
  amount := a.amount_paise::numeric/100;

  if a.payment_type='ORDER' then
    select * into o from public.orders where id=a.order_id for update;
    if not found or o.customer_id<>a.customer_id or o.status='CANCELLED' then raise exception 'Order is not payable'; end if;
    if o.payment_status='PAID' then raise exception 'Order is already paid'; end if;
    if round(o.total*100)::bigint<>a.amount_paise then raise exception 'Order amount changed; payment needs review'; end if;
    update public.orders set payment_status='PAID',payment_method='ONLINE',updated_at=now() where id=o.id;
    insert into public.payments(order_id,amount,method,status,reference,created_by)
      values(o.id,o.total,'ONLINE','PAID',p_payment_id,a.created_by);
  elsif a.payment_type='CATERING' then
    select greatest(coalesce(quoted_amount,0)-paid_amount,0) into due from public.catering_requests
      where id=a.catering_request_id and customer_id=a.customer_id and status not in ('CANCELLED') for update;
    if not found then raise exception 'Catering request is not payable'; end if;
    if round(due*100)::bigint<>a.amount_paise then raise exception 'Catering balance changed; payment needs review'; end if;
    insert into public.service_payments(catering_request_id,amount,method,reference,created_by)
      values(a.catering_request_id,amount,'ONLINE',p_payment_id,a.created_by);
    update public.catering_requests set paid_amount=paid_amount+amount,updated_at=now() where id=a.catering_request_id;
  else
    select greatest(coalesce(quoted_amount,0)-paid_amount,0) into due from public.subscription_requests
      where id=a.subscription_request_id and customer_id=a.customer_id and status not in ('DECLINED') for update;
    if not found then raise exception 'Meal plan request is not payable'; end if;
    if round(due*100)::bigint<>a.amount_paise then raise exception 'Meal plan balance changed; payment needs review'; end if;
    insert into public.service_payments(subscription_request_id,amount,method,reference,created_by)
      values(a.subscription_request_id,amount,'ONLINE',p_payment_id,a.created_by);
    update public.subscription_requests set paid_amount=paid_amount+amount,updated_at=now() where id=a.subscription_request_id;
  end if;
  update public.gateway_payment_attempts set status='PAID',razorpay_payment_id=p_payment_id,updated_at=now() where id=a.id;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details)
    values(a.created_by,'RAZORPAY_PAYMENT','payment',a.id,jsonb_build_object('payment_type',a.payment_type,'amount_paise',a.amount_paise,'payment_id',p_payment_id));
  return jsonb_build_object('paid',true,'duplicate',false,'payment_type',a.payment_type);
end $$;
revoke all on function public.record_razorpay_payment(uuid,text,text) from public,anon,authenticated;
grant execute on function public.record_razorpay_payment(uuid,text,text) to service_role;

-- Keep manual receipts from racing an in-progress online attempt for the same amount.
create or replace function public.record_manual_payment(p_order uuid, p_method text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare order_row public.orders;
begin
  if not private.has_staff_role(array['owner','manager','cashier']) then raise exception 'Cashier access required'; end if;
  if p_method not in ('CASH','UPI','CARD') then raise exception 'Choose cash, UPI or card'; end if;
  select * into order_row from public.orders where id=p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if order_row.status='CANCELLED' then raise exception 'Cancelled orders cannot be paid'; end if;
  if order_row.payment_status='PAID' then raise exception 'This order is already paid'; end if;
  if exists(select 1 from public.gateway_payment_attempts where order_id=p_order and status in ('CREATING','CREATED')) then raise exception 'An online payment is already in progress'; end if;
  update public.orders set payment_method=p_method,payment_status='PAID',updated_at=now() where id=p_order;
  insert into public.payments(order_id,amount,method,status,created_by)
  values(p_order,order_row.total,p_method,'PAID',(select auth.uid()));
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details)
  values((select auth.uid()),'MANUAL_PAYMENT','order',p_order,jsonb_build_object('method',p_method,'amount',order_row.total));
  return true;
end
$$;
revoke all on function public.record_manual_payment(uuid,text) from public,anon;
grant execute on function public.record_manual_payment(uuid,text) to authenticated;

create or replace function public.record_service_payment(p_service_type text,p_request uuid,p_amount numeric,p_method text,p_reference text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare caller uuid := (select auth.uid()); due numeric(12,2); paid numeric(12,2); result_id uuid; target_customer uuid;
begin
  if p_amount is null or p_amount<=0 or p_method not in ('CASH','UPI','CARD') then raise exception 'Enter a positive amount and a valid method'; end if;
  if p_service_type='CATERING' then
    if not private.has_staff_role(array['owner','manager','cashier','catering']) then raise exception 'Catering payment access required'; end if;
    select c.customer_id,coalesce(c.quoted_amount,0),c.paid_amount into target_customer,due,paid from public.catering_requests c where c.id=p_request and c.status not in ('CANCELLED') for update;
    if not found then raise exception 'Catering request not found'; end if;
    if exists(select 1 from public.gateway_payment_attempts where catering_request_id=p_request and status in ('CREATING','CREATED')) then raise exception 'An online payment is already in progress'; end if;
    if due<=0 or paid+p_amount>due then raise exception 'Payment exceeds the confirmed catering quote'; end if;
    insert into public.service_payments(catering_request_id,amount,method,reference,created_by) values(p_request,p_amount,p_method,nullif(trim(coalesce(p_reference,'')),''),caller) returning id into result_id;
    update public.catering_requests set paid_amount=paid+p_amount,updated_at=now() where id=p_request;
  elsif p_service_type='SUBSCRIPTION' then
    if not private.has_staff_role(array['owner','manager','cashier','subscriptions']) then raise exception 'Subscription payment access required'; end if;
    select s.customer_id,coalesce(s.quoted_amount,0),s.paid_amount into target_customer,due,paid from public.subscription_requests s where s.id=p_request and s.status not in ('DECLINED') for update;
    if not found then raise exception 'Subscription request not found'; end if;
    if exists(select 1 from public.gateway_payment_attempts where subscription_request_id=p_request and status in ('CREATING','CREATED')) then raise exception 'An online payment is already in progress'; end if;
    if due<=0 or paid+p_amount>due then raise exception 'Payment exceeds the confirmed subscription quote'; end if;
    insert into public.service_payments(subscription_request_id,amount,method,reference,created_by) values(p_request,p_amount,p_method,nullif(trim(coalesce(p_reference,'')),''),caller) returning id into result_id;
    update public.subscription_requests set paid_amount=paid+p_amount,updated_at=now() where id=p_request;
  else raise exception 'Choose catering or subscription'; end if;
  insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(caller,'SERVICE_PAYMENT',lower(p_service_type),p_request,jsonb_build_object('amount',p_amount,'method',p_method));
  return result_id;
end $$;
revoke all on function public.record_service_payment(text,uuid,numeric,text,text) from public,anon;
grant execute on function public.record_service_payment(text,uuid,numeric,text,text) to authenticated;

notify pgrst, 'reload schema';
