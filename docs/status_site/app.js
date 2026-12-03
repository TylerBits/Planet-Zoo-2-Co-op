const D = window.STATUS, $ = id => document.getElementById(id);
const el = (t, c, h) => { const e = document.createElement(t); if (c) e.className = c; if (h != null) e.textContent = h; return e; };
const LAB = { w: 'Verified 2-PC', b: 'Solo-verified', s: 'Offline only', o: 'Blocked / planned' };
const KINDS = ['w', 'b', 's', 'o'];
const rows = D.sections.flatMap(s => s.rows);
$('ver').textContent = 'v1.0.0 - ' + D.date;
for (const [v, l] of [[D.ver + '%', 'Release verification'], [D.code + '%', 'Code completeness']]) {
  const s = el('div', 'stat'); s.append(el('b', '', v), el('span', 'label', l)); $('stats').prepend(s);
}
for (const k of KINDS) {
  const s = el('div', 'stat');
  s.append(el('b', '', rows.filter(r => r.kind === k).length), el('span', 'pill k-' + k, LAB[k]));
  $('stats').append(s);
}
const list = (cls, h, a, none) => {
  const d = el('div', cls); d.append(el('h3', '', h));
  const u = el('ul'); (a.length ? a : [none]).forEach(x => u.append(el('li', '', x)));
  d.append(u); return d;
};
const items = [];
let n = 0;
for (const s of D.sections) {
  const sec = el('section', 'sec'), h = el('h2');
  sec.id = 's' + s.num;
  const avg = Math.round(s.rows.reduce((t, r) => t + r.pct, 0) / s.rows.length);
  h.append(el('span', '', s.num), el('em', '', s.title), el('small', 'sum', `${s.rows.length} features - avg ${avg}%`));
  const a = el('a', '', s.num + ' ' + s.title.split(/[,&(]/)[0].trim()); a.href = '#s' + s.num; $('nav').append(a);
  const p = el('div', 'panel'); sec.append(h, p);
  for (const r of s.rows) {
    const it = el('div', 'item'); it.id = 'f' + (++n); const b = el('button'); b.setAttribute('aria-expanded', 'false');
    const pc = el('div', 'pct'), t = el('div', 'track'), f = el('i');
    f.style.width = r.pct + '%'; t.append(f);
    const pctColor = p => p >= 100 ? '#FFFFFF' : p >= 85 ? '#9CD159' : p >= 70 ? '#F0A830' : p > 0 ? '#D96846' : 'var(--off)';
    pc.style.setProperty('--c', pctColor(r.pct)); pc.append(t, el('span', '', r.pct + '%'));
    b.append(el('span', '', r.feature), el('span', 'pill k-' + r.kind, r.state), pc, el('span', 'note', r.note), el('span', 'chev', '›'));
    const body = el('div', 'body');
    body.append(list('d', 'Tested / verified', r.done, 'Nothing verified yet.'), list('l', 'Left to test or build', r.left, 'Nothing outstanding.'));
    b.onclick = () => { b.setAttribute('aria-expanded', it.classList.toggle('open')); if (it.classList.contains('open')) history.replaceState(null, '', '#' + it.id); };
    it.append(b, body); p.append(it); items.push({ it, r });
  }
  $('sections').append(sec);
}
D.milestones.forEach((m, i) => { const c = el('div', 'card'); c.append(el('p', 'eyebrow', 'STEP ' + (i + 1)), el('p', '', m)); $('road').append(c); });
$('bottom').textContent = D.bottom;
const on = new Set(KINDS);
function apply() {
  const q = $('q').value.toLowerCase();
  for (const { it, r } of items)
    it.classList.toggle('hidden', !on.has(r.kind) || !(r.feature + ' ' + r.note + ' ' + r.state).toLowerCase().includes(q));
  document.querySelectorAll('.sec').forEach(s => s.classList.toggle('hidden', !s.querySelector('.item:not(.hidden)')));
  $('none').classList.toggle('hidden', !!document.querySelector('.item:not(.hidden)'));
}
for (const k of KINDS) {
  const c = el('button', 'chip k-' + k, LAB[k]); c.setAttribute('aria-pressed', 'true');
  c.onclick = () => { on.has(k) ? on.delete(k) : on.add(k); c.setAttribute('aria-pressed', on.has(k)); apply(); };
  $('chips').append(c);
}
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
