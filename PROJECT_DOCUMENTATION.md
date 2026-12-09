# Smart Waste Management System — Complete Project Documentation

> **SDG 11 (Sustainable Cities and Communities)**
> Target 11.6: Reduce the environmental impact of cities — specifically through sensor-driven waste collection that eliminates unnecessary pickup trips and prevents bins from overflowing.

---

## Table of Contents

1. [Project Overview](#1-project-overview)
2. [Problem Statement & SDG Link](#2-problem-statement--sdg-link)
3. [Architecture](#3-architecture)
4. [Data Flow — End-to-End Story](#4-data-flow--end-to-end-story)
5. [Project Structure](#5-project-structure)
6. [Database Design](#6-database-design)
7. [Cloud Logic — Database Functions & Triggers](#7-cloud-logic--database-functions--triggers)
8. [Security Model](#8-security-model)
9. [Realtime WebSocket Push](#9-realtime-websocket-push)
10. [Web Frontend](#10-web-frontend)
11. [Python Simulator (CLI)](#11-python-simulator-cli)
12. [Role-Based Dashboards](#12-role-based-dashboards)
13. [Key Business Rules & Thresholds](#13-key-business-rules--thresholds)
14. [Demo Accounts & Seed Data](#14-demo-accounts--seed-data)
15. [Setup Guide](#15-setup-guide)
16. [Technology Stack](#16-technology-stack)
17. [Limitations & Future Scope](#17-limitations--future-scope)
18. [Complete Code Reference](#18-complete-code-reference)

---

## 1. Project Overview

**Smart Waste Management System** is a cloud-hosted, real-time dashboard where simulated IoT smart bins stream their fill levels to a PostgreSQL database in the cloud. The system:

- **Monitors** 10 bins across 3 zones in real time
- **Alerts** assigned workers the instant a bin crosses the 80% threshold (once per crossing — no duplicate spam)
- **Pushes** all updates to every open browser tab simultaneously via WebSocket — no page refresh needed
- **Enforces** role-based access so Admin, Worker, and Customer each see only what they should
- **Verifies** pickups automatically when a low sensor reading arrives shortly after a worker marks a bin emptied
- **Tracks** citizen-reported issues through a full Pending → Assigned → Completed lifecycle

---

## 2. Problem Statement & SDG Link

### The Problem
Traditional waste collection follows a **fixed schedule** (e.g., every Monday and Thursday), regardless of whether bins are full or nearly empty. This causes:

- **Wasted collection trips** to bins that are only 20% full
- **Overflowing bins** in high-traffic areas that fill up between scheduled pickups
- **Environmental harm** from overflow: littering, pests, groundwater contamination
- **Citizen frustration** with no visibility into bin status or report tracking

### The Solution
Sensor-driven, demand-based pickup:
- Bins are only collected when they reach 80%+ fill level
- Workers are alerted instantly and prioritize by criticality
- Citizens can see nearby bin status and file reports
- Admins get a full city-level view with analytics

### SDG 11.6 Connection
> *"By 2030, reduce the adverse per capita environmental impact of cities, including by paying special attention to air quality and municipal and other waste management."*

This system directly supports SDG 11.6 by making waste collection smarter, greener, and more responsive to real conditions.

---

## 3. Architecture

### Architecture Diagram

```
Python Simulator         Supabase Cloud (Free Tier)                 Browser
(on demand, CLI)
                     ┌─────────────────────────────────────┐
                     │                                     │
  simulator.py  ──── │──> REST API / RPC                   │
  (HTTPS POST)       │         │                           │
                     │         ▼                           │
                     │    PostgreSQL DB                    │
                     │  (bins, readings, pickups,          │
                     │   reports, notifications,           │
                     │   profiles)                         │
                     │         │                           │
                     │    [INSERT on readings]             │
                     │         │                           │
                     │         ▼                           │
                     │  process_reading() trigger          │
                     │  - update bin fill & status         │
                     │  - alert once if Critical           │
                     │  - verify pickup if low reading     │
                     │         │                           │
                     │    Row changes detected             │
                     │         │                           │
                     │         ▼                           │
                     │  Supabase Realtime (WebSocket) ─────│──> Admin Dashboard
                     │                                     │──> Worker Dashboard
                     │  Auth + Row Level Security          │──> Customer Dashboard
                     │  (protects all tables)              │
                     └─────────────────────────────────────┘
                              ▲
                     Browser calls mark_emptied() RPC
                     or reads data via REST API
```

### Component Roles

| Layer | Technology | Role |
|---|---|---|
| Sensor simulation | Python CLI | Pushes fake fill-level readings via HTTPS |
| Cloud database | Supabase / PostgreSQL | Stores all data; fires triggers on new readings |
| Cloud logic | PostgreSQL functions (PL/pgSQL) | Serverless event-driven processing — no server to manage |
| Realtime | Supabase Realtime (WebSocket) | Pushes row changes to all connected browsers |
| Auth & Security | Supabase Auth + Row Level Security | Role-based access enforced at the database level |
| Frontend | Vanilla HTML + CSS + JS (static) | Single-page app, no build step, no framework |
| Hosting | Netlify / GitHub Pages | Free static hosting |

### Why Serverless / Event-Driven?

The database trigger `process_reading()` fires automatically inside the database every time a new sensor reading arrives. There is **no backend server to manage, scale, or pay for**. The logic runs atomically in a single transaction — either everything succeeds or nothing changes.

---

## 4. Data Flow — End-to-End Story

This is the complete journey of one sensor reading:

```
Step 1: python simulator.py demo 3
        → Press Enter → INSERT into readings(bin_id=3, fill_percent=88)
        → Sent as HTTPS POST to Supabase REST API

Step 2: The INSERT fires the database trigger trg_process_reading
        → process_reading() PL/pgSQL function runs

Step 3: Inside process_reading() (one atomic transaction):
        ├── fill >= 80 AND alert_sent = false?
        │   → YES: set alert_sent = true
        │          INSERT into notifications(type='bin_critical', recipient=assigned_worker)
        │
        ├── fill < 80?
        │   → YES: set alert_sent = false (re-arm for next time)
        │          UPDATE notifications SET resolved = true (close open alert)
        │
        ├── fill < 10% AND unverified pickup in last 10 minutes?
        │   → YES: UPDATE pickups SET verified = true
        │
        └── UPDATE bins SET fill_percent=88, status='Critical', last_updated=now()

Step 4: Supabase Realtime detects changed rows in bins and notifications tables
        → Pushes changes over WebSocket to every connected browser tab

Step 5: Browser receives the push event
        → refreshSoon() runs (150ms debounce)
        → Dashboard re-renders: bar turns red, toast popup appears
        → No page refresh needed

Step 6: Worker clicks "Mark Emptied"
        → Browser calls sb.rpc("mark_emptied", { p_bin_id: 3 })
        → mark_emptied() runs (atomic transaction):
           UPDATE bins: fill=0, status='Green', alert_sent=false
           INSERT into pickups(bin_id=3, emptied_by=worker_id)  ← Unverified
           UPDATE notifications: resolved=true (close the alert)
        → Realtime pushes to all tabs → "Bins Emptied Today" counter goes 5 → 6

Step 7: python simulator.py empty-reading 3
        → Sends a ~2% reading
        → process_reading() sees fill < 10% with recent unverified pickup
        → UPDATE pickups SET verified = true ← pickup is now "Verified ✓"
```

---

## 5. Project Structure

```
smart-waste/
├── supabase/
│   ├── schema.sql      # Tables, RLS policies, triggers, functions, Realtime setup
│   └── seed.sql        # Demo data: roles, 10 bins, history, 5 pickups, 1 report
│
├── simulator/
│   ├── simulator.py    # Python CLI — pushes readings on demand (never loops)
│   ├── requirements.txt
│   ├── .env.example    # Template for env vars (copy to .env, never commit)
│   └── .env            # SUPABASE_URL + SUPABASE_SERVICE_KEY (git-ignored)
│
├── web/                # Static website — no build step
│   ├── index.html      # Single HTML file with all three dashboard layouts
│   ├── app.js          # All JS: auth, realtime, rendering, button actions
│   ├── style.css       # All CSS: green-themed, responsive
│   ├── config.js       # Supabase URL + anon key (git-ignored)
│   └── config.example.js
│
└── docs/
    ├── ARCHITECTURE.md
    ├── BUILD_PLAN.md
    ├── architecture.png
    └── architecture.svg
```

---

## 6. Database Design

### Tables Overview

| Table | Purpose |
|---|---|
| `profiles` | One row per user: name, role (admin/worker/customer), zone |
| `bins` | Label, text location, zone, fill %, status, assigned worker, `alert_sent` flag |
| `readings` | Every sensor reading — feeds the history chart |
| `pickups` | Who emptied which bin and when, plus `verified` status |
| `reports` | Customer reports: Pending → Assigned → Completed |
| `notifications` | In-app alerts for bins going critical and assigned reports |

### `profiles` — User Accounts

```sql
create table profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  email       text,
  name        text,
  role        text not null default 'customer'
                   check (role in ('admin','worker','customer')),
  zone        text,           -- e.g. 'Zone A', 'Zone B', 'Zone C'
  created_at  timestamptz not null default now()
);
```

| Field | Description |
|---|---|
| `id` | UUID, matches Supabase Auth user ID |
| `role` | `admin`, `worker`, or `customer` — controls dashboard and RLS |
| `zone` | Geographical zone; customers see only bins in their zone |

### `bins` — The Core Table

```sql
create table bins (
  id               serial primary key,
  label            text not null,          -- e.g. 'Bin #01'
  location         text not null,          -- text description (no map)
  zone             text not null,
  fill_percent     int  not null default 0
                        check (fill_percent between 0 and 100),
  status           text not null default 'Green'
                        check (status in ('Green','Amber','Critical')),
  assigned_worker  uuid references profiles(id) on delete set null,
  alert_sent       boolean not null default false,  -- prevents duplicate alerts
  last_updated     timestamptz not null default now()
);
```

| Field | Description |
|---|---|
| `fill_percent` | 0–100; updated automatically by `process_reading()` trigger |
| `status` | Computed by `bin_status()` function: Green/Amber/Critical |
| `alert_sent` | **The key flag** — once set, prevents sending duplicate critical alerts |
| `assigned_worker` | The worker responsible for emptying this bin |

### `readings` — Time Series Data

```sql
create table readings (
  id            bigserial primary key,
  bin_id        int not null references bins(id) on delete cascade,
  fill_percent  int not null check (fill_percent between 0 and 100),
  created_at    timestamptz not null default now()
);
create index readings_bin_time on readings (bin_id, created_at desc);
```

> Only the Python simulator (using the `service_role` key) can insert readings. Browsers cannot write to this table.

### `pickups` — Pickup Log

```sql
create table pickups (
  id           bigserial primary key,
  bin_id       int not null references bins(id) on delete cascade,
  emptied_by   uuid references profiles(id) on delete set null,
  emptied_at   timestamptz not null default now(),
  verified     boolean not null default false,   -- flipped by a low sensor reading
  verified_at  timestamptz
);
```

Verification flow: When a reading under 10% arrives within 10 minutes of a pickup, the pickup is automatically flipped to `verified = true` by the `process_reading()` trigger.

### `reports` — Citizen Issue Reports

```sql
create table reports (
  id               bigserial primary key,
  customer_id      uuid not null references profiles(id) on delete cascade,
  bin_id           int references bins(id) on delete set null,
  type             text not null
                        check (type in ('Overfilled','Not cleaned in a while','Other')),
  description      text not null,
  status           text not null default 'Pending'
                        check (status in ('Pending','Assigned','Completed')),
  assigned_worker  uuid references profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  completed_at     timestamptz
);
```

### `notifications` — In-App Alerts

```sql
create table notifications (
  id          bigserial primary key,
  recipient   uuid references profiles(id) on delete cascade,
  type        text not null check (type in ('bin_critical','report_assigned')),
  message     text not null,
  bin_id      int references bins(id) on delete cascade,
  report_id   bigint references reports(id) on delete cascade,
  read        boolean not null default false,
  resolved    boolean not null default false,
  created_at  timestamptz not null default now()
);
```

| Field | Description |
|---|---|
| `recipient` | The worker or admin who receives the alert |
| `type` | `bin_critical` or `report_assigned` |
| `read` | Whether the recipient has opened it |
| `resolved` | Automatically set when bin is emptied or fill drops below 80% |

---

## 7. Cloud Logic — Database Functions & Triggers

All business logic runs **inside the database** as PostgreSQL functions. There is no separate application server.

### `bin_status(fill)` — The Threshold Function

```sql
create or replace function bin_status(p_fill int) returns text
language sql immutable as $$
  select case when p_fill >= 80 then 'Critical'
              when p_fill >= 50 then 'Amber'
              else 'Green' end
$$;
```

This is the **single source of truth** for fill thresholds. The web app mirrors these same numbers as constants:
```js
const CRITICAL_AT = 80, AMBER_AT = 50;
```

### `process_reading()` — The Core Event Handler (Trigger Function)

This is the heart of the system. It fires automatically on every new reading inserted into the `readings` table.

```sql
create or replace function process_reading() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  b          bins%rowtype;
  new_alert  boolean;
begin
  -- Lock the bin row to prevent race conditions
  select * into b from bins where id = new.bin_id for update;
  if not found then return new; end if;

  new_alert := b.alert_sent;

  if new.fill_percent >= 80 and not b.alert_sent then
    -- Crossed into Critical for the first time: alert ONCE
    new_alert := true;
    insert into notifications (recipient, type, message, bin_id)
    values (b.assigned_worker, 'bin_critical',
            b.label || ' (' || b.location || ') is ' || new.fill_percent || '% full - pickup needed',
            b.id);

  elsif new.fill_percent < 80 then
    -- Dropped back below 80: re-arm the flag and close open alerts
    new_alert := false;
    update notifications set resolved = true
     where bin_id = b.id and type = 'bin_critical' and not resolved;
  end if;

  -- Always update the bin's fill and status
  update bins
     set fill_percent = new.fill_percent,
         status       = bin_status(new.fill_percent),
         alert_sent   = new_alert,
         last_updated = now()
   where id = b.id;

  -- Auto-verify pickup: a low reading shortly after "Mark Emptied"
  if new.fill_percent < 10 then
    update pickups set verified = true, verified_at = now()
     where id = (select id from pickups
                  where bin_id = b.id and not verified
                    and emptied_at > now() - interval '10 minutes'
                  order by emptied_at desc limit 1);
  end if;

  return new;
end $$;

-- Attached to the readings table
create trigger trg_process_reading after insert on readings
  for each row execute function process_reading();
```

**What this trigger does (in one atomic transaction):**
1. Locks the bin row (prevents race conditions with concurrent readings)
2. If fill ≥ 80 AND alert not yet sent → creates one `bin_critical` notification for the assigned worker, sets `alert_sent = true`
3. If fill < 80 → resets `alert_sent = false`, closes any open alerts
4. Always updates the bin's `fill_percent`, `status`, and `last_updated`
5. If fill < 10% → looks for an unverified pickup from the last 10 minutes and marks it verified

### `mark_emptied(bin_id)` — The Pickup Action

Called from the browser when a worker or admin clicks "Mark Emptied".

```sql
create or replace function mark_emptied(p_bin_id int) returns void
language plpgsql security definer set search_path = public as $$
declare r text := app_role();
begin
  -- Role check: only admin or worker
  if r is null or r not in ('admin','worker') then
    raise exception 'Not allowed';
  end if;
  -- Workers can only empty their own assigned bins
  if r = 'worker' and not exists
       (select 1 from bins where id = p_bin_id and assigned_worker = auth.uid()) then
    raise exception 'This bin is not assigned to you';
  end if;

  -- Reset the bin
  update bins
     set fill_percent = 0, status = 'Green', alert_sent = false, last_updated = now()
   where id = p_bin_id;
  if not found then raise exception 'Bin not found'; end if;

  -- Log the pickup (Unverified — a later low reading will verify it)
  insert into pickups (bin_id, emptied_by) values (p_bin_id, auth.uid());

  -- Close any open critical alert for this bin
  update notifications set resolved = true
   where bin_id = p_bin_id and type = 'bin_critical' and not resolved;
end $$;
```

**This one RPC call atomically:**
- Resets fill to 0, status to Green, `alert_sent` to false
- Logs the pickup as Unverified
- Resolves the open critical alert

### `complete_report(report_id)` — Report Completion

```sql
create or replace function complete_report(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  -- Worker can only complete their own assigned report; admin can complete any
  update reports set status = 'Completed', completed_at = now()
   where id = p_id and (assigned_worker = auth.uid() or app_role() = 'admin');
  if not found then raise exception 'Report not found or not yours'; end if;
  update notifications set resolved = true, read = true where report_id = p_id;
end $$;
```

### `emptied_today(mine)` — Daily Counter

```sql
create or replace function emptied_today(mine boolean default false) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from pickups
   where emptied_at >= (date_trunc('day', now() at time zone 'Asia/Kolkata')
                        at time zone 'Asia/Kolkata')
     and (not mine or emptied_by = auth.uid())
$$;
```

Counts pickups since midnight IST. Resets itself automatically each day — no scheduled job needed.

### `on_report_assigned()` — Report Assignment Trigger

```sql
create or replace function on_report_assigned() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.assigned_worker is not null
     and new.assigned_worker is distinct from old.assigned_worker
     and new.status <> 'Completed' then
    new.status := 'Assigned';
    insert into notifications (recipient, type, message, report_id)
    values (new.assigned_worker, 'report_assigned',
            'New report assigned: ' || new.type || ' - ' || left(new.description, 60),
            new.id);
  end if;
  return new;
end $$;

create trigger trg_report_assigned before update on reports
  for each row execute function on_report_assigned();
```

When admin assigns a report to a worker, this trigger:
- Sets status to `Assigned`
- Sends a `report_assigned` notification to that worker

### Helper Functions

```sql
-- Returns the role of the currently logged-in user
create or replace function app_role() returns text
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid()
$$;

-- Returns the zone of the currently logged-in user
create or replace function app_zone() returns text
language sql stable security definer set search_path = public as $$
  select zone from profiles where id = auth.uid()
$$;

-- Auto-creates a profile row when a new user signs up
-- ALL new sign-ups start as 'customer' — role promotion only in SQL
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

create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();
```

---

## 8. Security Model

Security is enforced at the **database layer** using Row Level Security (RLS) — not in the browser JavaScript. Even if someone bypasses the UI, the database will refuse unauthorized operations.

### Principles

1. **New sign-ups are always `customer`** — role promotion only happens in SQL, never from the browser
2. **Browsers hold only the public `anon` key** — this key is designed to be public; RLS controls what it can access
3. **The `service_role` key** (which bypasses RLS) lives only in `simulator/.env` and is git-ignored
4. **Column-level grants** restrict even authenticated users to only the specific columns they need

### Row Level Security Policies

```sql
-- profiles: users see only themselves; admin sees everyone
create policy profiles_select on profiles for select to authenticated
  using (id = auth.uid() or app_role() = 'admin');

-- bins: admin = all, worker = assigned bins only, customer = bins in their zone only
create policy bins_select on bins for select to authenticated using (
  app_role() = 'admin'
  or (app_role() = 'worker'   and assigned_worker = auth.uid())
  or (app_role() = 'customer' and zone = app_zone())
);

-- Only admin can directly update bins
create policy bins_admin_update on bins for update to authenticated
  using (app_role() = 'admin') with check (app_role() = 'admin');

-- readings: admin only (for the chart). Simulator writes with service_role key.
create policy readings_select on readings for select to authenticated
  using (app_role() = 'admin');

-- pickups: admin sees all; workers see only their own pickups
create policy pickups_select on pickups for select to authenticated
  using (app_role() = 'admin' or emptied_by = auth.uid());

-- reports: admin sees all; customer sees own; assigned worker sees theirs
create policy reports_select on reports for select to authenticated using (
  app_role() = 'admin' or customer_id = auth.uid() or assigned_worker = auth.uid()
);

-- Only customers can file reports
create policy reports_insert on reports for insert to authenticated
  with check (customer_id = auth.uid() and app_role() = 'customer');

-- Only admin can assign reports
create policy reports_admin_update on reports for update to authenticated
  using (app_role() = 'admin') with check (app_role() = 'admin');

-- notifications: admin sees all; others see only their own
create policy notifications_select on notifications for select to authenticated
  using (app_role() = 'admin' or recipient = auth.uid());
```

### Column-Level Grants (Minimal Privilege)

```sql
-- Strip all direct table write access from browsers
revoke all on all tables in schema public from anon;
revoke insert, update, delete on profiles, bins, readings, pickups, notifications from authenticated;
revoke insert, update, delete on reports from authenticated;

-- Only grant the specific columns browsers legitimately need
grant update (assigned_worker) on bins to authenticated;         -- admin assigns workers
grant update (read) on notifications to authenticated;           -- mark notifications read
grant update (assigned_worker) on reports to authenticated;      -- admin assigns reports
grant insert (customer_id, bin_id, type, description) on reports to authenticated; -- customers file reports
```

### Security Summary

| What browsers CAN do | What browsers CANNOT do |
|---|---|
| Read bins visible to their role | Read other users' bins |
| Call `mark_emptied()` RPC | Directly update `fill_percent` |
| File reports (customers only) | Change their own role |
| Mark notifications as read | Insert readings |
| Assign reports/bins (admin only) | Bypass RLS policies |

---

## 9. Realtime WebSocket Push

Supabase Realtime is enabled on four tables. When any row in these tables changes, every connected browser receives the update instantly over WebSocket — no polling, no refresh.

```sql
-- Enable realtime on the tables that browsers need to watch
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
```

### Browser Subscription (from `app.js`)

```js
function subscribe() {
  if (channel) sb.removeChannel(channel);
  channel = sb.channel("live-" + me.id)
    // Watch all changes to bins, reports, and pickups → trigger a re-render
    .on("postgres_changes", { event: "*", schema: "public", table: "bins" }, refreshSoon)
    .on("postgres_changes", { event: "*", schema: "public", table: "reports" }, refreshSoon)
    .on("postgres_changes", { event: "*", schema: "public", table: "pickups" }, refreshSoon)
    // Watch notifications → show a toast popup AND re-render
    .on("postgres_changes", { event: "*", schema: "public", table: "notifications" }, (payload) => {
      if (payload.eventType === "INSERT")
        toast(payload.new.message, payload.new.type === "bin_critical" ? "" : "info");
      refreshSoon();
    })
    .subscribe();
}

// Debounce rapid updates (e.g., many readings at once) into one re-render
function refreshSoon() {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, 150);
}
```

### Toast Notifications

```js
function toast(text, cls = "") {
  const t = document.createElement("div");
  t.className = "toast " + cls;
  t.textContent = (cls ? "ℹ " : "🚨 ") + text;
  document.getElementById("toasts").appendChild(t);
  setTimeout(() => t.remove(), 7000);  // auto-dismiss after 7 seconds
}
```

- **Red toast (🚨)** — `bin_critical` alerts
- **Teal toast (ℹ)** — `report_assigned` and other info notifications

---

## 10. Web Frontend

The entire frontend is **three files** with no build step, no npm, no framework.

### `config.js` — Supabase Connection

```js
// ONLY the public anon key — never the service_role key
const SUPABASE_URL = "https://YOUR-PROJECT-ID.supabase.co";
const SUPABASE_ANON_KEY = "paste-the-anon-public-key-here";
```

### `index.html` — Page Structure

The HTML contains four `<main>` sections, only one visible at a time based on role:

| Section ID | Shown to | Contents |
|---|---|---|
| `authView` | Everyone (logged out) | Login / sign-up form |
| `adminView` | Admin | Cards, bin table, fill chart, alert log, reports, pickups |
| `workerView` | Worker | Cards, pickup queue (critical first), assigned reports, notifications |
| `customerView` | Customer | Bin grid for their zone, report filing form, own reports |

External libraries loaded from CDN:
- **`@supabase/supabase-js@2.45.4`** — Supabase client for auth, database, and realtime
- **`Chart.js@4.4.1`** — Line chart for fill history

### `app.js` — Application Logic

#### Authentication Flow

```js
const sb = supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);

// Thresholds — keep identical to bin_status() in schema.sql
const CRITICAL_AT = 80, AMBER_AT = 50;
const statusOf = (p) => (p >= CRITICAL_AT ? "Critical" : p >= AMBER_AT ? "Amber" : "Green");

// Listen for auth state changes (login/logout)
sb.auth.onAuthStateChange((_event, session) => {
  setTimeout(() => (session ? startApp(session.user) : stopApp()), 0);
});

async function startApp(user) {
  // Load profile to get role and zone
  const { data: p } = await sb.from("profiles").select("id,name,role,zone").eq("id", user.id).single();
  me = p;
  // Show the correct dashboard based on role
  document.getElementById(`${me.role}View`).hidden = false;
  await refresh();
  subscribe();  // Start realtime WebSocket
}
```

#### Admin Dashboard — Fetches 6 Data Sources in Parallel

```js
async function renderAdmin() {
  const [bins, workers, notifs, reports, pickups, today] = await Promise.all([
    sb.from("bins").select("*").order("id"),
    sb.from("profiles").select("id,name").eq("role", "worker").order("name"),
    sb.from("notifications").select("*, bins(label)").eq("type", "bin_critical")
       .order("created_at", { ascending: false }).limit(15),
    sb.from("reports").select("*, bins(label), customer:profiles!reports_customer_id_fkey(name)")
       .order("created_at", { ascending: false }),
    sb.from("pickups").select("*, bins(label), emptier:profiles!pickups_emptied_by_fkey(name)")
       .order("emptied_at", { ascending: false }).limit(10),
    sb.rpc("emptied_today", { mine: false }),
  ]);
  // ... render everything
}
```

#### Worker Dashboard — Bins Sorted Critical First

```js
async function renderWorker() {
  const [bins, reports, notifs, mine] = await Promise.all([
    sb.from("bins").select("*").order("fill_percent", { ascending: false }),  // Critical first
    sb.from("reports").select("*, bins(label)").eq("assigned_worker", me.id).neq("status", "Completed"),
    sb.from("notifications").select("*").eq("recipient", me.id)
       .order("created_at", { ascending: false }).limit(20),
    sb.rpc("emptied_today", { mine: true }),
  ]);
  // ... render queue with critical bins highlighted
}
```

#### Button Actions (Event Delegation)

```js
document.addEventListener("click", async (e) => {
  const empty = e.target.closest("[data-empty]");  // "Mark Emptied" button
  const done  = e.target.closest("[data-done]");   // "Mark done" button

  if (empty) {
    empty.disabled = true;
    const { error } = await sb.rpc("mark_emptied", { p_bin_id: Number(empty.dataset.empty) });
    if (error) { toast(error.message, "info"); empty.disabled = false; }
    refresh();
  }
  if (done) {
    done.disabled = true;
    const { error } = await sb.rpc("complete_report", { p_id: Number(done.dataset.done) });
    if (error) toast(error.message, "info");
    refresh();
  }
});

// Bin/report assignment dropdowns
document.addEventListener("change", async (e) => {
  const ab = e.target.dataset.assignBin;
  const ar = e.target.dataset.assignReport;
  const val = e.target.value || null;
  if (ab) await sb.from("bins").update({ assigned_worker: val }).eq("id", Number(ab));
  if (ar) await sb.from("reports").update({ assigned_worker: val }).eq("id", Number(ar));
  refresh();
});
```

#### Fill History Chart

```js
async function drawChart(binId) {
  const { data } = await sb.from("readings")
    .select("fill_percent,created_at")
    .eq("bin_id", binId)
    .order("created_at", { ascending: false })
    .limit(40);
  const rows = (data || []).reverse();
  chart = new Chart(document.getElementById("histChart"), {
    type: "line",
    data: { labels: rows.map(r => new Date(r.created_at).toLocaleTimeString("en-IN", { timeZone: "Asia/Kolkata" })),
            datasets: [
              { label: "Fill %", data: rows.map(r => r.fill_percent),
                borderColor: "#1f7a4d", backgroundColor: "#1f7a4d22", fill: true, tension: .25 },
              // Threshold reference lines
              { data: rows.map(() => CRITICAL_AT), borderColor: "#d6402f", borderDash: [5,4], pointRadius: 0 },
              { data: rows.map(() => AMBER_AT),    borderColor: "#e0a100", borderDash: [5,4], pointRadius: 0 },
            ]},
    options: { responsive: true, scales: { y: { min: 0, max: 100 } } }
  });
}
```

### `style.css` — Design System

Color palette themed around sustainability:

```css
:root {
  --bg:     #eaf2ee;  /* Soft misty sage canvas */
  --card:   #f9fbf9;  /* Warm botanical alabaster */
  --text:   #10241b;  /* Deep pine-charcoal */
  --muted:  #4b665a;  /* Muted eucalyptus grey-green */
  --line:   #cfe0d7;  /* Subtle sage-tinted dividers */
  --brand:  #0f766e;  /* Deep sustainable teal-emerald */
  --green:  #16a34a;  /* Vibrant leaf green (0–49%) */
  --amber:  #d97706;  /* Warm harvest ochre (50–79%) */
  --red:    #dc2626;  /* Terracotta crimson (80%+) */
}
```

Fill bar rendering (animated):
```css
.bar > i { transition: width .6s ease, background .3s; }
.bar.Green    > i { background: var(--green); }
.bar.Amber    > i { background: var(--amber); }
.bar.Critical > i { background: var(--red);   }
```

Toast animation:
```css
#toasts { position: fixed; right: 14px; top: 64px; z-index: 20; }
.toast { background: var(--red); color: #fff; padding: 12px 14px; border-radius: 10px;
         box-shadow: 0 6px 20px #0004; animation: pop .25s ease; }
.toast.info { background: var(--brand); }
@keyframes pop { from { transform: translateY(-8px); opacity: 0; } }
```

---

## 11. Python Simulator (CLI)

The simulator pushes fake fill-level readings to the cloud **on demand**. It never runs in a loop — every command sends readings once and returns.

### Setup

```bash
cd simulator
pip install -r requirements.txt  # supabase>=2.0.0, python-dotenv>=1.0.0
cp .env.example .env
# Edit .env: add SUPABASE_URL and SUPABASE_SERVICE_KEY
```

### Environment Variables (`.env`)

```env
SUPABASE_URL=https://your-project.supabase.co
SUPABASE_SERVICE_KEY=your-service-role-key-here
```

> **IMPORTANT:** The `SUPABASE_SERVICE_KEY` bypasses all Row Level Security. It must **never** be committed to git or put in the web app. It stays only on the developer's machine.

### Commands Reference

| Command | What it does |
|---|---|
| `python simulator.py status` | Print all bins with current fill level and status |
| `python simulator.py set 3 72` | Set bin 3 to exactly 72% (Amber) |
| `python simulator.py demo 3` | Interactive: press Enter to send 45% → 72% → 88% on bin 3 |
| `python simulator.py demo 3 --steps 45,72,88` | Same but with custom steps |
| `python simulator.py nudge` | Random small change (±3 to +8%) on every bin |
| `python simulator.py empty-reading 3` | Send a ~0–4% reading to bin 3 (triggers pickup verification) |

### Complete Source Code — `simulator.py`

```python
"""
Smart Bin Simulator - pushes FAKE fill-level readings to the cloud, only when YOU ask.

Nothing runs in a loop. Every command sends readings once and returns.

    python simulator.py status                 # show all bins
    python simulator.py set 3 72               # bin 3 -> 72%
    python simulator.py demo 3                 # 45 -> 72 -> 88 on bin 3, one step per Enter
    python simulator.py demo 3 --steps 45,72,88
    python simulator.py nudge                  # random small change on every bin
    python simulator.py empty-reading 3        # a ~2% reading (verifies a "Mark Emptied" click)

Setup: pip install supabase python-dotenv
"""
import argparse
import os
import random
import sys

from dotenv import load_dotenv
from supabase import create_client

load_dotenv()
URL = os.getenv("SUPABASE_URL")
KEY = os.getenv("SUPABASE_SERVICE_KEY")  # service role key: stays on THIS laptop, never in the website
if not URL or not KEY:
    sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY. Copy .env.example to .env and fill it in.")

db = create_client(URL, KEY)


def push(bin_id: int, fill: int) -> None:
    """One reading = one row. The database trigger does everything else (status, alert, verify)."""
    fill = max(0, min(100, int(fill)))
    db.table("readings").insert({"bin_id": bin_id, "fill_percent": fill}).execute()
    print(f"  -> Bin {bin_id:>2}: {fill}%")


def status() -> None:
    rows = db.table("bins").select("id,label,location,fill_percent,status").order("id").execute().data
    for b in rows:
        print(f"  {b['id']:>2}  {b['label']:<8} {b['fill_percent']:>3}%  {b['status']:<9} {b['location']}")


def demo(bin_id: int, steps: list[int]) -> None:
    print(f"Demo on bin {bin_id}: {' -> '.join(f'{s}%' for s in steps)}")
    for s in steps:
        input(f"Press Enter to send {s}% ... ")
        push(bin_id, s)
    print("Done.")


def nudge() -> None:
    rows = db.table("bins").select("id,fill_percent").order("id").execute().data
    for b in rows:
        push(b["id"], b["fill_percent"] + random.randint(-3, 8))


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    s = sub.add_parser("set"); s.add_argument("bin", type=int); s.add_argument("percent", type=int)
    d = sub.add_parser("demo"); d.add_argument("bin", type=int); d.add_argument("--steps", default="45,72,88")
    sub.add_parser("nudge")
    e = sub.add_parser("empty-reading"); e.add_argument("bin", type=int)
    a = p.parse_args()

    if   a.cmd == "status":        status()
    elif a.cmd == "set":           push(a.bin, a.percent)
    elif a.cmd == "demo":          demo(a.bin, [int(x) for x in a.steps.split(",")])
    elif a.cmd == "nudge":         nudge()
    elif a.cmd == "empty-reading": push(a.bin, random.randint(0, 4))


if __name__ == "__main__":
    main()
```

---

## 12. Role-Based Dashboards

### Admin Dashboard

The admin is the only user who sees the full city picture.

| Section | Contents |
|---|---|
| **Summary cards** | Total bins · Bins needing pickup (80%+, shown red if >0) · Bins emptied today |
| **Bins table** ● live | All 10 bins: fill bars, status pills, worker assignment dropdowns, Mark Emptied buttons |
| **Fill history chart** | Line chart of last 40 readings for a selected bin, with threshold lines at 50% and 80% |
| **Alert log** | Last 15 `bin_critical` notifications with Open/Resolved status |
| **Citizen reports** | All reports with status, assignment dropdown, description |
| **Recent pickups** | Last 10 pickups: who did it, when, Verified/Unverified status |

**Admin capabilities:**
- Assign any bin to any worker (dropdown → triggers Realtime update)
- Assign any report to any worker (triggers `report_assigned` notification via DB trigger)
- Mark any bin as emptied (not just assigned ones)
- View fill history chart for any bin
- See all alerts, reports, and pickups across all zones

### Worker Dashboard

The worker sees only what belongs to them (enforced by RLS).

| Section | Contents |
|---|---|
| **Summary cards** | My bins · Critical (pickup now, in red) · Emptied by me today |
| **Pickup queue** ● live | Critical bins first (red left border), then Amber — each with fill bar and Mark Emptied button |
| **Assigned reports** | Reports assigned to this worker (not Completed) with Mark Done button |
| **Notifications** | In-app alerts with read/unread indicator and Open/Resolved status |

**Worker capabilities:**
- Mark their assigned bins as emptied (atomic DB operation)
- Mark assigned reports as done
- Mark all notifications as read
- See only their own bins (Zone-level separation via RLS)

### Customer Dashboard

The customer has a simplified, citizen-facing view.

| Section | Contents |
|---|---|
| **Bins in [Zone]** ● live | Grid of bin cards: label, status pill, location, fill bar — only their zone |
| **Report a problem** | Form with bin selector, issue type (Overfilled / Not cleaned / Other), description |
| **My reports** | Their submitted reports with current status (Pending / Assigned / Completed) |

**Customer capabilities:**
- View bins in their geographic zone (customer can't see other zones)
- File new reports linked to a specific bin or general
- Track their own reports through the lifecycle

---

## 13. Key Business Rules & Thresholds

All rules are defined **once** in `schema.sql` and mirrored in `app.js`:

| Rule | Implementation |
|---|---|
| **Green**: fill < 50% | `bin_status()` SQL function; `AMBER_AT = 50` JS constant |
| **Amber**: 50% ≤ fill < 80% | Same functions |
| **Critical**: fill ≥ 80% | `CRITICAL_AT = 80` JS constant |
| **Alert once** per crossing | `alert_sent` boolean flag; reset when fill drops below 80% |
| **No duplicate alerts** | Second reading at 90% when already critical: no new notification |
| **Alert re-arms** | Fill drops to 70% → `alert_sent = false` → next crossing creates new alert |
| **Mark Emptied** = atomic | One RPC call: fill → 0, status → Green, alert resolved, pickup logged |
| **Pickup verification** | fill < 10% within 10 minutes of a pickup → `verified = true` |
| **Bins needing pickup** | Count of bins with fill ≥ 80% |
| **Emptied today** | Pickups since midnight IST; resets automatically at midnight |

### Threshold Visual

```
Fill %     Status     Bar Color    Action
 0–49      Green      ████ Green   No action needed
50–79      Amber      ████ Amber   Coming up — plan pickup
80–100     Critical   ████ Red     Pickup now! One alert sent.
```

---

## 14. Demo Accounts & Seed Data

### Demo Users

| Email | Password | Role | Zone |
|---|---|---|---|
| `admin@demo.com` | `Demo@12345` | Admin | — (sees all zones) |
| `worker1@demo.com` | `Demo@12345` | Worker A | Zone A |
| `worker2@demo.com` | `Demo@12345` | Worker B | Zone B |
| `cust1@demo.com` | `Demo@12345` | Customer A | Zone A |
| `cust2@demo.com` | `Demo@12345` | Customer B | Zone B |

### Seeded Bin State (after `seed.sql`)

| Bin | Location | Zone | Fill | Status | Worker |
|---|---|---|---|---|---|
| Bin #01 | MG Road Junction | Zone A | **91%** | 🔴 Critical | Worker A |
| Bin #02 | City Market Gate 2 | Zone A | 12% | 🟢 Green | Worker A |
| Bin #03 | Bus Stand Entrance | Zone A | 55% | 🟡 Amber | Worker A |
| Bin #04 | Lakeview Park North | Zone A | 35% | 🟢 Green | Worker A |
| Bin #05 | Central Library Road | Zone A | 20% | 🟢 Green | Worker A |
| Bin #06 | Railway Station Exit | Zone B | **82%** | 🔴 Critical | Worker B |
| Bin #07 | Hospital Main Gate | Zone B | 63% | 🟡 Amber | Worker B |
| Bin #08 | College Canteen Back | Zone B | 74% | 🟡 Amber | Worker B |
| Bin #09 | Temple Street Corner | Zone B | 41% | 🟢 Green | Worker B |
| Bin #10 | Industrial Estate Gate | Zone C | 48% | 🟢 Green | Worker B |

**Seed data also includes:**
- ~24 historical readings per bin over the last 12 hours (for the history chart)
- 5 verified pickups spread across today (so "Emptied Today" starts at 5)
- 2 `bin_critical` notifications for Bin #01 and Bin #06
- 1 pending customer report: "Not cleaned in a while" on Bin #03

> **Tip:** Re-run `seed.sql` on the morning of a demo to reset everything cleanly. The seeded pickups are timestamped relative to `now()`, so "Bins Emptied Today" always starts at 5.

---

## 15. Setup Guide

### Prerequisites
- A free [Supabase](https://supabase.com) account
- Python 3.11+ (for the simulator)
- A web browser

### Step 1: Supabase Project (~10 min)

1. Create a new project at [supabase.com](https://supabase.com)
2. Note: **Project URL**, **anon key**, and **service_role key** (Project Settings → API)
3. Authentication → Providers → Email → turn **off** "Confirm email"
4. SQL Editor → New Query → paste entire `supabase/schema.sql` → Run
5. Authentication → Users → Add user (tick *Auto Confirm User*) for all five demo accounts with password `Demo@12345`
6. SQL Editor → paste entire `supabase/seed.sql` → Run

**Verify:** Table Editor should show 10 bins, 5 pickups, 2 notifications, and correct roles in profiles.

### Step 2: Website (~5 min)

```bash
cd web
# Edit config.js: replace YOUR-PROJECT-ID with your project URL
# Replace paste-the-anon-public-key-here with your anon key
# NEVER put the service_role key here

python -m http.server 8000
# Open http://localhost:8000
```

**To deploy publicly:**
- **Netlify:** Drag and drop the `web/` folder onto [app.netlify.com](https://app.netlify.com)
- **GitHub Pages:** Push `web/` contents to a repository's `gh-pages` branch

### Step 3: Simulator (~5 min)

```bash
cd simulator
pip install -r requirements.txt
cp .env.example .env
# Edit .env: add your SUPABASE_URL and SUPABASE_SERVICE_KEY

python simulator.py status          # verify connection — should show all 10 bins
python simulator.py set 3 72        # test: bin 3 → 72% — should appear in dashboard
python simulator.py demo 3          # run the interactive demo sequence
```

### Demo Script (4 minutes)

1. **Customer** tab: show bins in Zone A, file a report ("Overfilled" on Bin #03)
2. **Admin** tab: summary cards read 10 bins / 2 critical / 5 emptied. Open Reports, assign to Worker A
3. **Worker** tab (side by side): toast "New report assigned" appears and bell badge lights up
4. Terminal: `python simulator.py demo 3` — press Enter for 45%, then 72% (bar goes amber), then 88%
5. Bar turns **red** in all tabs, alert toast appears for the worker. Press Enter again or send 90% — **no duplicate alert**
6. **Worker**: click **Mark Emptied** on Bin #03. Bar drops to 0% green, "Bins Emptied Today" goes 5 → 6
7. Terminal: `python simulator.py empty-reading 3`. Pickup flips to **Verified ✓** in admin's pickup list
8. Show the history chart and architecture diagram, explain trigger → realtime

---

## 16. Technology Stack

| Component | Technology | Why chosen |
|---|---|---|
| Cloud database | **PostgreSQL** (via Supabase) | Mature, full SQL, triggers, RLS, free tier |
| Auth | **Supabase Auth** | Built-in JWT sessions, email login, ties to RLS |
| Cloud functions | **PL/pgSQL triggers** | No server to manage; runs atomically inside DB |
| Realtime | **Supabase Realtime** (WebSocket) | Built-in; no extra infrastructure needed |
| Backend API | **Supabase REST API + RPC** | Auto-generated from DB schema |
| Frontend | **Vanilla HTML/CSS/JS** | Zero build tools; deploy by dragging a folder |
| Charts | **Chart.js** | Lightweight; CDN-loaded; no install needed |
| Hosting | **Netlify / GitHub Pages** | Free static hosting; works globally |
| Sensor simulation | **Python + supabase-py** | Simple CLI; `service_role` key kept off-browser |

### Dependencies

**Simulator (`requirements.txt`):**
```
supabase>=2.0.0
python-dotenv>=1.0.0
```

**Web (CDN, no install):**
```html
<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.min.js"></script>
<script src="https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js"></script>
```

---

## 17. Limitations & Future Scope

### Current Limitations

| Limitation | Detail |
|---|---|
| **Simulated sensors** | No real hardware. Readings come from the Python CLI, not actual IoT sensors. |
| **In-app alerts only** | Notifications only reach users who are logged into the browser. No email, SMS, or push notifications. |
| **No map** | Bin locations are text-only. No geographic visualization. |
| **No photo upload** | Reports cannot include photos of the problem. |
| **Free-tier limits** | Supabase free projects pause after ~1 week of inactivity. |
| **Zone system is simple** | Only 3 hardcoded zones (A, B, C); no geofencing or dynamic zone assignment. |
| **No bin route optimization** | Workers must manually prioritize; no suggested routes. |

### Future Scope

| Enhancement | Description |
|---|---|
| **Real IoT sensors** | ESP32 microcontrollers + HC-SR04 ultrasonic sensors send readings over MQTT/HTTP |
| **Email/SMS/push alerts** | Notify workers even when they're offline (Supabase Edge Functions + Twilio/FCM) |
| **Route optimization** | Suggest the most efficient pickup route for workers with multiple critical bins |
| **Map view** | Leaflet.js map showing bin locations with colored markers by status |
| **Fill prediction** | ML model that predicts when a bin will reach 80% based on historical fill patterns |
| **Photo upload** | Customers attach photos to reports (Supabase Storage) |
| **Dashboard analytics** | Weekly/monthly charts, peak overflow times, worker performance metrics |
| **Multi-city support** | Multi-tenant architecture for different municipalities |

---

## 18. Complete Code Reference

### File Index

| File | Lines | Purpose |
|---|---|---|
| `supabase/schema.sql` | 312 | All DB tables, functions, triggers, RLS policies, Realtime setup |
| `supabase/seed.sql` | 70 | Demo data: 10 bins, roles, history, pickups, alerts, 1 report |
| `simulator/simulator.py` | 82 | Python CLI to push simulated readings |
| `simulator/requirements.txt` | 2 | `supabase>=2.0.0`, `python-dotenv>=1.0.0` |
| `web/index.html` | 95 | Single-page app HTML with 4 view sections |
| `web/app.js` | 270 | All JS: auth, realtime, rendering, button handlers |
| `web/style.css` | 73 | Full CSS: green-themed, responsive, animated |
| `web/config.example.js` | 4 | Template for Supabase URL + anon key |
| `docs/ARCHITECTURE.md` | 56 | Architecture overview with Mermaid diagram |
| `docs/BUILD_PLAN.md` | 55 | 6-phase build plan, demo script, report outline |

### Quick Reference: User Flows

```
NEW USER signs up
  → always gets 'customer' role (handle_new_user trigger)
  → sees bins in their zone, can file reports

CUSTOMER files a report
  → INSERT into reports (Pending)
  → Admin sees it in Citizen Reports table

ADMIN assigns report to Worker A
  → UPDATE reports SET assigned_worker = worker_a_id
  → trg_report_assigned trigger fires:
     - status → 'Assigned'
     - INSERT into notifications (report_assigned) for Worker A
  → Realtime pushes to Worker A's browser → toast appears

WORKER clicks "Mark Emptied" on Bin #01
  → sb.rpc("mark_emptied", { p_bin_id: 1 })
  → mark_emptied() runs (atomic):
     - UPDATE bins: fill=0, status='Green', alert_sent=false
     - INSERT into pickups (Unverified)
     - UPDATE notifications: resolved=true
  → Realtime pushes to all tabs → counter goes 5 → 6

SIMULATOR sends empty-reading 1
  → push(1, random 0-4%)
  → process_reading() trigger fires:
     - fill < 10% + recent unverified pickup found
     - UPDATE pickups SET verified=true
  → Realtime pushes → Pickup shows "Verified ✓"
```

### Quick Reference: What Runs Where

| Operation | Where it runs | Why |
|---|---|---|
| Threshold calculation | `bin_status()` SQL function | Single source of truth |
| Alert creation | `process_reading()` trigger | Atomic, inside DB, no race conditions |
| Pickup logging | `mark_emptied()` RPC | Atomic, enforces role check |
| Pickup verification | `process_reading()` trigger | Automatic, sensor-driven |
| Report assignment notification | `trg_report_assigned` trigger | Automatic, event-driven |
| Role assignment | `seed.sql` SQL only | Never from browser |
| Sensor readings | `simulator.py` (service_role) | Never from browser |
| Dashboard rendering | Browser JS | Presentation only |
| Access control | RLS policies | Database level, can't be bypassed |

---

*This document covers every component, every piece of logic, and every design decision in the Smart Waste Management System. All source code is included inline.*
