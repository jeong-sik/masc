// The name the DOS lane gives a browser key press.

// Browser key -> the DOS lane's key names (masc_dos_press). Anything not
// listed and not a single character is not sent.
const KEY_NAMES = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Home: 'home', End: 'end', PageUp: 'pgup', PageDown: 'pgdn',
  Insert: 'insert', Delete: 'delete', Enter: 'return', Escape: 'esc',
  ' ': 'space', Backspace: 'backspace',
  F1: 'f1', F2: 'f2', F3: 'f3', F4: 'f4', F5: 'f5',
  F6: 'f6', F7: 'f7', F8: 'f8', F9: 'f9', F10: 'f10'
};

// An input method hands keydown what it would type, not the key cap: with the
// Korean 2-set on, the Y key arrives as 「ㅛ」 or "Process". The machine reads a
// US keyboard, so such a key is named by where it sits, as a scan code is:
// KeyY is y, and Y with Shift. A shifted digit depends on the layout and is
// left alone.
function keyAtPosition(event) {
  // Enter, Escape and the arrows have a code named like their key; Space's key is ' '.
  const code = event.code === 'Space' ? ' ' : event.code;
  if (Object.prototype.hasOwnProperty.call(KEY_NAMES, code)) return KEY_NAMES[code];
  const letter = /^Key([A-Z])$/.exec(code || '');
  if (letter) return event.shiftKey ? letter[1] : letter[1].toLowerCase();
  const digit = /^Digit([0-9])$/.exec(code || '');
  return digit && !event.shiftKey ? digit[1] : null;
}

// The 2-set hands one Hangul compatibility jamo (ㄱ U+3131 .. ㆎ U+318E) per
// key. A key outside that and outside ASCII is a layout's own character
// (AZERTY's 「é」 on the 2 key, a dead key) and has no US key to stand for.
const HANGUL_JAMO = /^[ㄱ-ㆎ]$/;

export function keyName(event) {
  if (event.key === 'Tab') return event.shiftKey ? 'backtab' : 'tab';
  if (Object.prototype.hasOwnProperty.call(KEY_NAMES, event.key)) return KEY_NAMES[event.key];
  if (event.ctrlKey || event.metaKey || event.altKey) return null;
  if (/^[!-~]$/.test(event.key)) return event.key;
  return event.key === 'Process' || HANGUL_JAMO.test(event.key) ? keyAtPosition(event) : null;
}
