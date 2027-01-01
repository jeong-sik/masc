// The attributes that the types of React 19 have, by the names they have there.
// Read off @types/react 19.3.3. An attribute or element that is missing here is
// still carried, only without a type, so the lists need not follow every release.

/** What an attribute takes: any words, true or false, a number, one of a few words, or a style. */
export type Kind = 'words' | 'switch' | 'number' | 'choice' | 'style'
export interface Known { readonly name: string; readonly kind: Kind; /** Whether the types of React 17 do not have it. */ readonly isNew: boolean }

// A mark tells the kind: ? for a switch, # for a number, ! for a choice. After it, + is for what the types of React 17 do not have. `for=htmlFor` is a name that is not the page's own in capitals.
const EVERY = `about accessKey autoCapitalize autoCorrect autoFocus? autoSave color content contentEditable! contextMenu datatype dir draggable! enterKeyHint! exportparts hidden? id
  inert?+ inlist inputMode! is itemID itemProp itemRef itemScope? itemType lang nonce part popover!+ popoverTarget+ popoverTargetAction!+ prefix property radioGroup rel
  resource results# rev role security slot spellCheck! tabIndex# title translate! typeof unselectable! vocab`
const ARIA = `activedescendant atomic! autocomplete! braillelabel brailleroledescription busy! checked! colcount# colindex# colindextext colspan# controls current! describedby
  description details disabled! dropeffect! errormessage expanded! flowto grabbed! haspopup! hidden! invalid! keyshortcuts label labelledby level# live! modal! multiline!
  multiselectable! orientation! owns placeholder posinset# pressed! readonly! relevant! required! roledescription rowcount# rowindex# rowindextext rowspan# selected!
  setsize# sort! valuemax# valuemin# valuenow# valuetext`
const DRAWN = `accentHeight accumulate! additive! alignmentBaseline! allowReorder! alphabetic amplitude arabicForm! ascent attributeName attributeType autoReverse! azimuth baseFrequency
  baseProfile baselineShift bbox begin bias by calcMode capHeight clip clipPath clipRule clipPathUnits color colorInterpolation colorInterpolationFilters! colorProfile
  colorRendering contentScriptType contentStyleType crossOrigin! cursor cx cy d decelerate descent diffuseConstant direction display divisor dominantBaseline! dur dx dy
  edgeMode elevation enableBackground end exponent externalResourcesRequired! fill fillOpacity fillRule! filter filterRes filterUnits floodColor floodOpacity focusable!
  fontFamily fontSize fontSizeAdjust fontStretch fontStyle fontVariant fontWeight format fr from fx fy g1 g2 glyphName glyphOrientationHorizontal glyphOrientationVertical
  glyphRef gradientTransform gradientUnits hanging height horizAdvX horizOriginX href id ideographic imageRendering in in2 intercept k k1 k2 k3 k4 kernelMatrix
  kernelUnitLength kerning keyPoints keySplines keyTimes lang lengthAdjust letterSpacing lightingColor limitingConeAngle local markerEnd markerMid markerStart markerHeight
  markerUnits markerWidth mask maskContentUnits maskUnits mathematical max media method min mode name nonce+ numOctaves offset opacity operator order orient orientation
  origin overflow overlinePosition overlineThickness paintOrder panose1 part+ path pathLength patternContentUnits patternTransform patternUnits pointerEvents points
  pointsAtX pointsAtY pointsAtZ preserveAlpha! preserveAspectRatio primitiveUnits r radius refX refY renderingIntent repeatCount repeatDur requiredExtensions
  requiredFeatures restart result role rotate rx ry scale seed shapeRendering slope slot+ spacing specularConstant specularExponent speed spreadMethod startOffset
  stdDeviation stemh stemv stitchTiles stopColor stopOpacity strikethroughPosition strikethroughThickness string stroke strokeDasharray strokeDashoffset strokeLinecap!
  strokeLinejoin! strokeMiterlimit strokeOpacity strokeWidth surfaceScale systemLanguage tabIndex# tableValues target targetX targetY textAnchor! textDecoration
  textRendering textLength to transform type u1 u2 underlinePosition underlineThickness unicode unicodeBidi unicodeRange unitsPerEm vAlphabetic vHanging vIdeographic
  vMathematical values vectorEffect version vertAdvY vertOriginX vertOriginY viewBox viewTarget visibility width widths wordSpacing writingMode x xHeight x1 x2
  xChannelSelector xlinkActuate xlinkArcrole xlinkHref xlinkRole xlinkShow xlinkTitle xlinkType xmlBase xmlLang xmlSpace xmlns xmlnsXlink y y1 y2 yChannelSelector z
  zoomAndPan`
