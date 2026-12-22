// Crash sites the game exe has, by build. Offsets belong to one PlanetZoo2.exe: a game patch moves them, so the
// table is keyed by the build stamp that every 0.6.9+ crash log prints (`game_build: ... stamp=0x6B199D31`).
// Key: the function START (not the faulting instruction), the first entry of the log's `signature: game_functions=`.
// Fill it with: python tools/crash_triage.py --seed   (needs the game exe of that build).
// status 'fixed' + fixedIn makes the embed say "update" or "REGRESSION" instead of "known crash".
export const SYMBOLS = {
    '6B199D31': {
        '25B64EE': { label: 'CRS-05: null write (null+0x58) in a tiny setter whose first instruction faults, right after a friend avatar was built; camera mode explore in 3 of 4 reports', status: 'open', firstSeen: '0.6.8' },
        '21F080': { label: 'CRS-01: wild read, host; seen after physics re-seats and Select tool', status: 'open', firstSeen: '0.6.7' },
        '15356F70': { label: 'wild write while a guest joins (co-op phase loading)', status: 'open', firstSeen: '0.6.8' },
        'E8610': { label: 'game raised its own fatal error (0x000FDEAD): the cause is earlier, see in-flight work and last actions (CRS-03)', status: 'open', firstSeen: '0.6.7' },
    },
};

// "0.6.10" > "0.6.9": numeric parts, missing parts count as 0.
export function compareVersions(a, b) {
    const pa = String(a).split('.').map(Number);
    const pb = String(b).split('.').map(Number);
    for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
        const d = (pa[i] || 0) - (pb[i] || 0);
        if (d) return Math.sign(d);
    }
    return 0;
}
