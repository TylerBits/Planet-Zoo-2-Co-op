// Headless Node.js check for src/ovl_ui/*.js (run: node tools/test_ui_js.mjs).
// Verifies JS syntax, pure state/label helpers in CoopMenu.js & JoinFriends.js, literal tag sanitization,
// and controller/focus invariants in our modal components without needing the game running.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const UI_DIR = path.join(ROOT, 'src', 'ovl_ui');

// 1. Check ES module syntax on CoopMenu.js, JoinFriends.js, and EmoteWheel.js
for (const name of ['CoopMenu.js', 'JoinFriends.js', 'EmoteWheel.js', 'BugReporter.js']) {
    const file = path.join(UI_DIR, name);
    execFileSync(process.execPath, ['--input-type=module', '--check'], {
        input: fs.readFileSync(file, 'utf8'),
        stdio: ['pipe', 'pipe', 'pipe'],
    });
}

// 2. Verify CoopMenu, JoinFriends, EmoteWheel & Browser patch source invariants
const coopSrc = fs.readFileSync(path.join(UI_DIR, 'CoopMenu.js'), 'utf8');
const coopCss = fs.readFileSync(path.join(UI_DIR, 'CoopMenu.css'), 'utf8');
const joinSrc = fs.readFileSync(path.join(UI_DIR, 'JoinFriends.js'), 'utf8');
const wheelSrc = fs.readFileSync(path.join(UI_DIR, 'EmoteWheel.js'), 'utf8');
const browserItemsPatch = fs.readFileSync(path.join(UI_DIR, 'browseritemsdatabase_patch.js'), 'utf8');
const browserUtilsPatch = fs.readFileSync(path.join(UI_DIR, 'browserutils_patch.js'), 'utf8');
const pauseMenuPatch = fs.readFileSync(path.join(UI_DIR, 'pausemenu_patch.js'), 'utf8');
const pausePatch = fs.readFileSync(path.join(UI_DIR, 'pausemenumodule_patch.js'), 'utf8');

