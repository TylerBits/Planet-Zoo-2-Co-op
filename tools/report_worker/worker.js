// PZ2-Coop issue report receiver (Cloudflare Worker).
// The game's version.dll POSTs multipart/form-data to /report:
//   meta    - JSON {category, title, description, mod_version, game_mode, role, peers, dropped_shots}
//   log_*   - scrubbed text logs (diag.log tail, newest crash_*.log)
//   shot_*  - Steam screenshots (JPEG)
// Logs and screenshots go only to a private Discord channel; the public GitHub issue gets the text and the
// Discord message id. Secrets (GITHUB_TOKEN, DISCORD_WEBHOOK) live in the Worker, never in the DLL.

import { crashKeys, groupNotes, logFindings } from './log_findings.js';
import { REPO, pairReport, syncStatuses } from './sync.js';

// Category -> GitHub label (GitHub creates a missing label for a token with write access).
const LABELS = {
    'Bug Report': 'bug',
    'Crash / Performance': 'crash',
    'Feature Request': 'enhancement',
    'Co-op Sync / Multiplayer': 'desync',
    'UI & UX Feedback': 'feedback',
    'Question / General': 'question',
};
export const CATEGORIES = Object.keys(LABELS);
// Category -> [forum tag id, icon emoji id] in the private reports forum. Not secrets; printed by
// scripts/report_tags.js in the PZ2 Bot folder.
const FORUM_TAGS = {
    'Bug Report': ['1580370927399739449', '1580370905123528867'],
    'Crash / Performance': ['1580370927399739450', '1580370907828854875'],
    'Feature Request': ['1580370927399739451', '1580370916850929744'],
    'Co-op Sync / Multiplayer': ['1580370927399739452', '1580370919648395286'],
    'UI & UX Feedback': ['1580370927407988837', '1580370922328563752'],
    'Question / General': ['1580370927407988838', '1580370924979495043'],
};
// Older builds' category names (matched case-insensitively).
const ALIASES = {
    bug: 'Bug Report',
    visuals: 'Bug Report',
    crash: 'Crash / Performance',
    performance: 'Crash / Performance',
    'co-op sync': 'Co-op Sync / Multiplayer',
    desync: 'Co-op Sync / Multiplayer',
    sync: 'Co-op Sync / Multiplayer',
    'feature request': 'Feature Request',
    feature: 'Feature Request',
    suggestion: 'Feature Request',
    ui: 'UI & UX Feedback',
    ux: 'UI & UX Feedback',
    question: 'Question / General',
    other: 'Question / General',
    general: 'Question / General',
};

function normalizeCategory(value) {
    const key = String(value ?? '').trim().toLowerCase();
    return CATEGORIES.find((c) => c.toLowerCase() === key) ?? (Object.hasOwn(ALIASES, key) ? ALIASES[key] : null);
}
export const MAX_TOTAL_BYTES = 9 * 1024 * 1024;
export const MAX_SHOTS = 5;
export const MAX_LOGS = 3;
export const RATE_LIMIT_PER_HOUR = 5;

function json(status, body) {
    return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
}

function clip(value, max) {
    return String(value ?? '').slice(0, max);
}

function isJpeg(bytes) {
    return bytes.length > 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
}

// Returns {meta, logs:[{name, file}], shots:[{name, file}]} or {error}.
export async function parseReport(form) {
    let meta;
    try {
        meta = JSON.parse(String(form.get('meta') ?? ''));
    } catch {
        return { error: 'bad meta' };
    }
    if (!meta || typeof meta !== 'object') return { error: 'bad meta' };
    const title = clip(meta.title, 120).trim();
    if (title.length < 3) return { error: 'title too short' };
    const category = normalizeCategory(meta.category);
    if (!category) return { error: 'bad category' };
    const clean = {
        category,
        title,
        description: clip(meta.description, 4000),
        mod_version: clip(meta.mod_version, 32),
        game_mode: clip(meta.game_mode, 32),
        role: clip(meta.role, 16),
        peers: Number.isInteger(meta.peers) ? meta.peers : 0,
        dropped_shots: Number.isInteger(meta.dropped_shots) ? meta.dropped_shots : 0,
    };
    const logs = [];
    const shots = [];
    let total = 0;
    for (const [key, value] of form.entries()) {
        if (key === 'meta') continue;
        if (typeof value === 'string') return { error: 'unexpected field' };
        const bytes = new Uint8Array(await value.arrayBuffer());
        total += bytes.length;
        if (total > MAX_TOTAL_BYTES) return { error: 'too large' };
        if (key.startsWith('log_')) {
            if (logs.length >= MAX_LOGS) return { error: 'too many logs' };
            logs.push({ name: clip(value.name || `${key}.log`, 40).replace(/[^\w.-]/g, '_'), file: value });
        } else if (key.startsWith('shot_')) {
            if (shots.length >= MAX_SHOTS) return { error: 'too many screenshots' };
            if (!isJpeg(bytes)) return { error: 'screenshot not jpeg' };
            shots.push({ name: `screenshot_${shots.length + 1}.jpg`, file: value });
        } else {
            return { error: 'unexpected field' };
        }
    }
    return { meta: clean, logs, shots };
}

