// PZ2-Coop: in-game Feedback & Issue Reporter (served as UIGameface/js/project/modules/PZ2Coop/BugReporter.js).
// Opened from the Co-op menu (CoopMenu.js, Settings tab) and from the main-menu crash notice (JoinFriends.js).
// Flow: send('report_info') -> version.dll lists recent Steam screenshots with thumbnails and log sizes
// (pz2coopState.reportInfo); send('report_screenshot') -> Steam screenshot, then a fresh report_info;
// send('report_submit', packReport(...)) -> version.dll uploads scrubbed logs + chosen screenshots to the
// PZ2-Coop report server (pz2coopState.reportResult).
// No dependency on CoopMenu.js (CoopMenu imports this module).
import * as preact from '/js/common/lib/preact.js';
import * as Focusable from '/js/common/components/Focusable.js';
import * as Focus from '/js/common/core/Focus.js';
import { classNames } from '/js/common/lib/classnames.js';
import { loadCSS } from '/js/common/util/CSSUtil.js';
import * as Input from '/js/common/core/Input.js';
import { InputName } from '/js/common/core/InputTypes.js';
import { ControlContextPriority } from '/js/config/ControlContextPriority.js';
import { Canvas } from '/js/common/components/Canvas.js';
import * as RadialMenuAccess from '/js/project/modules/RadialMenu/RadialMenuAccess.js';
import { InputField } from '/js/project/components/InputField.js';
import { LoadingSpinner } from '/js/project/components/LoadingSpinner.js';
loadCSS('project/components/PZ2Coop/BugReporter');

// [name sent to the server (must match bug_report.cpp and worker.js), icon, includes logs by default, details prompt]
const TYPES = [
    ['Bug Report', 'IconWarning', true, 'What happened? What were you and your friends doing? Can you make it happen again?'],
    ['Crash / Performance', 'Icon_LoadingTip', true, 'When did it crash or slow down? What were you doing just before?'],
    ['Feature Request', 'Icon_FancyStarFill', false, 'What would you like added or improved, and how would it help?'],
    ['Co-op Sync / Multiplayer', 'IconPeople', true, 'What did you see, and what did your friend see? Who was hosting?'],
    ['UI & UX Feedback', 'Icon_Eye_Visible', false, 'Which screen or button, and what would make it clearer or easier?'],
    ['Question / General', 'Icon_FaceHappy', false, 'Ask us anything, or tell us how co-op is going.'],
];
export const REPORT_CATEGORIES = TYPES.map((t) => t[0]);
const CRASH_CATEGORIES = ['Bug Report', 'Crash / Performance'];
const MAX_SHOTS = 5;
const MAX_TITLE = 120;
const MAX_DESCRIPTION = 2000;

function literal(text) {
    return `[STRING_LITERAL:Value=|${String(text).replace(/[|[\]<>&]/g, '')}|]`;
}

function icon(name, className) {
    return preact.h("img", { className, src: `img/icons/${name}.svg` });
}

// Send button names what is being sent (falls back to "Send Feedback").
export function sendLabel(category) {
    return {
        'Bug Report': 'Send Bug Report',
        'Crash / Performance': 'Send Crash Report',
        'Feature Request': 'Send Request',
        'Co-op Sync / Multiplayer': 'Send Bug Report',
        'Question / General': 'Send Question',
    }[category] || 'Send Feedback';
}

// Title needs at least 3 visible characters (the report server enforces the same).
export function canSubmitReport(title) {
    return String(title || '').trim().length >= 3;
}

// UI -> Lua -> version.dll payload: encodeURIComponent'd "category|title|description|shot,shot|crash|logs".
// encodeURIComponent leaves no '|', '"' or '\' behind, so the fields survive the Lua and JSON hops as-is.
export function packReport(r) {
    const shots = (r.shots || []).filter((n) => /^\d{14}_\d+\.jpg$/.test(n)).slice(0, 5);
    return [
        encodeURIComponent(r.category),
        encodeURIComponent(String(r.title || '').trim().slice(0, 120)),
        encodeURIComponent(String(r.description || '').slice(0, 2000)),
        shots.join(','),
        r.includeCrash ? '1' : '0',
        r.includeLogs ? '1' : '0',
    ].join('|');
}

