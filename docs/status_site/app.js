const D = window.STATUS, $ = id => document.getElementById(id);
const el = (t, c, h) => { const e = document.createElement(t); if (c) e.className = c; if (h != null) e.textContent = h; return e; };
const LAB = { w: 'Fully tested', b: 'Tested on 1 PC', s: 'Not tried in game', o: 'Needs work', x: 'Backlog' };
const KINDS = ['w', 'b', 's', 'o', 'x'];
const STEPS = ['Built', 'Works in the game on one PC', 'Works between two PCs'];
const rows = D.sections.flatMap(s => s.rows);
// checks.js holds only the boxes that differ from the list in data.js.
const C = window.CHECKS || {};
const EDIT = location.protocol === 'file:' || ['localhost', '127.0.0.1'].includes(location.hostname);
const steps = r => r.solo ? 2 : 3; // own-PC-only features have no two-PC box
const boxes = r => [
  ...STEPS.slice(0, steps(r)).map((text, i) => ({ text, key: r.feature + '|' + text, def: r.level > i })),
  ...r.jobs.map(text => ({ text, key: r.feature + '|' + text, def: false, job: true })),
];
const on1 = b => C[b.key] ?? b.def;
const pctOf = r => { const a = boxes(r); return Math.floor(100 * a.filter(on1).length / a.length); };
const kindOf = r => {
  if (on1(parkKey(r))) return 'x';
  const a = boxes(r), n = steps(r), done = a.slice(0, n).map(on1);
  if (!done[0] || a.some(b => b.job && !on1(b))) return 'o';
  return done[n - 1] ? 'w' : done[1] ? 'b' : 's';
};
const parkKey = r => ({ text: 'Backlog: leave out of totals until after open release', key: r.feature + '|Backlog', def: r.backlog });
const live = a => a.filter(r => !on1(parkKey(r)));
const avgOf = a => a.length ? Math.round(a.reduce((t, r) => t + pctOf(r), 0) / a.length) : 0;
const share = (i, a = rows) => Math.round(100 * a.filter(r => on1(boxes(r)[i])).length / a.length);
const pctColor = p => p >= 100 ? '#FFFFFF' : p >= 66 ? '#9CD159' : p >= 33 ? '#F0A830' : p > 0 ? '#D96846' : 'var(--off)';
$('ver').textContent = 'v1.0.0 - ' + D.date;

let file = null, dirty = false, queue = Promise.resolve();
const say = t => { $('state').textContent = t; };
async function write() {
  const w = await file.createWritable();
  await w.write('window.CHECKS=' + JSON.stringify(C, null, 1) + ';\n');
  await w.close();
  dirty = false; say('Saved');
}
const autosave = () => { queue = queue.then(write).catch(e => say('Save failed: ' + e.message)); };
$('save').onclick = async () => {
  if (!window.showSaveFilePicker) { say('Saving needs Chrome or Edge'); return; }
  try {
    file ??= await showSaveFilePicker({ suggestedName: 'checks.js', types: [{ accept: { 'text/javascript': ['.js'] } }] });
  } catch { return; }
  if (file.name !== 'checks.js') { file = null; say('Pick the file named checks.js next to this page'); return; }
  autosave();
};
if (EDIT) $('save').classList.remove('hidden');
addEventListener('beforeunload', e => { if (dirty) e.preventDefault(); });

