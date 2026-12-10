// Keeps a report's status in step between its GitHub issue and its Discord forum post (cron, every 2 minutes).
//   open               <-> Open          open + `in-progress` label <-> In Progress
//   closed: completed  <-> Fixed         closed: not planned        <-> Won't Fix
//   closed: duplicate  <-> Duplicate
// The link is the forum post id that worker.js writes into every issue body. KV key `sync` remembers the last
// agreed status per issue, which shows which side changed; GitHub wins when both did.
// Deleting one side deletes the other, but only for pairs seen together at least once, and only on a definite
// "gone" answer (Discord 404, GitHub 410): losing access must never delete anything.
// Needs secrets GITHUB_TOKEN and DISCORD_BOT_TOKEN and the RATE KV namespace; does nothing without them.

export const REPO = 'TylerBits/Planet-Zoo-2-Co-op';
const GUILD_ID = '1575022381217611895';
const FORUM_ID = '1580335065907601428';
const IN_PROGRESS = 'in-progress';
const MAX_CHANGES = 10; // per run: the free plan allows 50 subrequests
const MAX_DELETES = 3;

// Status -> [forum tag id (scripts/report_tags.js in the PZ2 Bot folder), issue state, state_reason]
export const STATUSES = {
    'Open': ['1580376715656700051', 'open', null],
    'In Progress': ['1580376715656700052', 'open', null],
    'Fixed': ['1580376715656700053', 'closed', 'completed'],
    "Won't Fix": ['1580376715656700054', 'closed', 'not_planned'],
    'Duplicate': ['1580376715656700055', 'closed', 'duplicate'],
};

export function issueStatus(issue) {
    if (issue.state === 'closed') {
        if (issue.state_reason === 'not_planned') return "Won't Fix";
        return issue.state_reason === 'duplicate' ? 'Duplicate' : 'Fixed';
    }
    return (issue.labels ?? []).some((l) => l.name === IN_PROGRESS) ? 'In Progress' : 'Open';
}

// The footer comes after the player's text, so the last match is the worker's own.
export function threadIdOf(issue) {
    const all = [...String(issue.body ?? '').matchAll(/private reports channel \(message (\d{15,21})\)/g)];
    return all.length ? all[all.length - 1][1] : null;
}

// A newly added status tag wins over the one agreed last time (staff often add without removing).
function threadStatus(tags, last) {
    const present = Object.keys(STATUSES).filter((s) => tags.includes(STATUSES[s][0]));
    return present.find((s) => s !== last) ?? present[0];
}

function withStatus(tags, status) {
    const statusIds = Object.values(STATUSES).map((s) => s[0]);
    // Discord allows 5 tags on a post.
    return [...tags.filter((t) => !statusIds.includes(t)).slice(0, 4), STATUSES[status][0]];
}

// A different slice each run, so every entry gets checked in turn.
function rotate(list, count) {
    if (list.length <= count) return list;
    const start = (Math.floor(Date.now() / 120000) * count) % list.length;
    return [...list.slice(start), ...list.slice(0, start)].slice(0, count);
}

async function call(url, init) {
    const res = await fetch(url, init);
    if (res.status === 404) return null;
    if (!res.ok) throw new Error(`${new URL(url).hostname} ${res.status}`);
    return res.json();
}

// Pairs a new report at once, so deleting either side works before the first sync run.
// ponytail: shares one KV key with the cron; a run that overlaps a send can drop the pairing until the next run
// sees both sides. Per-report keys if that ever matters.
export async function pairReport(env, issueUrl, postId) {
    const number = /\/issues\/(\d+)$/.exec(issueUrl)?.[1];
    if (!env.RATE || !number) return;
    const agreed = JSON.parse((await env.RATE.get('sync')) ?? '{}');
    agreed[number] = [null, postId];
    await env.RATE.put('sync', JSON.stringify(agreed));
}

