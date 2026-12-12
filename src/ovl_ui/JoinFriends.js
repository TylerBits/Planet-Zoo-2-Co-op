// PZ2-Coop: main menu "Join Friends" card and its join-only popup
// (served as UIGameface/js/project/modules/PZ2Coop/JoinFriends.js; placed by homebuttons_patch.js).
// Same data as the Esc-menu Co-op screen (CoopMenu.js): Lua publishes pz2coopState in the 'ui' data store.
// The Frontend view has no MainHUD, so actions go out as sendEvent('PZ2Coop_Select', 'pz2coop_<cmd>[:<arg>]'),
// which pz2coop.ui.lua listens for on the Frontend view. No hosting controls here by design.
import * as preact from '/js/common/lib/preact.js';
import * as Focusable from '/js/common/components/Focusable.js';
import * as Focus from '/js/common/core/Focus.js';
import { classNames } from '/js/common/lib/classnames.js';
import { loadCSS } from '/js/common/util/CSSUtil.js';
import { sendEvent } from '/js/common/core/Engine.js';
import * as Input from '/js/common/core/Input.js';
import { InputName } from '/js/common/core/InputTypes.js';
import { ControlContextPriority } from '/js/config/ControlContextPriority.js';
import { DataStoreHelper } from '/js/common/util/DataStoreHelper.js';
import { bindDSPropsToState } from '/js/common/util/DataStoreUtil.js';
import { Icon } from '/js/common/components/Icon.js';
import { Layer } from '/js/common/components/Layer.js';
import { ScrollPane, Policy } from '/js/common/components/ScrollPane.js';
import * as RadialMenuAccess from '/js/project/modules/RadialMenu/RadialMenuAccess.js';
import { UI_CONTEXT } from '/js/project/utils/ContextUtil.js';
import { ProjectModuleFocusPriority } from '/js/project/utils/ProjectModuleFocusPriority.js';
import { SpecialModal } from '/js/project/components/SpecialModal.js';
import { ImageButton } from '/js/project/components/ImageButton.js';
import { Button } from '/js/project/components/Button.js';
import { DialogContainer } from '/js/project/components/Dialog.js';
import { InputField } from '/js/project/components/InputField.js';
import { LoadingSpinner } from '/js/project/components/LoadingSpinner.js';
import { BugReporterModal } from '/js/project/modules/PZ2Coop/BugReporter.js';
import { literal, formatModVersion, parseCoopState, statusOf, ERRORS, CoopAvatar, StatusPanel, Notice, SectionHeader, Empty, scrollFocusedIntoView } from '/js/project/modules/PZ2Coop/CoopMenu.js';
loadCSS('project/components/PZ2Coop/JoinFriends');

const ICON = {
    people: 'img/icons/IconPeople.svg',
    arrow: 'img/icons/Icon_Arrow_Right.svg',
    refresh: 'img/icons/Icon_CircleWithArrows.svg',
    back: 'img/icons/Icon_Back.svg',
    warning: 'img/icons/IconWarning.svg',
};
const REFRESH_MS = 1500;

function send(cmd, arg) {
    sendEvent('PZ2Coop_Select', arg === undefined ? `pz2coop_${cmd}` : `pz2coop_${cmd}:${arg}`);
}

// Pill on the card: friends with an open co-op room ("N hosting", matching the popup section), or Offline when Steam friends can't be read.
export function joinPill(json) {
    const s = parseCoopState(json);
    if (s.friendsAvailable !== true) {
        return { text: 'Offline', live: false };
    }
    const count = (s.friends || []).filter((f) => Boolean(f.lobby) && f.playing !== false).length;
    return { text: `${count} hosting`, live: count > 0 };
}

// latest (latest.json via version.dll) is a newer release than current, semver order:
// 0.5.1-beta.2 < 0.5.1-beta.10 < 0.5.1 < 0.5.2. Anything unparsable is never newer.
export function isNewerVersion(latest, current) {
    const parse = (v) => {
        const m = /^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+.*)?$/.exec(typeof v === 'string' ? v.trim() : '');
        return m ? { nums: [Number(m[1]), Number(m[2]), Number(m[3])], pre: m[4] ? m[4].split('.') : [] } : null;
    };
    const a = parse(latest);
    const b = parse(current);
    if (!a || !b) {
        return false;
    }
    for (let i = 0; i < 3; i++) {
        if (a.nums[i] !== b.nums[i]) {
            return a.nums[i] > b.nums[i];
        }
    }
    if (a.pre.length === 0 || b.pre.length === 0) {
        return a.pre.length === 0 && b.pre.length > 0;
    }
    for (let i = 0; i < Math.max(a.pre.length, b.pre.length); i++) {
        const x = a.pre[i];
        const y = b.pre[i];
        if (x === undefined || y === undefined) {
            return y === undefined;
        }
        if (x !== y) {
            const xn = /^\d+$/.test(x);
            const yn = /^\d+$/.test(y);
            if (xn && yn) {
                return Number(x) > Number(y);
            }
            return xn !== yn ? yn : x > y;
        }
    }
    return false;
}

