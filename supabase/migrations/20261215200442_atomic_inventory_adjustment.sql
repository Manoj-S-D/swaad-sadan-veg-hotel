-- Atomic inventory adjustment with a durable audit row.
create or replace function public.adjust_inventory(p_item uuid, p_stock numeric)
returns boolean language plpgsql security definer set search_path = '' as $$
declare old_stock numeric;
begin
  if p_stock is null or p_stock < 0 then raise exception 'Stock must be zero or greater'; end if;
  if not private.has_staff_role(array['owner','manager','inventory']) then raise exception 'Inventory access required'; end if;
  select stock into old_stock from public.inventory_items where id=p_item for update;
  if not found then raise exception 'Inventory item not found'; end if;
  update public.inventory_items set stock=p_stock,updated_at=now() where id=p_item;
  if p_stock<>old_stock then
    insert into public.inventory_transactions(inventory_item_id,transaction_type,quantity,reference,created_by)
    values(p_item,'ADJUSTMENT',p_stock-old_stock,'Manual stock adjustment',(select auth.uid()));
  end if;
  return true;
end
$$;
revoke all on function public.adjust_inventory(uuid,numeric) from public,anon;
grant execute on function public.adjust_inventory(uuid,numeric) to authenticated;
