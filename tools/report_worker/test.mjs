// Offline test for the report Worker: node tools/report_worker/test.mjs (mocked fetch, no network).
import assert from 'node:assert/strict';
import worker, { parseReport } from './worker.js';
import { crashFindings, crashKeys, diagFindings, groupNotes, logFindings, netReason } from './log_findings.js';
import { compareVersions } from './crash_symbols.js';
import { syncStatuses, pairReport, STATUSES } from './sync.js';

const env = { DISCORD_WEBHOOK: 'https://discord.test/api/webhooks/1/x', GITHUB_TOKEN: 't' };
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

function makeRequest(meta, extra = (f) => f, headers = { 'x-pz2coop-version': '0.6.2' }) {
    const form = new FormData();
    form.append('meta', JSON.stringify(meta));
    form.append('log_0', new Blob(['diag line\n5 LOG  lua: boat sync failed\n']), 'diag.log');
    extra(form);
    return new Request('https://w.test/report', { method: 'POST', body: form, headers });
}

const calls = [];
globalThis.fetch = async (url, init) => {
    calls.push(String(url));
    if (String(url).startsWith('https://cdn.discordapp.com/')) return new Response(new Blob(['png']), { status: 200 });
    if (String(url).startsWith('https://discord.test')) {
        if (init.method === 'PATCH') {
            assert.ok(String(url).endsWith('/messages/42?thread_id=42'));
            assert.equal(JSON.parse(init.body).embeds[0].url, 'https://github.com/x/1', 'post links to the issue');
            assert.ok(JSON.parse(init.body).embeds[0].fields[0].value.includes('boat sync'), 'the link edit keeps the findings');
            return new Response('{}', { status: 200 });
        }
        const body = init.body;
        if (String(url).includes('thread_id=')) {
            assert.ok(String(url).endsWith('thread_id=77'));
            assert.equal(body.get('files[0]').name, 'screenshot_1.jpg', 'screenshots go in their own message');
            return new Response(JSON.stringify({ id: '43' }), { status: 200 });
        }
        assert.equal(body.get('files[0]').name, 'category.png', 'the icon is the first image: forum preview');
        assert.equal(body.get('files[1]').name, 'diag.log');
        assert.equal(body.get('files[2]'), null, 'no screenshot in the post banner');
        const payload = JSON.parse(body.get('payload_json'));
        assert.equal(payload.thread_name, 'Game froze', 'forum post needs a thread name');
        assert.deepEqual(payload.applied_tags, ['1580370927399739450']);
        return new Response(JSON.stringify({ id: '42', channel_id: '77' }), { status: 200 });
    }
    const issue = JSON.parse(init.body);
    assert.equal(issue.title, 'Game froze');
    assert.deepEqual(issue.labels, ['in-game-report', 'crash']);
    assert.ok(issue.body.includes('message 42'));
    assert.ok(!issue.body.includes('diag line') && !issue.body.includes('boat sync'), 'logs never go to the public issue');
    return new Response(JSON.stringify({ html_url: 'https://github.com/x/1' }), { status: 201 });
};

const good = { category: 'Crash / Performance', title: 'Game froze', description: 'placing a path', mod_version: '0.6.2', peers: 1 };

let res = await worker.fetch(makeRequest(good, (f) => f.append('shot_0', new Blob([jpeg]), 'a.jpg')), env);
assert.equal(res.status, 200);
assert.deepEqual(await res.json(), { ok: true, issue_url: 'https://github.com/x/1' });
assert.deepEqual(calls, ['https://cdn.discordapp.com/emojis/1580370907828854875.png', 'https://discord.test/api/webhooks/1/x?wait=true', 'https://discord.test/api/webhooks/1/x?wait=true&thread_id=77', 'https://api.github.com/repos/TylerBits/Planet-Zoo-2-Co-op/issues', 'https://discord.test/api/webhooks/1/x/messages/42?thread_id=42']);