const OWN: Readonly<Record<string, string>> = {
  a: 'download href hrefLang media ping target type referrerPolicy!',
  area: 'alt coords download href hrefLang media referrerPolicy! shape target',
  audio: 'autoPlay? controls? controlsList crossOrigin! loop? mediaGroup muted? playsInline? preload src',
  blockquote: 'cite',
  button: 'disabled? form formAction formEncType formMethod formNoValidate? formTarget name type! value',
  canvas: 'height width',
  col: 'span# width',
  colgroup: 'span#',
  data: 'value',
  del: 'cite dateTime',
  details: 'open? name',
  dialog: 'closedby! open?',
  embed: 'height src type width',
  fieldset: 'disabled? form name',
  form: 'accept-charset=acceptCharset action autoComplete encType method name noValidate? target',
  iframe: 'allow allowFullScreen? allowTransparency? frameBorder height loading! marginHeight# marginWidth# name referrerPolicy! sandbox scrolling seamless? src srcDoc width',
  img: 'alt crossOrigin! decoding! fetchPriority!+ height loading! referrerPolicy! sizes src srcSet useMap width',
  input: 'accept alt autoComplete capture! checked? disabled? form formAction formEncType formMethod formNoValidate? formTarget height list max maxLength# min minLength# multiple? name pattern placeholder readOnly? required? size# src step type value webkitdirectory+ width',
  ins: 'cite dateTime',
  label: 'form for=htmlFor',
  li: 'value',
  map: 'name',
  menu: 'type',
  meter: 'form high# low# max min optimum# value',
  object: 'classID data form height name type useMap width wmode',
  ol: 'reversed? start# type!',
  optgroup: 'disabled? label',
  option: 'disabled? label selected? value',
  output: 'form for=htmlFor name',
  progress: 'max value',
  q: 'cite',
  select: 'autoComplete disabled? form multiple? name required? size# value',
  source: 'height media sizes src srcSet type width',
  table: 'align!+ bgcolor+ border#+ cellPadding cellSpacing frame?+ rules!+ summary width',
  td: 'align! colSpan# headers rowSpan# scope abbr height width valign!',
  textarea: 'autoComplete cols# dirName disabled? form maxLength# minLength# name placeholder readOnly? required? rows# value wrap',
  th: 'align! colSpan# headers rowSpan# scope abbr',
  time: 'dateTime',
  track: 'default? kind label src srcLang',
  video: 'height playsInline? poster width disablePictureInPicture? disableRemotePlayback? autoPlay? controls? controlsList crossOrigin! loop? mediaGroup muted? preload src',
}
const PLAIN = `abbr address article aside b bdi bdo br caption center+ cite code datalist dd dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hgroup hr i kbd legend
  main mark nav p picture pre rp rt ruby s samp search+ section small span strong sub summary sup tbody tfoot thead title tr u ul var wbr`
const DRAWINGS = `svg animate animateMotion animateTransform circle clipPath defs desc ellipse feBlend feColorMatrix feComponentTransfer feComposite feConvolveMatrix feDiffuseLighting
  feDisplacementMap feDistantLight feDropShadow feFlood feFuncA feFuncB feFuncG feFuncR feGaussianBlur feImage feMerge feMergeNode feMorphology feOffset fePointLight
  feSpecularLighting feSpotLight feTile feTurbulence filter foreignObject g image line linearGradient marker mask metadata mpath path pattern polygon polyline
  radialGradient rect set+ stop switch symbol text textPath tspan use view`

const KINDS: Readonly<Record<string, Kind>> = { '?': 'switch', '#': 'number', '!': 'choice' }
function listed(text: string, before = ''): [string, Known][] {
  return text.split(/\s+/).map(entry => {
    const [, page, name = '', mark = '', added] = /^(?:(.+)=)?(.+?)([?#!]?)(\+?)$/.exec(entry) ?? []
    return [before + (page ?? name.toLowerCase()), { name: before + name, kind: KINDS[mark] ?? 'words', isNew: added === '+' }]
  })
}
const shared = new Map<string, Known>([...listed(ARIA, 'aria-'), ['class', { name: 'className', kind: 'words', isNew: false }], ['style', { name: 'style', kind: 'style', isNew: false }]])
const onPages = new Map([...listed(EVERY), ...shared]), onDrawings = new Map([...listed(DRAWN), ...shared])
const own = new Map(Object.entries(OWN).map(([tag, text]) => [tag, new Map(listed(text))]))
const tagsIn = (text: string): readonly string[] => text.replaceAll('+', '').split(/\s+/)
const typed = new Map([...own.keys(), ...tagsIn(PLAIN), ...tagsIn(DRAWINGS)].map(tag => [tag.toLowerCase(), tag])), drawings = new Set(tagsIn(DRAWINGS.toLowerCase())), added = new Set([...`${PLAIN} ${DRAWINGS}`.matchAll(/(\S+)\+/g)].map(([, tag]) => tag!.toLowerCase()))

/** What React's types call an element, if they have it. */
export const typedTag = (tag: string): string | undefined => typed.get(tag.toLowerCase())

/** What React's types have for an attribute that the page calls so. A drawing writes stroke-width and xlink:href, and React strokeWidth and xlinkHref. */
export function known(tag: string, attribute: string): Known | undefined {
  if (!typedTag(tag) || attribute.startsWith('aria-')) return shared.get(attribute)
  if (drawings.has(tag.toLowerCase())) return onDrawings.get(attribute.replaceAll(/[-:]/g, '').toLowerCase())
  return own.get(tag)?.get(attribute) ?? onPages.get(attribute)
}

/** Whether the types of React 17 lack an element, or one of these attributes on it. */
export const isNewIn = (tag: string, attributes: readonly string[]): boolean => added.has(tag.toLowerCase()) || attributes.some(attribute => known(tag, attribute)?.isNew)
