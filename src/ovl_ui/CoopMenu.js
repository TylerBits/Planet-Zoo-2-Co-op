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
import { InputName } from '/js/common/core/InputTypes.js';
import { ControlContextPriority } from '/js/config/ControlContextPriority.js';
import { DataStoreHelper } from '/js/common/util/DataStoreHelper.js';
import { bindDSPropsToState } from '/js/common/util/DataStoreUtil.js';
import { Canvas } from '/js/common/components/Canvas.js';
import { Icon } from '/js/common/components/Icon.js';
import { ScrollPane, Policy } from '/js/common/components/ScrollPane.js';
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
import { ProjectModuleFocusPriority } from '/js/project/utils/ProjectModuleFocusPriority.js';
loadCSS('project/components/PZ2Coop/CoopMenu');

const ICON = {
    people: 'img/icons/IconPeople.svg',
    person: 'img/icons/IconPerson.svg',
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
    zoo_transfer_failed: "The host's zoo didn't arrive complete. Leave and join again.",
    listen_socket_failed: 'Connection failed. Try again.',
    no_response: 'No answer from the co-op service. Try again, or restart the game if it keeps happening.',
};

// A choice made in the UI is shown at once and trusted for this long while Lua/Steam confirm it, so a
// click never flips back and forth.
const OPTIMISTIC_MS = 4000;

// Game text goes through the localiser; a literal tag shows our English text as-is.
// '|', '[' and ']' would break the tag; '<', '>' and '&' would be markup where the game draws rich text (dialogs).
export function literal(text) {
    return `[STRING_LITERAL:Value=|${String(text).replace(/[|[\]<>&]/g, '')}|]`;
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
        return literal(s.phase === 'joined' ? 'Connected' : 'Joining');
    }
    return literal(s.allowed ? 'Off' : 'Not available');
}

// Room code for the in-game HUD, '' when it must not show there.
export function hudRoomCode(json) {
    const s = parseCoopState(json);
    return s.role === 'host' && s.streamer === true && s.hudCode === true && s.code ? s.code : '';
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
        const viewer = (s.players || []).some((p) => p.me && p.role === 'viewer');
        return { text: `Connected to ${host}'s zoo${viewer ? ' as a guest' : ''}${ping}`, icon: ICON.people };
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
        preact.h("div", { className: 'CoopMenu_statusText' }, props.status.text),
        props.status.waiting && preact.h(LoadingSpinner, { rootClassName: 'CoopMenu_spinner', modifiers: 'show brown' }),
        props.children);
}

export function Notice(props) {
    return preact.h(InfoBox, { rootClassName: classNames('CoopMenu_notice', { error: props.error }), modifiers: props.error ? 'negative' : undefined, icon: props.error ? ICON.warning : undefined, text: literal(props.text) });
}

export function SectionHeader(props) {
    return preact.h(Header, { rootClassName: 'CoopMenu_header', label: literal(props.text) }, props.children);
}

export function Empty(props) {
    return preact.h(NoContent, { rootClassName: 'CoopMenu_empty', modifiers: 'flex0', text: literal(props.text), subText: props.subText ? literal(props.subText) : undefined });
}

