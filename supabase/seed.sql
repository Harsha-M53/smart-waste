-- =====================================================================
-- Demo seed data. Run AFTER schema.sql, and AFTER creating these 5 users in
-- Supabase -> Authentication -> Users -> "Add user" (tick "Auto Confirm User"):
--
--   admin@demo.com     worker1@demo.com   worker2@demo.com
--   cust1@demo.com     cust2@demo.com          (use any password, e.g. Demo@12345)
--
-- Run this on the day of the demo: seeded pickups are timestamped relative to "now"
-- so that "Bins Emptied Today" starts at 5.
-- =====================================================================

-- 1. Roles (everyone signs up as 'customer'; promotion is done here, never from the browser)
update profiles set role = 'admin',  name = 'Admin',   zone = null     where email = 'admin@demo.com';
update profiles set role = 'worker', name = 'Worker A',  zone = 'Zone A' where email = 'worker1@demo.com';
update profiles set role = 'worker', name = 'Worker B', zone = 'Zone B' where email = 'worker2@demo.com';
update profiles set role = 'customer', name = 'Customer A', zone = 'Zone A' where email = 'cust1@demo.com';
update profiles set role = 'customer', name = 'Customer B', zone = 'Zone B' where email = 'cust2@demo.com';

-- 2. Clean slate so the script can be re-run before every demo
truncate notifications, reports, pickups, readings, bins restart identity cascade;

-- 3. Ten bins: 2 Critical, 3 Amber, 5 Green
insert into bins (label, location, zone, fill_percent, status, alert_sent, assigned_worker)
select v.label, v.location, v.zone, v.fill, bin_status(v.fill), v.fill >= 80,
       (select id from profiles where email = v.worker)
from (values
  ('Bin #01', 'MG Road Junction',        'Zone A', 91, 'worker1@demo.com'),
  ('Bin #02', 'City Market Gate 2',      'Zone A', 12, 'worker1@demo.com'),
  ('Bin #03', 'Bus Stand Entrance',      'Zone A', 55, 'worker1@demo.com'),
  ('Bin #04', 'Lakeview Park North',     'Zone A', 35, 'worker1@demo.com'),
  ('Bin #05', 'Central Library Road',   'Zone A', 20, 'worker1@demo.com'),
  ('Bin #06', 'Railway Station Exit',    'Zone B', 82, 'worker2@demo.com'),
  ('Bin #07', 'Hospital Main Gate',      'Zone B', 63, 'worker2@demo.com'),
  ('Bin #08', 'College Canteen Back',    'Zone B', 74, 'worker2@demo.com'),
  ('Bin #09', 'Temple Street Corner',    'Zone B', 41, 'worker2@demo.com'),
  ('Bin #10', 'Industrial Estate Gate',  'Zone C', 48, 'worker2@demo.com')
) as v(label, location, zone, fill, worker);

-- 4. Fake history for the chart: ~24 readings per bin over the last 12 hours, trending up to now.
--    The trigger is switched off so this does not fire alerts or touch the bins table.
alter table readings disable trigger trg_process_reading;
insert into readings (bin_id, fill_percent, created_at)
select b.id,
       greatest(0, least(100, round(b.fill_percent * (g / 24.0) + (random() * 6 - 3))::int)),
       now() - ((24 - g) * interval '30 minutes')
from bins b, generate_series(1, 24) g;
alter table readings enable trigger trg_process_reading;

-- 5. Five pickups already done today (verified, so the pickup log looks realistic)
-- Timestamps are spread between today's IST midnight and now, so they always count as "today"
-- (even if you run this at 12:10 AM) and never lie in the future.
with d as (select (date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata') as s)
insert into pickups (bin_id, emptied_by, emptied_at, verified, verified_at)
select v.bin_id, (select id from profiles where email = v.worker),
       d.s + (now() - d.s) * v.frac::float8, true, d.s + (now() - d.s) * v.frac::float8
from d, (values
  (2, 'worker1@demo.com', 0.20), (4, 'worker1@demo.com', 0.35), (5, 'worker1@demo.com', 0.50),
  (9, 'worker2@demo.com', 0.70), (10,'worker2@demo.com', 0.90)
) as v(bin_id, worker, frac);

-- 6. Alerts already raised for the two Critical bins
insert into notifications (recipient, type, message, bin_id)
select assigned_worker, 'bin_critical',
       label || ' (' || location || ') is ' || fill_percent || '% full - pickup needed', id
from bins where fill_percent >= 80;

-- 7. One sample customer report waiting for the admin
insert into reports (customer_id, bin_id, type, description)
select (select id from profiles where email = 'cust1@demo.com'), 3, 'Not cleaned in a while',
       'Bin near the bus stand has not been cleared for two days, waste is spilling out.';
