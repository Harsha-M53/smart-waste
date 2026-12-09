/* Smart Waste Management - web app (plain JS, no build step).
   One login page; the user's role (from the `profiles` table) decides which dashboard is shown.
   Real security is enforced by Row Level Security in the database, not by this file. */

const sb = supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);

// Thresholds - keep identical to bin_status() in supabase/schema.sql
const CRITICAL_AT = 80, AMBER_AT = 50;
const statusOf = (p) => (p >= CRITICAL_AT ? "Critical" : p >= AMBER_AT ? "Amber" : "Green");

const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const fmt = (t) => new Date(t).toLocaleString("en-IN", { timeZone: "Asia/Kolkata", day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit" });

let me = null;          // { id, name, role, zone }
let channel = null;
let chart = null;
let refreshTimer = null;

/* ------------------------------------------------------------------ AUTH */
let signupMode = false;
function setMode(signup) {
  signupMode = signup;
  $("signupFields").hidden = !signup;
  $("authBtn").textContent = signup ? "Create account" : "Log in";
  $("authToggle").textContent = signup ? "Already have an account? Log in" : "New citizen? Create an account";
  $("aPass").autocomplete = signup ? "new-password" : "current-password";
  $("authMsg").textContent = "";
}
$("authToggle").onclick = (e) => { e.preventDefault(); setMode(!signupMode); };

$("authForm").onsubmit = async (e) => {
  e.preventDefault();
  const email = $("aEmail").value.trim(), password = $("aPass").value;
  const msg = $("authMsg"); msg.className = "msg"; msg.textContent = "Please wait...";
  if (signupMode) {
    const { data, error } = await sb.auth.signUp({
      email, password, options: { data: { name: $("aName").value.trim(), zone: $("aZone").value } },
    });
    if (error) { msg.textContent = error.message; return; }
    if (!data.session) { msg.className = "msg ok"; msg.textContent = "Account created. Check your email to confirm, then log in."; return; }
  } else {
    const { error } = await sb.auth.signInWithPassword({ email, password });
    if (error) { msg.textContent = error.message; return; }
  }
  msg.textContent = "";
};

$("logoutBtn").onclick = () => sb.auth.signOut();

sb.auth.onAuthStateChange((_event, session) => {
  // never call supabase inside this callback directly (can deadlock); defer
  setTimeout(() => (session ? startApp(session.user) : stopApp()), 0);
});

/* ------------------------------------------------------------------ START / STOP */
async function startApp(user) {
  const { data: p, error } = await sb.from("profiles").select("id,name,role,zone").eq("id", user.id).single();
  if (error || !p) { $("authMsg").textContent = "Could not load your profile."; await sb.auth.signOut(); return; }
  me = p;
  for (const v of ["authView", "adminView", "workerView", "customerView"]) $(v).hidden = true;
  $("topbar").hidden = false;
  $("whoName").textContent = me.name || user.email;
  $("whoRole").textContent = me.role;
  $(`${me.role}View`).hidden = false;
  if (me.role === "customer") { $("custZone").textContent = me.zone || "your area"; }
  await refresh();
  subscribe();
}

function stopApp() {
  me = null;
  if (channel) { sb.removeChannel(channel); channel = null; }
  $("topbar").hidden = true;
  for (const v of ["adminView", "workerView", "customerView"]) $(v).hidden = true;
  $("authView").hidden = false;
}

/* ------------------------------------------------------------------ REALTIME */
function subscribe() {
  if (channel) sb.removeChannel(channel);
  channel = sb.channel("live-" + me.id)
    .on("postgres_changes", { event: "*", schema: "public", table: "bins" }, refreshSoon)
    .on("postgres_changes", { event: "*", schema: "public", table: "reports" }, refreshSoon)
    .on("postgres_changes", { event: "*", schema: "public", table: "pickups" }, refreshSoon)
    .on("postgres_changes", { event: "*", schema: "public", table: "notifications" }, (payload) => {
      if (payload.eventType === "INSERT") toast(payload.new.message, payload.new.type === "bin_critical" ? "" : "info");
      refreshSoon();
    })
    .subscribe();
}
function refreshSoon() { clearTimeout(refreshTimer); refreshTimer = setTimeout(refresh, 150); }

function toast(text, cls = "") {
  const t = document.createElement("div");
  t.className = "toast " + cls;
  t.textContent = (cls ? "ℹ " : "🚨 ") + text;
  $("toasts").appendChild(t);
  setTimeout(() => t.remove(), 7000);
}

/* ------------------------------------------------------------------ DATA REFRESH */
async function refresh() {
  if (!me) return;
  try {
    if (me.role === "admin") await renderAdmin();
    else if (me.role === "worker") await renderWorker();
    else await renderCustomer();
  } catch (e) { console.error(e); }
}

const bar = (p) => `<span class="pct">${p}%</span><span class="bar ${statusOf(p)}"><i style="width:${p}%"></i></span>`;
const pill = (s) => `<span class="pill ${s}">${s}</span>`;
const stat = (n, l, cls = "") => `<div class="stat ${cls}"><div class="n">${n}</div><div class="l">${l}</div></div>`;
const setBell = (n) => { const b = $("bellCount"); b.textContent = n; b.className = n ? "" : "zero"; };

/* ------------------------------------------------------------------ ADMIN */
async function renderAdmin() {
  const [bins, workers, notifs, reports, pickups, today] = await Promise.all([
    sb.from("bins").select("*").order("id"),
    sb.from("profiles").select("id,name").eq("role", "worker").order("name"),
    sb.from("notifications").select("*, bins(label)").eq("type", "bin_critical").order("created_at", { ascending: false }).limit(15),
    sb.from("reports").select("*, bins(label), customer:profiles!reports_customer_id_fkey(name)").order("created_at", { ascending: false }),
    sb.from("pickups").select("*, bins(label), emptier:profiles!pickups_emptied_by_fkey(name)").order("emptied_at", { ascending: false }).limit(10),
    sb.rpc("emptied_today", { mine: false }),
  ]);
  const B = bins.data || [], W = workers.data || [];
  const needing = B.filter((b) => b.fill_percent >= CRITICAL_AT).length;

  $("adminCards").innerHTML =
    stat(B.length, "Total bins") + stat(needing, "Bins needing pickup (80%+)", needing ? "red" : "") + stat(today.data ?? 0, "Bins emptied today");
  setBell((notifs.data || []).filter((n) => !n.resolved).length);

  const wOpts = (sel) => `<option value="">- unassigned -</option>` + W.map((w) => `<option value="${w.id}" ${w.id === sel ? "selected" : ""}>${esc(w.name)}</option>`).join("");
  $("adminBins").innerHTML = `<table><thead><tr><th>Bin</th><th>Location</th><th>Zone</th><th>Fill</th><th>Status</th><th>Worker</th><th></th></tr></thead><tbody>` +
    B.map((b) => `<tr>
      <td><b>${esc(b.label)}</b></td><td>${esc(b.location)}</td><td>${esc(b.zone)}</td>
      <td>${bar(b.fill_percent)}</td><td>${pill(b.status)}</td>
      <td><select data-assign-bin="${b.id}">${wOpts(b.assigned_worker)}</select></td>
      <td>${b.fill_percent >= AMBER_AT ? `<button class="${b.status === "Critical" ? "danger" : ""}" data-empty="${b.id}">Mark Emptied</button>` : ""}</td></tr>`).join("") +
    `</tbody></table>`;

  // chart bin selector (keep current choice)
  const sel = $("chartBin"), cur = sel.value;
  sel.innerHTML = B.map((b) => `<option value="${b.id}">${esc(b.label)} - ${esc(b.location)}</option>`).join("");
  if (cur && B.some((b) => String(b.id) === cur)) sel.value = cur;
  drawChart(sel.value);

  $("adminAlerts").innerHTML = (notifs.data || []).map((n) => `<div class="row"><div>${esc(n.message)}<div class="t">${fmt(n.created_at)}</div></div>
    <span class="pill ${n.resolved ? "ok" : "Critical"}">${n.resolved ? "Resolved" : "Open"}</span></div>`).join("") || `<div class="empty">No alerts yet.</div>`;

  const R = reports.data || [];
  $("adminReports").innerHTML = R.map((r) => `<div class="row"><div>
      <b>${esc(r.type)}</b> ${r.bins ? "· " + esc(r.bins.label) : ""} <span class="pill ${r.status === "Completed" ? "ok" : r.status === "Assigned" ? "warn" : ""}">${r.status}</span>
      <div>${esc(r.description)}</div><div class="t">by ${esc(r.customer?.name || "citizen")} · ${fmt(r.created_at)}</div></div>
      ${r.status === "Completed" ? "" : `<select data-assign-report="${r.id}">${wOpts(r.assigned_worker)}</select>`}</div>`).join("") || `<div class="empty">No reports.</div>`;

  $("adminPickups").innerHTML = (pickups.data || []).map((p) => `<div class="row"><div><b>${esc(p.bins?.label || "Bin")}</b> emptied by ${esc(p.emptier?.name || "-")}
      <div class="t">${fmt(p.emptied_at)}</div></div><span class="pill ${p.verified ? "ok" : "warn"}">${p.verified ? "Verified ✓" : "Unverified"}</span></div>`).join("") || `<div class="empty">No pickups yet.</div>`;
}

async function drawChart(binId) {
  if (!binId) return;
  const { data } = await sb.from("readings").select("fill_percent,created_at").eq("bin_id", binId).order("created_at", { ascending: false }).limit(40);
  const rows = (data || []).reverse();
  const labels = rows.map((r) => new Date(r.created_at).toLocaleTimeString("en-IN", { timeZone: "Asia/Kolkata", hour: "2-digit", minute: "2-digit" }));
  const line = (v, color) => ({ data: rows.map(() => v), borderColor: color, borderDash: [5, 4], borderWidth: 1, pointRadius: 0 });
  if (chart) chart.destroy();
  chart = new Chart($("histChart"), {
    type: "line",
    data: { labels, datasets: [
      { label: "Fill %", data: rows.map((r) => r.fill_percent), borderColor: "#1f7a4d", backgroundColor: "#1f7a4d22", fill: true, tension: .25, pointRadius: 2 },
      line(CRITICAL_AT, "#d6402f"), line(AMBER_AT, "#e0a100"),
    ] },
    options: { responsive: true, maintainAspectRatio: false, animation: false, scales: { y: { min: 0, max: 100 } }, plugins: { legend: { display: false } } },
  });
}
$("chartBin").onchange = () => drawChart($("chartBin").value);

/* ------------------------------------------------------------------ WORKER */
async function renderWorker() {
  const [bins, reports, notifs, mine] = await Promise.all([
    sb.from("bins").select("*").order("fill_percent", { ascending: false }),
    sb.from("reports").select("*, bins(label)").eq("assigned_worker", me.id).neq("status", "Completed").order("created_at"),
    sb.from("notifications").select("*").eq("recipient", me.id).order("created_at", { ascending: false }).limit(20),
    sb.rpc("emptied_today", { mine: true }),
  ]);
  const B = bins.data || [];
  const crit = B.filter((b) => b.status === "Critical"), amb = B.filter((b) => b.status === "Amber"), ok = B.length - crit.length - amb.length;
  const unread = (notifs.data || []).filter((n) => !n.read).length;
  setBell(unread);

  $("workerCards").innerHTML = stat(B.length, "My bins") + stat(crit.length, "Critical - pickup now", crit.length ? "red" : "") + stat(mine.data ?? 0, "Emptied by me today");

  const row = (b, cls) => `<div class="row ${cls}"><div><b>${esc(b.label)}</b> · ${esc(b.location)}<div class="t">${esc(b.zone)}</div></div>
    <div>${bar(b.fill_percent)} <button class="${cls === "crit" ? "danger" : ""}" data-empty="${b.id}">Mark Emptied</button></div></div>`;
  $("workerQueue").innerHTML =
    (crit.length ? `<div class="q-title">Critical - pickup now</div>` + crit.map((b) => row(b, "crit")).join("") : "") +
    (amb.length ? `<div class="q-title">Coming up (amber)</div>` + amb.map((b) => row(b, "amb")).join("") : "") +
    `<div class="t" style="margin-top:10px">${ok} bin(s) below 50% - no action needed.</div>`;

  $("workerReports").innerHTML = (reports.data || []).map((r) => `<div class="row"><div><b>${esc(r.type)}</b> ${r.bins ? "· " + esc(r.bins.label) : ""}
    <div>${esc(r.description)}</div><div class="t">${fmt(r.created_at)}</div></div><button data-done="${r.id}">Mark done</button></div>`).join("") || `<div class="empty">No reports assigned to you.</div>`;

  $("workerNotifs").innerHTML = (notifs.data || []).map((n) => `<div class="row"><div>${n.read ? "" : "<b>● </b>"}${esc(n.message)}<div class="t">${fmt(n.created_at)}</div></div>
    <span class="pill ${n.resolved ? "ok" : "Critical"}">${n.resolved ? "Resolved" : "Open"}</span></div>`).join("") || `<div class="empty">Nothing yet.</div>`;
}
$("markRead").onclick = async () => { await sb.from("notifications").update({ read: true }).eq("recipient", me.id).eq("read", false); refresh(); };

/* ------------------------------------------------------------------ CUSTOMER */
async function renderCustomer() {
  const [bins, reports] = await Promise.all([
    sb.from("bins").select("id,label,location,fill_percent,status").order("id"),
    sb.from("reports").select("*, bins(label)").order("created_at", { ascending: false }),
  ]);
  const B = bins.data || [];
  $("custBins").innerHTML = B.map((b) => `<div class="bincard"><b>${esc(b.label)}</b> ${pill(b.status)}<div class="t muted">${esc(b.location)}</div>${bar(b.fill_percent)}</div>`).join("") || `<div class="empty">No bins in your area.</div>`;

  const sel = $("rBin"), cur = sel.value;
  sel.innerHTML = `<option value="">- not about a specific bin -</option>` + B.map((b) => `<option value="${b.id}">${esc(b.label)} - ${esc(b.location)}</option>`).join("");
  sel.value = cur;

  $("custReports").innerHTML = (reports.data || []).map((r) => `<div class="row"><div><b>${esc(r.type)}</b> ${r.bins ? "· " + esc(r.bins.label) : ""}
    <div>${esc(r.description)}</div><div class="t">${fmt(r.created_at)}</div></div>
    <span class="pill ${r.status === "Completed" ? "ok" : r.status === "Assigned" ? "warn" : ""}">${r.status}</span></div>`).join("") || `<div class="empty">You have not filed any reports.</div>`;
}

$("reportForm").onsubmit = async (e) => {
  e.preventDefault();
  const m = $("reportMsg"); m.className = "msg";
  const { error } = await sb.from("reports").insert({
    customer_id: me.id, bin_id: $("rBin").value ? Number($("rBin").value) : null,
    type: $("rType").value, description: $("rDesc").value.trim(),
  });
  if (error) { m.textContent = error.message; return; }
  m.className = "msg ok"; m.textContent = "Report submitted. Thank you!";
  $("rDesc").value = "";
  refresh();
};

/* ------------------------------------------------------------------ BUTTON ACTIONS (event delegation) */
document.addEventListener("click", async (e) => {
  const empty = e.target.closest("[data-empty]"), done = e.target.closest("[data-done]");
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

document.addEventListener("change", async (e) => {
  const ab = e.target.dataset.assignBin, ar = e.target.dataset.assignReport;
  const val = e.target.value || null;
  if (ab) {
    const { error } = await sb.from("bins").update({ assigned_worker: val }).eq("id", Number(ab));
    toast(error ? error.message : "Bin assignment updated", "info");
  }
  if (ar) {
    const { error } = await sb.from("reports").update({ assigned_worker: val }).eq("id", Number(ar));
    toast(error ? error.message : "Report assigned - worker notified", "info");
  }
  refresh();
});
