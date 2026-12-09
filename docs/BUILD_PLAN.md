# Build Plan (solo, about 2.5 weeks)

Rule: finish each phase's "done when" check before moving on. The core demo works at the end of Phase 3.

## Phase 1 - Cloud setup (Days 1-2)
- [ ] Create a free Supabase project (note the Project URL, `anon` key, `service_role` key).
- [ ] Authentication → Providers → Email: **turn off "Confirm email"** (so demo sign-ups work instantly).
- [ ] Run `supabase/schema.sql` in the SQL Editor.
- [ ] Create the 5 demo users (Authentication → Add user, tick Auto Confirm), then run `supabase/seed.sql`.
- **Done when:** Table Editor shows 10 bins, 5 pickups, 2 alerts, and roles are set on `profiles`.

## Phase 2 - Simulator + live data (Days 3-5)
- [ ] `cd simulator`, install requirements, fill `.env`.
- [ ] `python simulator.py status`, then `set 3 72`.
- **Done when:** the `bins` row for bin 3 changes in the dashboard of Supabase, and `python simulator.py set 3 88` creates exactly one notification (and a second `set 3 90` creates none).

## Phase 3 - Dashboard + real-time (Days 5-9)
- [ ] Copy `web/config.example.js` to `web/config.js` and fill in URL + anon key.
- [ ] Serve locally: `cd web && python -m http.server 8000`, open `http://localhost:8000`.
- [ ] Log in as admin. Open two tabs side by side.
- **Done when:** running `simulator.py set 1 50` changes the bar in both tabs with no refresh.

## Phase 4 - Roles, Mark Emptied, reports (Days 9-13)
- [ ] Worker view: critical-first queue, **Mark Emptied** (count 5 → 6), verified badge after `empty-reading`.
- [ ] Customer view: zone bins, file a report. Admin assigns it, worker gets the toast, marks done.
- **Done when:** the full rehearsal flow below runs without touching the database by hand.

## Phase 5 - Deploy + polish (Days 14-16)
- [ ] Deploy the `web/` folder to Netlify (drag and drop) or GitHub Pages.
- [ ] Test the public URL on a phone and a second laptop.
- [ ] Re-run `seed.sql` on the **morning of the demo** (so the "emptied today" count starts at 5), and open the Supabase project to make sure it is not paused.

## Phase 6 - Report + rehearsal (Days 16-18)
- [ ] Screenshots, architecture diagram (`docs/architecture.svg`), limitations, SDG 11.6 impact.
- [ ] Rehearse twice. Record a 2-minute backup screen recording.

## Demo script (about 4 minutes)

1. **Customer** tab: show bins in Zone A, file a report ("Overfilled").
2. **Admin** tab: cards read 10 / 2 / 5. Open Reports, assign it to Worker Ravi.
3. **Worker** tab (side by side): toast "New report assigned" and the badge lights up.
4. Terminal: `python simulator.py demo 3`, press Enter for 45%, then 72% (bar goes amber), then 88%.
5. Bar turns **red** in all tabs, alert toast appears for the worker, alert log shows the entry. Press Enter again or send another high reading to show **no duplicate alert**.
6. **Worker**: click **Mark Emptied** on Bin #03. Bar drops to 0% green, card **Bins Emptied Today 5 → 6**.
7. Terminal: `python simulator.py empty-reading 3`. The pickup flips to **Verified ✓** in the admin's pickup list.
8. Show the history chart and the architecture diagram, then explain trigger → realtime.

## Report outline
1. Problem and SDG 11.6 link (fixed-schedule collection wastes trips and lets bins overflow; sensor-driven pickup cuts both).
2. Architecture (diagram) and why serverless/event-driven.
3. Database design and security (RLS).
4. Implementation and screenshots.
5. Results: the demo flow, the `alert_sent` once-only alert, before/after reasoning.
6. **Limitations:** simulated data, in-app alerts reach only logged-in users, free-tier limits, no map, no photo upload.
7. Future scope: real ESP32 + ultrasonic sensors, email/SMS/push alerts, route optimization, map view, fill prediction.
