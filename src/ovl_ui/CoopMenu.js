// PZ2-Coop: the Co-op screen opened from the Esc menu (served as
// UIGameface/js/project/modules/PZ2Coop/CoopMenu.js by our UI overlay; see tools/build_ovl_mod.py).
// Built only from the game's own components so it matches the Save/Load screen.
// State: Lua publishes one JSON string in the 'ui' data store (key pz2coopState) plus one key per Steam
// picture (pz2coopAv_<steamid> = "<size>:<base64 RGB>"); see src/ovl_mod/pz2coop.ui.lua.
// Actions: sendEvent('PauseMenu_UI_Select', 'pz2coop_<cmd>[:<arg>]'), handled in pz2coop.ui.lua.
import * as preact from '/js/common/lib/preact.js';
import * as Focusable from '/js/common/components/Focusable.js';
import * as DS from '/js/common/core/DataStore.js';
import * as Engine from '/js/common/core/Engine.js';
import * as Focus from '/js/common/core/Focus.js';
import { classNames } from '/js/common/lib/classnames.js';
import { loadCSS } from '/js/common/util/CSSUtil.js';
import { sendEvent } from '/js/common/core/Engine.js';
import * as Input from '/js/common/core/Input.js';
import { InputMethod, InputName } from '/js/common/core/InputTypes.js';
import { ControlContextPriority } from '/js/config/ControlContextPriority.js';
import { DataStoreHelper } from '/js/common/util/DataStoreHelper.js';
import { bindDSPropsToState } from '/js/common/util/DataStoreUtil.js';
import { Canvas } from '/js/common/components/Canvas.js';
import { Icon } from '/js/common/components/Icon.js';
import { ScrollPane, Policy } from '/js/common/components/ScrollPane.js';
import { Tab } from '/js/common/components/Tab.js';
import { TabBar } from '/js/common/components/TabBar.js';
import * as RadialMenuAccess from '/js/project/modules/RadialMenu/RadialMenuAccess.js';
import { UI_CONTEXT } from '/js/project/utils/ContextUtil.js';
import { SpecialModal } from '/js/project/components/SpecialModal.js';
import { Button } from '/js/project/components/Button.js';
import { InputField } from '/js/project/components/InputField.js';
import { DialogContainer } from '/js/project/components/Dialog.js';
import { Header } from '/js/project/components/Header.js';
import { InfoBox } from '/js/project/components/InfoBox.js';
import { InnerPanel } from '/js/project/components/InnerPanel.js';
import { NoContent } from '/js/project/components/NoContent.js';
import { StatItem } from '/js/project/components/StatItem.js';
import { ToggleSwitch } from '/js/project/components/ToggleSwitch.js';
import { LoadingSpinner } from '/js/project/components/LoadingSpinner.js';
import { ToggleListItem, ListStepperListItem, SliderListItem } from '/js/project/modules/ListItems/ListItem.js';
import { ProjectModuleFocusPriority } from '/js/project/utils/ProjectModuleFocusPriority.js';
import { Layer } from '/js/common/components/Layer.js';
import { BugReporterModal } from '/js/project/modules/PZ2Coop/BugReporter.js';
loadCSS('project/components/PZ2Coop/CoopMenu');

const ICON = {
    people: 'img/icons/IconPeople.svg',
    person: 'img/icons/IconPerson.svg',
    settings: 'img/icons/IconSettings.svg',
    reset: 'img/icons/reset.svg',
    copy: 'img/icons/Icon_Copy.svg',
    leave: 'img/icons/IconLeave.svg',
    lock: 'img/icons/IconLock.svg',
    unlock: 'img/icons/IconUnlock.svg',
    tick: 'img/icons/Icon_Tick.svg',
    error: 'img/icons/Icon_NoConnection.svg',
    warning: 'img/icons/IconWarning.svg',
    host: 'img/icons/Icon_FancyStarFill.svg',
    builder: 'img/icons/IconBlueprint.svg',
    viewer: 'img/icons/Icon_Guests.svg',
    camera: 'img/icons/IconLocation.svg',
    walk: 'img/icons/IconWalking.svg',
    ban: 'img/icons/Icon_BlockUser.svg',
    hidden: 'img/icons/Icon_Eye_Hidden.svg',
    visible: 'img/icons/Icon_Eye_Visible.svg',
    refresh: 'img/icons/Icon_CircleWithArrows.svg',
    down: 'img/icons/Icon_Arrow_Down.svg',
    up: 'img/icons/Icon_Arrow_Up.svg',
};

const DEFAULT_PREFS = {
    veh_speed: 100,
    veh_free_roam: true,
    veh_auto_gates: true,
    walk_speed: 100,
    step_height: 32,
    jump_gravity: 100,
    cam_view: 'last',
    cam_shoulder: 'right',
    sprint_fov: true,
    name_tags: 'always',
    hud_ping: 'off',
    notifications: 'all',
    visitor_cap: 200,
    mob_sync: true,
    host_hide_tags: false,
    guest_drive: false,
    default_privacy: 'friends',
    default_role: 'friends_builder',
    speed_control: 'builders',
    sky_control: 'builders',
};

const STEPPER_OPTIONS = {
    cam_view: [
        { value: 'last', label: 'Remember last' },
        { value: 'first', label: 'First person' },
        { value: 'third', label: 'Third person' },
    ],
    cam_shoulder: [
        { value: 'right', label: 'Right shoulder' },
        { value: 'center', label: 'Centered' },
        { value: 'left', label: 'Left shoulder' },
    ],
    name_tags: [
        { value: 'always', label: 'Always' },
        { value: 'onfoot', label: 'On foot / vehicle' },
        { value: 'off', label: 'Off' },
    ],
    hud_ping: [
        { value: 'off', label: 'Off' },
        { value: 'warn', label: 'High ping only' },
        { value: 'always', label: 'Always' },
    ],
    notifications: [
        { value: 'all', label: 'All' },
        { value: 'important', label: 'Joins and alerts' },
        { value: 'off', label: 'Off' },
    ],
    visitor_cap: [
        { value: 0, label: 'Off (0)' },
        { value: 50, label: 'Low (50)' },
        { value: 100, label: 'Medium (100)' },
        { value: 200, label: 'High (200)' },
    ],
    default_privacy: [
        { value: 'friends', label: 'Friends only' },
        { value: 'public', label: 'Anyone with code' },
    ],
    default_role: [
        { value: 'friends_builder', label: 'Friends = Builder' },
        { value: 'all_builder', label: 'Everyone Builder' },
        { value: 'all_viewer', label: 'Everyone Guest' },
    ],
    speed_control: [
        { value: 'builders', label: 'Builders and Host' },
        { value: 'everyone', label: 'Everyone' },
        { value: 'host', label: 'Host only' },
    ],
    sky_control: [
        { value: 'builders', label: 'Builders and Host' },
        { value: 'everyone', label: 'Everyone' },
        { value: 'host', label: 'Host only' },
    ],
};

// Wire roles (host, builder, viewer) as the player sees them.
export const ROLE_LABEL = { host: 'Host', builder: 'Builder', viewer: 'Guest' };

export const ERRORS = {
    kicked: 'The host removed you from their zoo.',
    banned: "The host banned you. You can't join their zoo.",
    invalid_player: 'That player already left.',
    ban_list_full: 'The player was removed, but your ban list is full. Unban someone first.',
    prefs_not_saved: "Your co-op settings couldn't be saved. They last until you close the game.",
    invalid_room_code: "That room code isn't valid. Codes look like PZ-3YQd8w.",
    join_lobby_failed: "Couldn't join. The room may be closed or already full.",
    create_lobby_failed: "Couldn't open a room. Check that Steam is online.",
    steam_not_ready: "Steam isn't ready yet. Try again in a moment.",
    already_in_session: "You're already in a co-op session.",
    invite_failed: "The invite couldn't be sent.",
    connect_failed: "Couldn't reach the host's game. Check you both have the same mod version, then try again.",
    connection_lost: 'The connection to the host was lost. Join again to continue.',
    host_left: 'Host left the co-op session.',
    session_full: 'This co-op room is full.',
    version_mismatch: 'Mod version mismatch. Both players need the same PZ2Coop version.',
    not_lobby_member: "Couldn't verify lobby membership. Try joining again.",
    connect_timeout: "Timed out connecting to the host's game. Check your connection and try again.",
    host_save_timeout: "Timed out waiting for the host's zoo. Ask the host to finish placing items and try again.",
    download_stalled: 'Zoo download stalled. Try joining again.',
    save_send_failed: "Couldn't read the zoo save file to send to your friend.",
    zoo_transfer_failed: "The host's zoo didn't arrive complete. Leave and join again.",
    zoo_load_failed: "The host's zoo didn't start loading. Try joining again.",
    listen_socket_failed: 'Connection failed. Try again.',
    no_response: 'No answer from the co-op service. Try again, or restart the game if it keeps happening.',
};