// Clipboard edit of a reporter text box (UI-05): replaces [start, end) with insert, kept under max characters.
// The game InputField reverts any value holding '|', and the one-line Title gets spaces for line breaks.
export function spliceText(value, start, end, insert, max, singleLine) {
    const v = String(value || '');
    const a = Math.max(0, Math.min(start ?? v.length, v.length));
    const b = Math.max(a, Math.min(end ?? a, v.length));
    let clean = String(insert || '').replace(/\r/g, '').replace(/\|/g, '/');
    if (singleLine) {
        clean = clean.replace(/\n/g, ' ');
    }
    const room = Math.max(0, max - (v.length - (b - a)));
    const ins = clean.slice(0, room);
    return { value: v.slice(0, a) + ins + v.slice(b), caret: a + ins.length };
}

// Ctrl+A/C/V/X key codes the reporter handles itself (the game's web view has no clipboard).
const CLIP_KEYS = { 65: 'all', 67: 'copy', 86: 'paste', 88: 'cut' };

// Standard base64 -> byte array (Gameface has no atob).
export function decodeBase64Bytes(text) {
    const b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    const out = [];
    let buffer = 0;
    let bits = 0;
    for (let i = 0; i < text.length && text[i] !== '='; ++i) {
        const v = b64.indexOf(text[i]);
        if (v < 0) {
            continue;
        }
        buffer = ((buffer << 6) | v) & 0xFFFFFF;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push((buffer >> bits) & 0xFF);
        }
    }
    return out;
}

// Mouse and controller clickable box, styled entirely by this module (no game button skin).
const Pressable = Focusable.decorate(class Pressable extends preact.Component {
    handleInput(e) {
        if (e.inputName == InputName.Select && e.button && e.button.isPressed()) {
            this.press();
            return true;
        }
        return false;
    }
    press = () => {
        if (!this.props.disabled) {
            this.props.onPress?.();
        }
    };
    render(props) {
        // Game focus is a `focused` prop, not DOM :focus, so mark it with a class for controller users.
        return preact.h("div", { className: classNames(props.className, { disabled: props.disabled, focused: props.focused }), onClick: this.press }, props.children);
    }
});

// D-pad Up/Down target in reading order: rows top to bottom (tops within 12 px share a row), then left to right.
// items: [{ key, x, y }]; returns the key after (dir 1) or before (dir -1) `current`, or undefined at the ends.
export function readingOrderNext(items, current, dir) {
    const sorted = items.slice().sort((a, b) => (Math.abs(a.y - b.y) < 12 ? a.x - b.x : a.y - b.y));
    const i = sorted.findIndex((it) => it.key === current);
    return i < 0 ? undefined : sorted[i + dir]?.key;
}

function pressable(className, onPress, children, disabled) {
    return preact.h(Pressable, { focusableIfEmpty: true, className, onPress, disabled }, children);
}

function checkRow(label, on, disabled, onToggle) {
    return pressable('BugReporter_check', () => onToggle(!on), [
        preact.h("div", { className: classNames('BugReporter_box', { on }) }, on && icon('Icon_Tick', 'BugReporter_boxTick')),
        preact.h("div", { className: 'BugReporter_checkLabel' }, label),
    ], disabled);
}

// Screenshot thumbnail painted on the game's Canvas with fillRect, as CoopAvatar draws Steam pictures.
class ShotThumb extends preact.Component {
    _rgb = null;
    render(props) {
        const shot = props.shot;
        this._rgb = shot.rgb ? decodeBase64Bytes(shot.rgb) : null;
        const ok = this._rgb && shot.w > 0 && shot.h > 0 && this._rgb.length >= shot.w * shot.h * 3;
        return preact.h("div", { className: 'BugReporter_thumb' },
            ok ? preact.h(Canvas, { rootClassName: 'BugReporter_thumbCanvas', onDraw: this.draw, data: shot.name })
                : preact.h("div", { className: 'BugReporter_thumbEmpty' }, 'No preview'));
    }
    draw = (ctx) => {
        const { w, h } = this.props.shot;
        const rgb = this._rgb;
        if (!rgb) {
            return;
        }
        const cw = ctx.canvas.width / w;
        const ch = ctx.canvas.height / h;
        for (let y = 0; y < h; ++y) {
            for (let x = 0; x < w; ++x) {
                const p = (y * w + x) * 3;
                ctx.fillStyle = `rgb(${rgb[p]},${rgb[p + 1]},${rgb[p + 2]})`;
                ctx.fillRect(Math.floor(x * cw), Math.floor(y * ch), Math.ceil(cw), Math.ceil(ch));
            }
        }
    };
}

