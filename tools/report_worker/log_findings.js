// "What the logs show": fixed rules over a report's logs (no AI call). Log text is untrusted player data.

// Crash site -> bug notes (docs/BUGS.md, docs/HANDOFF.md). Offsets belong to one game build: a game patch moves them.
export const KNOWN_CRASHES = {
    'planetzoo2.exe+0x13a77a5e': 'PHY-03: guest crash near toy re-seating, cause not proven',
    'planetzoo2.exe+0x13351fee': 'CAR-02: guest crash joining a Career zoo',
    'planetzoo2.exe+0x21f0f6': 'CRS-01: cause not investigated',
    'planetzoo2.exe+0x21ff80': 'CRS-01: cause not investigated',
    'planetzoo2.exe+0x36da7d': 'CAR-01: animal box or habitat query in Career',
    'planetzoo2.exe+0x71675e4': 'new single part or fence in our own undo list',
    'planetzoo2.exe+0xb9af7b2': 'crowd guest prefab spawned as an avatar',
    // The game raises this code itself; the KERNELBASE offset depends on the Windows build.
    '0x000fdead': 'CRS-03: fatal error raised by the game, cause not proven',
};
const MAX_READ = 256 * 1024;
const MAX_FIELD = 1024; // Discord embed field limit
const NOT_AN_ERROR = /FILE \w+ FAIL|dismiss_crash|lua: alive:|AUTOTEST/;

const clean = (s, max = 160) => s.replace(/[`\x00-\x1f\x7f]/g, ' ').trim().slice(0, max);

export function crashFindings(text) {
    const value = (key) => clean(text.match(new RegExp(`^${key}: (.+)$`, 'm'))?.[1] ?? '');
    const out = [];
    const when = value('timestamp');
    const exception = value('exception');
    if (value('trigger').startsWith('LuaStall')) {
        out.push(`Game froze, it did not crash (${when})`);
    } else if (exception) {
        const [, code, site] = exception.match(/^(0x[0-9A-F]+) .* at (\S+)$/i) ?? [];
        out.push(`Crash (${when}): \`${exception}\``);
        const known = KNOWN_CRASHES[site?.toLowerCase()] ?? KNOWN_CRASHES[code?.toLowerCase()];
        if (known) out.push(`Known crash site. ${known}`);
        else if (site?.toLowerCase().startsWith('version.dll+')) out.push('New crash site, inside our mod');
        else out.push('New crash site: not in the known list');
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