// A choice made in the UI is shown at once and trusted for this long while Lua/Steam confirm it, so a
// click never flips back and forth.
const OPTIMISTIC_MS = 4000;
const GUEST_RESYNC_MS = 5000; // the host takes one Resync ask per guest per 5 s

// Game text goes through the localiser; a literal tag shows our English text as-is.
// '|', '[' and ']' would break the tag; '<', '>' and '&' would be markup where the game draws rich text (dialogs).
export function literal(text) {
    return `[STRING_LITERAL:Value=|${String(text).replace(/[|[\]<>&]/g, '')}|]`;
}

export function formatModVersion(version) {
    if (typeof version !== 'string') {
        return '';
    }
    const trimmed = version.trim();
    if (trimmed === '') {
        return '';
    }
    return /^v/i.test(trimmed) ? trimmed : `v${trimmed}`;
}

export function parseCoopState(json) {
    try {
        const state = typeof json === 'string' && json !== '' ? JSON.parse(json) : null;
        return state && typeof state === 'object' ? state : {};
    }
    catch (e) {
        return {};
    }
}

// True while the local player is viewing a host's world (blocks guest saving and save-on-exit prompts).
export function isGuestWorld(json) {
    const s = parseCoopState(json);
    return s.role === 'client' || s.guestWorld === true;
}

// Right-hand value on the Esc menu's Co-op button.
export function coopMenuValue(json) {
    const s = parseCoopState(json);
    if (s.role === 'host') {
        return literal(s.connected ? 'Playing' : 'Hosting');
    }
    if (s.role === 'client') {
        if (s.phase === 'download' && s.zooTotal > 0) {
            return literal(`Downloading ${Math.floor((100 * s.zooGot) / s.zooTotal)}%`);
        }
        if (s.phase === 'loading') {
            return literal('Loading');
        }
        return literal(s.phase === 'joined' ? 'Connected' : 'Joining');
    }
    return literal(s.allowed ? 'Off' : 'Not available');
}

// Room code for the in-game HUD, '' when it must not show there.
export function hudRoomCode(json) {
    const s = parseCoopState(json);
    return s.role === 'host' && s.streamer === true && s.hudCode === true && s.code ? s.code : '';
}

// Resync / zoo download banner for the in-game HUD (UI-02): shows during waitzoo, download, and loading.
export function hudResyncInfo(json) {
    const s = parseCoopState(json);
    if (s.role !== 'client' || !s.connected) {
        return null;
    }
    const host = s.partner || 'Host';
    const secs = typeof s.phaseSecs === 'number' && s.phaseSecs > 0 ? ` (${s.phaseSecs} s)` : '';
    if (s.phase === 'waitzoo') {
        return {
            text: s.guestWorld
                ? `Resyncing zoo — waiting for ${host} to save snapshot...${secs}`
                : `Waiting for ${host} to send zoo...${secs}`,
            pct: 0,
            indeterminate: true,
        };
    }
    if (s.phase === 'download') {
        const pct = s.zooTotal > 0 ? Math.floor((100 * s.zooGot) / s.zooTotal) : 0;
        const mb = ((s.zooBytes || 0) / 1048576).toFixed(1);
        return { text: `${s.guestWorld ? 'Resyncing zoo' : 'Downloading host zoo'}... ${pct}% (${mb} MB)`, pct, indeterminate: false };
    }
    if (s.phase === 'loading') {
        return {
            text: s.guestWorld ? `Reloading ${host}'s zoo...${secs}` : `Loading ${host}'s zoo...${secs}`,
            pct: 100,
            indeterminate: false,
        };
    }
    return null;
}

// True whenever any in-world co-op HUD element (resync banner, streamer room code, or ping pill) must render.
export function hudVisible(json) {
    return hudRoomCode(json) !== '' || hudPingInfo(json) !== null || hudResyncInfo(json) !== null;
}

// Keep D-pad / left-stick focused items inside the visible ScrollPane viewport without clipping first/last rows.
export function scrollFocusedIntoView(scrollPane, focusKey, focusApi) {
    if (!scrollPane || !scrollPane._content || !focusKey) {
        return false;
    }
    const fApi = focusApi || Focus;
    let el = typeof scrollPane.getFocusedDescendant === 'function'
        ? scrollPane.getFocusedDescendant(focusKey)
        : null;
    if (!el && fApi && typeof fApi.getParentFocusKey === 'function' && typeof fApi.getFocusableBase === 'function') {
        const paneKey = scrollPane.props && scrollPane.props.focusKey;
        let cur = focusKey;
        let inside = false;
        while (cur) {
            if (cur === paneKey) {
                inside = true;
                break;
            }
            cur = fApi.getParentFocusKey(cur);
        }
        if (inside) {
            el = fApi.getFocusableBase(focusKey);
        }
    }
    if (!el || typeof el.getBoundingClientRect !== 'function') {
        return false;
    }
    const maxScroll = Number(scrollPane.state && scrollPane.state.maxScroll) || 0;
    if (maxScroll <= 0) {
        return false;
    }
    const curScroll = Number(scrollPane.state && scrollPane.state.scroll) || 0;
    const elBounds = el.getBoundingClientRect();
    const paneBounds = scrollPane._content.getBoundingClientRect();
    if (!elBounds || !paneBounds || paneBounds.height <= 0) {
        return false;
    }
    const elTopInContent = curScroll + (elBounds.top - paneBounds.top);
    const elBottomInContent = curScroll + (elBounds.bottom - paneBounds.top);
    const contentHeight = paneBounds.height + maxScroll;
    const margin = Math.min(48, Math.max(16, Math.round(paneBounds.height * 0.12)));
    const edgeSnap = Math.min(140, Math.round(paneBounds.height * 0.25));
    let target = curScroll;
    if (elTopInContent <= edgeSnap) {
        target = 0;
    }
    else if (contentHeight - elBottomInContent <= edgeSnap) {
        target = maxScroll;
    }
    else if (elBounds.top < paneBounds.top + margin) {
        target = curScroll + (elBounds.top - (paneBounds.top + margin));
    }
    else if (elBounds.bottom > paneBounds.bottom - margin) {
        target = curScroll + (elBounds.bottom - (paneBounds.bottom - margin));
    }
    else {
        return false;
    }
    target = Math.max(0, Math.min(maxScroll, Math.round(target)));
    if (target === curScroll) {
        return false;
    }
    if (typeof scrollPane.scrollTo === 'function') {
        scrollPane.scrollTo(target);
        return true;
    }
    return false;
}

// Connection ping pill for the in-game HUD, null when disabled or not connected. Heavy packet loss always shows: it
// explains why friends freeze or vanish.
export function hudPingInfo(json) {
    const s = parseCoopState(json);
    if (s.connected && s.weakLink) {
        return { text: 'Poor, catching up', high: true };
    }
    const mode = (s.prefs && s.prefs.hud_ping) || 'off';
    if (mode === 'off' || !s.connected || typeof s.ping !== 'number' || s.ping < 0) {
        return null;
    }
    const high = s.ping >= 120;
    if (mode === 'warn' && !high) {
        return null;
    }
    return { text: `${s.ping} ms`, high };
}

// Everybody in the room. Until the host's list arrives (or while hosting alone): what the session knows.
export function playersOf(s) {
    if (s.players && s.players.length > 0) {
        return s.players;
    }
    const me = { slot: s.role === 'host' ? 0 : 1, id: s.selfId, name: s.self || 'You', role: s.role === 'host' ? 'host' : 'viewer', me: true };
    return s.role === 'host' ? [me] : [{ slot: 0, id: s.partnerId, name: s.partner || 'Host', role: 'host', pose: s.friendPose }, me];
}

// ---- Steam pictures ------------------------------------------------------------------------------
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const decodedAvatars = new Map(); // raw data-store string -> { size, rgb[] }

