# Architecture

Diagram: `docs/architecture.svg` (also below as Mermaid, which GitHub renders automatically).

```mermaid
flowchart LR
  SIM["Python simulator<br/>(on demand, fake readings)"] -- "1. INSERT reading (HTTPS)" --> API
  subgraph SB["Supabase cloud (free tier)"]
    API["REST API / RPC"] --> DB[("PostgreSQL<br/>bins, readings, pickups,<br/>reports, notifications, profiles")]
    DB -- "2. trigger fires" --> FN["process_reading()<br/>cloud function"]
    FN -- "3. update bin, alert once,<br/>verify pickup" --> DB
    DB -- "4. row changes" --> RT["Realtime<br/>WebSocket"]
    AUTH["Auth + Row Level Security<br/>(role-based access)"] -.protects.- DB
  end
  HOST["Static hosting<br/>Netlify / GitHub Pages"] --> WEB
  RT -- "push, no refresh" --> WEB["Browser dashboards<br/>Admin | Worker | Customer"]
  WEB -- "5. read data / Mark Emptied (RPC)" --> API
```

## Data flow (the demo story)

1. You run `python simulator.py demo 3` and press Enter. A row `(bin 3, 88%)` is inserted into `readings`.
2. The insert fires the database trigger `process_reading()`, which is the serverless, event-driven "cloud function".
3. Inside it, in one transaction:
   - `fill ≥ 80` and `alert_sent = false` → bin becomes **Critical**, `alert_sent = true`, and **one** `bin_critical` notification is written for the assigned worker.
   - `fill < 80` → `alert_sent` is reset to `false` and any open alert for that bin is marked resolved.
   - a reading `< 10%` shortly after a "Mark Emptied" click marks that pickup **Verified**.
4. Supabase Realtime pushes the changed rows over WebSocket to every open browser tab, so the bar turns red and a toast pops up with no refresh.
5. The worker clicks **Mark Emptied**, which calls the database function `mark_emptied()`. In one atomic transaction it sets fill to 0, clears `alert_sent`, logs the pickup (Unverified) and resolves the alert. Realtime updates every tab, and **Bins Emptied Today** goes 5 → 6.

## Rules defined in one place

| Rule | Where |
|---|---|
| Green < 50, Amber 50-79, Critical ≥ 80 | `bin_status()` in `schema.sql` (mirrored by two constants in `app.js`) |
| "Bins needing pickup" | bins with fill ≥ 80 |
| "Emptied today" | pickups since midnight **IST**; resets by itself, no scheduled job |
| "Low reading" that verifies a pickup | fill < 10% within 10 minutes of the pickup |

## Tables

| Table | Purpose |
|---|---|
| `profiles` | one row per user: name, **role** (admin/worker/customer), zone |
| `bins` | label, text location, zone, fill %, status, assigned worker, `alert_sent` |
| `readings` | every sensor reading (feeds the history chart) |
| `pickups` | who emptied which bin and when, plus `verified` |
| `reports` | customer reports: Pending → Assigned → Completed |
| `notifications` | in-app alerts for bins and assigned reports |

## Security model

- Passwords and sessions are handled by Supabase Auth. New sign-ups are always `customer`; admin and worker accounts are promoted in SQL (`seed.sql`).
- **Row Level Security** enforces who can see what: admin sees everything, a worker sees only their bins/pickups/notifications, a customer sees only bins in their zone and their own reports.
- Browsers cannot write readings, change fills, or change roles. They can only call `mark_emptied()` and `complete_report()`, which check the caller's role inside the database.
- The website holds only the public **anon** key. The powerful **service_role** key lives only in `simulator/.env` (git-ignored).
