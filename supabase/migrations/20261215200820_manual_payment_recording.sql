-- Record cash, UPI or card collected at the restaurant; no gateway is involved.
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