function decodeAvatar(raw) {
    if (typeof raw !== 'string' || raw.indexOf(':') < 1) {
        return null;
    }
    if (decodedAvatars.has(raw)) {
        return decodedAvatars.get(raw);
    }
    const size = parseInt(raw, 10);
    const text = raw.substr(raw.indexOf(':') + 1);
    const rgb = [];
    let buffer = 0;
    let bits = 0;
    for (let i = 0; i < text.length && text[i] !== '='; ++i) {
        const v = B64.indexOf(text[i]);
        if (v < 0) {
            continue;
        }
        buffer = ((buffer << 6) | v) & 0xFFFFFF;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            rgb.push((buffer >> bits) & 0xFF);
        }
    }
    const avatar = size > 0 && size <= 64 && rgb.length >= size * size * 3 ? { size, rgb } : null;
    decodedAvatars.set(raw, avatar);
    return avatar;
}

// Round Steam picture painted on the game's own Canvas with fillRect (as retail LineChartGraph draws);
// a coloured initial is shown until the picture arrives or if the user has none.
export class CoopAvatar extends preact.Component {
    _avatar = null;
    render(props) {
        const raw = props.has ? DS.getValue(UI_CONTEXT, `pz2coopAv_${props.id}`) : undefined;
        this._avatar = decodeAvatar(raw);
        const initial = String(props.name || '?').trim().charAt(0).toUpperCase() || '?';
        return preact.h("div", { className: classNames('CoopMenu_avatar', props.modifiers) },
            this._avatar
                ? preact.h(Canvas, { rootClassName: 'CoopMenu_avatarCanvas', onDraw: this.draw, data: raw })
                : preact.h("div", { className: 'CoopMenu_avatarInitial' }, initial));
    }
    draw = (ctx) => {
        const avatar = this._avatar;
        if (!avatar) {
            return;
        }
        const cell = ctx.canvas.width / avatar.size;
        const cellH = ctx.canvas.height / avatar.size;
        for (let y = 0; y < avatar.size; ++y) {
            for (let x = 0; x < avatar.size; ++x) {
                const p = (y * avatar.size + x) * 3;
                ctx.fillStyle = `rgb(${avatar.rgb[p]},${avatar.rgb[p + 1]},${avatar.rgb[p + 2]})`;
                ctx.fillRect(Math.floor(x * cell), Math.floor(y * cellH), Math.ceil(cell), Math.ceil(cellH));
            }
        }
    };
}

// Waits longer than this show a "taking longer than usual" hint so a tester knows to report it.
const SLOW_SECS = 60;

export function statusOf(s) {
    const ping = typeof s.ping === 'number' && s.ping >= 0 ? ` · ${s.ping} ms` : '';
    // A visible running timer shows the game isn't frozen while we wait.
    const secs = typeof s.phaseSecs === 'number' ? ` (${s.phaseSecs} s)` : '';
    const slow = s.phaseSecs >= SLOW_SECS;
    const host = s.partner || 'the host';
    if (s.role === 'host') {
        if (s.hostJoin && s.hostJoin.stage) {
            const who = s.hostJoin.name || 'A friend';
            const jSecs = typeof s.hostJoin.secs === 'number' && s.hostJoin.secs > 0 ? ` (${s.hostJoin.secs} s)` : '';
            if (s.hostJoin.stage === 'waiting_settle') {
                return { text: `${who} is joining — waiting for edits to finish...${jSecs}`, icon: ICON.people, waiting: true };
            }
            if (s.hostJoin.stage === 'saving') {
                return { text: `${who} is joining — saving zoo...${jSecs}`, icon: ICON.people, waiting: true };
            }
            if (s.hostJoin.stage === 'sending') {
                const pct = typeof s.hostJoin.pct === 'number' ? s.hostJoin.pct : 0;
                const mb = s.hostJoin.bytes > 0 ? ` (${(s.hostJoin.bytes / 1048576).toFixed(1)} MB)` : '';
                return { text: `${who} is joining — sending zoo ${pct}%${mb}...${jSecs}`, icon: ICON.people, waiting: true };
            }
            if (s.hostJoin.stage === 'loading') {
                return { text: `${who} is loading your zoo...${jSecs}`, icon: ICON.people, waiting: true };
            }
        }
        const guests = (s.players || []).filter((p) => !p.me).length;
        const others = guests > 1 ? `${guests} friends` : `${s.partner || 'your friend'}${ping}`;
        return s.connected
            ? { text: `Playing with ${others}`, icon: ICON.people }
            : { text: 'Room open. Waiting for a friend to join.', icon: ICON.people, waiting: true };
    }
    if (s.role === 'client') {
        if (s.phase === 'joining') {
            return { text: `Step 1 of 3: connecting to ${host}'s game...${secs}`, icon: ICON.people, waiting: true, slow };
        }
        if (s.phase === 'waitzoo') {
            return { text: `Step 2 of 3: waiting for ${host} to send their zoo...${secs}`, icon: ICON.people, waiting: true, slow };
        }
        if (s.phase === 'download') {
            const pct = s.zooTotal > 0 ? Math.floor((100 * s.zooGot) / s.zooTotal) : 0;
            const mb = ((s.zooBytes || 0) / 1048576).toFixed(1);
            return { text: `Step 3 of 3: downloading ${host}'s zoo... ${pct}% (${mb} MB)${secs}`, icon: ICON.people, waiting: true, slow };
        }
        if (s.phase === 'loading') {
            return { text: `Loading ${host}'s zoo...${secs}`, icon: ICON.people, waiting: true, slow };
        }
        const viewer = (s.players || []).some((p) => p.me && p.role === 'viewer');
        return { text: `Connected to ${host}'s zoo${viewer ? ' as a guest' : ''}${ping}`, icon: ICON.people };
    }
    if (s.rejoining) {
        return { text: 'Connection lost. Reconnecting to the zoo...', icon: ICON.people, waiting: true };
    }
    if (s.busy) {
        return { text: `Finding the room...${secs}`, icon: ICON.people, waiting: true };
    }
    if (!s.allowed) {
        return { text: 'Co-op works in Sandbox, Challenge, and Scenario parks (disabled in Franchise).', icon: ICON.error };
    }
    return { text: 'Not in a co-op session', icon: ICON.person };
}

// ---- shared pieces (JoinFriends.js uses them too), built from the game's own panels -------------------
export function StatusPanel(props) {
    return preact.h(InnerPanel, { rootClassName: classNames('CoopMenu_status', { live: props.live }), modifiers: 'horizontal largeSpacing alignItemsCenter' },
        preact.h(Icon, { rootClassName: 'CoopMenu_statusIcon', src: props.status.icon }),
        props.live && preact.h("span", { className: 'CoopMenu_statusDot' }),
        preact.h("div", { className: 'CoopMenu_statusText' }, props.status.text),
        props.status.waiting && preact.h(LoadingSpinner, { rootClassName: 'CoopMenu_spinner', modifiers: 'show brown' }),
        props.children);
}

// Esc menu Exit / Quit dialogs (pausemenumodule_patch.js): a host leaving disconnects every guest, so say so.
export function hostLeaveWarning(json) {
    const s = parseCoopState(json);
    const others = s.role === 'host' ? (s.players || []).filter((p) => !p.me).length : 0;
    return others > 0 ? literal(`Your co-op room closes for ${others} ${others === 1 ? 'player' : 'players'}.`) : undefined;
}

// Streamer mode: friend names on screen keep only their first 3 characters (enough to pick the right friend).
export function streamerName(name) {
    const chars = Array.from(String(name || ''));
    return chars.length <= 3 ? chars.join('') : `${chars.slice(0, 3).join('')}...`;
}

export function Notice(props) {
    return preact.h(InfoBox, { rootClassName: classNames('CoopMenu_notice', { error: props.error }), icon: props.error ? ICON.warning : undefined, text: literal(props.text) });
}

export function SectionHeader(props) {
    return preact.h(Header, { rootClassName: 'CoopMenu_header', label: literal(props.text) }, props.children);
}

export function Empty(props) {
    return preact.h(NoContent, { rootClassName: 'CoopMenu_empty', modifiers: 'flex0', text: literal(props.text), subText: props.subText ? literal(props.subText) : undefined });
}

