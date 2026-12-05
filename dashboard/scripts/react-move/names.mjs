// Name tables for the Preact -> React 19 move.
//
// DOM_ATTRIBUTES and DOM_EVENTS were filled from React's own answers: each
// attribute name the dashboard's templates use was rendered with react-dom
// 19.3.1 (development build), and every name React rejected with
// "Invalid DOM property `a`. Did you mean `b`?" is listed here as a -> b.

/** Where the module that binds htm to React lives, relative to the dashboard root. */
export const BINDING_MODULE = 'src/lib/html'

const REACT = 'react'
const REACT_DOM = 'react-dom'
const TESTING = '@testing-library/react'

/** @typedef {[module: string, name: string]} Target */

/**
 * Preact-family module -> where each of its names goes.
 * A string moves every name unchanged to that module.
 * `null` as a target means "a person decides": the import is left alone and reported.
 * @type {Record<string, string | Record<string, Target | null>>}
 */
export const IMPORTS = {
  'htm/preact': { html: [BINDING_MODULE, 'html'] },
  'preact/hooks': REACT,
  preact: {
    ComponentChildren: [REACT, 'ReactNode'],
    VNode: [REACT, 'ReactElement'],
    h: [BINDING_MODULE, 'h'],
    createElement: [BINDING_MODULE, 'h'],
    Fragment: [REACT, 'Fragment'],
    RefObject: [REACT, 'RefObject'],
    ComponentType: [REACT, 'ComponentType'],
    Component: [REACT, 'Component'],
    createRef: [REACT, 'createRef'],
    createContext: [REACT, 'createContext'],
    // Preact's JSX.Targeted* event types and its `options` hooks have no one-to-one React name.
    JSX: null,
    options: null,
  },
  'preact/compat': {
    Suspense: [REACT, 'Suspense'],
    lazy: [BINDING_MODULE, 'lazy'],
    createPortal: [REACT_DOM, 'createPortal'],
  },
  '@preact/signals': '@preact/signals-react',
  '@testing-library/preact': TESTING,
  'preact/test-utils': { act: [TESTING, 'act'] },
  'lucide-preact': 'lucide-react',
  '@tanstack/preact-table': '@tanstack/react-table',
}

/** `render` from 'preact' in a test file: the testing library renders inside act(). */
export const TEST_RENDER = /** @type {Target} */ ([TESTING, 'render'])

/** Side-effect imports that have no React counterpart and are removed. */
export const DROPPED_IMPORTS = new Set(['preact/debug'])

/** @type {Record<string, string>} */
export const DOM_ATTRIBUTES = {
  class: 'className',
  for: 'htmlFor',
  tabindex: 'tabIndex',
  readonly: 'readOnly',
  colspan: 'colSpan',
  autocomplete: 'autoComplete',
  spellcheck: 'spellCheck',
  datetime: 'dateTime',
  referrerpolicy: 'referrerPolicy',
  'stroke-width': 'strokeWidth',
  'stroke-dasharray': 'strokeDasharray',
  'stroke-dashoffset': 'strokeDashoffset',
  'stroke-linecap': 'strokeLinecap',
  'stroke-linejoin': 'strokeLinejoin',
  'fill-opacity': 'fillOpacity',
  'text-anchor': 'textAnchor',
  'font-size': 'fontSize',
  'marker-end': 'markerEnd',
  'vector-effect': 'vectorEffect',
}

/** @type {Record<string, string>} */
export const DOM_EVENTS = {
  onDblClick: 'onDoubleClick',
  // React's onFocus and onBlur are built on focusin and focusout, so they bubble.
  onFocusIn: 'onFocus',
  onFocusOut: 'onBlur',
  // React attaches a listener only for the camelCase name; these five were silently dropped.
  ondragenter: 'onDragEnter',
  ondragover: 'onDragOver',
  ondragleave: 'onDragLeave',
  ondrop: 'onDrop',
  onpaste: 'onPaste',
}

/**
 * The DOM's event type -> React's type for the same event: [name react exports, name it is imported under].
 * React's names repeat the DOM's, so each is imported under an alias and the DOM's stays usable for addEventListener.
 * @type {Record<string, [string, string]>}
 */
export const EVENT_TYPES = {
  Event: ['SyntheticEvent', 'SyntheticEvent'],
  KeyboardEvent: ['KeyboardEvent', 'ReactKeyboardEvent'],
  MouseEvent: ['MouseEvent', 'ReactMouseEvent'],
  FocusEvent: ['FocusEvent', 'ReactFocusEvent'],
  PointerEvent: ['PointerEvent', 'ReactPointerEvent'],
  DragEvent: ['DragEvent', 'ReactDragEvent'],
  ClipboardEvent: ['ClipboardEvent', 'ReactClipboardEvent'],
  WheelEvent: ['WheelEvent', 'ReactWheelEvent'],
  SubmitEvent: ['SubmitEvent', 'ReactSubmitEvent'],
}

/** Elements whose onChange means the same thing in Preact and React. */
export const SAME_CHANGE_INPUT_TYPES = new Set(['checkbox', 'radio', 'file', 'color', 'date', 'time', 'datetime-local', 'month', 'week'])
