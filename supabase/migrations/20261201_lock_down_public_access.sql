-- Security: stop the public (anon) key from reading private data or changing data.

-- 1. chat_history: its SELECT policy was `true`, so anyone could read every row. Nothing on the site
--    reads or writes it; remove all public access.
drop policy if exists "Users can view own chat history" on public.chat_history;
drop policy if exists "Users can insert chat history" on public.chat_history;
revoke all on public.chat_history from anon, authenticated;

-- 2. visitor_tracking: holds visitor IP addresses, browsers and locations, and was publicly readable.
--    Visitors may still record a visit; nobody can read the table with the public key.
do $$ declare p record; begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'visitor_tracking' and cmd in ('SELECT', 'ALL', 'UPDATE', 'DELETE') loop
    execute format('drop policy %I on public.visitor_tracking', p.policyname);
  end loop;
end $$;
revoke select, update, delete on public.visitor_tracking from anon, authenticated;

-- 3. police_logs: row level security was OFF, so anyone could read every column (including the raw log
--    text with names and ages) and insert, edit or delete rows. Read-only now, and only the columns
--    the site shows. The sync function uses the service role and is unaffected.
alter table public.police_logs enable row level security;
drop policy if exists "police_logs are public" on public.police_logs;
create policy "police_logs are public" on public.police_logs for select using (true);
revoke all on public.police_logs from anon, authenticated;
grant select (id, call_number, log_date, time_24h, call_reason, call_type_category, action, action_category, location_street, source_url, created_at)
  on public.police_logs to anon, authenticated;

alter table public.police_logs_sync_status enable row level security;
drop policy if exists "sync status is public" on public.police_logs_sync_status;
create policy "sync status is public" on public.police_logs_sync_status for select using (true);
revoke insert, update, delete on public.police_logs_sync_status from anon, authenticated;

-- 4. Tables whose policies let anyone change data (`for all using (true)`): read-only for the public key.
revoke insert, update, delete on public.knowledge_base_updates, public.processed_documents, public.document_chunks from anon, authenticated;

-- police_stats runs as the caller, so it may only touch the columns the public key can read.
grant select (timestamp) on public.police_logs to anon, authenticated;
create or replace function public.police_stats(since date, until date, streets text[] default null::text[])
 returns json language sql stable as $function$
  with base as (
    select call_number, log_date, time_24h, timestamp, call_reason, action, call_type_category, action_category, location_street, source_url
    from public.police_logs
    where log_date between since and until
      and (streets is null or exists (select 1 from unnest(streets) s where location_street ilike '%' || s || '%'))
  )
  select json_build_object(
    'total', (select count(*) from base),
    'by_category', coalesce((select json_agg(x order by x.n desc) from (select call_type_category k, count(*) n from base group by 1) x), '[]'),
    'by_street', coalesce((select json_agg(x order by x.n desc) from (select location_street k, count(*) n from base where location_street is not null group by 1 order by 2 desc limit 10) x), '[]'),
    'by_hour', coalesce((select json_agg(x order by x.n desc) from (select left(time_24h,2) k, count(*) n from base group by 1 order by 2 desc limit 6) x), '[]'),
    'by_day', coalesce((select json_agg(x order by x.k) from (select log_date k, count(*) n from base group by 1) x), '[]'),
    'notable', coalesce((select json_agg(x) from (
        select call_number, log_date, time_24h, call_reason, action, call_type_category, action_category, location_street
        from base
        where call_type_category in ('VIOLENCE_THREATS','DOMESTIC','THEFT_PROPERTY','CRASH','SUSPICIOUS','DISTURBANCE') or action_category = 'ARREST'
        order by timestamp desc limit 25) x), '[]'),
    'sources', coalesce((select json_agg(distinct source_url) from base), '[]')
  );
$function$;
