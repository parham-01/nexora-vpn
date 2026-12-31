// ساخته‌شده از tools/pool.sql
const String kPoolSql = r'''
-- NEXORA: استخر کانفیگ‌های GitHub (جمع‌آوری خودکار + تست پینگ کاربران + افزودن خودکار)
-- امن است و چند بار اجرا شدنش داده‌ای را پاک نمی‌کند.

create table if not exists public.pool_candidates (
  id           uuid primary key default gen_random_uuid(),
  hash         text not null unique,
  link         text not null,
  name         text not null default '',
  country      text not null default '',
  code         text not null default '',
  source       text not null default '',
  status       text not null default 'new',   -- new | ready | promoted | dead
  ok_users     int  not null default 0,
  tested_users int  not null default 0,
  first_seen   timestamptz not null default now(),
  last_seen    timestamptz not null default now(),
  config_id    text,
  promoted_at  timestamptz
);
alter table public.pool_candidates add column if not exists promoted_at timestamptz;
create index if not exists pool_candidates_status_idx on public.pool_candidates (status);

create table if not exists public.pool_pings (
  cand_id   uuid not null references public.pool_candidates(id) on delete cascade,
  device_id text not null,
  ms        int  not null,
  at        timestamptz not null default now(),
  primary key (cand_id, device_id)
);
create index if not exists pool_pings_dev_idx on public.pool_pings (device_id, at);

create table if not exists public.pool_settings (
  key        text primary key,
  value      text not null default '',
  updated_at timestamptz not null default now()
);

create table if not exists public.pool_checks (
  cfg_id      text primary key,
  last_check  timestamptz,
  fail_streak int not null default 0,
  claimed_at  timestamptz
);

alter table public.pool_candidates enable row level security;
alter table public.pool_checks     enable row level security;
revoke all on public.pool_checks from anon, authenticated;
grant all on public.pool_checks to service_role;
alter table public.pool_pings      enable row level security;
alter table public.pool_settings   enable row level security;
revoke all on public.pool_candidates from anon, authenticated;
revoke all on public.pool_pings      from anon, authenticated;
revoke all on public.pool_settings   from anon, authenticated;
grant all on public.pool_candidates to service_role;
grant all on public.pool_pings      to service_role;
grant all on public.pool_settings   to service_role;

create or replace function public.pool_conf(p_key text, p_def text)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select value from public.pool_settings where key = p_key), p_def);
$$;

create or replace function public.pool_secret_ok(p_secret text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(p_secret, '') <> ''
     and p_secret = coalesce((select value from public.pool_settings where key = 'secret'), '');
$$;

-- ساخت کانفیگ واقعی از یک کاندید (برای افزودن خودکار یا تأیید دستی ادمین)
create or replace function public.pool_promote(p_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare c public.pool_candidates; nm text; cid text; dup text;
begin
  select * into c from public.pool_candidates where id = p_id;
  if not found then return 'missing'; end if;
  if c.status = 'promoted' then return coalesce(c.config_id, 'promoted'); end if;
  select id into dup from public.configs
   where split_part(link, '#', 1) = split_part(c.link, '#', 1) limit 1;
  if dup is not null then
    update public.pool_candidates set status = 'promoted', config_id = dup, promoted_at = now() where id = p_id;
    return dup;
  end if;
  nm := case when c.country <> '' then c.country
             else 'Public' end;
  insert into public.configs (name, link, protocol, country, code, source, enabled)
  values (nm, c.link, lower(split_part(c.link, '://', 1)), c.country, upper(c.code), 'pool', true)
  returning id into cid;
  update public.pool_candidates set status = 'promoted', config_id = cid, promoted_at = now() where id = p_id;
  return cid;
end $$;
revoke execute on function public.pool_promote(uuid) from public, anon, authenticated;

-- سقف افزودن: حداکثر max_add کانفیگ در هر بازه‌ی ۳ ساعته (پیش‌فرض ۴)
create or replace function public.pool_slots_left()
returns int language sql stable security definer set search_path = public as $$
  select greatest(
    coalesce(nullif(public.pool_conf('max_add', '4'), '')::int, 4)
    - (select count(*)::int from public.pool_candidates where promoted_at > now() - interval '3 hours'), 0);
$$;

-- «آماده»های منتظر سقف را وقتی جا باز شد اضافه می‌کند (فقط اگر افزودن خودکار روشن باشد)
create or replace function public.pool_flush_ready()
returns int language plpgsql security definer set search_path = public as $$
declare n int := 0; r record;
begin
  if public.pool_conf('auto_add', 'true') <> 'true' then return 0; end if;
  for r in select id from public.pool_candidates where status = 'ready' order by ok_users desc, first_seen limit 20 loop
    exit when public.pool_slots_left() <= 0;
    perform public.pool_promote(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public.pool_flush_ready() from public, anon, authenticated;
revoke execute on function public.pool_slots_left() from public, anon, authenticated;

-- ورودی از GitHub Actions (با رمز استخر)
create or replace function public.pool_known(p_secret text)
returns text[] language plpgsql stable security definer set search_path = public as $$
begin
  if not public.pool_secret_ok(p_secret) then raise exception 'forbidden'; end if;
  return coalesce((select array_agg(hash) from public.pool_candidates), '{}');
end $$;

create or replace function public.pool_ingest(p_secret text, p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.pool_secret_ok(p_secret) then raise exception 'forbidden'; end if;
  insert into public.pool_candidates (hash, link, name, country, code, source)
  select r->>'hash', r->>'link', coalesce(r->>'name', ''), coalesce(r->>'country', ''),
         upper(coalesce(r->>'code', '')), coalesce(r->>'source', '')
    from jsonb_array_elements(p_rows) r
   where coalesce(r->>'hash', '') <> '' and coalesce(r->>'link', '') <> ''
     and length(r->>'link') < 4096
  on conflict (hash) do update set last_seen = now();
  get diagnostics n = row_count;
  perform public.pool_flush_ready();
  return n;
end $$;

-- اپ کاربر: چند کاندید برای تست با اینترنت خودش
create or replace function public.pool_next(p_device text, p_limit int default 3)
returns table (id uuid, link text)
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(length(p_device), 0) < 8 then return; end if;
  if not exists (select 1 from public.users u where u.id = p_device and u.first_seen < now() - interval '1 day') then return; end if;
  if (select count(*) from public.pool_pings where device_id = p_device and at > now() - interval '1 day') >= 24 then return; end if;
  return query
    select c.id, c.link from public.pool_candidates c
     where c.status = 'new'
       and not exists (select 1 from public.pool_pings p where p.cand_id = c.id and p.device_id = p_device)
     order by c.ok_users desc, c.tested_users asc, random()
     limit least(greatest(coalesce(p_limit, 3), 1), 5);
end $$;

-- اپ کاربر: نتیجه‌ی پینگ واقعی. بیش از ۳ کاربر (پیش‌فرض ۴) با پینگ واقعی = افزودن خودکار (تا سقف max_add در هر ۳ ساعت؛ بقیه «ready» می‌مانند)
create or replace function public.pool_report(p_device text, p_id uuid, p_ms int)
returns text language plpgsql security definer set search_path = public as $$
declare c public.pool_candidates; oks int; tested int; need int;
begin
  if coalesce(length(p_device), 0) < 8 then return 'bad'; end if;
  if not exists (select 1 from public.users u where u.id = p_device and u.first_seen < now() - interval '1 day') then return 'bad'; end if;
  select * into c from public.pool_candidates where id = p_id;
  if not found or c.status <> 'new' then return 'skip'; end if;
  insert into public.pool_pings (cand_id, device_id, ms) values (p_id, p_device, coalesce(p_ms, -1))
  on conflict do nothing;
  select count(*) filter (where ms > 0 and ms < 8000), count(*) into oks, tested
    from public.pool_pings where cand_id = p_id;
  update public.pool_candidates set ok_users = oks, tested_users = tested where id = p_id;
  need := coalesce(nullif(public.pool_conf('min_users', '4'), '')::int, 4);
  if oks >= need then
    if public.pool_conf('auto_add', 'true') = 'true' and public.pool_slots_left() > 0 then
      perform public.pool_promote(p_id);
      return 'promoted';
    end if;
    update public.pool_candidates set status = 'ready' where id = p_id;
    return 'ready';
  elsif tested >= 10 then
    update public.pool_candidates set status = 'dead' where id = p_id;
    return 'dead';
  end if;
  return 'ok';
end $$;


-- بررسی ساعتی: هر کانفیگ (پیش‌فرض فقط خودکارها؛ recheck_scope = all برای همه) هر ۱ ساعت توسط یک کاربر آنلاین پینگ می‌شود
create or replace function public.pool_recheck_next(p_device text, p_limit int default 5)
returns table (id text, link text)
language plpgsql security definer set search_path = public as $$
declare scope text := public.pool_conf('recheck_scope', 'pool');
begin
  if coalesce(length(p_device), 0) < 8 then return; end if;
  if not exists (select 1 from public.users u where u.id = p_device and u.first_seen < now() - interval '1 day') then return; end if;
  return query
    with due as (
      select c.id as cid, c.link as clink
        from public.configs c
        left join public.pool_checks k on k.cfg_id = c.id
       where c.enabled and c.link <> ''
         and (scope = 'all' or c.source = 'pool')
         and coalesce(k.last_check, 'epoch'::timestamptz) < now() - interval '1 hour'
         and coalesce(k.claimed_at, 'epoch'::timestamptz) < now() - interval '15 minutes'
       order by coalesce(k.last_check, 'epoch'::timestamptz)
       limit least(greatest(coalesce(p_limit, 5), 1), 8)
    ), mark as (
      insert into public.pool_checks (cfg_id, claimed_at)
      select cid, now() from due
      on conflict (cfg_id) do update set claimed_at = now()
      returning cfg_id
    )
    select d.cid, d.clink from due d;
end $$;

-- نتیجه‌ی بررسی: اگر آف بود حذف می‌شود (اولین شکست → ۱۰ دقیقه بعد کاربر دیگری دوباره تست می‌کند؛ شکست دوم پشت‌سرهم = حذف)
create or replace function public.pool_recheck_report(p_device text, p_cfg text, p_ms int)
returns text language plpgsql security definer set search_path = public as $$
declare f int; scope text := public.pool_conf('recheck_scope', 'pool'); lim int := coalesce(nullif(public.pool_conf('fail_limit', '2'), '')::int, 2);
begin
  if coalesce(length(p_device), 0) < 8 then return 'bad'; end if;
  if not exists (select 1 from public.users u where u.id = p_device and u.first_seen < now() - interval '1 day') then return 'bad'; end if;
  if not exists (select 1 from public.configs c where c.id = p_cfg and (scope = 'all' or c.source = 'pool')) then return 'skip'; end if;
  if coalesce(p_ms, -1) > 0 and p_ms < 8000 then
    insert into public.pool_checks (cfg_id, last_check, fail_streak, claimed_at) values (p_cfg, now(), 0, null)
    on conflict (cfg_id) do update set last_check = now(), fail_streak = 0, claimed_at = null;
    return 'ok';
  end if;
  insert into public.pool_checks (cfg_id, last_check, fail_streak, claimed_at)
  values (p_cfg, now() - interval '50 minutes', 1, null)
  on conflict (cfg_id) do update set last_check = now() - interval '50 minutes', fail_streak = public.pool_checks.fail_streak + 1, claimed_at = null
  returning fail_streak into f;
  if f >= lim then
    delete from public.configs where id = p_cfg;
    update public.pool_candidates set status = 'dead' where config_id = p_cfg;
    delete from public.pool_checks where cfg_id = p_cfg;
    return 'deleted';
  end if;
  return 'fail';
end $$;

grant execute on function public.pool_known(text)            to anon, authenticated;
grant execute on function public.pool_ingest(text, jsonb)    to anon, authenticated;
grant execute on function public.pool_next(text, int)        to anon, authenticated;
grant execute on function public.pool_report(text, uuid, int) to anon, authenticated;
grant execute on function public.pool_recheck_next(text, int)  to anon, authenticated;
grant execute on function public.pool_recheck_report(text, text, int) to anon, authenticated;
''';
