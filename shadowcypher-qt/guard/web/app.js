'use strict';
// ShadowCypher Guard dashboard. Everything shown comes from the box's API and
// is put on the page as text, never as HTML: names devices look up can be
// chosen by anyone on the internet.

const $ = (id) => document.getElementById(id);

const TITLES = {
  router_impersonated: 'Someone is pretending to be your router',
  router_changed: 'Your router changed',
  address_conflict: 'Two devices on one address',
  address_hoarding: 'One device claiming many addresses',
  new_device: 'New device on the network',
  rogue_dhcp: 'Another device is handing out network settings',
  rogue_router: 'A new IPv6 router appeared',
  router_dns_changed: 'The IPv6 router changed its DNS servers',
};

function el(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === 'class') e.className = v;
    else if (k === 'on') for (const [ev, fn] of Object.entries(v)) e.addEventListener(ev, fn);
    else if (v !== undefined && v !== null) e.setAttribute(k, v);
  }
  for (const c of children) if (c !== null && c !== undefined) e.append(c instanceof Node ? c : String(c));
  return e;
}

async function api(path, body) {
  const opts = body === undefined ? {} : {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-ShadowCypher': '1' },
    body: JSON.stringify(body),
  };
  const res = await fetch('/api/' + path, { credentials: 'same-origin', cache: 'no-store', ...opts });
  let data = {};
  try { data = await res.json(); } catch { /* an empty or broken reply */ }
  if (res.status === 401 && path !== 'login' && path !== 'setup' && path !== 'password') {
    showGate();
    throw new Error('signed out');
  }
  if (!res.ok) throw new Error(data.error || 'The box said no (' + res.status + ').');
  return data;
}

const fmt = new Intl.NumberFormat();
function when(iso) {
  if (!iso) return '';
  const t = new Date(iso);
  const s = Math.round((Date.now() - t.getTime()) / 1000);
  if (s < 10) return 'just now';
  if (s < 60) return s + ' s ago';
  if (s < 3600) return Math.round(s / 60) + ' min ago';
  if (s < 86400) return Math.round(s / 3600) + ' h ago';
  return t.toLocaleDateString();
}
function clock(iso) {
  return iso ? new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' }) : '';
}

// ── Sign in ───────────────────────────────────────────────────────────────────

let session = null;

async function showGate() {
  stopRefresh();
  session = await api('session');
  document.querySelectorAll('.fp').forEach((n) => { n.textContent = session.fingerprint || ''; });
  $('app').hidden = true;
  $('signout').hidden = !session.signed_in;
  $('state').hidden = true;
  if (session.signed_in) return showApp();
  $('setup').hidden = !session.setup_needed;
  $('login').hidden = session.setup_needed;
}

function formHandler(form, run) {
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const error = form.querySelector('.error');
    const button = form.querySelector('button[type=submit]');
    error.textContent = '';
    button.disabled = true;
    try { await run(new FormData(form), error); }
    catch (e) { error.textContent = e.message; }
    finally { button.disabled = false; }
  });
}

formHandler($('setup-form'), async (f, error) => {
  if (f.get('password') !== f.get('again')) { error.textContent = 'The two passwords are different.'; return; }
  await api('setup', { code: f.get('code'), password: f.get('password') });
  $('setup-form').reset();
  await showGate();
});

formHandler($('login-form'), async (f) => {
  await api('login', { password: f.get('password') });
  $('login-form').reset();
  await showGate();
});

formHandler($('password-form'), async (f, error) => {
  await api('password', { current: f.get('current'), next: f.get('next') });
  $('password-form').reset();
  error.textContent = 'Changed. Other devices signed in with the old password are signed out.';
});

$('signout').addEventListener('click', async () => {
  await api('logout', {});
  await showGate();
});

// ── The dashboard ─────────────────────────────────────────────────────────────

let timer = null;
function stopRefresh() { if (timer) clearInterval(timer); timer = null; }

async function showApp() {
  $('setup').hidden = true;
  $('login').hidden = true;
  $('app').hidden = false;
  $('signout').hidden = false;
  await refresh();
  stopRefresh();
  timer = setInterval(() => { if (!document.hidden) refresh().catch(() => {}); }, 5000);
}

async function refresh() {
  const [overview, incidents, devices, queries] = await Promise.all([
    api('overview'), api('incidents'), api('devices'), api('queries'),
  ]);
  renderOverview(overview, devices.devices);
  renderIncidents(incidents.incidents);
  renderDevices(devices.devices);
  renderQueries(queries.queries);
}