export async function syncStatuses(env) {
    if (!env.DISCORD_BOT_TOKEN || !env.GITHUB_TOKEN || !env.RATE) return;
    const githubHeaders = {
        authorization: `Bearer ${env.GITHUB_TOKEN}`,
        accept: 'application/vnd.github+json',
        'user-agent': 'pz2coop-report-worker',
        'content-type': 'application/json',
    };
    const github = (path, init = {}) => call(`https://api.github.com/repos/${REPO}${path}`, { ...init, headers: githubHeaders });
    const discord = (path, init = {}) => call(`https://discord.com/api/v10${path}`, {
        ...init,
        headers: {
            authorization: `Bot ${env.DISCORD_BOT_TOKEN}`,
            'user-agent': 'DiscordBot (https://github.com, 1.0)',
            'content-type': 'application/json',
        },
    });

    // ponytail: the 50 most recently updated reports; page through when there are more open ones than that.
    const issues = (await github('/issues?labels=in-game-report&state=all&sort=updated&per_page=50')) ?? [];
    const active = (await discord(`/guilds/${GUILD_ID}/threads/active`))?.threads ?? [];
    const threads = new Map(active.filter((t) => t.parent_id === FORUM_ID).map((t) => [t.id, t]));
    const agreed = JSON.parse((await env.RATE.get('sync')) ?? '{}');
    let changes = 0;
    let dirty = false;

    for (const issue of issues) {
        const id = threadIdOf(issue);
        if (!id || changes >= MAX_CHANGES) continue;
        const [stored, known] = [].concat(agreed[issue.number] ?? []); // [status, post id seen]
        const last = stored ?? undefined;
        const fromGitHub = issueStatus(issue);
        let thread = threads.get(id);
        const fromDiscord = thread ? threadStatus(thread.applied_tags ?? [], last) : undefined;
        if (thread && !known && last) {
            agreed[issue.number] = [last, id];
            dirty = true;
        }
        let target;
        if (fromGitHub !== last) target = fromGitHub;
        else if (fromDiscord && fromDiscord !== last) target = fromDiscord;
        else continue;
        ++changes;
        try {
            if (target !== fromGitHub) {
                const [, state, reason] = STATUSES[target];
                const labels = (issue.labels ?? []).map((l) => l.name).filter((n) => n !== IN_PROGRESS);
                if (target === 'In Progress') labels.push(IN_PROGRESS);
                const body = { state, labels, ...(reason ? { state_reason: reason } : {}) };
                await github(`/issues/${issue.number}`, { method: 'PATCH', body: JSON.stringify(body) });
            }
            thread ??= await discord(`/channels/${id}`); // archived posts are not in the active list
            if (thread && thread.parent_id === FORUM_ID) {
                const tags = thread.applied_tags ?? [];
                const wanted = withStatus(tags, target);
                if (wanted.length !== tags.length || wanted.some((t) => !tags.includes(t))) {
                    await discord(`/channels/${id}`, {
                        method: 'PATCH',
                        body: JSON.stringify({ archived: false, applied_tags: wanted }),
                    });
                }
            }
            agreed[issue.number] = [target, thread?.parent_id === FORUM_ID ? id : (known ?? null)];
            dirty = true;
        } catch (e) {
            console.log(`sync issue ${issue.number}: ${e.message}`); // retried next run
        }
    }
    console.log(`sync: ${issues.length} issues, ${threads.size} active posts, ${changes} status changes`);
    let deletes = 0;
    const forget = (number) => {
        delete agreed[number];
        dirty = true;
        ++deletes;
    };
    const paired = Object.entries(agreed).filter(([, v]) => Array.isArray(v) && v[1]);

    // Issue deleted on GitHub -> delete the post.
    const listed = new Set(issues.map((i) => String(i.number)));
    for (const [number, [, id]] of rotate(paired.filter(([n]) => !listed.has(n)), 4)) {
        if (deletes >= MAX_DELETES) break;
        try {
            const res = await fetch(`https://api.github.com/repos/${REPO}/issues/${number}`, { headers: githubHeaders });
            if (res.status !== 410) continue;
            const thread = threads.get(id) ?? (await discord(`/channels/${id}`));
            if (thread && thread.parent_id === FORUM_ID) await discord(`/channels/${id}`, { method: 'DELETE' });
            forget(number);
        } catch (e) {
            console.log(`delete post for issue ${number}: ${e.message}`);
        }
    }

    // Post deleted on Discord -> delete the issue.
    for (const [number, [, id]] of rotate(paired.filter(([n, v]) => agreed[n] && !threads.has(v[1])), 8)) {
        if (deletes >= MAX_DELETES) break;
        try {
            if ((await discord(`/channels/${id}`)) !== null) continue; // only archived
            const issue = issues.find((i) => String(i.number) === number) ?? (await github(`/issues/${number}`));
            if (issue && threadIdOf(issue) === id) {
                const done = await call('https://api.github.com/graphql', {
                    method: 'POST',
                    headers: githubHeaders,
                    body: JSON.stringify({
                        query: 'mutation($id: ID!) { deleteIssue(input: { issueId: $id }) { clientMutationId } }',
                        variables: { id: issue.node_id },
                    }),
                });
                if (done?.errors) {
                    // Token not allowed to delete: close it instead, so the report is at least off the open list.
                    console.log(`delete issue ${number}: ${done.errors[0]?.message}`);
                    await github(`/issues/${number}`, { method: 'PATCH', body: JSON.stringify({ state: 'closed', state_reason: 'not_planned' }) });
                }
            }
            forget(number);
        } catch (e) {
            console.log(`delete issue ${number}: ${e.message}`);
        }
    }
    if (dirty) await env.RATE.put('sync', JSON.stringify(agreed));
}