// NET-02: auto-open JoinFriendsModal when a Steam invite / background join enters an active join phase.
const JOIN_AUTO_OPEN_PHASES = { connecting: true, joining: true, waitzoo: true, download: true, loading: true };

export function shouldAutoOpenJoinModal(json, prevOpen, dismissedJoin) {
    const s = parseCoopState(json);
    const active = (s.role === 'client' || s.busy === true) && Boolean(JOIN_AUTO_OPEN_PHASES[s.phase]);
    if (!active) {
        return { active: false, open: Boolean(prevOpen), dismissedJoin: false };
    }
    if (prevOpen || dismissedJoin) {
        return { active: true, open: Boolean(prevOpen), dismissedJoin: Boolean(dismissedJoin) };
    }
    return { active: true, open: true, dismissedJoin: false };
}

// Version / crash notice whose popup was closed: survives the card remounting each time the main menu comes back.
let dismissedUpdate = '';
let dismissedCrash = '';

export class JoinFriendsCard extends preact.Component {
    _dataHelper = new DataStoreHelper();
    _dismissedJoin = false;
    state = { open: false, reporter: false };
    componentWillMount() {
        bindDSPropsToState(this, UI_CONTEXT, this._dataHelper, 'pz2coopState');
        this._dataHelper.getAllPropertiesNow();
        send('watch', 'on');
        send('update_check');
    }
    componentDidMount() {
        this.syncAutoOpen();
    }
    componentDidUpdate() {
        this.syncAutoOpen();
    }
    componentWillUnmount() {
        this._dataHelper.clear();
        send('watch', 'off');
    }
    syncAutoOpen() {
        const next = shouldAutoOpenJoinModal(this.state.pz2coopState, this.state.open, this._dismissedJoin);
        this._dismissedJoin = next.dismissedJoin;
        if (next.open !== this.state.open) {
            this.setState({ open: next.open });
        }
    }
    render(props, state) {
        // Nothing published yet = the mod's Lua side isn't running: show the card, but disabled.
        const known = typeof state.pz2coopState === 'string' && state.pz2coopState !== '';
        const s = known ? parseCoopState(state.pz2coopState) : {};
        const pill = known ? joinPill(state.pz2coopState) : { text: 'Offline', live: false };
        const disconnectText = s.disconnectReason ? (ERRORS[s.disconnectReason] ?? `Disconnected from co-op (${s.disconnectReason}).`) : null;
        const recentCrash = !disconnectText && !state.open && s.recentCrash && s.recentCrash !== dismissedCrash ? s.recentCrash : null;
        const update = !disconnectText && !recentCrash && !state.open && !state.reporter && s.latestVersion !== dismissedUpdate && isNewerVersion(s.latestVersion, s.version) ? s.latestVersion : null;
        return preact.h("div", { className: classNames('JoinFriends_card', { fill: props.fill }) },
            preact.h(ImageButton, { rootClassName: 'HomeButtons_button', showLabelCuts: true, modifiers: 'secondary leftAlign joinFriends HomeButtons autoHeightLabel mediumLabel', labelIcon: ICON.people, label: literal('Join Friends'), disabled: !known, onSelect: this.open, imageChildren: [
                    preact.h("div", { className: 'JoinFriends_glyph', key: 'glyph' },
                        preact.h(Icon, { rootClassName: 'JoinFriends_glyphPeople', src: ICON.people }),
                        preact.h(Icon, { rootClassName: 'JoinFriends_glyphArrow', src: ICON.arrow })),
                    preact.h("div", { className: classNames('JoinFriends_pill', { live: pill.live }), key: 'pill' },
                        preact.h("span", { className: 'JoinFriends_pillDot' }),
                        pill.text)
                ] }),
            disconnectText && !state.open &&
                preact.h(DialogContainer, {
                    controlContextName: 'UI_PZ2CoopDisconnectNotice',
                    focusModulePriority: ProjectModuleFocusPriority.GameDialog,
                    focusBarrier: Focus.Barrier.Input_Hover_Spatial,
                    header: literal('Co-op Disconnected'),
                    headerIcon: ICON.warning,
                    primaryLabel: literal(disconnectText),
                    onMouseDownBackground: this.dismissDisconnect,
                    onClose: this.dismissDisconnect,
                    items: [
                        { label: literal('OK'), modifiers: 'white', focusable: false, inputName: InputName.Select, onSelect: this.dismissDisconnect },
                    ],
                }),
            recentCrash &&
                preact.h(DialogContainer, {
                    controlContextName: 'UI_PZ2CoopCrashNotice',
                    focusModulePriority: ProjectModuleFocusPriority.GameDialog,
                    focusBarrier: Focus.Barrier.Input_Hover_Spatial,
                    header: literal('Previous Co-op Session Crashed'),
                    headerIcon: ICON.warning,
                    primaryLabel: literal(`Planet Zoo 2 closed unexpectedly last time${s.recentCrashSummary ? ` (${s.recentCrashSummary})` : ''}. Would you like to send the crash log to the developer? You can add a description and screenshots first.`),
                    onMouseDownBackground: this.dismissCrash,
                    onClose: this.dismissCrash,
                    items: [
                        { label: literal('Submit Crash Report'), modifiers: 'white', focusable: false, inputName: InputName.Select, onSelect: this.reportCrash },
                        { label: literal('Dismiss'), focusable: false, inputName: InputName.Cancel, onSelect: this.dismissCrash },
                    ],
                }),
            update &&
                preact.h(DialogContainer, {
                    controlContextName: 'UI_PZ2CoopUpdateNotice',
                    focusModulePriority: ProjectModuleFocusPriority.GameDialog,
                    focusBarrier: Focus.Barrier.Input_Hover_Spatial,
                    header: literal('Co-op Mod Update Available'),
                    headerIcon: ICON.warning,
                    primaryLabel: literal(`PZ2 Co-op ${formatModVersion(update)} is out (you have ${formatModVersion(s.version)}). Download it from Nexus Mods.`),
                    onMouseDownBackground: this.dismissUpdate,
                    onClose: this.dismissUpdate,
                    items: [
                        { label: literal('Open Nexus Mods'), modifiers: 'white', focusable: false, inputName: InputName.Select, onSelect: this.openUpdate },
                        { label: literal('Later'), focusable: false, inputName: InputName.Cancel, onSelect: this.dismissUpdate },
                    ],
                }),
            state.reporter &&
                preact.h(Layer, { darkenBackground: true },
                    preact.h(BugReporterModal, { focusableIfEmpty: true, focusBarrier: Focus.Barrier.Input_Hover_Spatial, focusModulePriority: ProjectModuleFocusPriority.GameDialog, coopState: s, send, category: 'Crash / Performance', attachCrash: true, onClose: () => this.setState({ reporter: false }) })),
            state.open &&
                preact.h(Layer, { darkenBackground: true, onMouseDownBackground: this.close },
                    preact.h(JoinFriendsModal, { focusableIfEmpty: true, focusBarrier: Focus.Barrier.Input_Hover_Spatial, focusModulePriority: ProjectModuleFocusPriority.SaveLoadMenu, coopState: state.pz2coopState, onClose: this.close })));
    }
    dismissDisconnect = () => {
        send('dismiss_disconnect');
    };
    dismissCrash = () => {
        const cur = parseCoopState(this.state.pz2coopState).recentCrash || '';
        dismissedCrash = cur;
        send('dismiss_crash', cur);
        this.forceUpdate();
    };
    // Crash notice -> Issue Reporter prefilled as a Crash with the crash log attached; the notice is dismissed
    // for good whether the report is sent or cancelled.
    reportCrash = () => {
        this.dismissCrash();
        this.setState({ reporter: true });
    };
    dismissUpdate = () => {
        dismissedUpdate = parseCoopState(this.state.pz2coopState).latestVersion;
        this.forceUpdate();
    };
    openUpdate = () => {
        send('open_update');
        this.dismissUpdate();
    };
    open = () => {
        this._dismissedJoin = false;
        this.setState({ open: true });
    };
    close = () => {
        const cur = shouldAutoOpenJoinModal(this.state.pz2coopState, true, false);
        this._dismissedJoin = cur.active;
        this.setState({ open: false });
    };
}