function renderOverview(o, devices) {
  const dns = o.dns || {};
  const net = o.network || {};
  const open = o.open_incidents || 0;

  $('t-queries').textContent = fmt.format(dns.queries || 0);
  $('t-since').textContent = dns.since ? 'since ' + new Date(dns.since).toLocaleString() : '';
  $('t-blocked').textContent = fmt.format(dns.blocked || 0);
  $('t-share').textContent = dns.queries ? Math.round((100 * dns.blocked) / dns.queries) + '% of lookups' : '';
  $('t-devices').textContent = fmt.format(devices.length);
  $('t-learning').textContent = net.learning ? 'still learning the network' : '';
  $('t-incidents').textContent = fmt.format(open);

  // The header says the one thing that matters most right now.
  const state = $('state');
  state.hidden = false;
  if (net.repairing) {
    state.textContent = 'Under attack';
    state.className = 'chip danger';
  } else if (!dns.blocking) {
    state.textContent = o.paused_until ? 'Blocking paused' : 'Blocking off';
    state.className = 'chip caution';
  } else {
    state.textContent = 'Protected';
    state.className = 'chip safe';
  }
  const alert = $('alert');
  alert.hidden = !net.repairing;
  alert.textContent = net.repairing
    ? 'A device is pretending to be your router. The Guard is telling every device where the real router is ' +
      'and has sent ' + fmt.format(net.repairs_sent || 0) + ' corrections. Find the device in Incidents and unplug it.'
    : '';

  const bs = $('blocking-state');
  if (dns.blocking) bs.textContent = 'On. Ads, trackers and malware hosts are blocked for every device that uses this box for DNS.';
  else if (o.paused_until) bs.textContent = 'Paused until ' + new Date(o.paused_until).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) + '.';
  else bs.textContent = 'Off. Lookups still go out encrypted, but nothing is blocked.';
  const toggle = $('toggle-blocking');
  toggle.textContent = dns.blocking ? 'Turn off' : 'Turn on';
  toggle.className = dns.blocking ? 'ghost' : '';
  toggle.onclick = () => act('blocking', { enabled: !dns.blocking });
  $('pause-10').hidden = $('pause-60').hidden = !dns.blocking;

  const lists = $('lists');
  lists.replaceChildren(...(o.lists || []).map((l) => el('li', {},
    el('span', { class: 'what' }, l.name, l.error ? el('span', { class: 'fine' }, ' · last update failed: ' + l.error) : null),
    el('span', { class: 'fine' }, fmt.format(l.entries) + ' names' + (l.updated ? ' · ' + when(l.updated) : '')))));
  $('upstream').textContent = 'Everything not blocked is looked up through ' + (dns.upstream || 'the upstream') +
    '. ' + (dns.home_names && dns.home_names !== 'not looked up'
      ? 'Names on your own network go to the ' + dns.home_names + '.'
      : 'Names on your own network are not looked up.');

  const facts = [
    ['Box', (net.address || '–') + (net.interface ? ' on ' + net.interface : '')],
    ['Router', net.router ? net.router + (net.router_mac ? ' (' + net.router_mac + ')' : '') : 'not found'],
    ['ARP watch', net.arp_watch ? 'on' + (net.last_sweep ? ', last sweep ' + when(net.last_sweep) : '') : 'off'],
    ['Router protection', net.repair ? (net.repairing ? 'pushing back now' : 'ready') : 'off in settings'],
    ['DHCP check', net.dhcp_probe ? (net.last_dhcp_probe ? when(net.last_dhcp_probe) + ': ' + dhcpText(net.dhcp_offers) : 'soon') : 'off'],
    ['IPv6 routers', net.ipv6_watch ? 'listening' : 'off'],
  ];
  if (net.problems) facts.push(['Cannot', net.problems]);
  $('network').replaceChildren(...facts.flatMap(([k, v]) => [el('dt', {}, k), el('dd', {}, v)]));

  const top = $('top');
  const rows = (dns.top_blocked || []).map((t) => el('tr', {},
    el('td', { class: 'name' }, t.name), el('td', { class: 'num' }, fmt.format(t.count)),
    el('td', {}, el('button', { class: 'small ghost', on: { click: () => allow(t.name) } }, 'Allow'))));
  top.replaceChildren(...(rows.length ? rows : [el('tr', {}, el('td', { colspan: 3, class: 'fine' }, 'Nothing blocked yet.'))]));

  const allowed = $('allowed');
  allowed.replaceChildren(...(o.allow || []).map((name) => el('li', {},
    el('span', { class: 'what mono' }, name),
    el('button', { class: 'small ghost', on: { click: () => act('allow/remove', { name }) } }, 'Remove'))));
}