calls.length = 0;
const rejects = [
    [{ ...good, title: 'ab' }, undefined, 'title too short'],
    [{ ...good, category: 'Cheat' }, undefined, 'bad category'],
    [good, (f) => f.append('shot_0', new Blob(['notjpeg']), 'a.jpg'), 'screenshot not jpeg'],
    [good, (f) => f.append('path', new Blob(['x']), 'x'), 'unexpected field'],
];
for (const [meta, extra, error] of rejects) {
    res = await worker.fetch(makeRequest(meta, extra), env);
    assert.equal(res.status, 400);
    assert.equal((await res.json()).error, error);
}
res = await worker.fetch(makeRequest(good, undefined, {}), env);
assert.equal(res.status, 400, 'version header required');
assert.equal(calls.length, 0, 'rejected reports never reach Discord or GitHub');

// Every category maps to its label; the forum thread name stays within 100 chars.
const wanted = {
    'Bug Report': 'bug',
    'Crash / Performance': 'crash',
    'Feature Request': 'enhancement',
    'Co-op Sync / Multiplayer': 'desync',
    'UI & UX Feedback': 'feedback',
    'Question / General': 'question',
};
for (const [category, label] of Object.entries(wanted)) {
    globalThis.fetch = async (url, init) => {
        if (String(url).includes('discord')) {
            assert.ok(JSON.parse(init.body.get('payload_json')).thread_name.length <= 100);
            return new Response(JSON.stringify({ id: '1' }), { status: 200 });
        }
        const issue = JSON.parse(init.body);
        assert.deepEqual(issue.labels, ['in-game-report', label]);
        return new Response(JSON.stringify({ html_url: 'u' }), { status: 201 });
    };
    res = await worker.fetch(makeRequest({ category, title: 'x'.repeat(120) }), env);
    assert.equal(res.status, 200, category);
}

// Older builds' category names are normalized, in any case.
const legacy = {
    Bug: 'Bug Report', CRASH: 'Crash / Performance', Performance: 'Crash / Performance', Visuals: 'Bug Report',
    'Co-op Sync': 'Co-op Sync / Multiplayer', desync: 'Co-op Sync / Multiplayer', sync: 'Co-op Sync / Multiplayer',
    feature: 'Feature Request', Suggestion: 'Feature Request', ui: 'UI & UX Feedback', UX: 'UI & UX Feedback',
    other: 'Question / General', general: 'Question / General', 'bug report': 'Bug Report',
};
for (const [category, canonical] of Object.entries(legacy)) {
    const form = new FormData();
    form.append('meta', JSON.stringify({ category, title: 'old build' }));
    assert.equal((await parseReport(form)).meta?.category, canonical, category);
}

// A rejected tag is retried untagged instead of losing the report.
const tagTries = [];
globalThis.fetch = async (url, init) => {
    if (!String(url).includes('discord')) return new Response(JSON.stringify({ html_url: 'u' }), { status: 201 });
    const tags = JSON.parse(init.body.get('payload_json')).applied_tags;
    tagTries.push(tags.length);
    return new Response(JSON.stringify({ id: '1' }), { status: tags.length ? 400 : 200 });
};
assert.equal((await worker.fetch(makeRequest(good), env)).status, 200);
assert.deepEqual(tagTries, [1, 0]);

// GitHub down after the Discord post: still filed, no link, no second Discord call.
for (const github of [() => new Response('{}', { status: 500 }), () => { throw new Error('offline'); }]) {
    const discord = [];
    globalThis.fetch = async (url, init) => {
        if (String(url).includes('api.github.com')) return github();
        if (String(url).startsWith('https://discord.test')) discord.push(init.method);
        return new Response(JSON.stringify({ id: '1' }), { status: 200 });
    };
    res = await worker.fetch(makeRequest(good), env);
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { ok: true, issue_url: '' });
    assert.deepEqual(discord, ['POST']);
}

// Player text cannot ping GitHub users from the public issue.
let publicIssue;
globalThis.fetch = async (url, init) => {
    if (String(url).includes('api.github.com')) publicIssue = JSON.parse(init.body);
    return new Response(JSON.stringify({ id: '1', html_url: 'u' }), { status: 200 });
};
await worker.fetch(makeRequest({ ...good, title: '@octocat hi', description: 'a @org/team b', mod_version: '@v', game_mode: '@g', role: '@r' }), env);
assert.equal(publicIssue.title, '@\u200Boctocat hi');
assert.equal((publicIssue.body.match(/@\u200B/g) ?? []).length, 4);
assert.ok(!/@(?!\u200B)/.test(publicIssue.title + publicIssue.body), 'every @ is broken up');