function metaLines(meta) {
    return [
        `Mod version: ${meta.mod_version || 'unknown'}`,
        `Game mode: ${meta.game_mode || 'unknown'}`,
        `Co-op role: ${meta.role || 'none'} (peers: ${meta.peers})`,
    ];
}

async function postDiscord(env, report) {
    const { meta, logs, shots } = report;
    const description = [meta.description || '_(no description)_', '', ...metaLines(meta)];
    if (meta.dropped_shots > 0) description.push(`Screenshots dropped (size budget): ${meta.dropped_shots}`);
    const [tagId, emojiId] = FORUM_TAGS[meta.category];
    // A forum post's preview is the first message's image, so that message holds only the category icon (and
    // logs); screenshots follow in their own message.
    const icon = await fetch(`https://cdn.discordapp.com/emojis/${emojiId}.png`)
        .then(async (r) => (r.ok ? [{ name: 'category.png', file: await r.blob() }] : []))
        .catch(() => []); // no icon is better than no report
    const embed = { title: meta.title, description: clip(description.join('\n'), 4000) };
    // Private post only: logs never go to the public issue. A parser bug must not lose the report.
    const findings = await logFindings(logs).catch((e) => console.log(`log findings: ${e.message}`));
    const keys = await crashKeys(logs).catch((e) => console.log(`crash keys: ${e.message}`));
    const notes = await groupNotes(env.RATE, keys).catch((e) => console.log(`group notes: ${e.message}`));
    embed.fields = [
        findings && { name: 'What the logs show', value: findings },
        notes?.length && { name: 'Seen before', value: clip(notes.map((n) => `- ${n}`).join('\n'), 1024) },
        keys && { name: 'Triage (machine-readable)', value: `\`\`\`json\n${clip(keys.json, 950)}\n\`\`\`` },
    ].filter(Boolean);
    if (!embed.fields.length) delete embed.fields;
    const send = (tags) => {
        const body = new FormData();
        body.append('payload_json', JSON.stringify({
            username: 'PZ2-Coop Reports',
            // Forum channel webhooks reject a post without a thread name (max 100 chars).
            thread_name: clip(meta.title, 100),
            applied_tags: tags,
            allowed_mentions: { parse: [] },
            embeds: [embed],
        }));
        [...icon, ...logs].forEach((a, i) => body.append(`files[${i}]`, a.file, a.name));
        return fetch(`${env.DISCORD_WEBHOOK}?wait=true`, { method: 'POST', body });
    };
    let res = await send([tagId]);
    // A deleted or renamed-away tag must not lose the report: post it untagged.
    if (res.status === 400) res = await send([]);
    if (!res.ok) throw new Error(`discord ${res.status}`);
    const msg = await res.json();
    if (shots.length) {
        const body = new FormData();
        body.append('payload_json', JSON.stringify({ username: 'PZ2-Coop Reports', allowed_mentions: { parse: [] } }));
        shots.forEach((a, i) => body.append(`files[${i}]`, a.file, a.name));
        // In a forum, the first message's channel is the new thread. The post already exists, so a failure here
        // must not fail the report (the player would resend it): drop the screenshots from the count instead.
        const sent = await fetch(`${env.DISCORD_WEBHOOK}?wait=true&thread_id=${msg.channel_id}`, { method: 'POST', body })
            .then((r) => r.ok)
            .catch(() => false);
        if (!sent) report.shots = [];
    }
    return { id: String(msg.id ?? ''), embed };
}