function dhcpText(offers) {
  if (!offers || !offers.length) return 'no server answered';
  return offers.map((o) => o.server).join(', ') + ' answered';
}

function renderIncidents(list) {
  const ol = $('incidents');
  ol.replaceChildren(...list.slice(0, 100).map((i) => {
    const done = i.status !== 'open';
    return el('li', { class: 'incident ' + i.severity + (done ? ' done' : '') },
      el('div', { class: 'top' },
        el('span', { class: 'pill ' + i.severity }, i.severity),
        el('span', { class: 'title' }, TITLES[i.type] || i.type),
        done ? el('span', { class: 'fine' }, 'acknowledged')
             : el('button', { class: 'small ghost', on: { click: () => act('incidents/ack', { id: i.id }) } }, 'Acknowledge')),
      el('div', {}, i.description),
      el('div', { class: 'meta' }, 'First ' + when(i.first_seen) + (i.count > 1 ? ' · seen ' + i.count + ' times, last ' + when(i.last_seen) : '')));
  }));
  $('no-incidents').hidden = list.some((i) => i.status === 'open');
  $('ack-all').hidden = !list.some((i) => i.status === 'open');
  const open = list.filter((i) => i.status === 'open');
  const worst = open.find((i) => i.severity === 'high') || open.find((i) => i.severity === 'medium') || open[0];
  $('t-worst').textContent = worst ? (TITLES[worst.type] || worst.type) : 'all clear';
}

function renderDevices(list) {
  const rows = list.map((d) => el('tr', {},
    el('td', {}, d.ip || '', d.router ? el('span', { class: 'tag' }, 'router') : null),
    el('td', { class: 'mono' }, d.mac || '–'),
    el('td', {}, when(d.first_seen) || '–'),
    el('td', {}, when(d.last_seen) || '–'),
    el('td', { class: 'num' }, fmt.format(d.queries || 0)),
    el('td', { class: 'num' }, fmt.format(d.blocked || 0))));
  $('devices').replaceChildren(...(rows.length ? rows : [el('tr', {}, el('td', { colspan: 6, class: 'fine' }, 'No devices seen yet.'))]));
}

function renderQueries(list) {
  const onlyBlocked = $('only-blocked').checked;
  const rows = list.filter((q) => !onlyBlocked || q.result === 'blocked').slice(0, 200).map((q) => el('tr', {},
    el('td', {}, clock(q.at)),
    el('td', {}, q.client),
    el('td', { class: 'name' }, q.name),
    el('td', {}, q.type),
    el('td', { class: 'result-' + q.result, title: q.reason || '' }, q.result + (q.reason ? ' · ' + q.reason : '')),
    el('td', {}, q.result === 'blocked' && q.name ? el('button', { class: 'small ghost', on: { click: () => allow(q.name) } }, 'Allow') : null)));
  $('queries').replaceChildren(...(rows.length ? rows : [el('tr', {}, el('td', { colspan: 6, class: 'fine' }, 'No lookups yet.'))]));
}

async function act(path, body) {
  try { await api(path, body); await refresh(); }
  catch (e) { if (e.message !== 'signed out') window.alert(e.message); }
}

function allow(name) {
  if (window.confirm('Stop blocking ' + name + ' and everything under it?')) act('allow', { name });
}

$('pause-10').addEventListener('click', () => act('blocking', { enabled: false, minutes: 10 }));
$('pause-60').addEventListener('click', () => act('blocking', { enabled: false, minutes: 60 }));
$('update-lists').addEventListener('click', () => act('lists/update', {}));
$('ack-all').addEventListener('click', () => act('incidents/ack', { all: true }));
$('only-blocked').addEventListener('change', () => api('queries').then((q) => renderQueries(q.queries)).catch(() => {}));
formHandlerAllow();

function formHandlerAllow() {
  const form = $('allow-form');
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const name = new FormData(form).get('name');
    await act('allow', { name });
    form.reset();
  });
}

showGate().catch((e) => { document.body.append(el('p', { class: 'error' }, 'Cannot reach the box: ' + e.message)); });