// Props: coopState (parsed pz2coopState), send(cmd, arg), onClose, category (initial), attachCrash (bool).
export const BugReporterModal = Focusable.decorate(class BugReporterModal extends preact.Component {
    _componentName = 'UI_PZ2BugReporter';
    _radialRequestName = Symbol('UI_PZ2BugReporter');
    _timers = [];
    _before = null; // screenshot names listed before "Take Screenshot"
    constructor(props) {
        super(props);
        const category = REPORT_CATEGORIES.indexOf(props.category) >= 0 ? props.category : REPORT_CATEGORIES[0];
        // includeCrash / includeLogs stay null until the player toggles them; until then the type decides.
        this.state = { title: '', description: '', category, shots: [], includeCrash: props.attachCrash ? true : null, includeLogs: null, menu: false, confirm: false, submitted: false };
    }
    componentWillMount() {
        Input.createExtendedUIControlContext(this._componentName, ControlContextPriority.SaveLoadMenu, true, () => {
            Input.getControlContext(this._componentName)?.enable();
        });
        RadialMenuAccess.requestRadialDisable(this._radialRequestName);
        this.props.send('report_info');
    }
    // Text box keys (UI-05). Game InputFieldBase confirms on every Enter (window keydown): Shift+Enter must reach
    // the textarea as a newline. Ctrl+A/C/X/V: the web view has no clipboard, so copy/paste go through
    // version.dll (report_clip_set / report_clip_get -> pz2coopState.reportClip).
    _onKey = (e) => {
        const el = e.target;
        if (!el || (el.tagName != 'TEXTAREA' && el.tagName != 'INPUT')) {
            return;
        }
        if (e.keyCode == 13 && e.shiftKey && el.tagName == 'TEXTAREA') {
            e.stopImmediatePropagation();
            return;
        }
        const action = e.ctrlKey && !e.altKey ? CLIP_KEYS[e.keyCode] : undefined;
        if (!action) {
            return;
        }
        e.preventDefault();
        e.stopImmediatePropagation();
        if (action == 'all') {
            el.select();
            return;
        }
        const value = String(el.value || '');
        const start = el.selectionStart ?? 0;
        const end = el.selectionEnd ?? value.length;
        if (action == 'paste') {
            this._paste = { el, start, end, seq: this.props.coopState?.reportClip?.seq };
            this.props.send('report_clip_get');
        } else if (end > start) {
            this.props.send('report_clip_set', encodeURIComponent(value.slice(start, end)));
            if (action == 'cut') {
                this.setFieldText(el, spliceText(value, start, end, '', Infinity, false));
            }
        }
    };
    // Writes the box the way typing does: the game InputField reads the value on its 'input' event.
    setFieldText(el, r) {
        el.value = r.value;
        el.setSelectionRange?.(r.caret, r.caret);
        let ev;
        try {
            ev = new Event('input', { bubbles: true });
        } catch (_) {
            ev = document.createEvent('Event');
            ev.initEvent('input', true, false);
        }
        el.dispatchEvent(ev);
    }
    applyPaste() {
        const clip = this.props.coopState?.reportClip;
        const p = this._paste;
        if (!p || !clip || clip.seq == p.seq) {
            return;
        }
        this._paste = null;
        let text = '';
        try {
            text = decodeURIComponent(clip.text || '');
        } catch (_) {
            return;
        }
        const multiline = p.el.tagName == 'TEXTAREA';
        if (text) {
            this.setFieldText(p.el, spliceText(p.el.value, p.start, p.end, text, multiline ? MAX_DESCRIPTION : MAX_TITLE, !multiline));
        }
    }
    componentDidMount() {
        window.addEventListener('keydown', this._onKey, true);
    }
    componentWillUnmount() {
        window.removeEventListener('keydown', this._onKey, true);
        this._timers.forEach(clearTimeout);
        document.body.style.opacity = '';
        Input.getControlContext(this._componentName)?.destroy();
        RadialMenuAccess.clearRadialDisable(this._radialRequestName);
        this.props.send('report_close');
    }
    componentDidUpdate() {
        this.applyPaste();
        const shots = this.props.coopState?.reportInfo?.shots;
        if (!this._before || !shots) {
            return;
        }
        const taken = shots.find((s) => this._before.indexOf(s.name) < 0);
        if (taken) {
            this._before = null;
            if (this.state.shots.length < MAX_SHOTS) {
                this.setState({ shots: [...this.state.shots, taken.name] });
            }
        }
    }
    handleInput(e) {
        if (e.inputName == InputName.Cancel && e.button && e.button.isPressed()) {
            if (this.state.menu || this.state.confirm) {
                this.setState({ menu: false, confirm: false });
            } else {
                this.requestClose();
            }
            return true;
        }
        // Spatial navigation skips Details, thumbnails and checkboxes in this two-column layout, so Up/Down walk
        // the controls in reading order instead (Left/Right stay spatial). An open Type menu walks only its options.
        if ((e.inputName == InputName.Up || e.inputName == InputName.Down) && e.button && e.button.isPressed(true)) {
            // InputFields focus a nested skin: climb to the control that is a direct child of this modal.
            let current = Focus.get();
            while (current && Focus.getParentFocusKey(current) !== this.props.focusKey) {
                current = Focus.getParentFocusKey(current);
            }
            if (!current) {
                return false;
            }
            // shortcut: one D-pad press can reach here twice (once per active control context) and skip a control;
            // drop repeats within 90 ms. Upgrade if the engine exposes a per-press id.
            const now = Date.now();
            if (now - (this._navAt || 0) < 90) {
                return true;
            }
            this._navAt = now;
            const items = [];
            for (const child of Focus.__getChildren(this.props.focusKey)) {
                const base = Focus.getFocusableBase(child.focusKey);
                if (!child.focusable || !base || !base.isConnected) {
                    continue;
                }
                const inMenu = base.classList.contains('BugReporter_option') || base.classList.contains('BugReporter_typeButton');
                if (this.state.menu && !inMenu) {
                    continue;
                }
                const r = base.getBoundingClientRect();
                items.push({ key: child.focusKey, x: r.left, y: r.top });
            }
            const next = readingOrderNext(items, current, e.inputName == InputName.Down ? 1 : -1);
            if (next !== undefined) {
                Focus.set(next, Focus.ChangeReason.Spatial);
            }
            return true;
        }
        return false;
    }
    close = () => {
        this.props.onClose?.(this.state.submitted && this.result()?.ok === true);
    };
    requestClose = () => {
        const dirty = !this.state.submitted && (this.state.title.trim() || this.state.description.trim());
        if (dirty) {
            this.setState({ confirm: true, menu: false });
        } else {
            this.close();
        }
    };
    result() {
        const s = this.props.coopState || {};
        return this.state.submitted ? s.reportResult || { sending: true } : null;
    }
    type() {
        return TYPES[REPORT_CATEGORIES.indexOf(this.state.category)];
    }
    includeCrash() {
        return this.state.includeCrash ?? CRASH_CATEGORIES.indexOf(this.state.category) >= 0;
    }
    includeLogs() {
        return this.state.includeLogs ?? this.type()[2];
    }
    // The whole game UI is hidden for the capture frame so the screenshot shows the zoo, not this window.
    takeScreenshot = () => {
        const info = this.props.coopState?.reportInfo;
        this._before = (info?.shots || []).map((s) => s.name);
        document.body.style.opacity = '0';
        this._timers.push(setTimeout(() => this.props.send('report_screenshot'), 250));
        this._timers.push(setTimeout(() => {
            document.body.style.opacity = '';
        }, 1000));
    };
    addShot(name) {
        if (this.state.shots.length < MAX_SHOTS) {
            this.setState({ shots: [...this.state.shots, name] });
        }
    }
    removeShot(name) {
        this.setState({ shots: this.state.shots.filter((n) => n !== name) });
    }
    submit = () => {
        if (!canSubmitReport(this.state.title) || this.result()?.sending) {
            return;
        }
        this.props.send('report_submit', packReport({
            category: this.state.category,
            title: this.state.title,
            description: this.state.description,
            shots: this.state.shots,
            includeCrash: this.includeCrash() && Boolean(this.props.coopState?.reportInfo?.crash),
            includeLogs: this.includeLogs(),
        }));
        this.setState({ submitted: true, menu: false });
    };
    // Lua forgets the failed result, so the next submit shows "Sending" instead of the old error.
    retry = () => {
        this.props.send('report_reset');
        this.setState({ submitted: false });
    };
    render(props) {
        const info = (props.coopState || {}).reportInfo;
        const result = this.result();
        return preact.h("div", { className: 'BugReporter_modal' },
                preact.h("div", { className: 'BugReporter_header' },
                    icon('IconWarning', 'BugReporter_headerIcon'),
                    preact.h("div", { className: 'BugReporter_headerText' },
                        preact.h("div", { className: 'BugReporter_heading' }, 'Feedback & Issue Reporter'),
                        preact.h("div", { className: 'BugReporter_subheading' }, 'Share a bug, feature request, or co-op feedback with the team')),
                    pressable('BugReporter_close', this.requestClose, '×')),
                preact.h("img", { className: 'BugReporter_torn', src: 'img/icons/PZ2Coop_Torn.svg' }),
                result && !result.sending ? this.renderResult(result) : this.renderForm(info, Boolean(result && result.sending)));
    }
    renderForm(info, sending) {
        const state = this.state;
        const ready = canSubmitReport(state.title);
        return [
            preact.h("div", { key: 'body', className: 'BugReporter_body' },
                preact.h("div", { className: 'BugReporter_left' },
                    preact.h("div", { className: 'BugReporter_label' }, 'Title'),
                    preact.h(InputField, { rootClassName: 'BugReporter_input BugReporter_title', promptText: literal('Paths vanish for my friend when building queue'), text: state.title, maxInputLength: MAX_TITLE, oskTitle: 'Title', defaultFocus: true, disabled: sending, onChange: (e) => this.setState({ title: e.text }) }),
                    preact.h("div", { className: 'BugReporter_labelRow' },
                        preact.h("div", { className: 'BugReporter_label' }, 'Details'),
                        preact.h("div", { className: 'BugReporter_counter' }, `${state.description.length} / ${MAX_DESCRIPTION}`)),
                    // Keyed by type: InputField must remount to pick up the new prompt.
                    preact.h(InputField, { key: state.category, rootClassName: 'BugReporter_input BugReporter_description', multiline: true, promptText: literal(this.type()[3]), text: state.description, maxInputLength: MAX_DESCRIPTION, oskTitle: 'Details', disabled: sending, onChange: (e) => this.setState({ description: e.text }) }),
                    this.renderAttachments(info, sending)),
                preact.h("div", { className: 'BugReporter_right' },
                    preact.h("div", { className: 'BugReporter_label' }, 'Type / Tag'),
                    pressable('BugReporter_typeButton', () => this.setState({ menu: !state.menu }), [
                        icon(this.type()[1], 'BugReporter_typeIcon'),
                        preact.h("div", { className: 'BugReporter_typeName' }, state.category),
                        icon('Icon_Arrow_Down', 'BugReporter_chevron'),
                    ], sending),
                    state.menu && preact.h("div", { className: 'BugReporter_menu' },
                        TYPES.map(([name, iconName]) => pressable(classNames('BugReporter_option', { active: name === state.category }), () => this.setState({ category: name, menu: false }), [
                            icon(iconName, 'BugReporter_typeIcon'),
                            preact.h("div", { className: 'BugReporter_typeName' }, name),
                        ]))))),
            preact.h("div", { key: 'footer', className: 'BugReporter_footer' },
                state.confirm
                    ? [
                        pressable('BugReporter_pill', () => this.setState({ confirm: false }), 'Keep editing'),
                        preact.h("div", { className: 'BugReporter_status' }, 'Discard draft?'),
                        pressable('BugReporter_pill solid', this.close, 'Discard'),
                    ]
                    : [
                        pressable('BugReporter_pill', this.requestClose, 'Cancel'),
                        preact.h("div", { className: 'BugReporter_status' }, ready ? 'Report will be posted to GitHub & Discord' : 'Add a title (3+ chars)'),
                        sending
                            ? preact.h("div", { className: 'BugReporter_sending' },
                                preact.h(LoadingSpinner, { rootClassName: 'CoopMenu_spinner', modifiers: 'show brown' }),
                                'Sending...')
                            : pressable('BugReporter_pill solid', this.submit, [icon('Icon_Tick', 'BugReporter_pillIcon'), sendLabel(state.category)], !info || !ready),
                    ]),
        ];
    }
    renderAttachments(info, sending) {
        const chosen = this.state.shots;
        const shots = (info && info.shots) || [];
        const full = chosen.length >= MAX_SHOTS;
        const picked = shots.filter((s) => chosen.indexOf(s.name) >= 0);
        const others = shots.filter((s) => chosen.indexOf(s.name) < 0);
        const empty = [];
        for (let i = picked.length; i < MAX_SHOTS; ++i) {
            empty.push(preact.h("div", { className: 'BugReporter_slot', key: `slot${i}` }, '+'));
        }
        return preact.h("div", { className: 'BugReporter_card' },
            preact.h("div", { className: 'BugReporter_labelRow' },
                preact.h("div", { className: 'BugReporter_label' }, `Screenshots (${chosen.length}/${MAX_SHOTS})`),
                pressable('BugReporter_pill small', this.takeScreenshot, 'Take Screenshot', sending || !info || full)),
            preact.h("div", { className: 'BugReporter_shots' },
                picked.map((shot) => preact.h("div", { className: 'BugReporter_shot', key: shot.name },
                    preact.h(ShotThumb, { shot }),
                    pressable('BugReporter_remove', () => this.removeShot(shot.name), '×', sending))),
                empty),
            // Earlier Steam screenshots (F12): click one to attach it.
            !full && others.length > 0 && preact.h("div", { className: 'BugReporter_hint' }, 'Recent screenshots (select to attach)'),
            !full && others.length > 0 && preact.h("div", { className: 'BugReporter_shots recent' },
                others.slice(0, MAX_SHOTS).map((shot) => preact.h("div", { className: 'BugReporter_shot', key: shot.name },
                    pressable('BugReporter_pick', () => this.addShot(shot.name), preact.h(ShotThumb, { shot }), sending)))),
            info && info.crash && checkRow(`Attach last crash log (${info.crash})`, this.includeCrash(), sending, (on) => this.setState({ includeCrash: on })),
            checkRow(`Include session logs (diag.log, ${info ? `${info.logsKb} KB` : '...'} — personal info removed)`, this.includeLogs(), sending, (on) => this.setState({ includeLogs: on })));
    }
    renderResult(result) {
        const ok = result.ok === true;
        return [
            preact.h("div", { key: 'body', className: 'BugReporter_result' },
                preact.h("div", { className: classNames('BugReporter_resultTitle', { error: !ok }) }, ok ? 'Feedback sent. Thank you!' : 'The report could not be sent.'),
                preact.h("div", { className: 'BugReporter_hint' }, ok
                    ? result.url || 'The developer has your report.'
                    : `${result.error || 'Unknown error'}. Check your internet connection and try again, or open your logs folder to attach them on GitHub yourself.`),
                ok && result.url && preact.h("div", { className: 'BugReporter_linkRow' },
                    pressable('BugReporter_pill', () => this.props.send('report_open'), 'Open'),
                    pressable('BugReporter_pill', () => this.props.send('report_copy'), [icon('Icon_Copy', 'BugReporter_pillIcon dark'), 'Copy']))),
            preact.h("div", { key: 'footer', className: 'BugReporter_footer' },
                !ok && pressable('BugReporter_pill', () => this.props.send('report_bug'), 'Open Logs Folder'),
                !ok && pressable('BugReporter_pill', this.retry, 'Try Again'),
                preact.h("div", { className: 'BugReporter_status' }),
                pressable('BugReporter_pill solid', this.close, 'Close')),
        ];
    }
});
