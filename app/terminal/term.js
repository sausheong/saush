// Answer a terminal background query using the active Saush palette.
const setBackground = hterm.VT.OSC['11'];
hterm.VT.OSC['11'] = function(state) {
    if (state.args[0] !== '?')
        return setBackground.call(this, state);
    const color = lib.colors.rgbToX11(this.terminal.getBackgroundColor());
    if (color)
        this.terminal.io.sendString('\x1b]11;' + color + '\x1b\\');
};

hterm.defaultStorage = new lib.Storage.Memory();
window.onload = async function() {
    await lib.init();
    window.term = new hterm.Terminal();

    // make everything invisible so as to not be embarrassing
    term.getPrefs().set('background-color', 'transparent');
    term.getPrefs().set('foreground-color', 'transparent');
    term.getPrefs().set('cursor-color', 'transparent');

    term.getPrefs().set('terminal-encoding', 'iso-2022');
    term.getPrefs().set('enable-resize-status', false);
    term.getPrefs().set('copy-on-select', false);
    term.getPrefs().set('enable-clipboard-notice', false);
    term.getPrefs().set('user-css-text', termCss);
    term.getPrefs().set('screen-padding-size', 4);
    // Creating and preloading the <audio> element for this sometimes hangs WebKit on iOS 16 for some reason. Can be most easily reproduced by resetting a simulator and starting the app. System logs show Fig hanging while trying to do work.
    term.getPrefs().set('audible-bell-sound', '');

    term.onTerminalReady = onTerminalReady;
    term.decorate(document.getElementById('terminal'));
};

var termCss = `
x-screen {
    background: transparent !important;
    overflow: hidden !important;
    -webkit-tap-highlight-color: transparent;
}
x-row {
  text-rendering: optimizeLegibility;
  font-variant-ligatures: normal;
}
.uri-node {
  text-decoration: underline;
}
`;

