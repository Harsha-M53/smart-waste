# Smart Waste Management System (SDG 11)

A cloud-hosted dashboard where **simulated smart bins** stream fill levels to the cloud. A serverless database trigger flags bins at **80%+ as Critical**, raises a **one-time in-app alert** for the assigned worker, and every open browser updates **instantly**. Three roles, one login: **Admin, Worker, Customer**.

SDG 11 (Sustainable Cities), target 11.6: reduce the environmental impact of cities through better waste management.

```
smart-waste/
├── supabase/
│   ├── schema.sql      tables, security rules (RLS), cloud trigger, Mark Emptied, realtime
│   └── seed.sql        demo users' roles, 10 bins, history, 5 pickups, sample report
├── simulator/
│   ├── simulator.py    on-demand Python CLI (nothing runs in a loop)
│   ├── requirements.txt
│   └── .env.example    copy to .env (git-ignored)
├── web/                static site: index.html, style.css, app.js, config.js
└── docs/               architecture.svg, ARCHITECTURE.md, BUILD_PLAN.md
```

## Setup (about 20 minutes)

### 1. Supabase project
1. Create a free project at supabase.com. Keep the Project URL, the **anon** key and the **service_role** key (Project Settings → API).
2. Authentication → Providers → Email → turn **off** "Confirm email".
3. SQL Editor → paste `supabase/schema.sql` → Run.
4. Authentication → Users → **Add user** (tick *Auto Confirm User*) for these five, any password, e.g. `Demo@12345`:
   `admin@demo.com`, `worker1@demo.com`, `worker2@demo.com`, `cust1@demo.com`, `cust2@demo.com`
5. SQL Editor → paste `supabase/seed.sql` → Run. Re-run it any time to reset the demo data (do it on the morning of the demo).

### 2. Website
```bash
cd web
# edit config.js: put your Project URL and the ANON key (never the service_role key)
python -m http.server 8000      # open http://localhost:8000
```
Deploy by dragging the `web/` folder onto Netlify, or publish it with GitHub Pages.

### 3. Simulator
```bash
cd simulator
pip install -r requirements.txt
cp .env.example .env            # fill SUPABASE_URL and SUPABASE_SERVICE_KEY
python simulator.py status
python simulator.py set 3 72            # bin 3 -> 72% (Amber)
python simulator.py demo 3              # 45 -> 72 -> 88, one step per Enter key
python simulator.py nudge               # random small change on every bin
python simulator.py empty-reading 3     # ~2% reading: verifies a Mark Emptied click
```

## Demo accounts
| Role | Login | Sees |
|---|---|---|
| Admin | admin@demo.com | everything: cards, bin table, assign workers, alerts, reports, pickups, chart |
| Worker | worker1@demo.com / worker2@demo.com | own bins (critical first), Mark Emptied, assigned reports, notifications |
| Customer | cust1@demo.com / cust2@demo.com (or sign up) | bins in own zone, file and track reports |

## Behaviour to remember
- **Thresholds:** below 50 Green, 50-79 Amber, 80+ Critical. "Bins needing pickup" counts 80+.
- **Alert once:** the `alert_sent` flag stops repeats. It resets when the bin is emptied or drops below 80.
- **Mark Emptied** is one atomic database action: fill → 0, flag cleared, pickup logged, alert resolved.
- **Verified pickups:** a later reading under 10% (within 10 minutes) flips the pickup to Verified.
- **Emptied today** counts pickups since midnight IST, so it resets itself.

## Security notes
- `simulator/.env` holds the powerful `service_role` key. It is in `.gitignore`. Never put it in `web/`.
- `web/config.js` holds only the public anon key, which is designed to be public. Access control is enforced by Row Level Security in `schema.sql`.
- Free Supabase projects pause after about a week of inactivity. Open the project the day before your demo. Check Supabase's pricing page for current free-tier limits.

See `docs/BUILD_PLAN.md` for the phase checklist, demo script and report outline.
