import { SYMBOLS, compareVersions } from './crash_symbols.js';

// "What the logs show": fixed rules over a report's logs (no AI call). Log text is untrusted player data.

// Crash site -> bug notes (docs/BUGS.md, docs/HANDOFF.md). Offsets belong to one game build: a game patch moves them.
export const KNOWN_CRASHES = {
    'planetzoo2.exe+0x13a77a5e': 'PHY-03: guest crash near toy re-seating, cause not proven',
    'planetzoo2.exe+0x13351fee': 'CAR-02: guest crash joining a Career zoo',
    'planetzoo2.exe+0x21f0f6': 'CRS-01: cause not investigated',
    'planetzoo2.exe+0x21ff80': 'CRS-01: cause not investigated',
    'planetzoo2.exe+0x36da7d': 'CAR-01: animal box or habitat query in Career',
    'planetzoo2.exe+0x25b64ee': 'CRS-05: null write (null+0x58) right after a friend avatar was built; 4 clients in 0.6.8, camera mode explore in 3',
    'planetzoo2.exe+0x15356ffa': 'wild write while joining (co-op phase loading)',
    'planetzoo2.exe+0x71675e4': 'new single part or fence in our own undo list',
    'planetzoo2.exe+0xb9af7b2': 'crowd guest prefab spawned as an avatar',
    // The game raises this code itself; the KERNELBASE offset depends on the Windows build.
    '0x000fdead': 'CRS-03: fatal error raised by the game, cause not proven',
};
const MAX_READ = 256 * 1024;
const MAX_FIELD = 1024; // Discord embed field limit
const NOT_AN_ERROR = /FILE \w+ FAIL|dismiss_crash|lua: alive:|AUTOTEST/;

