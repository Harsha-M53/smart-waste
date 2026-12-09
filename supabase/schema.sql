-- =====================================================================
-- Smart Waste Management (SDG 11) - database, security and cloud logic
-- Run ONCE in Supabase: SQL Editor -> New query -> paste -> Run.
-- Safe to re-run (uses IF NOT EXISTS / CREATE OR REPLACE / DROP IF EXISTS).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. TABLES
-- ---------------------------------------------------------------------
create table if not exists profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  email       text,
  name        text,
  role        text not null default 'customer' check (role in ('admin','worker','customer')),
  zone        text,
  created_at  timestamptz not null default now()
);

create table if not exists bins (
  id               serial primary key,
  label            text not null,
  location         text not null,                 -- text-only location (no map)
  zone             text not null,
  fill_percent     int  not null default 0 check (fill_percent between 0 and 100),
  status           text not null default 'Green' check (status in ('Green','Amber','Critical')),
  assigned_worker  uuid references profiles(id) on delete set null,
  alert_sent       boolean not null default false, -- the alertSent flag
  last_updated     timestamptz not null default now()
);

create table if not exists readings (             -- every simulator reading (feeds the chart)
  id            bigserial primary key,
  bin_id        int not null references bins(id) on delete cascade,
  fill_percent  int not null check (fill_percent between 0 and 100),
  created_at    timestamptz not null default now()
);
create index if not exists readings_bin_time on readings (bin_id, created_at desc);

create table if not exists pickups (
  id           bigserial primary key,
  bin_id       int not null references bins(id) on delete cascade,
  emptied_by   uuid references profiles(id) on delete set null,
  emptied_at   timestamptz not null default now(),
  verified     boolean not null default false,    -- flipped by a low sensor reading
  verified_at  timestamptz
);

create table if not exists reports (
  id               bigserial primary key,
  customer_id      uuid not null references profiles(id) on delete cascade,
  bin_id           int references bins(id) on delete set null,
  type             text not null check (type in ('Overfilled','Not cleaned in a while','Other')),
  description      text not null,
  status           text not null default 'Pending' check (status in ('Pending','Assigned','Completed')),
  assigned_worker  uuid references profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  completed_at     timestamptz
);

create table if not exists notifications (        -- in-app alerts for bins AND reports
  id          bigserial primary key,
  recipient   uuid references profiles(id) on delete cascade, -- NULL = admin-only (no worker assigned)
  type        text not null check (type in ('bin_critical','report_assigned')),
  message     text not null,
  bin_id      int references bins(id) on delete cascade,
  report_id   bigint references reports(id) on delete cascade,
  read        boolean not null default false,
  resolved    boolean not null default false,
  created_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 2. THRESHOLDS - defined ONCE here (the web app mirrors these numbers)
--    below 50 = Green, 50-79 = Amber, 80 and above = Critical
-- ---------------------------------------------------------------------
create or replace function bin_status(p_fill int) returns text
language sql immutable as $$
  select case when p_fill >= 80 then 'Critical'
              when p_fill >= 50 then 'Amber'
              else 'Green' end
$$;

-- ---------------------------------------------------------------------
-- 3. HELPERS used by security policies
-- ---------------------------------------------------------------------
create or replace function app_role() returns text
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid()
$$;

create or replace function app_zone() returns text
language sql stable security definer set search_path = public as $$
  select zone from profiles where id = auth.uid()
$$;

-- New signups are ALWAYS customers. Admin/worker accounts are promoted by you in SQL.
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, email, name, role, zone)
  values (new.id, new.email,
          coalesce(nullif(new.raw_user_meta_data->>'name',''), split_part(new.email,'@',1)),
          'customer',
          new.raw_user_meta_data->>'zone');
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- ---------------------------------------------------------------------
-- 4. THE CLOUD "WATCHER": runs inside the database on every new reading
--    (serverless, event-driven; no server to manage)
-- ---------------------------------------------------------------------
create or replace function process_reading() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  b          bins%rowtype;
  new_alert  boolean;
begin
  select * into b from bins where id = new.bin_id for update;
  if not found then return new; end if;

  new_alert := b.alert_sent;

  if new.fill_percent >= 80 and not b.alert_sent then
    -- crossed into Critical for the first time: alert ONCE
    new_alert := true;
    insert into notifications (recipient, type, message, bin_id)
    values (b.assigned_worker, 'bin_critical',
            b.label || ' (' || b.location || ') is ' || new.fill_percent || '% full - pickup needed',
            b.id);
  elsif new.fill_percent < 80 then
    -- dropped back below 80: re-arm the flag and close open alerts
    new_alert := false;
    update notifications set resolved = true
     where bin_id = b.id and type = 'bin_critical' and not resolved;
  end if;

  update bins
     set fill_percent = new.fill_percent,
         status       = bin_status(new.fill_percent),
         alert_sent   = new_alert,
         last_updated = now()
   where id = b.id;

  -- Option A verification: a low reading shortly after "Mark Emptied" verifies that pickup
  if new.fill_percent < 10 then
    update pickups set verified = true, verified_at = now()
     where id = (select id from pickups
                  where bin_id = b.id and not verified
                    and emptied_at > now() - interval '10 minutes'
                  order by emptied_at desc limit 1);
  end if;

  return new;
end $$;

drop trigger if exists trg_process_reading on readings;
create trigger trg_process_reading after insert on readings
  for each row execute function process_reading();