export const JoinFriendsModal = Focusable.decorate(class JoinFriendsModal extends preact.Component {
    _timer = undefined;
    _componentName = 'UI_PZ2JoinFriendsModal';
    _radialRequestName = Symbol('UI_PZ2JoinFriendsModal');
    _scrollPane = null;
    state = { joinCode: '', search: '', joiningLobby: undefined, refreshedAt: 0, reporter: false };
    componentWillMount() {
        Input.createExtendedUIControlContext(this._componentName, ControlContextPriority.SaveLoadMenu, true, () => {
            Input.getControlContext(this._componentName)?.enable();
        });
        RadialMenuAccess.requestRadialDisable(this._radialRequestName);
        Focus.onChange?.add?.(this.onFocusChange);
        send('open');
    }
    componentWillUnmount() {
        clearTimeout(this._timer);
        Focus.onChange?.remove?.(this.onFocusChange);
        Input.getControlContext(this._componentName)?.destroy();
        RadialMenuAccess.clearRadialDisable(this._radialRequestName);
        send('close');
    }
    // Closing the reporter gives focus back to the button that opened it (as CoopMenu does for dialogs).
    componentWillUpdate(nextProps, nextState) {
        if (!this.state.reporter && nextState.reporter) {
            this._returnFocus = Focus.get();
        } else if (this.state.reporter && !nextState.reporter) {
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
    // Esc closes the popup only (as My Saves does); our focus barrier keeps it from the main menu.
    handleInput(e) {
        if (e.inputName == InputName.Cancel && e.button && e.button.isPressed() && this.props.onClose && !this.state.reporter) {
            this.props.onClose();
            return true;
        }
        return false;
    }
    render(props, state) {
        const s = parseCoopState(props.coopState);
        const joining = s.role === 'client' || s.busy === true;
        const status = joining ? statusOf(s) : null;
        const refreshing = Date.now() - state.refreshedAt < REFRESH_MS;
        const ver = formatModVersion(s.version);
        const subHeader = ver ? `Join a friend's zoo · ${ver}` : "Join a friend's zoo";
        return (preact.h(SpecialModal, { rootClassName: classNames('JoinFriends_modal', props.rootClassName), headerIcon: ICON.people, header: literal('Join Friends'), subHeader: literal(subHeader), onClose: props.onClose },
            preact.h(ScrollPane, { rootClassName: 'CoopMenu_scroll', contentClassName: 'CoopMenu_body', scrollBarPolicy: Policy.OnDemand, hasGlobalInput: true, upInput: InputName.Right_Thumbstick_Up, downInput: InputName.Right_Thumbstick_Down, ref: this.onScrollPaneRef },
                status &&
                    preact.h(StatusPanel, { status, live: s.role === 'client' && s.phase === 'joined' },
                        preact.h(Button, { label: literal('Cancel'), modifiers: 'autoWidth white', onSelect: () => send('leave') })),
                status && status.slow &&
                    preact.h(Notice, { text: 'Taking longer than usual. Press Cancel and try joining again.' }),
                s.versionMismatch &&
                    preact.h(Notice, { error: true, text: `Mod version mismatch (${s.versionMismatch}). Both players need the same version.` }),
                !s.error && s.disconnectReason &&
                    preact.h(Notice, { error: true, text: ERRORS[s.disconnectReason] ?? `Disconnected from co-op (${s.disconnectReason}).` }),
                this.renderFriends(s, joining),
                preact.h(SectionHeader, { text: 'Join with a room code' }),
                preact.h("div", { className: 'CoopMenu_row' },
                    preact.h(InputField, { rootClassName: 'CoopMenu_codeInput', promptText: literal('PZ-xxxxxx'), text: state.joinCode, maxInputLength: 12, oskTitle: 'Room code', defaultFocus: true, onChange: (e) => this.setState({ joinCode: e.text }), onCommit: (e) => this.joinWithCode(e.text) }),
                    preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !s.canJoin || joining || state.joinCode.trim() === '', onSelect: () => this.joinWithCode(state.joinCode) })),
                preact.h("div", { className: 'CoopMenu_hint' }, 'Enter the code from the host.'),
                // Join errors sit under the code box they are about.
                s.error &&
                    preact.h(Notice, { error: true, text: ERRORS[s.error] ?? `Something went wrong (${s.error}).` })),
            preact.h("div", { className: classNames('CoopMenu_footer', 'JoinFriends_footer') },
                // Back first (bottom-left), like the game's own menus.
                preact.h(Button, { icon: ICON.back, label: literal('Back'), modifiers: 'autoWidth', onSelect: props.onClose }),
                preact.h(Button, { icon: ICON.refresh, label: literal(refreshing ? 'Refreshing...' : 'Refresh'), modifiers: 'autoWidth white', disabled: refreshing, onSelect: this.refresh }),
                preact.h(Button, { icon: ICON.warning, label: literal('Report a Bug / Feedback'), modifiers: 'autoWidth white', onSelect: () => this.setState({ reporter: true }) })),
            this.state.reporter &&
                preact.h(Layer, { darkenBackground: true },
                    preact.h(BugReporterModal, { focusableIfEmpty: true, focusBarrier: Focus.Barrier.Input_Hover_Spatial, focusModulePriority: ProjectModuleFocusPriority.GameDialog, coopState: parseCoopState(props.coopState), send, onClose: () => this.setState({ reporter: false }) }))));
    }
    renderFriends(s, joining) {
        if (s.friendsAvailable !== true) {
            return preact.h(Empty, { text: 'Steam friends offline', subText: 'Check Steam and press Refresh, or join with a room code.' });
        }
        const friends = this.filtered(s.friends || []);
        const hosting = friends.filter((f) => Boolean(f.lobby) && f.playing !== false);
        const playing = friends.filter((f) => !f.lobby && f.playing);
        const total = (s.friends || []).filter((f) => (Boolean(f.lobby) && f.playing !== false) || f.playing).length;
        return preact.h("div", { className: 'CoopMenu_section' },
            preact.h(SectionHeader, { text: 'Friends hosting a zoo' }),
            total > 6 &&
                preact.h(InputField, { rootClassName: 'CoopMenu_search', isSearch: true, hasClearOption: true, promptText: literal('Search friends'), text: this.state.search, onChange: (e) => this.setState({ search: e.text }), onClear: () => this.setState({ search: '' }) }),
            hosting.map((f) => this.friendRow(f, s, 'Hosting', this.joinAction(f, s, joining))),
            hosting.length === 0 &&
                preact.h(Empty, { text: 'No friends hosting', subText: 'Ask a friend to host from their Co-op menu, then press Refresh.' }),
            playing.length > 0 && preact.h(SectionHeader, { text: 'Playing, not hosting' }),
            playing.map((f) => this.friendRow(f, s, 'In game', null)));
    }
    friendRow(f, s, detail, action) {
        return preact.h("div", { className: classNames('CoopMenu_row', { JoinFriends_muted: !f.lobby }), key: f.id },
            preact.h(CoopAvatar, { id: f.id, name: f.name, has: Boolean(s.avatars && s.avatars[f.id]) }),
            preact.h("div", { className: 'CoopMenu_rowText' },
                preact.h("div", { className: 'CoopMenu_name' }, f.name),
                preact.h("div", { className: 'CoopMenu_detail' },
                    preact.h("span", { className: classNames('CoopMenu_dot', { playing: f.playing || Boolean(f.lobby) }) }),
                    detail)),
            action);
    }
    joinAction(f, s, joining) {
        if (joining && this.state.joiningLobby === f.lobby) {
            return preact.h(LoadingSpinner, { rootClassName: 'CoopMenu_spinner', modifiers: 'show brown' });
        }
        return preact.h(Button, { label: literal('Join'), modifiers: 'autoWidth', disabled: !s.canJoin || joining, onSelect: () => this.joinLobby(f.lobby) });
    }
    filtered(list) {
        const term = this.state.search.trim().toLowerCase();
        return term === '' ? list : list.filter((f) => String(f.name).toLowerCase().indexOf(term) >= 0);
    }
    joinLobby(lobby) {
        this.setState({ joiningLobby: lobby });
        send('joinlobby', lobby);
    }
    joinWithCode(code) {
        const trimmed = String(code || '').trim();
        if (trimmed !== '') {
            this.setState({ joinCode: trimmed, joiningLobby: undefined });
            send('join', trimmed);
        }
    }
    refresh = () => {
        send('refresh');
        this.setState({ refreshedAt: Date.now() });
        clearTimeout(this._timer);
        this._timer = setTimeout(() => this.setState({}), REFRESH_MS);
    };
});