// Streamer mode "Show on HUD" & optional Connection Ping pill: mounted by pausemenumodule_patch.js,
// so it hides cleanly with the game's own HUD.
export class RoomCodeHud extends preact.Component {
    _dataHelper = new DataStoreHelper();
    state = { hudHidden: false };
    componentWillMount() {
        bindDSPropsToState(this, UI_CONTEXT, this._dataHelper, 'pz2coopState');
        this._dataHelper.getAllPropertiesNow();
        Engine.addListener('SetHUDHidden', this.onHudHidden);
    }
    componentWillUnmount() {
        this._dataHelper.clear();
        Engine.removeListener('SetHUDHidden', this.onHudHidden);
    }
    render(props, state) {
        if (props.hidden || state.hudHidden) {
            return null;
        }
        const code = hudRoomCode(state.pz2coopState);
        const ping = hudPingInfo(state.pz2coopState);
        const resync = hudResyncInfo(state.pz2coopState);
        if (code === '' && ping === null && resync === null) {
            return null;
        }
        return preact.h("div", { className: 'CoopHud_root' },
            resync !== null &&
                preact.h("div", { className: 'CoopHud_resync' },
                    preact.h("div", { className: 'CoopHud_resyncRow' },
                        resync.indeterminate && preact.h(LoadingSpinner, { rootClassName: 'CoopHud_resyncSpinner', modifiers: 'show white' }),
                        preact.h("div", { className: 'CoopHud_resyncText' }, resync.text)),
                    preact.h("div", { className: 'CoopHud_resyncBar' },
                        preact.h("div", {
                            className: classNames('CoopHud_resyncFill', { indeterminate: resync.indeterminate }),
                            style: resync.indeterminate ? undefined : { width: `${resync.pct}%` },
                        }))),
            code !== '' &&
                preact.h(StatItem, { modifiers: 'small', bgModifiers: 'land', icon: ICON.people, label: literal('Room code'), value: literal(code) }),
            ping !== null &&
                preact.h(StatItem, { modifiers: 'small', bgModifiers: ping.high ? 'negative' : 'land', icon: ping.high ? ICON.warning : ICON.people, label: literal('Co-op connection'), value: literal(ping.text) }));
    }
    onHudHidden = (hudHidden) => {
        this.setState({ hudHidden });
    };
}