function onTerminalReady() {

// Shorthand for JS -> native IPC
const native = new Proxy({}, {
    get(obj, prop) {
        return (...args) => {
            if (args.length == 0)
                args = null;
            else if (args.length == 1)
                args = args[0];
            webkit.messageHandlers[prop].postMessage(args);
        };
    },
});

// Functions for native -> JS
window.exports = {};

term.io.push();
term.reset();

let oldProps = {};
function syncProp(name, value) {
    if (oldProps[name] !== value) {
        oldProps[name] = value;
        native.propUpdate(name, value);
    }
}
let lastMatch = -1;
let lastQuery = '';
let markedRow;
exports.clearFind = () => {
    if (markedRow) markedRow.style.outline = '';
    markedRow = undefined;
    lastQuery = '';
};
exports.findRow = (query, direction) => {
    const count = term.getRowCount();
    if (!query || !count) return 0;
    const needle = query.toLocaleLowerCase();
    const start = lastQuery === needle ? lastMatch : (direction > 0 ? -1 : 0);
    for (let offset = 1; offset <= count; offset++) {
        const row = (start + direction * offset + count) % count;
        if (term.getRowText(row).toLocaleLowerCase().includes(needle)) {
            exports.clearFind();
            lastQuery = needle;
            lastMatch = row;
            term.scrollPort_.scrollRowToTop(row);
            markedRow = term.getRowNode(row);
            markedRow.style.outline = '1px solid currentColor';
            return row + 1;
        }
    }
    exports.clearFind();
    return 0;
};
let hand = null;
let baseFont;
let inertia = 0;
let copyDeadline = 0;
let gesture = null;
function updateHand() {
    const active = !!hand && term.screen_ === term.alternateScreen_;
    const controls = active && hand.ready;
    if (oldProps.handControls !== controls) {
        cancelAnimationFrame(inertia);
        gesture = null;
        copyDeadline = 0;
    }
    if (active !== oldProps.handFont && baseFont) {
        oldProps.handFont = active;
        term.getPrefs().set('font-size', baseFont + (active ? 2 : 0));
    }
    syncProp('handControls', controls);
    syncProp('handScrolled', controls && hand.scrolled);
}
hterm.VT.OSC['777'] = function(state) {
    const value = state.args[0];
    const status = /^saush-status=(Working|Needs input|Done|Failed|Ready)$/.exec(value);
    if (status) syncProp('programStatus', status[1]);
    const ui = /^saush-hand=(\d{1,3}),(true|false),(true|false)$/.exec(value);
    if (ui) hand = {bottom: Number(ui[1]), scrolled: ui[2] === 'true', ready: ui[3] === 'true'};
    // Only accept one reply to a recent touch. Never enable general OSC 52.
    if (value.startsWith('saush-copy=') && value.length < 350000 &&
        performance.now() < copyDeadline && oldProps.handControls) {
        copyDeadline = 0;
        native.handCopy(value.slice('saush-copy='.length));
    }
};
let decoder = new TextDecoder();
const applicationMouseScrolling = () => term.screen_ === term.alternateScreen_ &&
    term.vt.mouseReport !== term.vt.MOUSE_REPORT_DISABLED;
exports.write = (data) => {
    const wasAlternate = term.screen_ === term.alternateScreen_;
    term.io.writeUTF16(decoder.decode(lib.codec.stringToCodeUnitArray(data)));
    if (wasAlternate && term.screen_ !== term.alternateScreen_) {
        hand = null;
        syncProp('programStatus', '');
    }
    updateHand();
    syncProp('applicationMouseScrolling', applicationMouseScrolling());
    syncProp('applicationCursor', term.keyboard.applicationCursor);
};
term.io.sendString = term.io.onVTKeyStroke = (data) => {
    native.sendInput(data);
};

// hterm size updates native size
term.io.onTerminalResize = () => native.resize();
exports.getSize = () => [term.screenSize.width, term.screenSize.height];

// selection, copying
term.scrollPort_.screen_.contentEditable = false;
term.blur();
term.focus();
exports.copy = () => term.copySelectionToClipboard();

// focus
// This listener blocks blur events that come in because the webview has lost first responder
term.scrollPort_.screen_.addEventListener('blur', (e) => {
    if (e.target.ownerDocument.activeElement == e.target) {
        e.stopPropagation();
    }
}, {capture: true});
term.scrollPort_.screen_.addEventListener('mousedown', (e) => {
    // Taps while there is a selection should be left to the selection view
    if ((document.getSelection().rangeCount != 0) &&
        (!document.getSelection().isCollapsed)) return;
    native.focus();
});
exports.setFocused = (focus) => {
    if (focus)
        term.focus();
    else
        term.blur();
};
term.scrollPort_.screen_.addEventListener('focus', (e) => native.syncFocus());

// scrolling
// Disable hterm builtin touch scrolling
// The alternate screen has no native scrollback. Send row deltas to Hand
// and let its viewport own both scrolling and hit testing after reflow.
function handWheel(rows) {
    if (!rows || !oldProps.handControls || !applicationMouseScrolling()) return;
    const sequence = rows > 0 ? '\x1b[<65;1;1M' : '\x1b[<64;1;1M';
    native.sendInput(sequence.repeat(Math.min(12, Math.abs(rows))));
}
function glide(speed) {
    let remainder = 0;
    let previous = performance.now();
    function step(now) {
        if (!oldProps.handControls || !applicationMouseScrolling() || Math.abs(speed) < 0.004) return;
        const elapsed = Math.min(40, now - previous);
        previous = now;
        speed *= Math.exp(-elapsed / 180);
        remainder += speed * elapsed;
        const rows = Math.trunc(remainder);
        remainder -= rows;
        handWheel(rows);
        inertia = requestAnimationFrame(step);
    }
    inertia = requestAnimationFrame(step);
}
function handTouch(e, screen) {
    if (!e.isTrusted || !oldProps.handControls || !applicationMouseScrolling()) return false;
    if (e.touches.length > 1) {
        gesture = null;
        return false;
    }
    const touch = e.touches[0] || e.changedTouches[0];
    if (!touch) return false;
    const now = performance.now();
    const cell = term.scrollPort_.characterSize;
    if (e.type === 'touchstart') {
        cancelAnimationFrame(inertia);
        copyDeadline = 0;
        const rect = screen.getBoundingClientRect();
        const row = Math.max(1, Math.floor((touch.clientY - rect.top - 4) / cell.height) + 1);
        const col = Math.max(1, Math.floor((touch.clientX - rect.left - 4) / cell.width) + 1);
        gesture = {id: touch.identifier, row, col, start: now, time: now, y: touch.clientY,
            origin: touch.clientY, x: touch.clientX, speed: 0, moved: false, rest: 0,
            input: row > term.screenSize.height - hand.bottom && hand.bottom <= 5};
    }
    const g = gesture;
    if (!g || g.id !== touch.identifier) return false;
    e.preventDefault();
    const dy = g.origin - touch.clientY;
    if (Math.abs(dy) > 7 || Math.abs(g.x - touch.clientX) > 8) g.moved = true;
    if (e.type === 'touchmove' && g.moved && !g.input) {
        const delta = (g.y - touch.clientY) / cell.height;
        g.speed = 0.4 * g.speed + 0.6 * delta / Math.max(8, now - g.time);
        g.time = now;
        g.y = touch.clientY;
        g.rest += delta;
        const rows = Math.trunc(g.rest);
        g.rest -= rows;
        handWheel(rows);
    } else if (e.type === 'touchend') {
        gesture = null;
        if (!g.moved) {
            const hold = now - g.start >= 450;
            if (hold || g.row > 1) copyDeadline = now + 900;
            // Modified SGR clicks distinguish intentional Hand actions from
            // incidental mouse events synthesized by the terminal.
            native.sendInput('\x1b[<' + (hold ? 24 : 16) + ';' + g.col + ';' + g.row + 'M');
            if (g.input || g.row === 1) native.focus();
        } else if (g.input && dy < -24) {
            native.handDismiss();
        } else if (!g.input && now - g.time < 80 && hand.bottom <= 5) {
            glide(Math.max(-0.12, Math.min(0.12, g.speed)));
        }
    }
    return true;
}
term.scrollPort_.screen_.addEventListener('touchcancel', () => { gesture = null; });
let wheelTouch = null;
term.scrollPort_.onTouch = (e) => {
    const screen = term.scrollPort_.screen_;
    if (handTouch(e, screen)) return true;
    const touch = e.touches.length === 1 && e.touches[0];
    if (!touch || !applicationMouseScrolling() || !screen.ownerDocument.getSelection().isCollapsed) {
        wheelTouch = null;
    } else if (e.type === 'touchstart') {
        wheelTouch = {id: touch.identifier, y: touch.clientY};
    } else if (e.type === 'touchmove' && wheelTouch && wheelTouch.id === touch.identifier) {
        const cell = term.scrollPort_.characterSize;
        const step = Math.max(12, 3 * cell.height);
        const distance = wheelTouch.y - touch.clientY;
        const ticks = Math.trunc(distance / step);
        if (ticks) {
            const rect = screen.getBoundingClientRect();
            const col = Math.floor((touch.clientX - rect.left) / cell.width) + 1;
            const row = Math.floor((touch.clientY - rect.top) / cell.height) + 1;
            for (let i = 0; i < Math.min(Math.abs(ticks), 12); i++) {
                term.vt.onTerminalMouse_({
                    type: 'wheel', deltaY: Math.sign(ticks),
                    terminalColumn: Math.max(1, Math.min(term.screenSize.width, col)),
                    terminalRow: Math.max(1, Math.min(term.screenSize.height, row)),
                    preventDefault() {},
                });
            }
            wheelTouch.y = touch.clientY + distance % step;
            e.preventDefault();
            return;
        }
    }
    // Convince hterm that we called preventDefault() and that it shouldn't do more handling, but don't actually call it because that would break text selection
    Object.defineProperty(e, 'defaultPrevented', {value: true});
};
// Scroll to bottom wrapper
exports.scrollToBottom = () => {
    if (oldProps.handControls) {
        cancelAnimationFrame(inertia);
        native.sendInput('\x1b[33~');
    } else term.scrollEnd();
};
// Set scroll position
exports.newScrollTop = (y) => {
    // two lines instead of one because the value you read out of scrollTop can be different from the value you write into it
    term.scrollPort_.screen_.scrollTop = y;
    lastScrollTop = term.scrollPort_.screen_.scrollTop;
};

// Send scroll height and position to native code
let lastScrollHeight, lastScrollTop;
function syncScroll() {
    const scrollHeight = parseFloat(term.scrollPort_.scrollArea_.style.height);
    if (scrollHeight != lastScrollHeight)
        native.newScrollHeight(scrollHeight);
    lastScrollHeight = scrollHeight;

    const scrollTop = term.scrollPort_.screen_.scrollTop;
    if (scrollTop != lastScrollTop)
        native.newScrollTop(scrollTop);
    lastScrollTop = scrollTop;
}

const realSyncScrollHeight = hterm.ScrollPort.prototype.syncScrollHeight;
hterm.ScrollPort.prototype.syncScrollHeight = function() {
    realSyncScrollHeight.call(this);
    syncScroll();
};
term.scrollPort_.screen_.addEventListener('scroll', syncScroll);

exports.updateStyle = ({foregroundColor, backgroundColor, fontFamily, fontSize, colorPaletteOverrides, blinkCursor, cursorShape}) => {
    term.getPrefs().set('background-color', backgroundColor);
    term.getPrefs().set('foreground-color', foregroundColor);
    term.getPrefs().set('cursor-color', foregroundColor);
    term.getPrefs().set('font-family', fontFamily);
    baseFont = Number(fontSize);
    term.getPrefs().set('font-size', baseFont + (oldProps.handFont ? 2 : 0));
    term.getPrefs().set('color-palette-overrides', colorPaletteOverrides);
    term.getPrefs().set('cursor-blink', blinkCursor);
    term.getPrefs().set('cursor-shape', cursorShape);
};

exports.getCharacterSize = () => {
    return [term.scrollPort_.characterSize.width, term.scrollPort_.characterSize.height];
};

exports.clearScrollback = () => term.clearScrollback();
exports.setUserGesture = () => term.accessibilityReader_.hasUserGesture = true;

hterm.openUrl = (url) => native.openLink(url);

native.load();
native.syncFocus();

}