// Streamer mode "Show on HUD": mounted by pausemenumodule_patch.js, so it goes away with the game's own HUD.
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
        const code = hudRoomCode(state.pz2coopState);
        if (code === '' || props.hidden || state.hudHidden) {
            return null;
        }
        return preact.h("div", { className: 'CoopHud_root' },
            preact.h(StatItem, { modifiers: 'small', bgModifiers: 'land', icon: ICON.people, label: literal('Room code'), value: literal(code) }));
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
    state = { joinCode: '', search: '', privacyChoice: undefined, privacyAt: 0, invitedNow: {}, copiedAt: 0, resyncedAt: {}, roleChoice: {}, confirm: undefined };
    componentWillMount() {
        bindDSPropsToState(this, UI_CONTEXT, this._dataHelper, 'pz2coopState');
        this._dataHelper.getAllPropertiesNow();
        Input.createExtendedUIControlContext(this._componentName, ControlContextPriority.SaveLoadMenu, true, () => {
            Input.getControlContext(this._componentName)?.enable();
        });
        RadialMenuAccess.requestRadialDisable(this._radialRequestName);
        sendEvent('PauseMenu_UI_Select', 'pz2coop_open');
    }
    componentWillUnmount() {
        clearTimeout(this._timer);
        this._dataHelper.clear();
        Input.getControlContext(this._componentName)?.destroy();
        RadialMenuAccess.clearRadialDisable(this._radialRequestName);
        sendEvent('PauseMenu_UI_Select', 'pz2coop_close');
    }
    // Esc only closes this screen (the session keeps running). Our focus barrier stops input from
    // reaching PauseMenuModule, so Cancel is handled here as retail SaveLoadMenu does.
    handleInput(e) {
        if (e.inputName == InputName.Cancel && e.button && e.button.isPressed() && this.props.onClose) {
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
    render(props, state) {
        const s = parseCoopState(state.pz2coopState);
        const status = statusOf(s);
        const inSession = s.role === 'host' || s.role === 'client';
        return (preact.h(SpecialModal, { rootClassName: classNames('CoopMenu_root', props.rootClassName), headerIcon: ICON.people, header: literal('Co-op'), subHeader: literal('Build your zoo together with friends'), onClose: props.onClose },
            preact.h(ScrollPane, { rootClassName: 'CoopMenu_scroll', contentClassName: 'CoopMenu_body', scrollBarPolicy: Policy.OnDemand, hasGlobalInput: true },
                preact.h(StatusPanel, { status, live: inSession && s.connected }, status.waiting && !inSession &&
                    preact.h(Button, { label: literal('Cancel'), modifiers: 'autoWidth white', onSelect: () => this.send('leave') })),
                status.slow &&
                    preact.h(Notice, { text: "This is taking longer than usual. If nothing changes, press Leave Co-op, join again, and send both players' diag.log (PZ2Coop folder in the Planet Zoo 2 game folder)." }),
                s.versionMismatch &&
                    preact.h(Notice, { error: true, text: `Mod version mismatch (${s.versionMismatch}). Both players should install the same PZ2Coop.zip.` }),
                s.error &&
                    preact.h(Notice, { error: true, text: ERRORS[s.error] ?? `Something went wrong (${s.error}).` }),
                !inSession && this.renderLobby(s),
                s.role === 'host' && this.renderHost(s),
                s.role === 'client' && this.renderClient(s),
                s.hasVehicle && this.renderVehicleTools(s)),
            state.confirm && this.renderConfirm(state.confirm),
            inSession &&
                preact.h("div", { className: 'CoopMenu_footer' },
                    preact.h(Button, { icon: ICON.leave, label: literal(s.role === 'host' ? 'Close room' : 'Leave Co-op'), modifiers: 'stretch negative center', onSelect: () => this.send('leave') }))));
    }
    // ---- rows ------------------------------------------------------------------------------------
    playerRow(p, s) {
        const ping = typeof s.ping === 'number' && s.ping >= 0 && (s.role === 'host' ? p.id === s.partnerId : p.me) ? ` · ${s.ping} ms` : '';
        const manage = s.role === 'host' && !p.me;
        const choice = this.state.roleChoice[p.id];
        const role = choice && Date.now() - choice.at < OPTIMISTIC_MS ? choice.role : p.role;
        const icon = (src, label, modifiers, onSelect, disabled) => preact.h(Button, { icon: src, tooltip: literal(label), modifiers: classNames('square32', modifiers), disabled, onSelect });
        const roleButton = (value) => preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: role === value ? ICON.tick : ICON[value], label: literal(ROLE_LABEL[value]), modifiers: classNames('stretch center', { white: role !== value }), onSelect: () => role === value || this.chooseRole(p.id, value) });
        return preact.h(InnerPanel, { key: `${p.slot}:${p.id}`, modifiers: 'largeSpacing' },
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h(CoopAvatar, { id: p.id, name: p.name, has: Boolean(p.id && s.avatars && s.avatars[p.id]) }),
                preact.h("div", { className: 'CoopMenu_rowText' },
                    preact.h("div", { className: 'CoopMenu_name' }, p.name),
                    preact.h("div", { className: 'CoopMenu_detail' },
                        preact.h(Icon, { rootClassName: 'CoopMenu_roleIcon', src: ICON[role] ?? ICON.person }),
                        `${ROLE_LABEL[role] ?? ''}${p.me ? ' (you)' : ''}${ping}${p.repair ? ' · misses a change, resync' : ''}`)),
                !p.me && icon(ICON.camera, p.pose ? 'Jump camera to this player' : 'Waiting for their position', 'white', () => this.send('viewfriend', p.slot), !p.pose),
                !p.me && icon(ICON.walk, p.pose ? 'Walk beside this player' : 'Waiting for their position', 'white', () => this.send('gotofriend', p.slot), !p.pose),
                manage && s.connected && icon(ICON.refresh, this.resynced(p.id) ? 'Sending fresh zoo snapshot...' : 'Resync zoo for this player', 'white', () => this.askResync(s, p.id), this.resynced(p.id)),
                manage && icon(ICON.leave, 'Kick', 'white', () => this.setState({ confirm: { cmd: 'kick', id: p.id, name: p.name } })),
                manage && icon(ICON.ban, 'Ban', 'negative', () => this.setState({ confirm: { cmd: 'ban', id: p.id, name: p.name } }))),
            manage && preact.h("div", { className: 'CoopMenu_segmented' }, roleButton('builder'), roleButton('viewer')));
    }
    chooseRole(id, role) {
        this.send('setrole', `${id}:${role}`);
        this.setState({ roleChoice: { ...this.state.roleChoice, [id]: { role, at: Date.now() } } });
        this.refreshLater(OPTIMISTIC_MS);
    }
    closeConfirm = () => {
        this.setState({ confirm: undefined });
    };
    renderConfirm(c) {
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
    renderBans(s) {
        const bans = s.bans || [];
        return bans.length > 0 && preact.h("div", { className: 'CoopMenu_section', key: 'bans' },
            preact.h(SectionHeader, { text: 'Banned players' }),
            bans.map((b) => preact.h("div", { className: 'CoopMenu_row', key: b.id },
                preact.h(CoopAvatar, { id: b.id, name: b.name, has: Boolean(s.avatars && s.avatars[b.id]) }),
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
                choice(false, 'Hide room code', ICON.hidden),
                choice(true, 'Show on HUD', ICON.visible)),
            preact.h("div", { className: 'CoopMenu_hint' }, !s.streamer
                ? 'Choose who sees your room code while you stream or record.'
                : s.hudCode ? 'Your room code is shown on screen while you play, so viewers can join.'
                    : 'Your room code is hidden everywhere on screen. Copy still works.'));
    }
    friendRow(f, s, detail, action) {
        return preact.h("div", { className: 'CoopMenu_row', key: f.id },
            preact.h(CoopAvatar, { id: f.id, name: f.name, has: Boolean(s.avatars && s.avatars[f.id]) }),
            preact.h("div", { className: 'CoopMenu_rowText' },
                preact.h("div", { className: 'CoopMenu_name' }, f.name),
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
            preact.h("div", { className: 'CoopMenu_hint' }, 'Opens a room for your zoo. Friends can then join from their own Co-op menu.'),
            preact.h(SectionHeader, { text: 'Join a friend' }),
            this.searchBox(hosting.length + playing.length),
            hosting.map((f) => this.friendRow(f, s, 'Hosting a co-op room',
                preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !canAct, onSelect: () => this.send('joinlobby', f.lobby) }))),
            playing.map((f) => this.friendRow(f, s, 'Playing Planet Zoo 2, not hosting', null)),
            s.friendsAvailable && hosting.length === 0 && playing.length === 0 &&
                preact.h(Empty, { text: 'No friends are hosting right now', subText: 'Ask a friend to press Host Co-op.' }),
            !s.friendsAvailable &&
                preact.h(Empty, { text: "Can't read your Steam friends list", subText: 'You can still join with a room code.' }),
            preact.h(SectionHeader, { text: 'Join with a room code' }),
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h(InputField, { rootClassName: 'CoopMenu_codeInput', promptText: literal('PZ-xxxxxx'), text: this.state.joinCode, maxInputLength: 12, oskTitle: 'Room code', onChange: (e) => this.setState({ joinCode: e.text }), onCommit: (e) => this.joinWithCode(e.text) }),
                preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !canAct || this.state.joinCode.trim() === '', onSelect: () => this.joinWithCode(this.state.joinCode) })),
            preact.h("div", { className: 'CoopMenu_hint' }, "Joining loads your friend's zoo in place of this one. Save first if you want to keep it."),
            this.renderStreamer(s),
            this.renderBans(s));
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
        const free = Math.max(0, (s.maxPlayers || 2) - players.length);
        const privacyButton = (choice, label, icon) => {
            const selected = privacy === choice;
            return preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: selected ? ICON.tick : icon, label: literal(label), modifiers: classNames('stretch center', { white: !selected }), onSelect: () => selected || this.choosePrivacy(choice) });
        };
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: 'Room code' }),
            preact.h("div", { className: 'CoopMenu_row' },
                preact.h("div", { className: 'CoopMenu_code' }, s.code || (s.hasCode ? 'PZ-******' : '...')),
                preact.h(Button, { icon: copied ? ICON.tick : ICON.copy, label: literal(copied ? 'Copied!' : 'Copy'), modifiers: 'autoWidth', defaultFocus: true, disabled: !s.hasCode, onSelect: () => this.copyCode() })),
            preact.h("div", { className: 'CoopMenu_hint' }, 'Share this code with a friend, or invite them below.'),
            this.renderStreamer(s),
            preact.h(SectionHeader, { text: `Players (${players.length}/${players.length + free})` }),
            players.map((p) => this.playerRow(p, s)),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'Steam friends and players you made builders before join as Builder, everyone else as Guest. Builders change the zoo with you. Guests explore, walk and emote; what a guest builds stays on their own screen, so resync if you make them a builder again.'),
            free > 0 &&
                preact.h("div", { className: 'CoopMenu_row', key: 'free' },
                    preact.h("div", { className: 'CoopMenu_avatar free' }, preact.h("div", { className: 'CoopMenu_avatarInitial' }, '+')),
                    preact.h("div", { className: 'CoopMenu_rowText' },
                        preact.h("div", { className: 'CoopMenu_name' }, free > 1 ? `${free} free slots` : 'Free slot'),
                        preact.h("div", { className: 'CoopMenu_detail' }, 'Waiting for a friend'))),
            s.loopback && this.renderTogether(s),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'On foot, press C to switch between first and third person.'),
            s.connected && preact.h(Button, { icon: ICON.refresh, label: literal(this.resynced('all') ? 'Sending fresh zoo snapshot...' : 'Resync zoo for everyone'), modifiers: 'stretch white', disabled: this.resynced('all'), onSelect: () => this.askResync(s) }),
            s.hostMissing && preact.h(Notice, { error: true, text: `Your zoo lacks changes made by ${s.hostMissing}. A Resync would remove them for the players you resync.` }),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'Saves and re-sends your current zoo if anything ever drifts out of sync. To reload one player only, use the button next to their name.'),
            preact.h(SectionHeader, { text: 'Who can join' }),
            preact.h("div", { className: 'CoopMenu_segmented' },
                privacyButton('friends', 'Friends only', ICON.lock),
                privacyButton('public', 'Anyone with the code', ICON.unlock)),
            preact.h("div", { className: 'CoopMenu_hint' }, privacy === 'public'
                ? 'Anyone who has the room code can join, including people who are not your Steam friends.'
                : 'Only your Steam friends can join, using the code or the Join button in their Co-op menu.'),
            !s.connected && preact.h(SectionHeader, { text: 'Solo test mode' }),
            !s.connected &&
                preact.h(Button, { icon: s.loopback ? ICON.tick : undefined, label: literal(s.loopback ? 'Mirroring your builds' : 'Mirror my builds'), modifiers: classNames('stretch', { white: !s.loopback }), onSelect: () => this.send('loopback', s.loopback ? 'off' : 'on') }),
            !s.connected &&
                preact.h("div", { className: 'CoopMenu_hint' }, 'For testing without a friend: each building you place or delete is copied 50 m east, as if a friend did it.'),
            !s.connected && s.loopback &&
                preact.h(Button, { label: literal('Test join (reloads this zoo)'), modifiers: 'stretch white', onSelect: () => this.send('testjoin') }),
            !s.connected && s.loopback &&
                preact.h("div", { className: 'CoopMenu_hint' }, 'Saves this zoo the way the host does for a joining friend, then loads that copy. Save your zoo normally first.'),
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
                }),
            this.renderBans(s));
    }
    renderClient(s) {
        const players = playersOf(s);
        const viewer = players.some((p) => p.me && p.role === 'viewer');
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: `Players (${players.length})` }),
            viewer && preact.h(Notice, { text: "The host made you a guest: you can explore, walk and emote. What you build stays on your own screen." }),
            players.map((p) => this.playerRow(p, s)),
            s.connected && preact.h("div", { className: 'CoopMenu_hint' }, 'On foot, press C to switch between first and third person.'));
    }
    // Solo test mode: find the mirrored copy of yourself (pz2coop.presence.lua); real players have their own buttons.
    renderTogether(s) {
        return preact.h("div", { key: 'together' },
            preact.h(SectionHeader, { text: 'Find your mirror' }),
            preact.h("div", { className: 'CoopMenu_segmented' },
                preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: ICON.camera, label: literal('Jump camera'), modifiers: 'stretch center white', disabled: !s.friendPose, onSelect: () => this.send('viewfriend') }),
                preact.h(Button, { rootClassName: 'CoopMenu_segment', icon: ICON.walk, label: literal('Walk beside'), modifiers: 'stretch center', disabled: !s.friendPose, onSelect: () => this.send('gotofriend') })),
            preact.h("div", { className: 'CoopMenu_hint' }, s.friendPose
                ? 'Jump camera flies your build camera to your mirror; Walk beside lands on foot next to it.'
                : 'Waiting for its position...'),
            preact.h("div", { className: 'CoopMenu_hint' }, 'On foot, press C to switch between first and third person.'));
    }
    renderVehicleTools(s) {
        return preact.h("div", { key: 'vehicleTools', className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: 'Research Vehicle' }),
            preact.h("div", { className: 'CoopMenu_segmented' },
                preact.h(Button, { rootClassName: 'CoopMenu_segment', label: literal('Call vehicle nearby'), modifiers: 'stretch center', onSelect: () => this.send('vrecall') }),
                preact.h(Button, { rootClassName: 'CoopMenu_segment', label: literal('Return to Outpost'), modifiers: 'stretch center white', onSelect: () => this.send('vrecall', 'outpost') })),
            preact.h("div", { className: 'CoopMenu_hint' }, 'Inside the vehicle: Q (or D-Pad Up) swaps seats, L toggles headlights, C switches camera, F opens Photo Mode.'));
    }
});