export const CoopMenu = Focusable.decorate(class CoopMenu extends preact.Component {
    _dataHelper = new DataStoreHelper();
    _timer = undefined;
    _componentName = 'UI_PZ2CoopMenu';
    _radialRequestName = Symbol('UI_PZ2CoopMenu');
    _tabsFK = Symbol('CoopMenu:Tabs');
    _scrollPane = null;
    state = { tab: 0, joinCode: '', search: '', privacyChoice: undefined, privacyAt: 0, invitedNow: {}, copiedAt: 0, resyncedAt: {}, roleChoice: {}, prefChoice: {}, confirm: undefined, bansOpen: false, manageId: undefined, reporter: false };
    componentWillMount() {
        bindDSPropsToState(this, UI_CONTEXT, this._dataHelper, 'pz2coopState');
        this._dataHelper.getAllPropertiesNow();
        Input.createExtendedUIControlContext(this._componentName, ControlContextPriority.SaveLoadMenu, true, () => {
            Input.getControlContext(this._componentName)?.enable();
        });
        RadialMenuAccess.requestRadialDisable(this._radialRequestName);
        Focus.onChange?.add?.(this.onFocusChange);
        sendEvent('PauseMenu_UI_Select', 'pz2coop_open');
    }
    componentWillUnmount() {
        clearTimeout(this._timer);
        this._dataHelper.clear();
        Focus.onChange?.remove?.(this.onFocusChange);
        Input.getControlContext(this._componentName)?.destroy();
        RadialMenuAccess.clearRadialDisable(this._radialRequestName);
        sendEvent('PauseMenu_UI_Select', 'pz2coop_close');
    }
    // A confirm or the reporter takes focus; when it closes, give focus back to the button that opened it,
    // so a controller user is never left on an unrelated button (e.g. a friend's Invite).
    componentWillUpdate(nextProps, nextState) {
        const wasOpen = Boolean(this.state.confirm || this.state.reporter);
        const willOpen = Boolean(nextState.confirm || nextState.reporter);
        if (!wasOpen && willOpen) {
            this._returnFocus = Focus.get();
        } else if (wasOpen && !willOpen) {
            this._restoreFocus = this._returnFocus;
        }
    }
    componentDidUpdate() {
        const key = this._restoreFocus;
        this._restoreFocus = undefined;
        if (key && Focus.getFocusableBase(key)?.isConnected) {
            Focus.set(key);
        }
    }
    onScrollPaneRef = (ref) => {
        this._scrollPane = ref ? (ref._component || ref) : null;
    };
    onFocusChange = (e) => {
        scrollFocusedIntoView(this._scrollPane, e && e.currentFocusKey);
    };
    // Esc only closes this screen (the session keeps running). Our focus barrier stops input from
    // reaching PauseMenuModule, so Cancel is handled here as retail SaveLoadMenu does.
    handleInput(e) {
        if (!e.button || !e.button.isPressed() || this.state.reporter) {
            return false;
        }
        if (!this.state.confirm && Focus.getFocusable(this._tabsFK)?.handleInput(e)) {
            return true;
        }
        if (e.inputName == InputName.Cancel && this.props.onClose) {
            if (this.state.confirm) {
                this.closeConfirm();
                return true;
            }
            this.props.onClose();
            return true;
        }
        return false;
    }
    send(cmd, arg) {
        sendEvent('PauseMenu_UI_Select', arg === undefined ? `pz2coop_${cmd}` : `pz2coop_${cmd}:${arg}`);
    }
    // Re-render once a short-lived UI state (Copied!, optimistic choice) expires.
    refreshLater(ms) {
        clearTimeout(this._timer);
        this._timer = setTimeout(() => this.setState({}), ms);
    }
    prefValue(s, key) {
        const picked = this.state.prefChoice[key];
        if (picked && Date.now() - picked.at < OPTIMISTIC_MS) {
            return picked.val;
        }
        if (s.prefs && s.prefs[key] !== undefined) {
            return s.prefs[key];
        }
        return DEFAULT_PREFS[key];
    }
    setSetting(key, val) {
        const wire = typeof val === 'boolean' ? (val ? '1' : '0') : String(val);
        this.send('setting', `${key}=${wire}`);
        this.setState({ prefChoice: { ...this.state.prefChoice, [key]: { val, at: Date.now() } } });
        this.refreshLater(OPTIMISTIC_MS);
    }
    resetSettings() {
        this.send('resetprefs');
        this.setState({ prefChoice: {}, confirm: undefined });
    }
    onChangeTab = (tabIndex) => {
        this.setState({ tab: tabIndex });
        this._scrollPane?.scrollToTop?.();
    };
    render(props, state) {
        const s = parseCoopState(state.pz2coopState);
        const status = statusOf(s);
        const inSession = s.role === 'host' || s.role === 'client';
        const isGamepad = Input.getInputMethod() == InputMethod.Gamepad;
        const onSettings = state.tab === 1;
        const ver = formatModVersion(s.version);
        const baseSubHeader = onSettings ? 'Co-op settings' : 'Play together with friends';
        const subHeader = ver ? `${baseSubHeader} · ${ver}` : baseSubHeader;
        return (preact.h(SpecialModal, {
            rootClassName: classNames('CoopMenu_root', props.rootClassName),
            modifiers: 'tabbedHeader',
            header: literal('Co-op'),
            subHeader: literal(subHeader),
            headerRightChildren: preact.h(TabBar, {
                rootClassName: 'CoopMenu_tabs',
                showInputIcons: isGamepad,
                toggledIndex: state.tab,
                manualFocusKey: this._tabsFK,
                onChange: this.onChangeTab,
            },
                preact.h(Tab, { modifiers: 'autoSize first', label: literal('Session'), icon: ICON.people }),
                preact.h(Tab, { modifiers: 'autoSize', label: literal('Settings'), icon: ICON.settings })),
            onClose: props.onClose,
        },
            preact.h(ScrollPane, { rootClassName: 'CoopMenu_scroll', contentClassName: 'CoopMenu_body', scrollBarPolicy: Policy.OnDemand, hasGlobalInput: true, upInput: InputName.Right_Thumbstick_Up, downInput: InputName.Right_Thumbstick_Down, ref: this.onScrollPaneRef },
                !onSettings && preact.h(StatusPanel, { status, live: inSession && s.connected }, status.waiting && s.role !== 'host' &&
                    preact.h(Button, { label: literal('Cancel'), modifiers: 'autoWidth white', onSelect: () => this.send('leave') })),
                !onSettings && status.slow &&
                    preact.h(Notice, { text: 'Taking longer than usual. Leave and join again if stuck.' }),
                s.versionMismatch &&
                    preact.h(Notice, { error: true, text: `Mod version mismatch (${s.versionMismatch}). Both players need the same version.` }),
                s.error &&
                    preact.h(Notice, { error: true, text: ERRORS[s.error] ?? `Something went wrong (${s.error}).` }),
                !onSettings && !inSession && this.renderLobby(s),
                !onSettings && s.role === 'host' && this.renderHost(s),
                !onSettings && s.role === 'client' && this.renderClient(s),
                onSettings && this.renderSettings(s)),
            state.confirm && this.renderConfirm(state.confirm),
            state.reporter &&
                preact.h(Layer, { darkenBackground: true },
                    preact.h(BugReporterModal, { focusableIfEmpty: true, focusBarrier: Focus.Barrier.Input_Hover_Spatial, focusModulePriority: ProjectModuleFocusPriority.GameDialog, coopState: s, send: (cmd, arg) => this.send(cmd, arg), onClose: () => this.setState({ reporter: false }) })),
            // Always visible on both tabs, so players can find the reporter.
            preact.h("div", { className: 'CoopMenu_footer CoopMenu_footerRight' },
                preact.h(Button, { icon: ICON.warning, label: literal('Report a Bug / Feedback'), modifiers: 'autoWidth white', onSelect: () => this.setState({ reporter: true }) }),
                // One child only: a leftover `false` slot still counts in Coherent's space-between and centred this button.
                onSettings
                    ? preact.h(Button, { icon: ICON.reset, label: literal('Reset to defaults'), modifiers: 'autoWidth white', onSelect: () => this.setState({ confirm: { cmd: 'resetprefs' } }) })
                    : inSession ? preact.h(Button, { icon: ICON.leave, label: literal(s.role === 'host' ? 'Close room' : 'Leave Co-op'), modifiers: 'autoWidth negative', onSelect: () => this.askLeave(s) }) : null)));
    }
    // ---- rows ------------------------------------------------------------------------------------
    playerRow(p, s, builderFull) {
        const ping = typeof s.ping === 'number' && s.ping >= 0 && (s.role === 'host' ? p.id === s.partnerId : p.me) ? `${s.ping} ms` : '';
        const manage = s.role === 'host' && !p.me;
        const isGuest = s.role === 'client' && (s.players || []).some((pl) => pl.me && pl.role === 'viewer');
        const choice = this.state.roleChoice[p.id];
        const role = choice && Date.now() - choice.at < OPTIMISTIC_MS ? choice.role : p.role;
        const badgeMod = role === 'host' ? 'CoopMenu_badge--host' : role === 'builder' ? 'CoopMenu_badge--builder' : 'CoopMenu_badge--guest';
        const icon = (src, label, modifiers, onSelect, disabled, rootClassName) => preact.h(Button, { rootClassName, icon: src, tooltip: literal(label), modifiers: classNames('square32', modifiers), disabled, onSelect });
        // Row shows navigation only; host actions sit in a labelled strip behind "Manage" (one row open at a time).
        const open = manage && this.state.manageId === p.id;
        const action = (src, label, modifiers, onSelect, disabled, tooltip) => preact.h(Button, { icon: src, label: literal(label), tooltip: tooltip && literal(tooltip), modifiers: classNames('autoWidth', modifiers), disabled, onSelect });
        const nextRole = role === 'builder' ? 'viewer' : 'builder';
        const roleBlocked = nextRole === 'builder' && builderFull;
        const joinLabel = p.joinStage === 'waiting_settle' ? 'waiting for edits'
            : p.joinStage === 'saving' ? 'saving zoo...'
            : p.joinStage === 'sending' ? `sending ${p.joinPct ?? 0}%`
            : p.joinStage === 'loading' ? 'loading zoo...'
            : '';
        const meta = [ping, joinLabel, p.repair ? 'needs resync' : ''].filter(Boolean).join(' · ');
        return preact.h(InnerPanel, { key: `${p.slot}:${p.id}`, modifiers: 'largeSpacing' },
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h(CoopAvatar, { id: p.id, name: p.name, has: Boolean(p.id && s.avatars && s.avatars[p.id]) }),
                preact.h("div", { className: 'CoopMenu_rowText' },
                    preact.h("div", { className: 'CoopMenu_nameRow' },
                        preact.h("div", { className: 'CoopMenu_name' }, p.name),
                        p.me && preact.h("span", { className: 'CoopMenu_you' }, '(you)'),
                        ROLE_LABEL[role] && preact.h("span", { className: classNames('CoopMenu_badge', badgeMod) },
                            preact.h(Icon, { rootClassName: 'CoopMenu_badgeIcon', src: ICON[role] ?? ICON.person }),
                            ROLE_LABEL[role])),
                    meta !== '' && preact.h("div", { className: 'CoopMenu_detail' }, meta)),
                !p.me && !isGuest && icon(ICON.camera, p.pose ? 'Jump camera to player' : 'Waiting for position', 'white', () => this.send('viewfriend', p.slot), !p.pose),
                !p.me && icon(ICON.walk, p.pose ? 'Walk beside player' : 'Waiting for position', 'white', () => this.send('gotofriend', p.slot), !p.pose),
                manage && preact.h(Button, { icon: open ? ICON.up : ICON.down, label: literal('Manage'), modifiers: classNames('autoWidth', { white: !open }), onSelect: () => this.setState({ manageId: open ? undefined : p.id }) })),
            open && preact.h("div", { className: 'CoopMenu_manageStrip' },
                // Kick/Ban on the left, far from Manage: D-pad down from Manage lands on the role swap, not Ban.
                action(ICON.leave, 'Kick', 'white', () => this.setState({ confirm: { cmd: 'kick', id: p.id, name: p.name } })),
                action(ICON.ban, 'Ban', 'negative', () => this.setState({ confirm: { cmd: 'ban', id: p.id, name: p.name } })),
                preact.h("div", { className: 'CoopMenu_manageSpacer' }),
                s.connected && action(ICON.refresh, this.resynced(p.id) ? 'Sending...' : 'Resync', 'white', () => this.askResync(s, p.id), this.resynced(p.id), 'Re-send the zoo to this player'),
                action(ICON.person, 'Move', 'white', () => { this.send('movefriend', p.slot); this.props.onClose?.(); }, !p.walking, p.walking ? 'Move walking player' : 'Player is not walking'),
                action(ICON[nextRole], `Make ${ROLE_LABEL[nextRole]}`, 'white', () => this.chooseRole(p.id, nextRole), roleBlocked, roleBlocked && `Builder slots full (${builderFull})`)));
    }
    chooseRole(id, role) {
        this.send('setrole', `${id}:${role}`);
        this.setState({ roleChoice: { ...this.state.roleChoice, [id]: { role, at: Date.now() } } });
        this.refreshLater(OPTIMISTIC_MS);
    }
    askLeave(s) {
        const others = (s.players || []).filter((p) => !p.me).length;
        if (s.role === 'host' && others > 0) {
            this.setState({ confirm: { cmd: 'closeroom', others } });
        } else {
            this.send('leave');
        }
    }
    closeConfirm = () => {
        this.setState({ confirm: undefined });
    };
    renderConfirm(c) {
        if (c.cmd === 'resetprefs') {
            return preact.h(DialogContainer, { controlContextName: 'UI_PZ2CoopConfirm', focusModulePriority: ProjectModuleFocusPriority.GameDialog, focusBarrier: Focus.Barrier.Input_Hover_Spatial, header: literal('Reset co-op settings'), headerIcon: ICON.reset, primaryLabel: literal('Reset all co-op settings to defaults?'), secondaryLabel: literal('Your banned players and trusted builders are kept.'), onMouseDownBackground: this.closeConfirm, onClose: this.closeConfirm, items: [
                    { label: literal('Reset'), modifiers: 'negative', focusable: false, inputName: InputName.Select, onSelect: () => this.resetSettings() },
                    { label: '[Cancel]', modifiers: 'white', focusable: false, inputName: InputName.Cancel, onSelect: this.closeConfirm },
                ] });
        }
        if (c.cmd === 'closeroom') {
            return preact.h(DialogContainer, { controlContextName: 'UI_PZ2CoopConfirm', focusModulePriority: ProjectModuleFocusPriority.GameDialog, focusBarrier: Focus.Barrier.Input_Hover_Spatial, header: literal('Close room'), headerIcon: ICON.leave, bannerModifiers: 'colourBackground negative', primaryLabel: literal(`Close the room for ${c.others} ${c.others === 1 ? 'player' : 'players'}?`), secondaryLabel: literal('Everyone in your zoo is disconnected. Your zoo stays open on this PC.'), onMouseDownBackground: this.closeConfirm, onClose: this.closeConfirm, items: [
                    { label: literal('Close room'), modifiers: 'negative', focusable: false, inputName: InputName.Select, onSelect: () => { this.closeConfirm(); this.send('leave'); } },
                    { label: '[Cancel]', modifiers: 'white', focusable: false, inputName: InputName.Cancel, onSelect: this.closeConfirm },
                ] });
        }
        if (c.cmd === 'resync') {
            return preact.h(DialogContainer, { controlContextName: 'UI_PZ2CoopConfirm', focusModulePriority: ProjectModuleFocusPriority.GameDialog, focusBarrier: Focus.Barrier.Input_Hover_Spatial, header: literal('Resync zoo'), headerIcon: ICON.refresh, bannerModifiers: 'colourBackground negative', primaryLabel: literal(`Your zoo lacks changes made by ${c.missing}.`), secondaryLabel: literal('Resync copies your zoo, so those changes are removed for the players you resync.'), onMouseDownBackground: this.closeConfirm, onClose: this.closeConfirm, items: [
                    { label: literal('Resync'), modifiers: 'negative', focusable: false, inputName: InputName.Select, onSelect: () => this.resyncZoo(c.id) },
                    { label: '[Cancel]', modifiers: 'white', focusable: false, inputName: InputName.Cancel, onSelect: this.closeConfirm },
                ] });
        }
        const ban = c.cmd === 'ban';
        return preact.h(DialogContainer, { controlContextName: 'UI_PZ2CoopConfirm', focusModulePriority: ProjectModuleFocusPriority.GameDialog, focusBarrier: Focus.Barrier.Input_Hover_Spatial, header: literal(ban ? 'Ban player' : 'Kick player'), headerIcon: ban ? ICON.ban : ICON.leave, bannerModifiers: ban ? 'colourBackground negative' : '', primaryLabel: literal(ban ? `Ban ${c.name} from your zoos?` : `Remove ${c.name} from your zoo?`), secondaryLabel: literal(ban ? "They are removed now and can't join your rooms until you unban them here." : 'They can join again with the room code.'), onMouseDownBackground: this.closeConfirm, onClose: this.closeConfirm, items: [
                { label: literal(ban ? 'Ban' : 'Kick'), modifiers: 'negative', focusable: false, inputName: InputName.Select, onSelect: () => this.send(c.cmd, c.id) },
                { label: '[Cancel]', modifiers: 'white', focusable: false, inputName: InputName.Cancel, onSelect: this.closeConfirm },
            ] });
    }
    // G6: collapsed by default; open shows one compact line per ban (name + Unban), backed by the DLL ban store.
    renderBans(s) {
        const bans = s.bans || [];
        const open = this.state.bansOpen;
        return bans.length > 0 && preact.h("div", { className: 'CoopMenu_section', key: 'bans' },
            preact.h(Button, { rootClassName: 'CoopMenu_bansToggle', icon: open ? ICON.visible : ICON.hidden, label: literal(`Banned players (${bans.length})`), modifiers: 'stretch white', onSelect: () => this.setState({ bansOpen: !open }) }),
            open && bans.map((b) => preact.h("div", { className: 'CoopMenu_row CoopMenu_banRow', key: b.id },
                preact.h("div", { className: 'CoopMenu_rowText' }, preact.h("div", { className: 'CoopMenu_name' }, b.name || b.id)),
                preact.h(Button, { label: literal('Unban'), modifiers: 'autoWidth white', onSelect: () => this.send('unban', b.id) }))));
    }
    // Off: the code shows in this menu. On: hidden everywhere (Copy still works), or shown on the HUD for viewers.
    renderStreamer(s) {
        const choice = (onHud, label, icon) => {
            const selected = Boolean(s.hudCode) === onHud;
            return preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: selected ? ICON.tick : icon, label: literal(label), modifiers: classNames('stretch center', { white: !selected }), onSelect: () => selected || this.send('hudcode', onHud ? 'on' : 'off') });
        };
        return preact.h("div", { className: 'CoopMenu_section', key: 'streamer' },
            preact.h(SectionHeader, { text: 'Streamer mode' },
                preact.h(ToggleSwitch, { modifiers: 'brownBackground', toggled: s.streamer === true, icon: s.streamer ? ICON.hidden : ICON.visible, tooltip: literal('Streamer mode'), onToggle: () => this.send('streamer', s.streamer ? 'off' : 'on') })),
            s.streamer && preact.h("div", { className: 'CoopMenu_segmented' },
                choice(false, 'Code hidden', ICON.hidden),
                choice(true, 'Code on HUD', ICON.visible)),
            preact.h("div", { className: 'CoopMenu_hint' }, !s.streamer
                ? 'Control room code visibility while streaming.'
                : s.hudCode ? 'Room code shown on HUD.'
                    : 'Room code hidden on screen (Copy still works).'));
    }
    friendRow(f, s, detail, action) {
        const name = s.streamer ? streamerName(f.name) : f.name;
        return preact.h("div", { className: 'CoopMenu_row', key: f.id },
            preact.h(CoopAvatar, { id: f.id, name, has: !s.streamer && Boolean(s.avatars && s.avatars[f.id]) }),
            preact.h("div", { className: 'CoopMenu_rowText' },
                preact.h("div", { className: 'CoopMenu_name' }, name),
                preact.h("div", { className: 'CoopMenu_detail' },
                    preact.h("span", { className: classNames('CoopMenu_dot', { playing: f.playing }) }),
                    detail)),
            action);
    }
    searchBox(count) {
        return count > 6 &&
            preact.h(InputField, { rootClassName: 'CoopMenu_search', isSearch: true, hasClearOption: true, promptText: literal('Search friends'), text: this.state.search, onChange: (e) => this.setState({ search: e.text }), onClear: () => this.setState({ search: '' }) });
    }
    filtered(list) {
        const term = this.state.search.trim().toLowerCase();
        return term === '' ? list : list.filter((f) => String(f.name).toLowerCase().indexOf(term) >= 0);
    }
    // ---- views -----------------------------------------------------------------------------------
    renderLobby(s) {
        const friends = s.friends || [];
        const hosting = this.filtered(friends.filter((f) => f.lobby));
        const playing = this.filtered(friends.filter((f) => !f.lobby && f.playing));
        const canAct = s.allowed && !s.busy;
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(Button, { icon: ICON.people, label: literal('Host Co-op'), modifiers: 'stretch', defaultFocus: true, disabled: !canAct, onSelect: () => this.send('host') }),
            preact.h("div", { className: 'CoopMenu_hint' }, 'Open a room for friends to join.'),
            preact.h(SectionHeader, { text: 'Join a friend' }),
            this.searchBox(hosting.length + playing.length),
            hosting.map((f) => this.friendRow(f, s, 'Hosting',
                preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !canAct, onSelect: () => this.send('joinlobby', f.lobby) }))),
            playing.map((f) => this.friendRow(f, s, 'In game', null)),
            s.friendsAvailable && hosting.length === 0 && playing.length === 0 &&
                preact.h(Empty, { text: 'No friends hosting', subText: 'Ask a friend to press Host Co-op.' }),
            !s.friendsAvailable &&
                preact.h(Empty, { text: 'Steam friends unavailable', subText: 'Join with a room code below.' }),
            preact.h(SectionHeader, { text: 'Join with a room code' }),
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h(InputField, { rootClassName: 'CoopMenu_codeInput', promptText: literal('PZ-xxxxxx'), text: this.state.joinCode, maxInputLength: 12, oskTitle: 'Room code', onChange: (e) => this.setState({ joinCode: e.text }), onCommit: (e) => this.joinWithCode(e.text) }),
                preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !canAct || this.state.joinCode.trim() === '', onSelect: () => this.joinWithCode(this.state.joinCode) })),
            preact.h("div", { className: 'CoopMenu_hint' }, 'Replaces your current zoo. Save first if needed.'));
    }
    joinWithCode(code) {
        const trimmed = String(code || '').trim();
        if (trimmed !== '') {
            this.setState({ joinCode: trimmed });
            this.send('join', trimmed);
        }
    }
    copyCode() {
        this.send('copy');
        this.setState({ copiedAt: Date.now() });
        this.refreshLater(2000);
    }
    // Resync removes what only guests have, so the host is asked first.
    askResync(s, id) {
        if (s.hostMissing) {
            this.setState({ confirm: { cmd: 'resync', id, missing: s.hostMissing } });
        }
        else {
            this.resyncZoo(id);
        }
    }
    // One player, or everyone without an ID.
    resyncZoo(id) {
        this.send('resync', id);
        this.setState({ resyncedAt: { ...this.state.resyncedAt, [id ?? 'all']: Date.now() } });
        this.refreshLater(OPTIMISTIC_MS);
    }
    resynced(id) {
        return Date.now() - Math.max(this.state.resyncedAt[id] ?? 0, this.state.resyncedAt.all ?? 0) < OPTIMISTIC_MS;
    }
    choosePrivacy(choice) {
        this.send('privacy', choice);
        this.setState({ privacyChoice: choice, privacyAt: Date.now() });
        this.refreshLater(OPTIMISTIC_MS);
    }
    invite(id) {
        this.send('invite', id);
        this.setState({ invitedNow: { ...this.state.invitedNow, [id]: true } });
    }
    renderHost(s) {
        const now = Date.now();
        const privacy = this.state.privacyChoice && now - this.state.privacyAt < OPTIMISTIC_MS ? this.state.privacyChoice : (s.privacy || 'friends');
        const copied = now - this.state.copiedAt < 2000;
        const friends = this.filtered(s.friends || []);
        const players = playersOf(s);
        players.forEach((p) => delete this.state.invitedNow[p.id]); // invite used: button returns if they leave
        const free = Math.max(0, (s.maxPlayers || 2) - players.length);
        const maxTotal = players.length + free;
        const builders = players.filter((p) => p.role === 'host' || p.role === 'builder').length;
        const maxBuildersTotal = typeof s.maxBuilders === 'number' ? s.maxBuilders + 1 : null;
        const playersHeader = maxBuildersTotal !== null && maxTotal > 2
            ? `Players (${players.length}/${maxTotal} · ${builders}/${maxBuildersTotal} builders)`
            : `Players (${players.length}/${maxTotal})`;
        const builderFull = maxBuildersTotal !== null && builders >= maxBuildersTotal ? `${builders}/${maxBuildersTotal}` : '';
        const privacyButton = (choice, label, icon) => {
            const selected = privacy === choice;
            return preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: selected ? ICON.tick : icon, label: literal(label), modifiers: classNames('stretch center', { white: !selected }), onSelect: () => selected || this.choosePrivacy(choice) });
        };
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: 'Room code' }),
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h("div", { className: 'CoopMenu_code' }, s.code || (s.hasCode ? 'PZ-******' : '...')),
                preact.h(Button, { icon: copied ? ICON.tick : ICON.copy, label: literal(copied ? 'Copied!' : 'Copy'), modifiers: 'autoWidth', defaultFocus: true, disabled: !s.hasCode, onSelect: () => this.copyCode() })),
            preact.h("div", { className: 'CoopMenu_hint' }, 'Share this code or invite friends from the list.'),
            preact.h(SectionHeader, { text: 'Who can join' }),
            preact.h("div", { className: 'CoopMenu_segmented' },
                privacyButton('friends', 'Friends only', ICON.lock),
                privacyButton('public', 'Anyone with code', ICON.unlock)),
            preact.h("div", { className: 'CoopMenu_hint' }, privacy === 'public'
                ? 'Anyone with the room code can join.'
                : 'Only Steam friends can join.'),
            preact.h(SectionHeader, { text: playersHeader }),
            players.map((p) => this.playerRow(p, s, builderFull)),
            free === 0 && preact.h("div", { className: 'CoopMenu_hint' }, `Room full (${players.length}/${maxTotal}). Invites return when someone leaves.`),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'Builders edit the zoo with you. Guests explore and emote.'),
            free > 0 &&
                preact.h("div", { className: 'CoopMenu_row', key: 'free' },
                    preact.h("div", { className: 'CoopMenu_avatar free' }, preact.h("div", { className: 'CoopMenu_avatarInitial' }, '+')),
                    preact.h("div", { className: 'CoopMenu_rowText' },
                        preact.h("div", { className: 'CoopMenu_name' }, free > 1 ? `${free} free slots` : 'Free slot'),
                        preact.h("div", { className: 'CoopMenu_detail' }, 'Invite or share the code'))),
            s.dev && s.loopback && this.renderTogether(s),
            s.connected && preact.h(Button, { icon: ICON.refresh, label: literal(this.resynced('all') ? 'Sending snapshot...' : 'Resync zoo for everyone'), modifiers: 'stretch white', disabled: this.resynced('all'), onSelect: () => this.askResync(s) }),
            s.hostMissing && preact.h(Notice, { error: true, text: `Your zoo lacks changes made by ${s.hostMissing}. Resync will remove them.` }),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'Re-sends your zoo to fix desync.'),
            s.dev && !s.connected && preact.h(SectionHeader, { text: 'Solo test mode' }),
            s.dev && !s.connected &&
                preact.h(Button, { icon: s.loopback ? ICON.tick : undefined, label: literal(s.loopback ? 'Mirroring your builds' : 'Mirror my builds'), modifiers: classNames('stretch', { white: !s.loopback }), onSelect: () => this.send('loopback', s.loopback ? 'off' : 'on') }),
            s.dev && !s.connected &&
                preact.h("div", { className: 'CoopMenu_hint' }, 'Copies your builds 50 m east for solo testing.'),
            s.dev && !s.connected && s.loopback &&
                preact.h(Button, { label: literal('Test join (reloads this zoo)'), modifiers: 'stretch white', onSelect: () => this.send('testjoin') }),
            s.dev && !s.connected && s.loopback &&
                preact.h("div", { className: 'CoopMenu_hint' }, 'Saves and reloads this zoo like a joining client.'),
            free > 0 && preact.h(SectionHeader, { text: 'Invite friends' }),
            free > 0 && !s.friendsAvailable &&
                preact.h(Empty, { text: 'Steam friends list unavailable', subText: 'Share the room code instead.' }),
            free > 0 && s.friendsAvailable && this.searchBox((s.friends || []).length),
            free > 0 && s.friendsAvailable && friends.length === 0 &&
                preact.h(Empty, { text: (s.friends || []).length === 0 ? 'None of your Steam friends are online' : 'No friends match your search' }),
            free > 0 && s.friendsAvailable &&
                friends.map((f) => {
                    const invited = f.invited || this.state.invitedNow[f.id];
                    return this.friendRow(f, s, f.playing ? 'Playing Planet Zoo 2' : 'Online',
                        preact.h(Button, { icon: invited ? ICON.tick : undefined, label: literal(invited ? 'Invited' : 'Invite'), modifiers: classNames('autoWidth', { white: invited }), disabled: invited, onSelect: () => this.invite(f.id) }));
                }));
    }
    renderClient(s) {
        const players = playersOf(s);
        const viewer = players.some((p) => p.me && p.role === 'viewer');
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: `Players (${players.length})` }),
            viewer && preact.h(Notice, { text: 'You are a Guest — explore on foot, emote, and ride as a passenger.' }),
            viewer && preact.h(Button, { icon: ICON.walk, label: literal('Return to Entrance / Unstuck'), modifiers: 'stretch white', onSelect: () => { this.send('returnentrance'); this.props.onClose?.(); } }),
            players.map((p) => this.playerRow(p, s)),
            s.connected && preact.h(Button, { icon: ICON.refresh, label: literal(this.askedResync() ? 'Resync started...' : 'Resync zoo'), modifiers: 'stretch white', disabled: this.askedResync(), onSelect: () => this.requestResync() }),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, "Reloads the host's current zoo right away to fix desync. Progress shows at the top of the screen."));
    }
    // Guest: the host sends its join-time snapshot again; the button rests as long as the host's throttle.
    requestResync() {
        this.send('requestresync');
        this.setState({ resyncedAt: { ...this.state.resyncedAt, self: Date.now() } });
        this.refreshLater(GUEST_RESYNC_MS);
    }
    askedResync() {
        return Date.now() - (this.state.resyncedAt.self ?? 0) < GUEST_RESYNC_MS;
    }
    // Solo test mode: find the mirrored copy of yourself (pz2coop.presence.lua); real players have their own buttons.
    renderTogether(s) {
        return preact.h("div", { key: 'together' },
            preact.h(SectionHeader, { text: 'Find your mirror' }),
            preact.h("div", { className: 'CoopMenu_segmented' },
                preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: ICON.camera, label: literal('Jump camera'), modifiers: 'stretch center white', disabled: !s.friendPose, onSelect: () => this.send('viewfriend') }),
                preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: ICON.walk, label: literal('Walk beside'), modifiers: 'stretch center', disabled: !s.friendPose, onSelect: () => this.send('gotofriend') })),
            preact.h("div", { className: 'CoopMenu_hint' }, s.friendPose
                ? 'Fly camera or teleport on foot to your mirror.'
                : 'Waiting for position...'));
    }
    renderSettings(s) {
        const formatSpeed = (v) => literal(`${(Number(v) / 100).toFixed(2)}x`);
        const formatStepHeight = (v) => literal(`${(Number(v) / 100).toFixed(2)} m`);
        const stepper = (key, label, tooltip) => {
            const opts = STEPPER_OPTIONS[key];
            const cur = this.prefValue(s, key);
            const idx = Math.max(0, opts.findIndex((o) => o.value === cur));
            return preact.h(ListStepperListItem, {
                key,
                label: literal(label),
                tooltip: tooltip ? literal(tooltip) : undefined,
                listStepperModifiers: 'wideStepper',
                items: opts.map((o) => literal(o.label)),
                listIndex: idx,
                wrapValue: true,
                modal: false,
                onChange: (nextIdx) => {
                    const chosen = opts[nextIdx];
                    if (chosen !== undefined) {
                        this.setSetting(key, chosen.value);
                    }
                },
            });
        };
        const checkbox = (key, label, tooltip) => preact.h(ToggleListItem, { // switch, not the vanilla pink checkbox: on/off reads at a glance
            key,
            label: literal(label),
            tooltip: tooltip ? literal(tooltip) : undefined,
            toggled: Boolean(this.prefValue(s, key)),
            onToggle: (next) => this.setSetting(key, Boolean(next)),
        });
        const speedSlider = (key, label, tooltip) => preact.h(SliderListItem, {
            key,
            label: literal(label),
            tooltip: tooltip ? literal(tooltip) : undefined,
            modifiers: 'wideSlide',
            min: 50,
            max: 250,
            step: 25,
            snap: 25,
            showArrows: false,
            editable: false,
            value: Number(this.prefValue(s, key)),
            formatter: formatSpeed,
            onChange: (val) => {
                const rounded = Math.max(50, Math.min(250, Math.round(Number(val) / 5) * 5));
                if (rounded !== Number(this.prefValue(s, key))) {
                    this.setSetting(key, rounded);
                }
            },
        });
        const jumpGravitySlider = (key, label, tooltip) => preact.h(SliderListItem, {
            key,
            label: literal(label),
            tooltip: tooltip ? literal(tooltip) : undefined,
            modifiers: 'wideSlide',
            min: 25,
            max: 200,
            step: 25,
            snap: 25,
            showArrows: false,
            editable: false,
            value: Number(this.prefValue(s, key)),
            formatter: (v) => literal(`${Math.round(Number(v))}%`),
            onChange: (val) => {
                const rounded = Math.max(25, Math.min(200, Math.round(Number(val) / 25) * 25));
                if (rounded !== Number(this.prefValue(s, key))) {
                    this.setSetting(key, rounded);
                }
            },
        });
        const stepHeightSlider = (key, label, tooltip) => preact.h(SliderListItem, {
            key,
            label: literal(label),
            tooltip: tooltip ? literal(tooltip) : undefined,
            modifiers: 'wideSlide',
            min: 20,
            max: 100,
            step: 4,
            snap: 4,
            showArrows: false,
            editable: false,
            value: Number(this.prefValue(s, key)),
            formatter: formatStepHeight,
            onChange: (val) => {
                const rounded = Math.max(20, Math.min(100, Math.round(Number(val) / 4) * 4));
                if (rounded !== Number(this.prefValue(s, key))) {
                    this.setSetting(key, rounded);
                }
            },
        });
        // P2-3: a guest or builder sees only settings for its own client; speeds and room rules follow the host.
        const host = s.role !== 'client';
        return preact.h("div", { className: 'CoopMenu_settings' },
            !host && preact.h(Notice, { text: "Vehicle, walking speed, step height, and name-tag rules follow the host's settings." }),
            preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing', headerText: literal('Vehicles and Movement') },
                host && speedSlider('veh_speed', 'Vehicle speed', 'Scales Research Vehicle forward and reverse driving speed (0.50x to 2.50x). Wall collisions stay active.'),
                checkbox('veh_free_roam', 'Free-roam driving', 'Disables lookahead auto-brake and habitat keep-out zones while keeping real physical wall collisions intact.'),
                checkbox('veh_auto_gates', 'Auto-open gates while driving', 'Automatically opens guest, safari, and habitat gates as you drive up to them.'),
                host && speedSlider('walk_speed', 'On-foot walk / sprint speed', 'Scales walking and sprinting speed on foot for everyone in rooms you host (0.50x to 2.50x).'),
                host && stepHeightSlider('step_height', 'On-foot step height', 'Maximum ledge height players can step up onto while exploring on foot in rooms you host (0.20 m to 1.00 m; default 0.32 m).'),
                host && jumpGravitySlider('jump_gravity', 'Jump gravity', 'Gravity while jumping on foot (Space) for everyone in rooms you host. Lower means higher and longer jumps (25% to 200%; default 100%).')),
            preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing', headerText: literal('Camera and Comfort') },
                stepper('cam_view', 'Default on-foot camera', 'Choose whether Explore on Foot starts in first person, third person, or remembers your last view.'),
                stepper('cam_shoulder', 'Third-person framing', 'Positions the third-person on-foot camera over your right shoulder, centered, or left shoulder.'),
                checkbox('sprint_fov', 'Sprint camera zoom and FOV kick', 'Adds subtle camera pullback and FOV widening while sprinting on foot. Turn off for motion comfort.'),
                stepper('name_tags', 'Friend overhead name tags', 'Choose when to display floating name tags above friends in the zoo.')),
            preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing', headerText: literal('HUD and Notifications') },
                stepper('hud_ping', 'Connection ping on HUD', 'Shows a compact ping pill at the top of the screen while connected to a co-op session.'),
                stepper('notifications', 'Co-op toast notifications', 'Controls in-game notification pop-ups for joins, leaves, resyncs, and co-op status alerts.')),
            preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing', headerText: literal('This PC: Performance') },
                stepper('visitor_cap', 'Synced visitor crowd limit', 'Maximum nearby park visitors this PC mirrors from the host. Lowering this saves CPU on Steam Deck and lower-end PCs.'),
                checkbox('mob_sync', 'Sync animals and staff movement', "Mirrors the host's habitat animals and staff positions on this PC. Turn off for lighter co-op performance.")),
            host && preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing', headerText: literal('Host Defaults and Permissions') },
                stepper('default_privacy', 'Default room privacy', 'Sets whether new rooms you host open as Friends only or Anyone with the code.'),
                stepper('default_role', 'Default role on join', 'Choose who joins your rooms as a Builder vs. a Guest (view-only). Manually promoted builders stay remembered.'),
                stepper('speed_control', 'Who can pause and change speed', 'Controls whether guests or builders can pause and change simulation speed in rooms you host.'),
                stepper('sky_control', 'Who can change time and weather', 'Controls who can change the time of day, weather and season in rooms you host.'),
                checkbox('guest_drive', 'Guests can drive', 'Lets players with the Guest role drive Research Vehicles in rooms you host. Off: Guests ride as passengers only.'),
                checkbox('host_hide_tags', 'Hide name tags for everyone', 'Hides the floating name tags for every player in rooms you host, whatever their own name tag setting.')),
            preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing' },
                this.renderStreamer(s)),
            (s.bans || []).length > 0 &&
                preact.h(InnerPanel, { rootClassName: 'CoopMenu_settingsGroup', modifiers: 'mediumSpacing' },
                    this.renderBans(s)));
    }
});