assert.match(coopSrc, /Focusable\.decorate/, 'CoopMenu must be Focusable.decorate');
assert.match(coopSrc, /InputName\.Cancel/, 'CoopMenu must handle Cancel (Esc/B)');
assert.match(coopSrc, /oskTitle:\s*'Room code'/, 'CoopMenu room code input must set oskTitle for controllers');
assert.match(coopSrc, /createExtendedUIControlContext/, 'CoopMenu must create extended UI control context for controllers');
assert.match(coopSrc, /requestRadialDisable/, 'CoopMenu must disable radial menu while open');
assert.match(coopSrc, /hasGlobalInput:\s*true/, 'CoopMenu ScrollPane must enable controller scrolling');
assert.match(coopSrc, /downInput:\s*InputName\.Right_Thumbstick_Down/, 'CoopMenu ScrollPane must map the right stick (ScrollPane has no default scroll inputs)');
assert.match(coopSrc, /Focus\.onChange\?\.add/, 'CoopMenu must subscribe to Focus.onChange for D-pad/left-stick focus scrolling');
assert.match(coopSrc, /ref:\s*this\.onScrollPaneRef/, 'CoopMenu ScrollPane must bind ref for focus scrolling');
assert.match(coopSrc, /defaultFocus:\s*true/, 'CoopMenu must set defaultFocus for controllers');
assert.match(coopSrc, /viewfriend/, 'CoopMenu must expose Jump camera (viewfriend)');
assert.match(coopSrc, /returnentrance/, 'CoopMenu must expose Return to Entrance / Unstuck (returnentrance)');
assert.match(coopSrc, /movefriend/, 'CoopMenu must expose Move walking player (movefriend)');
assert.match(coopSrc, /!p\.me && !isGuest/, 'CoopMenu must hide Jump camera button for strict Guests');
assert.match(coopSrc, /askResync\(s\)/, 'CoopMenu must expose Resync zoo for everyone');
assert.match(coopSrc, /askResync\(s, p\.id\)/, 'CoopMenu must expose Resync zoo for one player');
assert.equal((coopSrc.match(/this\.resyncZoo\(/g) || []).length, 2, 'every Resync button must go through askResync');
assert.match(coopSrc, /versionMismatch/, 'CoopMenu must display version mismatch banner');
assert.match(joinSrc, /Focusable\.decorate/, 'JoinFriendsModal must be Focusable.decorate');
assert.match(joinSrc, /InputName\.Cancel/, 'JoinFriendsModal must handle Cancel (Esc/B)');
assert.match(joinSrc, /createExtendedUIControlContext/, 'JoinFriendsModal must create extended UI control context for controllers');
assert.match(joinSrc, /requestRadialDisable/, 'JoinFriendsModal must disable radial menu while open');
assert.match(joinSrc, /hasGlobalInput:\s*true/, 'JoinFriendsModal ScrollPane must enable controller scrolling');
assert.match(joinSrc, /downInput:\s*InputName\.Right_Thumbstick_Down/, 'JoinFriendsModal ScrollPane must map the right stick (ScrollPane has no default scroll inputs)');
assert.match(joinSrc, /Focus\.onChange\?\.add/, 'JoinFriendsModal must subscribe to Focus.onChange for D-pad/left-stick focus scrolling');
assert.match(joinSrc, /ref:\s*this\.onScrollPaneRef/, 'JoinFriendsModal ScrollPane must bind ref for focus scrolling');
assert.match(joinSrc, /shouldAutoOpenJoinModal/, 'JoinFriendsCard must auto-open JoinFriendsModal on invite join');
assert.match(joinSrc, /defaultFocus:\s*true/, 'JoinFriendsModal must set defaultFocus for controllers');
assert.match(joinSrc, /Focus\.Barrier\.Input_Hover_Spatial/, 'JoinFriendsModal must set focusBarrier');
assert.match(pausePatch, /Focus\.Barrier\.Input_Hover_Spatial/, 'PauseMenu CoopMenu layer must set focusBarrier');
assert.match(pausePatch, /hudVisible\(state\.pz2coopState\)/, 'PauseMenuModule must render unpaused HUD whenever hudVisible is true (UI-02)');
assert.match(pauseMenuPatch, /isGuestWorld\(state\.pz2coopState\)/, 'PauseMenu patch must disable Save button for guest worlds');
assert.match(pauseMenuPatch, /Only the host can save this zoo/, 'PauseMenu patch must show host-only save tooltip');
assert.match(pausePatch, /!isGuestWorld\(state\.pz2coopState\)/, 'PauseMenuModule patch must suppress saveOnExit for guest worlds');
assert.match(pausePatch, /EmoteWheel/, 'PauseMenuModule patch must mount EmoteWheel');
assert.match(pausePatch, /@@ before sendEvent\('PauseMenu_UI_Select', 'returntostartscreen'\);\nthis\._pz2coopLeaving = true;/, 'Exit must freeze PauseMenuModule before leaving the park');
assert.match(pausePatch, /shouldComponentUpdate\(\) \{\s*return !this\._pz2coopLeaving;/, 'a late co-op update must not re-render PauseMenuModule after Exit (re-enables its blocking pad context)');
assert.match(pausePatch, /ProjectModuleFocusPriority\.RadialMenu/, 'PauseMenuModule patch must pass RadialMenu focusModulePriority to EmoteWheel');
assert.match(wheelSrc, /Focusable\.decorate/, 'EmoteWheel must be Focusable.decorate');
assert.match(wheelSrc, /requestRadialDisable/, 'EmoteWheel must disable vanilla radial menu while open');
assert.match(wheelSrc, /pz2coopEmoteWheel/, 'EmoteWheel must bind pz2coopEmoteWheel data store key');
assert.match(wheelSrc, /RadialMenuContent/, 'EmoteWheel must reuse vanilla RadialMenuContent');
assert.match(wheelSrc, /RadialItem/, 'EmoteWheel must reuse vanilla RadialItem');
assert.match(wheelSrc, /PaperPanelBackground/, 'EmoteWheel must reuse vanilla PaperPanelBackground');
assert.match(wheelSrc, /Paginator/, 'EmoteWheel must reuse vanilla Paginator');
assert.match(wheelSrc, /enableHitBoxes:\s*true/, 'EmoteWheel must enable mouse hitboxes on RadialItem');
assert.doesNotMatch(pausePatch, /VehicleHUD/, 'Custom VehicleHUD must be removed from PauseMenuModule patch');
assert.doesNotMatch(pausePatch, /pz2coopVehicleHUD/, 'pz2coopVehicleHUD binding must be removed from PauseMenuModule patch');
assert.ok(!fs.existsSync(path.join(UI_DIR, 'VehicleHUD.js')), 'VehicleHUD.js must be deleted');
assert.ok(!fs.existsSync(path.join(UI_DIR, 'VehicleHUD.css')), 'VehicleHUD.css must be deleted');
assert.doesNotMatch(coopSrc, /vrecall|renderVehicleTools|Call vehicle nearby|Return to Outpost/, 'CoopMenu must not expose Research Vehicle recall buttons');
assert.match(coopSrc, /formatModVersion\(s\.version\)/, 'CoopMenu must display the mod version');
assert.match(joinSrc, /formatModVersion\(s\.version\)/, 'JoinFriends must display the mod version');
assert.match(browserItemsPatch, /isPz2CoopResearchVehicleItem/, 'BrowserItemsDatabase patch must export isPz2CoopResearchVehicleItem');
assert.match(browserItemsPatch, /MenuCategory_Facilities_Transport/, 'BrowserItemsDatabase patch must add leaf Facilities Transport tag');
assert.match(browserItemsPatch, /tags\.slice\(\)/, 'BrowserItemsDatabase patch must copy tags defensively before pushing');
assert.match(browserItemsPatch, /isCoreItem = true/, 'BrowserItemsDatabase patch must mark vehicle items as core/essential');
assert.doesNotMatch(browserItemsPatch, /currentGamemodeIs/, 'BrowserItemsDatabase patch must NOT call currentGamemodeIs during startup before gameModeHelper is ready');
assert.doesNotMatch(browserItemsPatch, /'MenuCategory_Facilities'/, 'BrowserItemsDatabase patch must never add root category tag MenuCategory_Facilities');
assert.match(browserUtilsPatch, /gameModeHelper && currentGamemodeIs\(GameMode\.Franchise\)/, 'BrowserUtils patch must gate out Franchise mode dynamically with null-safe gameModeHelper');
assert.match(browserUtilsPatch, /showEssentials == true && !item\.isCoreItem && !pz2CoopUnlockVehicle/, 'BrowserUtils patch must bypass Essentials filter for unlocked Research Vehicles');

// 2b. Verify every custom PZ2Coop_*.svg icon referenced in EmoteWheel.js exists and is a valid 40x40 white SVG
const iconMatches = [...wheelSrc.matchAll(/icon:\s*'(PZ2Coop_[A-Za-z0-9_]+)'/g)].map((m) => m[1]);
assert.equal(iconMatches.length, 12, `expected 12 custom PZ2Coop SVG icons, found ${iconMatches.length}`);
for (const iconName of iconMatches) {
    const svgPath = path.join(UI_DIR, 'icons', `${iconName}.svg`);
    assert.ok(fs.existsSync(svgPath), `missing custom SVG icon: ${svgPath}`);
    const svgText = fs.readFileSync(svgPath, 'utf8');
    assert.match(svgText, /viewBox="0 0 40 40"/, `${iconName}.svg must use 40x40 viewBox`);
    assert.match(svgText, /fill="white"/, `${iconName}.svg must use solid white fill for vanilla CSS tint filters`);
}

// 3. Extract and unit-test pure helpers from CoopMenu.js & JoinFriends.js in isolation
function extractFn(src, name) {
    const start = src.indexOf(`export function ${name}(`);
    assert.ok(start >= 0, `missing export function ${name}`);
    let depth = 0;
    let i = src.indexOf('{', start);
    for (; i < src.length; i++) {
        if (src[i] === '{') depth++;
        else if (src[i] === '}') {
            depth--;
            if (depth === 0) return src.slice(start + 'export '.length, i + 1);
        }
    }
    throw new Error(`unclosed function ${name}`);
}

const helpersCode = [
    'const ICON = { people: "p", person: "u", error: "e" };',
    'const SLOW_SECS = 60;',
    extractFn(coopSrc, 'literal'),
    extractFn(coopSrc, 'formatModVersion'),
    extractFn(coopSrc, 'parseCoopState'),
    extractFn(coopSrc, 'isGuestWorld'),
    extractFn(coopSrc, 'coopMenuValue'),
    extractFn(coopSrc, 'statusOf'),
    extractFn(coopSrc, 'hudRoomCode'),
    extractFn(coopSrc, 'hudPingInfo'),
    extractFn(coopSrc, 'hudResyncInfo'),
    extractFn(coopSrc, 'hudVisible'),
    extractFn(coopSrc, 'scrollFocusedIntoView'),
    extractFn(coopSrc, 'playersOf'),
    extractFn(coopSrc, 'streamerName'),
    extractFn(coopSrc, 'hostLeaveWarning'),
    'const JOIN_AUTO_OPEN_PHASES = { connecting: true, joining: true, waitzoo: true, download: true, loading: true };',
    extractFn(joinSrc, 'shouldAutoOpenJoinModal'),
    extractFn(joinSrc, 'joinPill'),
    extractFn(joinSrc, 'isNewerVersion'),
    extractFn(wheelSrc, 'parseEmoteState'),
    extractFn(wheelSrc, 'polarSegmentIndex'),
    'return { streamerName, hostLeaveWarning, hudRoomCode, hudPingInfo, hudResyncInfo, hudVisible, scrollFocusedIntoView, playersOf, literal, formatModVersion, parseCoopState, isGuestWorld, coopMenuValue, statusOf, shouldAutoOpenJoinModal, joinPill, isNewerVersion, parseEmoteState, polarSegmentIndex };',
].join('\n');

const { streamerName, hostLeaveWarning, hudRoomCode, hudPingInfo, hudResyncInfo, hudVisible, scrollFocusedIntoView, playersOf, literal, formatModVersion, parseCoopState, isGuestWorld, coopMenuValue, statusOf, shouldAutoOpenJoinModal, joinPill, isNewerVersion, parseEmoteState, polarSegmentIndex } = new Function(helpersCode)();

// 3a. Streamer mode friend names and the host Exit / Quit warning.
assert.equal(streamerName('Goose'), 'Goo...');
assert.equal(streamerName('Al'), 'Al');
assert.equal(streamerName(''), '');
assert.equal(hostLeaveWarning(JSON.stringify({ role: 'host', players: [{ me: true }, { me: false }, { me: false }] })), literal('Your co-op room closes for 2 players.'));
assert.equal(hostLeaveWarning(JSON.stringify({ role: 'host', players: [{ me: true }, { me: false }] })), literal('Your co-op room closes for 1 player.'));
assert.equal(hostLeaveWarning(JSON.stringify({ role: 'host', players: [{ me: true }] })), undefined, 'no warning when hosting alone');
assert.equal(hostLeaveWarning(JSON.stringify({ role: 'client', players: [{ me: true }, { me: false }] })), undefined, 'guests leaving close nothing');

// 3b. G5 guest Resync button: renderClient with a stub preact.h; press it, it asks the host once and rests 5 s.
{
    const extractMethod = (src, name) => {
        const start = src.indexOf(`\n    ${name}(`);
        assert.ok(start >= 0, `missing CoopMenu method ${name}`);
        let depth = 0;
        for (let i = src.indexOf('{', start); i < src.length; i++) {
            if (src[i] === '{') depth++;
            else if (src[i] === '}' && --depth === 0) return src.slice(start + 1, i + 1);
        }
        throw new Error(`unclosed method ${name}`);
    };
    const gapMatch = coopSrc.match(/const GUEST_RESYNC_MS = (\d+);/);
    assert.ok(gapMatch, 'CoopMenu must define GUEST_RESYNC_MS');
    assert.equal(Number(gapMatch[1]), 5000, 'guest Resync must rest as long as the host throttle (5 s)');
    const Menu = new Function('playersOf', 'literal', `
        const GUEST_RESYNC_MS = ${gapMatch[1]};
        const ICON = { walk: 'walk', refresh: 'refresh' };
        const Button = 'Button', SectionHeader = 'SectionHeader', Notice = 'Notice';
        const preact = { h: (type, props, ...children) => ({ type, props: props || {}, children: children.flat() }) };
        return class {
            constructor() { this.state = { resyncedAt: {} }; this.sent = []; this.props = {}; }
            send(cmd, arg) { this.sent.push(arg === undefined ? cmd : cmd + ':' + arg); }
            setState(patch) { Object.assign(this.state, patch); }
            refreshLater() {}
            playerRow(p) { return { type: 'row', props: { key: p.id }, children: [] }; }
            ${extractMethod(coopSrc, 'renderClient')}
            ${extractMethod(coopSrc, 'requestResync')}
            ${extractMethod(coopSrc, 'askedResync')}
        };`)(playersOf, literal);
    const buttons = (node, out = []) => {
        if (node && typeof node === 'object') {
            if (node.type === 'Button') out.push(node);
            (node.children || []).forEach((c) => buttons(c, out));
        }
        return out;
    };
    const resyncButton = (menu, s) => buttons(menu.renderClient(s)).find((b) => b.props.icon === 'refresh');
    const guest = { role: 'client', connected: true, players: [{ slot: 0, role: 'host', id: '1', name: 'Host' }, { slot: 1, role: 'viewer', id: '2', name: 'Me', me: true }] };
    const realNow = Date.now;
    let now = 1_000_000;
    Date.now = () => now;
    try {
        const menu = new Menu();
        assert.equal(resyncButton(menu, { ...guest, connected: false }), undefined, 'guest Resync button needs a connected host');
        const before = resyncButton(menu, guest);
        assert.ok(before, 'guest co-op menu must show a Resync button');
        assert.equal(before.props.label, literal('Resync zoo'), 'P2-1: the guest button reads "Resync zoo"');
        assert.equal(before.props.disabled, false, 'guest Resync button starts enabled');
        before.props.onSelect();
        assert.deepEqual(menu.sent, ['requestresync'], 'guest Resync must send requestresync once');
        now += 4999;
        const resting = resyncButton(menu, guest);
        assert.equal(resting.props.disabled, true, 'guest Resync button rests for 5 s after a press');
        now += 1;
        assert.equal(resyncButton(menu, guest).props.disabled, false, 'guest Resync button is enabled again after 5 s');
        resyncButton(menu, { ...guest, players: [guest.players[0], { ...guest.players[1], role: 'builder' }] }).props.onSelect();
        assert.deepEqual(menu.sent, ['requestresync', 'requestresync'], 'builders get the guest Resync button too');
    } finally {
        Date.now = realNow;
    }
}

// 3b2. P2-1 / UI-02 resync HUD: automatic banner for waitzoo, download, and loading without pressing Esc; gone when loaded/disconnected.
{
    const waitState = JSON.stringify({ role: 'client', guestWorld: true, connected: true, phase: 'waitzoo', partner: 'HostA', phaseSecs: 3 });
    const waitInfo = hudResyncInfo(waitState);
    assert.ok(waitInfo && waitInfo.indeterminate === true && waitInfo.text.includes('HostA') && waitInfo.text.includes('3 s'), 'waitzoo HUD banner must show while host saves');
    assert.equal(hudVisible(waitState), true, 'UI-02: hudVisible must be true during waitzoo without Esc');

    const dlState = JSON.stringify({ role: 'client', guestWorld: true, connected: true, phase: 'download', zooGot: 3, zooTotal: 12, zooBytes: 2097152 });
    assert.equal(hudResyncInfo(dlState).text, 'Resyncing zoo... 25% (2.0 MB)');
    assert.equal(hudResyncInfo(dlState).pct, 25);
    assert.equal(hudVisible(dlState), true, 'UI-02: hudVisible must be true during download without Esc');

    const loadState = JSON.stringify({ role: 'client', guestWorld: true, connected: true, phase: 'loading', partner: 'HostA' });
    const loadInfo = hudResyncInfo(loadState);
    assert.ok(loadInfo && loadInfo.pct === 100 && loadInfo.text.includes('Reloading'), 'UI-02: loading HUD banner must show until reload finishes');
    assert.equal(hudVisible(loadState), true, 'UI-02: hudVisible must be true during loading without Esc');

    assert.equal(hudResyncInfo(JSON.stringify({ role: 'client', connected: true, phase: 'download', zooGot: 0, zooTotal: 0 })).text,
        'Downloading host zoo... 0% (0.0 MB)');
    const joinedState = JSON.stringify({ role: 'client', guestWorld: true, connected: true, phase: 'joined' });
    assert.equal(hudResyncInfo(joinedState), null, 'no popup once loaded');
    assert.equal(hudVisible(joinedState), false, 'hudVisible clears once loaded (when ping off)');
    assert.equal(hudResyncInfo(JSON.stringify({ role: 'client', connected: false, phase: 'joining' })), null, 'no popup when disconnected');
    assert.equal(hudResyncInfo(JSON.stringify({ role: 'host', connected: true, phase: 'host' })), null, 'host never shows it');
}

// 3b2b. NET-02: Steam invite join auto-opens JoinFriendsModal on StartScreen and respects manual dismiss/cancel.
{
    const idle = JSON.stringify({ role: 'none', phase: 'none', busy: false });
    const connecting = JSON.stringify({ role: 'none', phase: 'connecting', busy: true });
    const downloading = JSON.stringify({ role: 'client', phase: 'download', busy: false, connected: true });
    let r = shouldAutoOpenJoinModal(idle, false, false);
    assert.deepEqual(r, { active: false, open: false, dismissedJoin: false });
    r = shouldAutoOpenJoinModal(connecting, false, false);
    assert.deepEqual(r, { active: true, open: true, dismissedJoin: false }, 'NET-02: connecting invite must auto-open modal');
    // User manually dismisses modal while join continues -> stays closed during download
    r = shouldAutoOpenJoinModal(downloading, false, true);
    assert.deepEqual(r, { active: true, open: false, dismissedJoin: true }, 'NET-02: manual dismiss must stay closed');
    // Join cancelled -> resets dismissedJoin so next invite auto-opens again
    r = shouldAutoOpenJoinModal(idle, false, true);
    assert.deepEqual(r, { active: false, open: false, dismissedJoin: false });
    r = shouldAutoOpenJoinModal(downloading, false, r.dismissedJoin);
    assert.deepEqual(r, { active: true, open: true, dismissedJoin: false }, 'NET-02: next invite auto-opens after reset');
}

// 3b2c. Controller D-pad / Left-Stick focus scrolling across first, middle, and last rows without clipping.
{
    const paneKey = Symbol('pane');
    const rowFirst = Symbol('rowFirst');
    const rowMid = Symbol('rowMid');
    const rowLast = Symbol('rowLast');
    const outsideKey = Symbol('footerBtn');
    const parents = new Map([[rowFirst, paneKey], [rowMid, paneKey], [rowLast, paneKey], [outsideKey, Symbol('root')]]);
    // Content height 1400, viewport height 500 -> maxScroll 900.
    const rowPositions = new Map([
        [rowFirst, { top: 60, bottom: 110 }],   // below section header
        [rowMid, { top: 680, bottom: 730 }],    // middle control
        [rowLast, { top: 1300, bottom: 1350 }], // bottom settings / step_height / report bug row
        [outsideKey, { top: 520, bottom: 560 }],
    ]);
    const pane = {
        props: { focusKey: paneKey },
        state: { scroll: 0, maxScroll: 900 },
        _content: { getBoundingClientRect: () => ({ top: 100, bottom: 600, height: 500 }) },
        scrollTo(v) { this.state.scroll = v; },
    };
    const fakeFocus = {
        getParentFocusKey: (k) => parents.get(k),
        getFocusableBase: (k) => {
            const p = rowPositions.get(k);
            return p ? { getBoundingClientRect: () => ({ top: 100 + p.top - pane.state.scroll, bottom: 100 + p.bottom - pane.state.scroll }) } : null;
        },
    };
    // Moving focus to middle row scrolls it comfortably into view
    assert.equal(scrollFocusedIntoView(pane, rowMid, fakeFocus), true);
    assert.ok(pane.state.scroll > 200 && pane.state.scroll < 400, `mid row should scroll into view, got ${pane.state.scroll}`);
    // Moving focus to last row snaps all the way to maxScroll so bottom controls/hints are never clipped
    assert.equal(scrollFocusedIntoView(pane, rowLast, fakeFocus), true);
    assert.equal(pane.state.scroll, 900, 'last row must scroll all the way to maxScroll');
    // Moving focus back up to first row snaps all the way to 0 so top header is never clipped
    assert.equal(scrollFocusedIntoView(pane, rowFirst, fakeFocus), true);
    assert.equal(pane.state.scroll, 0, 'first row must scroll all the way back to 0');
    // Focus outside the ScrollPane (e.g. footer button) must not alter scroll
    pane.state.scroll = 450;
    assert.equal(scrollFocusedIntoView(pane, outsideKey, fakeFocus), false);
    assert.equal(pane.state.scroll, 450, 'outside focus must not scroll the pane');
}

// 3b3. P2-3 settings split: guests and builders see only settings for their own client.
{
    const extractBlock = (src, marker) => {
        const start = src.indexOf(marker);
        assert.ok(start >= 0, `missing ${marker}`);
        let depth = 0;
        for (let i = src.indexOf('{', start); i < src.length; i++) {
            if (src[i] === '{') depth++;
            else if (src[i] === '}' && --depth === 0) return src.slice(start, i + 1);
        }
        throw new Error(`unclosed ${marker}`);
    };
    const Menu = new Function('literal', [
        extractBlock(coopSrc, 'const STEPPER_OPTIONS = ') + ';',
        "const ListStepperListItem = 'Stepper', ToggleListItem = 'Toggle', SliderListItem = 'Slider', InnerPanel = 'Panel', Notice = 'Notice', Button = 'Button', ICON = { warning: 'warn' };",
        'const preact = { h: (type, props, ...children) => ({ type, props: props || {}, children: children.flat() }) };',
        'return class { prefValue() { return undefined; } setSetting() {} renderStreamer() { return null; }',
        extractBlock(coopSrc, '\n    renderSettings(').slice(1),
        '};',
    ].join('\n'))(literal);
    const keys = (node, out = []) => {
        if (node && typeof node === 'object') {
            if (node.props && typeof node.props.key === 'string') out.push(node.props.key);
            (node.children || []).forEach((c) => keys(c, out));
        }
        return out;
    };
    const hostOnly = ['veh_speed', 'walk_speed', 'step_height', 'jump_gravity', 'default_privacy', 'default_role', 'speed_control', 'sky_control', 'host_hide_tags', 'guest_drive'];
    const asClient = keys(new Menu().renderSettings({ role: 'client' }));
    const asHost = keys(new Menu().renderSettings({ role: 'host' }));
    const asSolo = keys(new Menu().renderSettings({ role: 'none' }));
    for (const k of hostOnly) {
        assert.ok(!asClient.includes(k), `guests/builders must not see host-only setting ${k}`);
        assert.ok(asHost.includes(k) && asSolo.includes(k), `host (and a player not in a room) sees ${k}`);
    }
    for (const k of ['name_tags', 'cam_view', 'hud_ping', 'notifications', 'veh_free_roam']) {
        assert.ok(asClient.includes(k), `guests keep their own setting ${k}`);
    }
    // Crowd limit and animal/staff sync only limit what this PC mirrors: every role keeps them, under "This PC".
    const headers = (node, out = []) => {
        if (node && typeof node === 'object') {
            if (node.props && typeof node.props.headerText === 'string') out.push(node.props.headerText);
            (node.children || []).forEach((c) => headers(c, out));
        }
        return out;
    };
    for (const role of ['client', 'host', 'none']) {
        const tree = new Menu().renderSettings({ role });
        for (const k of ['visitor_cap', 'mob_sync']) {
            assert.ok(keys(tree).includes(k), `${role} keeps local performance setting ${k}`);
        }
        assert.ok(headers(tree).some((h) => h.includes('This PC: Performance')), `${role} sees the This PC: Performance group`);
    }
}

// 3c. G6 banned list: collapsed by default, toggle shows one compact row per ban, Unban sends that player's id.
{
    const start = coopSrc.indexOf('\n    renderBans(');
    assert.ok(start >= 0, 'missing CoopMenu method renderBans');
    let depth = 0, end = -1;
    for (let i = coopSrc.indexOf('{', start); i < coopSrc.length; i++) {
        if (coopSrc[i] === '{') depth++;
        else if (coopSrc[i] === '}' && --depth === 0) { end = i + 1; break; }
    }
    assert.match(coopSrc, /bansOpen: false/, 'banned list must start collapsed');
    const Menu = new Function('literal', `
        const ICON = { visible: 'visible', hidden: 'hidden' };
        const Button = 'Button';
        const preact = { h: (type, props, ...children) => ({ type, props: props || {}, children: children.flat() }) };
        return class {
            constructor() { this.state = { bansOpen: false }; this.sent = []; }
            send(cmd, arg) { this.sent.push(cmd + ':' + arg); }
            setState(patch) { Object.assign(this.state, patch); }
            ${coopSrc.slice(start + 1, end)}
        };`)(literal);
    const walk = (node, pred, out = []) => {
        if (node && typeof node === 'object') {
            if (pred(node)) out.push(node);
            (node.children || []).forEach((c) => walk(c, pred, out));
        }
        return out;
    };
    const buttons = (node) => walk(node, (n) => n.type === 'Button');
    const rows = (node) => walk(node, (n) => /CoopMenu_banRow/.test(n.props.className || ''));
    const s = { bans: [{ id: '76561198000000001', name: 'Griefer' }, { id: '76561198000000002', name: '' }] };
    const menu = new Menu();
    assert.equal(menu.renderBans({ bans: [] }), false, 'no bans: no banned list');
    assert.equal(menu.renderBans({}), false, 'missing bans: no banned list');
    let tree = menu.renderBans(s);
    assert.equal(rows(tree).length, 0, 'banned list is collapsed by default');
    assert.deepEqual(buttons(tree).map((b) => b.props.label), ['[STRING_LITERAL:Value=|Banned players (2)|]'], 'collapsed list shows only the toggle with the count');
    buttons(tree)[0].props.onSelect();
    assert.equal(menu.state.bansOpen, true, 'toggle opens the banned list');
    tree = menu.renderBans(s);
    assert.equal(rows(tree).length, 2, 'open list shows one row per ban');
    assert.deepEqual(rows(tree).map((r) => walk(r, (n) => n.props.className === 'CoopMenu_name')[0].children[0]), ['Griefer', '76561198000000002'], 'row shows the name, falling back to the Steam id');
    const unbans = buttons(tree).filter((b) => b.props.label === '[STRING_LITERAL:Value=|Unban|]');
    assert.equal(unbans.length, 2, 'every ban row has an Unban button');
    unbans[1].props.onSelect();
    assert.deepEqual(menu.sent, ['unban:76561198000000002'], 'Unban sends the Steam id of that row');
    buttons(tree)[0].props.onSelect();
    assert.equal(rows(menu.renderBans(s)).length, 0, 'toggle collapses the list again');
}

// 4. Test browseritemsdatabase_patch.js + browserutils_patch.js unlock logic (Sandbox vs Franchise, Outpost vs AcousticMonitor)
const isVehFnSrc = extractFn(browserItemsPatch, 'isPz2CoopResearchVehicleItem');
const isPz2CoopResearchVehicleItem = new Function(`${isVehFnSrc}\nreturn isPz2CoopResearchVehicleItem;`)();
assert.equal(isPz2CoopResearchVehicleItem('FAC_Wild_ResearchOutpost', 'img/Scenery/Textures/FAC_Wild_ResearchOutpost.png', 'Research Outpost'), true);
assert.equal(isPz2CoopResearchVehicleItem('921', 'img/Blueprints/Textures/RTW_GRASS_VehicleStation.png', 'Grassland Vehicle Station'), true, 'Blueprint numeric UID with VehicleStation icon must match');
assert.equal(isPz2CoopResearchVehicleItem('1234', 'img/Scenery/Textures/UndefinedImage.png', 'Research Outpost'), true, 'Label fallback must match Research Outpost');
assert.equal(isPz2CoopResearchVehicleItem('FAC_Wild_AcousticMonitor', 'img/Scenery/Textures/FAC_Wild_AcousticMonitor.png', 'Acoustic Monitor'), false, 'Acoustic Monitor must NOT match');
assert.equal(isPz2CoopResearchVehicleItem('FAC_Wild_CameraTrap', 'img/Scenery/Textures/FAC_Wild_CameraTrap.png', 'Camera Trap'), false, 'Camera Trap must NOT match');

const GM = { Franchise: 'Franchise', Sandbox: 'Sandbox' };
const Area = { Any: 0, ZooOnly: 1, WildAreaOnly: 2 };
function shouldRejectArea(item, isWildArea, modeHelper) {
    const currentGamemodeIs = (m) => modeHelper.value === m;
    const pz2CoopUnlockVehicle = isPz2CoopResearchVehicleItem(item.uid, item.icon) && !(modeHelper && currentGamemodeIs(GM.Franchise));
    return isWildArea && item.areaType == Area.ZooOnly || (!isWildArea && item.areaType == Area.WildAreaOnly && !pz2CoopUnlockVehicle);
}
assert.equal(shouldRejectArea({ uid: 'FAC_Wild_ResearchOutpost', icon: '', areaType: Area.WildAreaOnly }, false, { value: GM.Sandbox }), false, 'Sandbox must show Research Outpost in normal zoos');
assert.equal(shouldRejectArea({ uid: '921', icon: 'img/Blueprints/Textures/RTW_GRASS_VehicleStation.png', areaType: Area.WildAreaOnly }, false, { value: GM.Sandbox }), false, 'Sandbox must show Vehicle Station blueprint');
assert.equal(shouldRejectArea({ uid: 'FAC_Wild_AcousticMonitor', icon: '', areaType: Area.WildAreaOnly }, false, { value: GM.Sandbox }), true, 'Acoustic Monitor must stay Reserve-only');
assert.equal(shouldRejectArea({ uid: 'FAC_Wild_ResearchOutpost', icon: '', areaType: Area.WildAreaOnly }, false, { value: GM.Franchise }), true, 'Franchise must hide Research Outpost in normal zoos');
assert.equal(shouldRejectArea({ uid: 'FAC_Wild_ResearchOutpost', icon: '', areaType: Area.WildAreaOnly }, true, { value: GM.Franchise }), false, 'Franchise Reserve keeps vanilla Research Outpost');

assert.deepEqual(parseEmoteState(''), { open: false, page: 1 });
assert.equal(polarSegmentIndex(0, -100, 8).index, 0, '12 o-clock must map to segment 0');
assert.equal(polarSegmentIndex(100, -100, 8).index, 1, 'NE must map to segment 1');
assert.equal(polarSegmentIndex(100, 0, 8).index, 2, '3 o-clock must map to segment 2');
assert.equal(polarSegmentIndex(0, 100, 8).index, 4, '6 o-clock must map to segment 4');
assert.equal(polarSegmentIndex(-100, 0, 8).index, 6, '9 o-clock must map to segment 6');
assert.equal(polarSegmentIndex(-100, -100, 8).index, 7, 'NW must map to segment 7');

assert.equal(literal('Co-op | [test]'), '[STRING_LITERAL:Value=|Co-op  test|]');
assert.equal(literal('<b>&lt;'), '[STRING_LITERAL:Value=|blt;|]', 'player names must not become markup in dialogs');
assert.equal(formatModVersion('0.5.0-beta.3'), 'v0.5.0-beta.3');
assert.equal(formatModVersion('v0.5.0-beta.3'), 'v0.5.0-beta.3');
assert.equal(formatModVersion('  '), '');
assert.equal(formatModVersion(undefined), '');
for (const [latest, current, want] of [
    ['0.5.2', '0.5.1-beta.1', true], ['0.5.1', '0.5.1-beta.1', true], ['0.5.1-beta.2', '0.5.1-beta.1', true],
    ['0.5.1-beta.10', '0.5.1-beta.9', true], ['1.0.0', '0.9.9', true], ['v0.6.0', '0.5.1', true],
    ['0.5.1-beta.1', '0.5.1-beta.1', false], ['0.5.1-beta.1', '0.5.1', false], ['0.5.0', '0.5.1-beta.1', false],
    ['0.5.1-beta', '0.5.1-beta.1', false], [undefined, '0.5.1', false], ['garbage', '0.5.1', false], ['0.6.0', undefined, false],
]) {
    assert.equal(isNewerVersion(latest, current), want, `isNewerVersion(${latest}, ${current})`);
}
assert.match(joinSrc, /send\('update_check'\)/, 'main menu card must ask for the update check');
assert.match(joinSrc, /send\('open_update'\)/, 'update popup must open the Nexus page through version.dll');
// In-game Issue Reporter (BugReporter.js): opened from the Co-op menu and the crash notice, payload packing, thumbnails.
{
    const bugSrc = fs.readFileSync(path.join(UI_DIR, 'BugReporter.js'), 'utf8');
    const bugCss = fs.readFileSync(path.join(UI_DIR, 'BugReporter.css'), 'utf8');
    assert.match(coopSrc, /BugReporterModal/, 'CoopMenu must open the Issue Reporter');
    assert.match(joinSrc, /BugReporterModal, \{[^}]*category: 'Crash \/ Performance', attachCrash: true/, 'crash notice must open the reporter prefilled as a Crash with the crash log');
    assert.match(joinSrc, /send\('dismiss_crash'/, 'JoinFriends crash notice must dismiss persisted crash file');
    assert.match(bugSrc, /Focusable\.decorate/, 'BugReporterModal must be Focusable.decorate');
    assert.match(bugSrc, /InputName\.Cancel/, 'BugReporterModal must handle Cancel (Esc/B)');
    assert.match(bugSrc, /createExtendedUIControlContext/, 'BugReporterModal must create a control context');
    assert.match(bugSrc, /e\.shiftKey[\s\S]*stopImmediatePropagation[\s\S]*addEventListener\('keydown', this\._onKey, true\)/, 'Shift+Enter must reach the textarea (UI-05)');
    assert.match(bugSrc, /CLIP_KEYS = \{ 65: 'all', 67: 'copy', 86: 'paste', 88: 'cut' \}/, 'Ctrl+A/C/V/X must be handled (UI-05)');
    assert.match(bugSrc, /e\.preventDefault\(\);\s*e\.stopImmediatePropagation\(\);/, 'clipboard keys must not reach the game hotkeys (UI-05)');
    assert.match(bugSrc, /componentDidUpdate\(\) \{\s*this\.applyPaste\(\);/, 'paste must apply when pz2coopState.reportClip arrives (UI-05)');
    assert.match(bugCss, /\.BugReporter_description \{[^}]*overflow-y: auto/, 'long description must scroll (#21)');
    assert.match(bugCss, /\.BugReporter_typeIcon \{[^}]*filter: brightness\(0\) invert\(1\)/, 'tag icons must be white (#20)');
    assert.match(bugSrc, /requestRadialDisable/, 'BugReporterModal must disable the radial menu');
    assert.match(bugSrc, /defaultFocus:\s*true/, 'BugReporterModal must set defaultFocus for controllers');
    assert.match(bugSrc, /multiline:\s*true/, 'description must be a multiline InputField');
    for (const cmd of ['report_clip_set', 'report_clip_get', 'report_screenshot', 'report_open', 'report_copy', 'report_info', 'report_submit', 'report_close', 'report_reset', 'report_bug']) {
        assert.ok(bugSrc.includes(`'${cmd}'`), `BugReporter must send ${cmd}`);
    }
    assert.doesNotMatch(bugSrc, /from '\/js\/project\/modules\/PZ2Coop\/CoopMenu\.js'/, 'BugReporter must not import CoopMenu (circular import)');
    assert.match(bugSrc, /personal info removed/, 'log checkbox must say logs are scrubbed');
    assert.match(bugCss, /\.BugReporter_modal/, 'BugReporter.css must size the modal');
    // Controller: game focus is a `focused` prop, never DOM :focus; Up/Down use reading order; dialogs return focus.
    assert.doesNotMatch(bugCss, /:focus/, 'BugReporter focus ring must use .focused (Coherent never sets DOM :focus)');
    assert.match(bugSrc, /focused: props\.focused/, 'Pressable must mark the focused class');
    assert.match(bugSrc, /readingOrderNext\(items/, 'BugReporter Up/Down must walk controls in reading order');
    for (const [name, src] of [['CoopMenu', coopSrc], ['JoinFriends', joinSrc]]) {
        assert.match(src, /componentWillUpdate\(nextProps, nextState\)[\s\S]{0,400}_returnFocus = Focus\.get\(\)/, `${name} must remember focus when a dialog/reporter opens`);
        assert.match(src, /Focus\.set\(key\)/, `${name} must restore focus when the dialog/reporter closes`);
    }

    const bugHelpers = new Function([
        extractFn(bugSrc, 'canSubmitReport'),
        extractFn(bugSrc, 'packReport'),
        extractFn(bugSrc, 'decodeBase64Bytes'),
        extractFn(bugSrc, 'sendLabel'),
        extractFn(bugSrc, 'readingOrderNext'),
        extractFn(bugSrc, 'spliceText'),
        'return { canSubmitReport, packReport, decodeBase64Bytes, sendLabel, readingOrderNext, spliceText };',
    ].join('\n'))();
    assert.equal(bugHelpers.sendLabel('Bug Report'), 'Send Bug Report');
    // D-pad order: Title and Type share a row (tops 4 px apart), Details below, footer last.
    const navItems = [{ key: 'send', x: 500, y: 400 }, { key: 'type', x: 300, y: 54 }, { key: 'title', x: 10, y: 50 }, { key: 'details', x: 10, y: 100 }, { key: 'cancel', x: 10, y: 400 }];
    assert.equal(bugHelpers.readingOrderNext(navItems, 'title', 1), 'type');
    assert.equal(bugHelpers.readingOrderNext(navItems, 'type', 1), 'details');
    assert.equal(bugHelpers.readingOrderNext(navItems, 'details', 1), 'cancel');
    assert.equal(bugHelpers.readingOrderNext(navItems, 'cancel', -1), 'details');
    assert.equal(bugHelpers.readingOrderNext(navItems, 'send', 1), undefined, 'stops at the last control');
    assert.equal(bugHelpers.readingOrderNext(navItems, 'missing', 1), undefined);
    assert.equal(bugHelpers.sendLabel('UI & UX Feedback'), 'Send Feedback');
    assert.equal(bugHelpers.sendLabel('unknown'), 'Send Feedback');
    assert.doesNotMatch(bugSrc, /\u25be|▾/, 'no glyphs missing from the game font (use an icon)');
    assert.equal(bugHelpers.canSubmitReport('  ab '), false);
    assert.equal(bugHelpers.canSubmitReport('abc'), true);
    const packed = bugHelpers.packReport({ category: 'Co-op Sync', title: ' Path "x" | y ', description: 'a\\b\nc', shots: ['20261209123456_1.jpg', '..\\evil.jpg'], includeCrash: true });
    assert.equal(packed, 'Co-op%20Sync|Path%20%22x%22%20%7C%20y|a%5Cb%0Ac|20261209123456_1.jpg|1|0');
    assert.doesNotMatch(packed, /["\\]/, 'packed report must carry no quotes or backslashes through Lua/JSON');
    assert.equal(packed.split('|').length, 6, 'user text must never add field separators');
    const many = Array.from({ length: 7 }, (_, i) => `2026120912345${i}_1.jpg`);
    assert.equal(bugHelpers.packReport({ category: 'Bug', title: 'abc', shots: many }).split('|')[3].split(',').length, 5, 'at most 5 screenshots');
    assert.deepEqual(bugHelpers.decodeBase64Bytes('AAECA/8='), [0, 1, 2, 3, 255]);
    // Clipboard edits (UI-05): paste over the selection, cut, length cap, '|' and line breaks.
    const splice = bugHelpers.spliceText;
    assert.deepEqual(splice('hello world', 6, 11, 'there', 2000, false), { value: 'hello there', caret: 11 });
    assert.deepEqual(splice('hello world', 5, 11, '', Infinity, false), { value: 'hello', caret: 5 });
    assert.deepEqual(splice('abc', 3, 3, 'defgh', 5, false), { value: 'abcde', caret: 5 }, 'paste stops at the box limit');
    assert.deepEqual(splice('abc', 1, 2, 'xyz', 3, false), { value: 'axc', caret: 2 }, 'replaced text frees room');
    assert.deepEqual(splice('', 0, 0, 'a|b\r\nc', 100, false), { value: 'a/b\nc', caret: 5 }, "no '|' (InputField reverts it), no CR");
    assert.deepEqual(splice('t', 1, 1, 'x\ny', 120, true), { value: 'tx y', caret: 4 }, 'one-line Title gets spaces');
    assert.deepEqual(splice('ab', undefined, undefined, 'c', 10, false), { value: 'abc', caret: 3 }, 'no selection info appends');
    assert.deepEqual(splice('ab', 9, 1, 'c', 10, false), { value: 'abc', caret: 3 }, 'out-of-range selection is clamped');
}
const streaming = { role: 'host', streamer: true, hudCode: true, code: 'PZ-abc123' };
assert.equal(hudRoomCode(JSON.stringify(streaming)), 'PZ-abc123');
for (const off of [{ streamer: false }, { hudCode: false }, { role: 'client' }, { code: undefined }]) {
    assert.equal(hudRoomCode(JSON.stringify({ ...streaming, ...off })), '', `HUD code must be hidden for ${JSON.stringify(off)}`);
}
assert.equal(hudRoomCode(undefined), '');
assert.deepEqual(playersOf({ role: 'host', selfId: '1', self: 'A' }).map((p) => p.role), ['host']);
assert.deepEqual(playersOf({ role: 'client', selfId: '1', partnerId: '2' }).map((p) => [p.id, p.role]), [['2', 'host'], ['1', 'viewer']]);
assert.equal(playersOf({ role: 'host', players: [{ slot: 0 }, { slot: 1 }] }).length, 2);
const sixteen = Array.from({ length: 16 }, (_, i) => ({ slot: i, me: i === 0, role: i === 0 ? 'host' : i <= 3 ? 'builder' : 'viewer' }));
assert.equal(playersOf({ role: 'host', players: sixteen }).length, 16);
assert.match(statusOf({ role: 'host', connected: true, players: sixteen }).text, /15 friends/);
assert.match(statusOf({ role: 'client', phase: 'joined', partner: 'Al', players: [{ me: true, role: 'viewer' }] }).text, /Al's zoo as a guest/);
assert.match(statusOf({ role: 'host', connected: true, players: [{ me: true }, {}, {}] }).text, /2 friends/);
for (const part of ['setrole', 'kick', 'ban', 'unban', 'streamer', 'hudcode', 'DialogContainer', 'ToggleSwitch', 'StatItem']) {
    assert.ok(coopSrc.includes(part), `CoopMenu must use ${part}`);
}
assert.match(coopSrc, /s\.dev && !s\.connected && preact\.h\(SectionHeader, \{ text: 'Solo test mode' \}\)/,
    'Solo test mode must be hidden in non-dev builds');
assert.match(pausePatch, /RoomCodeHud/, 'PauseMenuModule patch must mount the HUD room code');
assert.deepEqual(parseCoopState(''), {});
assert.deepEqual(parseCoopState('{bad'), {});
assert.equal(coopMenuValue(JSON.stringify({ role: 'host', connected: true })), '[STRING_LITERAL:Value=|Playing|]');
assert.equal(coopMenuValue(JSON.stringify({ role: 'client', phase: 'download', zooGot: 5, zooTotal: 10 })), '[STRING_LITERAL:Value=|Downloading 50%|]');
assert.equal(coopMenuValue(JSON.stringify({ role: 'client', phase: 'loading' })), '[STRING_LITERAL:Value=|Loading|]');
assert.equal(coopMenuValue(JSON.stringify({ role: 'none', allowed: false })), '[STRING_LITERAL:Value=|Not available|]');
assert.equal(isGuestWorld(JSON.stringify({ role: 'host', guestWorld: false })), false);
assert.equal(isGuestWorld(JSON.stringify({ role: 'client', guestWorld: false })), true);
assert.equal(isGuestWorld(JSON.stringify({ role: 'none', guestWorld: true })), true);
assert.equal(isGuestWorld(''), false);

assert.match(statusOf({ role: 'none', busy: true, rejoining: true, allowed: true }).text, /Reconnecting/);
assert.equal(hudPingInfo(JSON.stringify({ connected: true, weakLink: true, ping: 40 })).high, true);
assert.equal(hudPingInfo(JSON.stringify({ connected: false, weakLink: true, ping: 40 })), null);
assert.equal(hudPingInfo(JSON.stringify({ connected: true, ping: 40 })), null);
const stDownload = statusOf({ role: 'client', phase: 'download', partner: 'Alex', zooGot: 4, zooTotal: 8, zooBytes: 2097152, phaseSecs: 12 });
assert.match(stDownload.text, /Step 3 of 3.*50%.*2\.0 MB.*12 s/);
assert.equal(stDownload.slow, false);
const stLoading = statusOf({ role: 'client', phase: 'loading', partner: 'Alex', phaseSecs: 4 });
assert.match(stLoading.text, /Loading Alex's zoo.*4 s/);
assert.equal(stLoading.waiting, true);
assert.equal(statusOf({ role: 'client', phase: 'joining', phaseSecs: 65 }).slow, true);

const stHostSave = statusOf({ role: 'host', connected: true, hostJoin: { name: 'Sam', stage: 'saving', secs: 4 } });
assert.match(stHostSave.text, /Sam is joining.*saving zoo.*4 s/);
assert.equal(stHostSave.waiting, true);
const stHostSend = statusOf({ role: 'host', connected: true, hostJoin: { name: 'Sam', stage: 'sending', pct: 60, bytes: 3145728, secs: 7 } });
assert.match(stHostSend.text, /Sam is joining.*sending zoo 60%.*3\.0 MB.*7 s/);
const stHostLoad = statusOf({ role: 'host', connected: true, hostJoin: { name: 'Sam', stage: 'loading', secs: 2 } });
assert.match(stHostLoad.text, /Sam is loading your zoo.*2 s/);
assert.match(coopSrc, /status\.waiting && s\.role !== 'host'/, 'Cancel button must remain visible for pre-joined clients');
assert.match(joinSrc, /disconnectReason/, 'JoinFriends must surface Start Screen disconnectReason');
assert.match(joinSrc, /dismiss_disconnect/, 'JoinFriends must dismiss disconnectReason');
assert.doesNotMatch(coopCss, /\.CoopMenu_status\.live\s+\.InnerPanel_bg/, 'CoopMenu.css must not tint InnerPanel_bg blue when live');
assert.match(coopCss, /\.CoopMenu_badge--host/, 'CoopMenu.css must style host role badge');
assert.match(coopCss, /\.CoopMenu_badge--builder/, 'CoopMenu.css must style builder role badge');
assert.match(coopCss, /\.CoopMenu_badge--guest/, 'CoopMenu.css must style guest role badge');
assert.match(coopSrc, /CoopMenu_badge--host/, 'CoopMenu.js must render role badges');
assert.match(coopSrc, /CoopMenu_statusDot/, 'CoopMenu.js StatusPanel must render live status dot');
assert.doesNotMatch(coopSrc, /diag\.log/, 'CoopMenu.js must not show diag.log jargon in UI copy');
assert.doesNotMatch(joinSrc, /diag\.log/, 'JoinFriends.js must not show diag.log jargon in UI copy');

assert.deepEqual(joinPill(JSON.stringify({ friendsAvailable: false })), { text: 'Offline', live: false });
assert.deepEqual(joinPill(JSON.stringify({ friendsAvailable: true, friends: [{ lobby: '123' }, { lobby: '' }] })), { text: '1 hosting', live: true });
assert.deepEqual(joinPill(JSON.stringify({ friendsAvailable: true, friends: [{ lobby: '123', playing: false }, { lobby: '456', playing: true }] })), { text: '1 hosting', live: true });
assert.deepEqual(joinPill(JSON.stringify({ friendsAvailable: true, friends: [{ lobby: '123', playing: false }] })), { text: '0 hosting', live: false });

console.log('ok: UI JS syntax, focus invariants, and state helpers');