const clean = (s, max = 160) => s.replace(/[`\x00-\x1f\x7f]/g, ' ').trim().slice(0, max);

// What the mod was doing when the game died, from the last mod lines / actions. First match wins.
const ACTIVITY = [
    [/build sync apply|build sync apply: load|remote (?:place|part|delete|change)/, 'applying a remote build/placement from the other player'],
    [/friend animated avatar|building friend avatar|received friend avatar/, 'building the other player\'s avatar'],
    [/PhysicsSync/, 're-seating a physics toy'],
    [/vehicles: friend (?:entered|exited)|friend driver rig/, 'seating the other player in a vehicle'],
    [/co-op phase: (?:download|loading|waitzoo)|join: /, 'joining / loading the host\'s zoo'],
    [/career sync/, 'syncing Career progress'],
    [/terrain sync|region sync/, 'applying terrain / path sync'],
    [/tool: WalkingCamera/, 'camera mode explore'],
];

// Rule-based guess at the cause. Not proof: says what the mod was doing, and whether the fault is ours.
export function crashVerdict(text, value, site, code) {
    const lines = [];
    const modLines = text.split(/^--- Last Mod Lines.*$/m)[1]?.split(/^---/m)[0] ?? '';
    const actions = text.split(/^--- Last Actions.*$/m)[1]?.split(/^\s*$/m)[0] ?? '';
    const recent = `${modLines.split('\n').slice(-4).join('\n')}\n${actions.split('\n').slice(-3).join('\n')}`;
    const inFlight = value('in_flight');
    const doing = ACTIVITY.find(([re]) => re.test(inFlight))?.[1] ?? ACTIVITY.find(([re]) => re.test(recent))?.[1];
    if (site?.toLowerCase().startsWith('version.dll+')) lines.push('Fault is inside the mod: our bug');
    else if (code?.toLowerCase() === '0x000fdead') lines.push('Game raised its own fatal error (not a memory fault)');
    else if (value('fault_kind')) lines.push(`Game-side fault: ${value('fault_kind')}`);
    if (doing) lines.push(`Mod was ${doing} ${inFlight ? `(in flight: ${inFlight.replace(/ \(set .*/, '')}, ${inFlight.match(/set ([\d.]+) s/)?.[1] ?? '?'} s before)` : 'just before it (last lines, not proof)'}`);
    else lines.push('No mod activity in the last lines: likely vanilla or unrelated to co-op');
    const ram = value('memory').match(/ram_free=(\d+)\//);
    if (ram && Number(ram[1]) < 800) lines.push(`Low memory: only ${ram[1]} MB RAM free`);
    return lines;
}

// Fields of one crash log (0.6.9+ logs carry build, signature, utc, room and in-flight work; older ones lack them).
export function crashInfo(text) {
    const value = (key) => clean(text.match(new RegExp(`^${key}: (.+)$`, 'm'))?.[1] ?? '');
    const stamp = value('game_build').match(/stamp=0x([0-9A-F]+)/i)?.[1]?.toUpperCase() ?? '';
    const fns = value('signature').replace('game_functions=', '');
    const fn = /^[0-9A-F]+(?:>[0-9A-F]+)*$/i.test(fns) ? fns.toUpperCase() : '';
    const utc = Date.parse(value('utc'));
    return { value, stamp, fn, fnFirst: fn.split('>')[0], room: value('room'), utc: Number.isFinite(utc) ? utc : 0, ver: value('mod_version') };
}

// Why it stopped, from the symbol table (by build + function) or the old instruction-offset table.
function siteVerdict({ value, stamp, fnFirst, ver }, site, code) {
    if (stamp && fnFirst) {
        const entry = SYMBOLS[stamp]?.[fnFirst];
        if (!entry) {
            return SYMBOLS[stamp] ? 'New crash site: not in crash_symbols.js'
                : `Game build ${stamp} is not in crash_symbols.js: the game was patched, known offsets may be wrong`;
        }
        if (entry.status === 'fixed' && entry.fixedIn) {
            return compareVersions(ver, entry.fixedIn) >= 0
                ? `REGRESSION: ${entry.label} was marked fixed in ${entry.fixedIn}, still crashes in ${ver}`
                : `Known crash, fixed in ${entry.fixedIn} (player is on ${ver}): ${entry.label}`;
        }
        return `Known crash site. ${entry.label}`;
    }
    const known = KNOWN_CRASHES[site?.toLowerCase()] ?? KNOWN_CRASHES[code?.toLowerCase()];
    if (known) return `Known crash site. ${known}`;
    return site?.toLowerCase().startsWith('version.dll+') ? 'New crash site, inside our mod' : 'New crash site: not in the known list';
}

const LOST = 'Windows ended the game before any crash handler ran';

export function crashFindings(text) {
    const info = crashInfo(text);
    const { value } = info;
    const out = [];
    const when = value('timestamp');
    const exception = value('exception');
    if (value('trigger').startsWith('UnexplainedExit')) {
        out.push(`Likely cause: ${LOST} (memory was nearly full at the last sample, ${when})`);
        out.push(`Last sample: game ${value('last_sample_game_commit_mb')} MB, commit ${value('last_sample_commit_used_mb')}/${value('last_sample_commit_limit_mb')} MB, RAM free ${value('last_sample_ram_free_mb')} MB`);
    } else if (value('trigger').startsWith('LuaStall')) {
        out.push(`Game froze, it did not crash (${when})`);
    } else if (exception) {
        const [, code, site] = exception.match(/^(0x[0-9A-F]+) .* at (\S+)$/i) ?? [];
        out.push(`Crash (${when}): \`${exception}\``);
        out.push(siteVerdict(info, site, code));
        out.unshift(...crashVerdict(text, value, site, code).map((l, i) => (i ? l : `Likely cause: ${l}`)));
        if (info.fn) out.push(`Signature \`${info.fn}\` build ${value('game_build').replace(/^PlanetZoo2.exe /, '') || 'unknown'}`);
        if (value('hardware')) out.push(`Hardware: ${clean(value('hardware'), 140)}`);
    } else {
        return [];
    }
    if (value('coop_role')) out.push(`At the time: ${value('coop_role')}, ${value('game_mode')}, tool ${value('active_tool') || 'none'}`);
    if (value('last_lua_error')) out.push(`Last Lua error: \`${value('last_lua_error')}\``);
    // 0.6.8+ logs list the last actions; older ones only have the recent lines.
    const actions = text.split(/^--- Last Actions.*$/m)[1]?.split(/^\s*$/m)[0].match(/^ +-[\d.]+ s .+$/gm)
        ?? text.match(/^LOG  lua: (?:tool: |[\w ]+: (?:local|remote) ).+$/gm);
    if (actions) out.push(`Last logged action (not proof of cause): \`${clean(actions.at(-1).replace(/^LOG  lua: /, ''))}\``);
    return out;
}