// Adds the issue link to the first message (its files are kept). The report is already filed, so a failure
// here is only logged.
async function linkIssue(env, post, issueUrl) {
    const embed = { ...post.embed, url: issueUrl, description: `${clip(post.embed.description, 3800)}

[View GitHub issue](${issueUrl})` };
    await fetch(`${env.DISCORD_WEBHOOK}/messages/${post.id}?thread_id=${post.id}`, {
        method: 'PATCH',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ embeds: [embed], allowed_mentions: { parse: [] } }),
    }).catch((e) => console.log(`link issue: ${e.message}`));
}

async function postGitHub(env, report, discordId) {
    const { logs, shots } = report;
    // Player text goes public under the bot account: a zero-width space after @ stops it pinging GitHub users.
    const meta = Object.fromEntries(Object.entries(report.meta)
        .map(([k, v]) => [k, typeof v === 'string' ? v.replaceAll('@', '@\u200B') : v]));
    const body = [
        '### What happened?',
        meta.description || '_(no description)_',
        '',
        '### Mod & Game Info',
        ...metaLines(meta).map((l) => `- ${l}`),
        '',
        `_Submitted in game. ${logs.length} log(s) and ${shots.length} screenshot(s) are in the private reports channel (message ${discordId || 'n/a'})._`,
    ].join('\n');
    const res = await fetch(`https://api.github.com/repos/${REPO}/issues`, {
        method: 'POST',
        headers: {
            authorization: `Bearer ${env.GITHUB_TOKEN}`,
            accept: 'application/vnd.github+json',
            'user-agent': 'pz2coop-report-worker',
            'content-type': 'application/json',
        },
        body: JSON.stringify({
            title: meta.title,
            body,
            labels: ['in-game-report', LABELS[meta.category]],
        }),
    });
    if (!res.ok) throw new Error(`github ${res.status}`);
    const issue = await res.json();
    return String(issue.html_url ?? '');
}

// KV-backed fixed window per client IP; skipped when no RATE namespace is bound.
async function rateLimited(env, ip) {
    if (!env.RATE) return false;
    const key = `r:${ip}:${Math.floor(Date.now() / 3600000)}`;
    const count = Number((await env.RATE.get(key)) ?? 0);
    if (count >= RATE_LIMIT_PER_HOUR) return true;
    await env.RATE.put(key, String(count + 1), { expirationTtl: 3700 });
    return false;
}

export default {
    async scheduled(event, env) {
        await syncStatuses(env);
    },
    async fetch(request, env) {
        const url = new URL(request.url);
        if (request.method !== 'POST' || url.pathname !== '/report') return json(404, { ok: false, error: 'not found' });
        if (!request.headers.get('x-pz2coop-version')) return json(400, { ok: false, error: 'missing version' });
        const length = Number(request.headers.get('content-length') ?? 0);
        if (length > MAX_TOTAL_BYTES + 64 * 1024) return json(413, { ok: false, error: 'too large' });
        if (await rateLimited(env, request.headers.get('cf-connecting-ip') ?? 'unknown')) {
            return json(429, { ok: false, error: 'rate limited, try again later' });
        }
        let form;
        try {
            form = await request.formData();
        } catch {
            return json(400, { ok: false, error: 'bad form' });
        }
        const report = await parseReport(form);
        if (report.error) return json(400, { ok: false, error: report.error });
        try {
            const post = await postDiscord(env, report);
            // The report is filed once Discord has it: a GitHub failure must not make the player resend it.
            const issueUrl = await postGitHub(env, report, post.id).catch((e) => {
                console.log(`github issue: ${e.message}`);
                return '';
            });
            if (issueUrl) {
                await linkIssue(env, post, issueUrl);
                await pairReport(env, issueUrl, post.id).catch((e) => console.log(`pair report: ${e.message}`));
            }
            return json(200, { ok: true, issue_url: issueUrl });
        } catch (e) {
            return json(502, { ok: false, error: String(e.message || e) });
        }
    },
};