// Rate limit: in-memory KV stand-in.
const store = new Map();
const rateEnv = { ...env, RATE: { get: async (k) => store.get(k), put: async (k, v) => store.set(k, v) } };
globalThis.fetch = async (url) =>
    new Response(JSON.stringify(String(url).includes('discord') ? { id: '1' } : { html_url: 'u' }), { status: 200 });
for (let i = 0; i < 5; ++i) assert.equal((await worker.fetch(makeRequest(good), rateEnv)).status, 200);
assert.equal((await worker.fetch(makeRequest(good), rateEnv)).status, 429);

// Status sync: GitHub -> Discord, then Discord -> GitHub, then nothing to do.
const kv = new Map();
const syncEnv = { GITHUB_TOKEN: 't', DISCORD_BOT_TOKEN: 'b', RATE: { get: async (k) => kv.get(k), put: async (k, v) => kv.set(k, v) } };
const tagOf = (s) => STATUSES[s][0];
const issue = { number: 7, state: 'closed', state_reason: 'completed', labels: [{ name: 'bug' }], body: 'x private reports channel (message 111111111111111111)' };
const thread = { id: '111111111111111111', parent_id: '1580335065907601428', applied_tags: ['cat', tagOf('Open')] };
let writes = [];
globalThis.fetch = async (url, init) => {
    const u = String(url);
    if (init.method === 'PATCH') {
        const body = JSON.parse(init.body);
        writes.push(u.includes('github') ? 'github' : 'discord');
        if (u.includes('github')) Object.assign(issue, body, { labels: body.labels.map((name) => ({ name })) });
        else thread.applied_tags = body.applied_tags;
        return new Response('{}', { status: 200 });
    }
    return new Response(JSON.stringify(u.includes('github') ? [issue] : { threads: [thread] }), { status: 200 });
};
await syncStatuses(syncEnv);
assert.deepEqual(writes, ['discord']);
assert.deepEqual(thread.applied_tags, ['cat', tagOf('Fixed')]);

writes = [];
thread.applied_tags = ['cat', tagOf('Fixed'), tagOf('In Progress')];
await syncStatuses(syncEnv);
assert.deepEqual(writes, ['github', 'discord']);
assert.equal(issue.state, 'open');
assert.deepEqual(issue.labels.map((l) => l.name), ['bug', 'in-progress']);
assert.deepEqual(thread.applied_tags, ['cat', tagOf('In Progress')]);

writes = [];
await syncStatuses(syncEnv);
assert.deepEqual(writes, [], 'agreed statuses are left alone');

thread.applied_tags = ['cat', tagOf("Won't Fix")];
await syncStatuses(syncEnv);
assert.equal(issue.state_reason, 'not_planned');
assert.equal(issue.state, 'closed');

// Deletes travel both ways; access errors delete nothing.
const post = (id) => ({ id, parent_id: '1580335065907601428', applied_tags: [tagOf('Open')] });
const report = (number, id) => ({ number, node_id: `N${number}`, state: 'open', labels: [], body: `private reports channel (message ${id})` });
const posts = new Map([['222222222222222222', post('222222222222222222')], ['333333333333333333', post('333333333333333333')]]);
const reports = new Map([[2, report(2, '222222222222222222')], [3, report(3, '333333333333333333')]]);
let gone = 410;
const deleted = [];
globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    const reply = (body, status = 200) => new Response(JSON.stringify(body), { status });
    if (u.endsWith('/graphql')) {
        const number = Number(JSON.parse(init.body).variables.id.slice(1));
        reports.delete(number);
        deleted.push(`issue ${number}`);
        return reply({ data: {} });
    }
    if (u.includes('/threads/active')) return reply({ threads: [...posts.values()] });
    if (u.includes('/channels/')) {
        const id = u.split('/').pop();
        if (init.method === 'DELETE') {
            posts.delete(id);
            deleted.push(`post ${id[0]}`);
        }
        return posts.has(id) || init.method === 'DELETE' ? reply(posts.get(id) ?? {}) : reply({}, 404);
    }
    if (u.includes('?labels=')) return reply([...reports.values()]);
    return reply({}, gone);
};
kv.clear();
await syncStatuses(syncEnv);
reports.delete(2);
gone = 404;
await syncStatuses(syncEnv);
assert.deepEqual(deleted, [], 'a 404 from GitHub may be lost access');
gone = 410;
await syncStatuses(syncEnv);
assert.deepEqual(deleted, ['post 2']);
posts.delete('333333333333333333');
await syncStatuses(syncEnv);
assert.deepEqual(deleted, ['post 2', 'issue 3']);