export function diagFindings(text) {
    const seen = new Map(); // line with numbers masked -> [count, latest line]
    for (const raw of text.split('\n')) {
        const line = raw.replace(/^\d+ +\w+ +/, '');
        if (NOT_AN_ERROR.test(raw) || !/error|fail|refused/i.test(line.replace(/\w*(?:fail(?:ed)?|errors?)=0\b/gi, ''))) continue;
        const key = line.replace(/\d+/g, '#');
        const count = seen.get(key)?.[0] ?? 0;
        seen.delete(key); // re-inserted, so order is by last occurrence
        seen.set(key, [count + 1, line]);
    }
    return [...seen.values()].slice(-4).map(([n, line]) => `${n}x \`${clean(line, 120)}\``);
}

const NET_CODES = {
    connection_lost: 'the link to the other player dropped (their game, their internet or the relay), not necessarily a game crash',
    connection_closed: 'the other player closed the connection',
    timeout: 'no packets arrived in time',
};
// Last network error event in diag.log, as plain words.
export function netReason(text) {
    const code = [...text.matchAll(/"event":"error","code":"(\w+)"/g)].at(-1)?.[1];
    return code ? `Disconnect: ${code} - ${NET_CODES[code] ?? 'see diag.log'}` : '';
}

// Machine-readable summary of the newest crash log (for AI triage and for the counters below), or null.
export async function crashKeys(logs) {
    const log = logs.find(({ name }) => name.startsWith('crash_'));
    if (!log) return null;
    const text = (await log.file.slice(0, MAX_READ).text()).replace(/\r/g, '');
    const info = crashInfo(text);
    const { value } = info;
    if (!value('exception') && !value('trigger')) return null;
    const summary = {
        sig: info.fn, build: info.stamp, ver: info.ver, trigger: value('trigger'), fault: value('fault_kind').slice(0, 60),
        in_flight: value('in_flight').replace(/ \(set .*/, ''), room: info.room, utc: value('utc'), role: value('coop_role').split(' ')[0],
        mode: value('game_mode').split(' ')[0],
    };
    return { ...info, json: JSON.stringify(summary) };
}

// Counters in KV: how often this crash site was seen, and other crash reports at the same moment (one host action
// can take down every player). Returns plain lines for the embed; no KV means no lines.
export async function groupNotes(kv, k, now = Date.now()) {
    if (!kv || !k) return [];
    const out = [];
    if (k.stamp && k.fn) {
        const key = `sig:${k.stamp}:${k.fn}`;
        const prev = JSON.parse((await kv.get(key)) ?? 'null') ?? { n: 0, first: now, vers: [] };
        prev.n += 1;
        if (k.ver && !prev.vers.includes(k.ver)) prev.vers = [...prev.vers, k.ver].slice(-6);
        await kv.put(key, JSON.stringify(prev), { expirationTtl: 90 * 86400 });
        if (prev.n > 1) out.push(`Seen ${prev.n} times since ${new Date(prev.first).toISOString().slice(0, 10)} (versions ${prev.vers.join(', ')})`);
    }
    if (k.utc) {
        const bucket = Math.floor(k.utc / 20000);
        const scope = k.room || 'any';
        let others = 0;
        for (const b of [bucket - 1, bucket, bucket + 1]) others += Number((await kv.get(`moment:${scope}:${b}`)) ?? 0);
        await kv.put(`moment:${scope}:${bucket}`, String(Number((await kv.get(`moment:${scope}:${bucket}`)) ?? 0) + 1), { expirationTtl: 7 * 86400 });
        if (others > 0) out.push(`${others} other crash report${others > 1 ? 's' : ''} within ~20 s${k.room ? ' from this room' : ''}: probably one cause for everyone`);
    }
    return out;
}

// logs: [{name, file}]. Returns the embed field text, or '' when the report has no readable log.
export async function logFindings(logs) {
    const out = [];
    for (const { name, file } of logs) {
        const isCrash = name.startsWith('crash_');
        if (!isCrash && name !== 'diag.log') continue;
        const part = isCrash ? file.slice(0, MAX_READ) : file.slice(Math.max(0, file.size - MAX_READ));
        const text = (await part.text()).replace(/\r/g, '');
        if (isCrash) {
            out.unshift(...crashFindings(text));
        } else {
            const errors = diagFindings(text);
            const net = netReason(text);
            if (net && !logs.some((l) => l.name.startsWith('crash_'))) out.unshift(net);
            out.push(...(errors.length ? ['Latest errors in diag.log:', ...errors] : ['No error lines in diag.log']));
        }
    }
    let field = '';
    for (const line of out) {
        if (field.length + line.length + 3 > MAX_FIELD) break; // whole lines only: no half-open code span
        field += `${field ? '\n' : ''}- ${line}`;
    }
    return field;
}