-- ---------------------------------------------------------------------
-- 5. ACTIONS (one function = one transaction = atomic)
-- ---------------------------------------------------------------------
create or replace function mark_emptied(p_bin_id int) returns void
language plpgsql security definer set search_path = public as $$
declare r text := app_role();
begin
  if r is null or r not in ('admin','worker') then
    raise exception 'Not allowed';
  end if;
  if r = 'worker' and not exists
       (select 1 from bins where id = p_bin_id and assigned_worker = auth.uid()) then
    raise exception 'This bin is not assigned to you';
  end if;

  update bins
     set fill_percent = 0, status = 'Green', alert_sent = false, last_updated = now()
   where id = p_bin_id;
  if not found then raise exception 'Bin not found'; end if;

  insert into pickups (bin_id, emptied_by) values (p_bin_id, auth.uid());   -- unverified for now

  update notifications set resolved = true
   where bin_id = p_bin_id and type = 'bin_critical' and not resolved;
end $$;

create or replace function complete_report(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  update reports set status = 'Completed', completed_at = now()
   where id = p_id and (assigned_worker = auth.uid() or app_role() = 'admin');
  if not found then raise exception 'Report not found or not yours'; end if;
  update notifications set resolved = true, read = true where report_id = p_id;
end $$;

-- "Bins Emptied Today": counts pickups since midnight IST, so it resets itself daily
create or replace function emptied_today(mine boolean default false) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from pickups
   where emptied_at >= (date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata')
     and (not mine or emptied_by = auth.uid())
$$;

-- When admin assigns a report to a worker: status -> Assigned + in-app notification
create or replace function on_report_assigned() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.assigned_worker is not null
     and new.assigned_worker is distinct from old.assigned_worker
     and new.status <> 'Completed' then
    new.status := 'Assigned';
    insert into notifications (recipient, type, message, report_id)
    values (new.assigned_worker, 'report_assigned',
            'New report assigned: ' || new.type || ' - ' || left(new.description, 60), new.id);
  end if;
  return new;
end $$;

drop trigger if exists trg_report_assigned on reports;
create trigger trg_report_assigned before update on reports
  for each row execute function on_report_assigned();

-- ---------------------------------------------------------------------
-- 6. SECURITY: Row Level Security (the real access control, not the UI)
-- ---------------------------------------------------------------------
alter table profiles      enable row level security;
alter table bins          enable row level security;
alter table readings      enable row level security;
alter table pickups       enable row level security;
alter table reports       enable row level security;
alter table notifications enable row level security;

-- profiles: see yourself; admin sees everyone. Nobody can edit roles from the browser.
drop policy if exists profiles_select on profiles;
create policy profiles_select on profiles for select to authenticated
  using (id = auth.uid() or app_role() = 'admin');

-- bins: admin = all, worker = assigned bins, customer = bins in their zone
drop policy if exists bins_select on bins;
create policy bins_select on bins for select to authenticated using (
  app_role() = 'admin'
  or (app_role() = 'worker'   and assigned_worker = auth.uid())
  or (app_role() = 'customer' and zone = app_zone())
);
drop policy if exists bins_admin_update on bins;
create policy bins_admin_update on bins for update to authenticated
  using (app_role() = 'admin') with check (app_role() = 'admin');

-- readings: admin can read (chart). Only the simulator (service role) can write.
drop policy if exists readings_select on readings;
create policy readings_select on readings for select to authenticated
  using (app_role() = 'admin');

-- pickups: admin sees all, worker sees own. Written only by mark_emptied().
drop policy if exists pickups_select on pickups;
create policy pickups_select on pickups for select to authenticated
  using (app_role() = 'admin' or emptied_by = auth.uid());

-- reports
drop policy if exists reports_select on reports;
create policy reports_select on reports for select to authenticated using (
  app_role() = 'admin' or customer_id = auth.uid() or assigned_worker = auth.uid()
);
drop policy if exists reports_insert on reports;
create policy reports_insert on reports for insert to authenticated
  with check (customer_id = auth.uid() and app_role() = 'customer');
drop policy if exists reports_admin_update on reports;
create policy reports_admin_update on reports for update to authenticated
  using (app_role() = 'admin') with check (app_role() = 'admin');

-- notifications: admin sees all, others see only their own
drop policy if exists notifications_select on notifications;
create policy notifications_select on notifications for select to authenticated
  using (app_role() = 'admin' or recipient = auth.uid());
drop policy if exists notifications_update on notifications;
create policy notifications_update on notifications for update to authenticated
  using (app_role() = 'admin' or recipient = auth.uid());

-- Column-level limits: browsers may only touch the few columns they need
revoke all on all tables in schema public from anon;
revoke insert, update, delete on profiles, bins, readings, pickups, notifications from authenticated;
revoke insert, update, delete on reports from authenticated;
grant update (assigned_worker) on bins to authenticated;
grant update (read) on notifications to authenticated;
grant update (assigned_worker) on reports to authenticated;      -- status is set by triggers/RPCs only
grant insert (customer_id, bin_id, type, description) on reports to authenticated; -- customers can't pick status
grant usage on all sequences in schema public to authenticated;

-- RPCs: logged-in users only
revoke execute on function mark_emptied(int)      from public, anon;
revoke execute on function complete_report(bigint) from public, anon;
revoke execute on function emptied_today(boolean)  from public, anon;
grant  execute on function mark_emptied(int)       to authenticated;
grant  execute on function complete_report(bigint) to authenticated;
grant  execute on function emptied_today(boolean)  to authenticated;

-- ---------------------------------------------------------------------
-- 7. REALTIME: browsers get pushed changes instantly (no refresh)
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['bins','notifications','reports','pickups'] loop
    begin
      execute format('alter publication supabase_realtime add table %I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;