const stat = (v, label, cls) => { const s = el('div', 'stat'); s.append(el('b', '', v), el('span', cls, label)); $('stats').append(s); };
const items = [], sums = [];
const parked = el('div', 'panel'), parkedSum = el('small', 'sum');
function refresh() {
  $('stats').replaceChildren();
  const now = live(rows);
  stat(share(2, now.filter(r => !r.solo)) + '%', 'Shared features tested on two PCs', 'label');
  stat(share(0, now) + '%', 'Features built', 'label');
  for (const k of KINDS.slice(0, 4)) stat(now.filter(r => kindOf(r) === k).length, LAB[k], 'pill k-' + k);
  for (const { s, sum } of sums) sum.textContent = `${live(s.rows).length} features - ${avgOf(live(s.rows))}% done`;
  parkedSum.textContent = `${rows.length - now.length} features - not counted`;
  for (const it of items) {
    const p = pctOf(it.r), k = kindOf(it.r), open = boxes(it.r).filter(b => !on1(b));
    it.pill.className = 'pill k-' + k; it.pill.textContent = LAB[k];
    it.fill.style.width = p + '%'; it.num.textContent = p + '%';
    it.pc.style.setProperty('--c', pctColor(p));
    it.note.textContent = open.length ? 'Still to do: ' + (open.find(b => b.job) || open[0]).text : 'Finished and tested.';
  }
  // Highest percent first inside each group. Moving a row drops keyboard focus, so put it back.
  const focused = document.activeElement;
  for (const { it, r, home } of [...items].sort((a, b) => pctOf(b.r) - pctOf(a.r))) (on1(parkKey(r)) ? parked : home).append(it);
  focused?.focus();
}
let n = 0;
for (const s of D.sections) {
  const sec = el('section', 'sec'), h = el('h2'), sum = el('small', 'sum');
  sec.id = 's' + s.num; sums.push({ s, sum });
  h.append(el('span', '', s.num), el('em', '', s.title), sum);
  const a = el('a', '', s.num + ' ' + s.title.split(/[,&(]/)[0].trim()); a.href = '#s' + s.num; $('nav').append(a);
  const p = el('div', 'panel'); sec.append(h, p);
  for (const r of s.rows) {
    const it = el('div', 'item'); it.id = 'f' + (++n); const b = el('button'); b.setAttribute('aria-expanded', 'false');
    const pc = el('div', 'pct'), t = el('div', 'track'), fill = el('i'), num = el('span');
    t.append(fill); pc.append(t, num);
    const pill = el('span'), note = el('span', 'note');
    b.append(el('span', '', r.feature), pill, pc, note, el('span', 'chev', '›'));
    const body = el('div', 'body');
    for (const x of [...boxes(r), parkKey(r)]) {
      const l = el('label'), c = el('input');
      c.type = 'checkbox'; c.checked = on1(x); c.disabled = !EDIT;
      c.onchange = () => {
        if (c.checked === x.def) delete C[x.key]; else C[x.key] = c.checked;
        dirty = true; refresh(); apply();
        if (file) autosave(); else say('Not saved yet - press Save');
      };
      l.append(c, el('span', '', x.text)); body.append(l);
    }
    b.onclick = () => { b.setAttribute('aria-expanded', it.classList.toggle('open')); if (it.classList.contains('open')) history.replaceState(null, '', '#' + it.id); };
    it.append(b, body); p.append(it); items.push({ it, r, home: p, pill, fill, num, pc, note });
  }
  $('sections').append(sec);
}
{
  const num = String(D.sections.length + 1).padStart(2, '0'), sec = el('section', 'sec'), h = el('h2');
  sec.id = 's' + num;
  h.append(el('span', '', num), el('em', '', 'Backlog'), parkedSum);
  const a = el('a', '', num + ' Backlog'); a.href = '#s' + num; $('nav').append(a);
  sec.append(h, parked); $('sections').append(sec);
}
D.milestones.forEach((m, i) => { const c = el('div', 'card'); c.append(el('p', 'eyebrow', 'STEP ' + (i + 1)), el('p', '', m)); $('road').append(c); });
$('bottom').textContent = D.bottom;
const on = new Set(KINDS);
function apply() {
  const q = $('q').value.toLowerCase();
  for (const { it, r } of items)
    it.classList.toggle('hidden', !on.has(kindOf(r)) || !(r.feature + ' ' + r.jobs.join(' ') + ' ' + LAB[kindOf(r)]).toLowerCase().includes(q));
  document.querySelectorAll('.sec').forEach(s => s.classList.toggle('hidden', !s.querySelector('.item:not(.hidden)')));
  $('none').classList.toggle('hidden', !!document.querySelector('.item:not(.hidden)'));
}
for (const k of KINDS) {
  const c = el('button', 'chip k-' + k, LAB[k]); c.setAttribute('aria-pressed', 'true');
  c.onclick = () => { on.has(k) ? on.delete(k) : on.add(k); c.setAttribute('aria-pressed', on.has(k)); apply(); };
  $('chips').append(c);
}
refresh();
apply();
$('q').oninput = apply;
$('all').onclick = () => {
  const open = $('all').textContent === 'Expand all';
  items.forEach(({ it }) => { it.classList.toggle('open', open); it.firstChild.setAttribute('aria-expanded', open); });
  $('all').textContent = open ? 'Collapse all' : 'Expand all';
};
function fromHash() {
  const t = document.getElementById(location.hash.slice(1));
  if (!t || !t.classList.contains('item')) return;
  t.classList.add('open'); t.firstChild.setAttribute('aria-expanded', 'true'); t.scrollIntoView({ block: 'center' });
}
addEventListener('hashchange', fromHash); fromHash();