// A report paired at send time can be deleted before any sync run saw both sides.
kv.clear();
deleted.length = 0;
posts.set('444444444444444444', post('444444444444444444'));
await pairReport(syncEnv, 'https://github.com/x/y/issues/4', '444444444444444444');
await syncStatuses(syncEnv);
assert.deepEqual(deleted, ['post 4']);

// Log findings: fixed rules, known crash table, untrusted text.
const crashLog = (site, code = '0xC0000005', rest = '') => `=== PZ2-Coop Crash Report ===
timestamp: 2026-12-18 21:57:52
trigger: VectoredExceptionHandler
exception: ${code} (EXCEPTION_ACCESS_VIOLATION) at ${site}
game_mode: ScenarioCareer scenario=Career_Zoo_02_01
coop_role: client (peers=1)
${rest}`;
const has = (text, part) => assert.ok(crashFindings(text).join('\n').includes(part), part);
has(crashLog('PlanetZoo2.exe+0x13A77A5E'), 'Known crash site. PHY-03');
has(crashLog('KERNELBASE.dll+0x1', '0x000FDEAD'), 'CRS-03');
has(crashLog('PlanetZoo2.exe+0x1234'), 'New crash site: not in the known list');
has(crashLog('VERSION.dll+0x1234'), 'inside our mod');
has(crashLog('a+0x1', undefined, `
--- Last Actions (newest last, not proof of cause) ---
  -9.0 s  tool: Empty
  -0.4 s  tool: \`Select\`

--- Stack Trace (module+RVA) ---
LOG  lua: tool: Wrong
`), 'Last logged action (not proof of cause): `-0.4 s  tool:  Select`');
has(crashLog('a+0x1', undefined, 'LOG  lua: build sync: local place part 7\nLOG  net: x\n'), '`build sync: local place part 7`');
has('timestamp: t\ntrigger: LuaStall (no Lua heartbeat for 60 s)\n', 'Game froze');
has(crashLog('PlanetZoo2.exe+0x25B64EE', undefined, `fault_kind: null object (write at null+0x58): x
memory: ram_free=300/16000 MB, commit_used=1/2 MB
signature: game_functions=25B64EE>25B6878
game_build: PlanetZoo2.exe stamp=0x1 size=0x2

--- Last Actions (newest last, not proof of cause) ---
  -0.4 s  tool: Empty

--- Last Mod Lines (probe/file/net noise removed, newest last) ---
LOG  lua: build sync apply: load /run/PZ2Coop/rx_1.bin

--- Recent Diagnostic Lines ---
`), 'Likely cause: Game-side fault: null object');
has(crashLog('a+0x1', undefined, '--- Last Mod Lines (x) ---\nLOG  lua: build sync apply: load rx_1.bin\n'), 'applying a remote build');
has(crashLog('a+0x1', undefined, 'memory: ram_free=300/16000 MB\n'), 'Low memory: only 300 MB');
has(crashLog('a+0x1', undefined, 'signature: game_functions=AA>BB\ngame_build: PlanetZoo2.exe stamp=0x1 size=0x2\n'), 'Signature `AA>BB` build stamp=0x1');
const sig = (stamp, fn, ver = '0.6.9', extra = '') => crashLog('PlanetZoo2.exe+0x25B64EE', undefined, `mod_version: ${ver}\nsignature: game_functions=${fn}>1\ngame_build: PlanetZoo2.exe stamp=0x${stamp} size=0x2\n${extra}`);
has(sig('6B199D31', '25B64EE'), 'Known crash site. CRS-05');
has(sig('6B199D31', 'DEAD1'), 'New crash site: not in crash_symbols.js');
has(sig('11111111', '25B64EE'), 'Game build 11111111 is not in crash_symbols.js');
has(crashLog('a+0x1', undefined, 'in_flight: building friend avatar (group AM) (set 0.4 s before the crash)\n'), 'building the other player');
has(crashLog('a+0x1', undefined, 'hardware: cpu=Test CPU; gpu=Test GPU; windows_build=26300\n'), 'Hardware: cpu=Test CPU');
has('timestamp: 2026-12-22 09:00:00\ntrigger: UnexplainedExit (memory nearly full at the last sample)\nexception: none\nlast_sample_game_commit_mb=6600\nlast_sample_commit_used_mb=19500\nlast_sample_commit_limit_mb=20000\nlast_sample_ram_free_mb=300\n'.replace(/last_sample_(\w+)=/g, 'last_sample_$1: '), 'Windows ended the game before any crash handler ran');
assert.equal(compareVersions('0.6.10', '0.6.9'), 1);
assert.equal(compareVersions('0.6.8', '0.6.8'), 0);
assert.equal(netReason('1 LOG  steam: event {"event":"error","code":"connection_lost"}'), 'Disconnect: connection_lost - the link to the other player dropped (their game, their internet or the relay), not necessarily a game crash');
assert.equal(netReason('nothing'), '');
{
    // Known crash marked fixed: an update fixes it, the same build or later is a regression.
    const mod = await import('./crash_symbols.js');
    mod.SYMBOLS['11111111'] = { AB: { label: 'FIXME-1 test crash', status: 'fixed', fixedIn: '0.6.9', firstSeen: '0.6.7' } };
    has(sig('11111111', 'AB', '0.6.8'), 'fixed in 0.6.9 (player is on 0.6.8)');
    has(sig('11111111', 'AB', '0.6.9'), 'REGRESSION');
    delete mod.SYMBOLS['11111111'];
}
{
    const store = new Map();
    const kv = { get: async (k) => store.get(k), put: async (k, v) => store.set(k, v) };
    const logs = [{ name: 'crash_1.log', file: new Blob([sig('6B199D31', '25B64EE', '0.6.9', 'room: abc\nutc: 2026-12-22T10:00:05Z\nfault_kind: null object\n')]) }];
    const keys = await crashKeys(logs);
    assert.equal(keys.fnFirst, '25B64EE');
    assert.equal(JSON.parse(keys.json).room, 'abc');
    assert.deepEqual(await groupNotes(kv, keys), []);
    const second = await groupNotes(kv, { ...keys, utc: keys.utc + 3000 });
    assert.ok(second.some((n) => n.startsWith('Seen 2 times')) && second.some((n) => n.includes('1 other crash report within ~20 s from this room')), second.join('|'));
    assert.deepEqual(await groupNotes(undefined, keys), []);
    assert.equal(await crashKeys([{ name: 'diag.log', file: new Blob(['x']) }]), null);
}
has(crashLog('a+0x1'), 'No mod activity in the last lines');
assert.deepEqual(crashFindings('garbage'), []);
assert.deepEqual(diagFindings([
    '1 FILE CreateFileW FAIL x', '2 LOG  steam: cmd {"cmd":"dismiss_crash"}', '3 LOG  lua: mob sync: off (failed=0)',
    '4 LOG  lua: send failed 1', '5 LOG  lua: send failed 2', '6 LOG  lua: ok',
].join('\n')), ['2x `lua: send failed 2`']);
const longLog = { name: 'diag.log', file: new Blob(Array.from({ length: 9 }, (_, i) => `1 LOG  failed ${'x'.repeat(i)}${'`@y'.repeat(200)}\n`)) };
const longField = await logFindings([longLog, { name: 'crash_1.log', file: new Blob([crashLog('b'.repeat(900) + '+0x1', undefined, `last_lua_error: ${'e'.repeat(900)}`)]) }]);
assert.ok(longField.length <= 1024 && longField.startsWith('- Likely cause'), 'verdict first, within the Discord field limit');
assert.equal((longField.match(/`/g) ?? []).length % 2, 0, 'code spans stay closed');
assert.equal(await logFindings([]), '');

console.log('report_worker: PASS');
