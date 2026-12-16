-- Publish service conversations and quote/payment updates for live customer and staff workspaces.
do $$
declare t text;
begin
  for t in select unnest(array['service_messages','subscription_requests','service_payments','service_catalog']) loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname='supabase_realtime' and schemaname='public' and tablename=t
    ) then
      execute format('alter publication supabase_realtime add table public.%I',t);
    end if;
  end loop;
end $$;
notify pgrst,'reload schema';
