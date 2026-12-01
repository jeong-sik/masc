(** Pure terminal graphics protocol encoder for Kitty APC and iTerm2 OSC 1337.

    The Kitty graphics protocol carries image bytes to the terminal inside APC
    escapes ([ESC _ G ... ESC \\]) and asks it to place them at the cursor.
    Terminals that implement it (Ghostty, Kitty, WezTerm) draw the picture;
    terminals that do not ignore the escapes entirely, which is why the
    capability is queried rather than assumed.

    Pure byte-producing module: every function returns bytes for the caller to
    write. Zero terminal or filesystem I/O. *)

type placement = {
  columns : int;
  rows : int;
      (** The cell box an iTerm2 placement fits inside (with
          [preserveAspectRatio=1]). *)
}

val default_cell_pixels : int * int
(** Fallback 1:2 monospace cell aspect ratio [(8, 16)] when terminal pixel
    dimensions were not reported by startup probe. *)

val fit_cells :
  cell_pixels:(int * int) option ->
  image_pixels:(int * int) option ->
  columns:int ->
  rows:int ->
  int * int
(** Aspect-preserving [(cols, rows)] strictly bounded within
    [(1 .. max 1 columns, 1 .. max 1 rows)]. When [cell_pixels] is absent, uses
    a conservative 1:2 monospace cell aspect ratio ([8 x 16]) so wide images
    never overflow split panes or terminal edges. When [image_pixels] is absent
    or invalid, returns [(max 1 columns, max 1 rows)]. *)

(** Distinct fixed Kitty image slots owned by this process. *)
type image =
  | Image_inspection  (** Full-screen zoom/pan image inspector *)
  | Memory_diagram  (** Memory transition SVG / formation graph diagram *)

val all_of_image : image list
(** Exhaustive list of every {!image} slot constructor. *)

val image_id : image -> int
(** Unique Kitty [i=] identifier per {!image} slot, so placing or deleting one
    surface never clobbers another. *)

val resource_image_id : int -> int
(** Zero-based document occurrence in the resource image ID namespace
    ([0x10000 + index]), disjoint from every {!image} slot. *)

(** Vertical source-pixel slice for scrolled full-width PNG placements. *)
type crop = {
  top_px : int;
  height_px : int;
}

val replace_png :
  image_id:int ->
  placement_id:int ->
  data:string ->
  rows:int ->
  cols:int ->
  crop:crop option ->
  string
(** Transmit PNG bytes ([f=100]) under a stable image/placement ID over [cols]
    by [rows] cells with optional vertical source-pixel [crop]. Returns [""]
    when [data] is empty. *)

val put_png :
  image_id:int ->
  placement_id:int ->
  rows:int ->
  cols:int ->
  crop:crop option ->
  string
(** Re-place or re-crop already transmitted PNG pixels without re-sending bytes. *)

(** Explicit 2D source-pixel crop and cell target for zoom/pan inspection. *)
type viewport_window = {
  x : int;
  y : int;
  width : int;
  height : int;
  columns : int;
  rows : int;
}

val place_viewport :
  ?image_id:int -> ?placement_id:int -> data:string -> viewport_window -> string
(** Transmit PNG bytes with explicit [x/y/w/h] source-pixel crop and [c/r] cell
    geometry (defaults to {!Image_inspection}, placement [1]). *)

val put_viewport :
  ?image_id:int -> ?placement_id:int -> viewport_window -> string
(** Re-crop an already transmitted viewport image without re-sending bytes. *)

val delete_placement : image_id:int -> placement_id:int -> string
(** Delete one placement while retaining the stored image pixels ([d=i]). *)

val delete_image : image_id:int -> string
(** Delete all placements of [image_id] and free its stored pixels ([d=I]). *)

val png_signature : string
(** Canonical 8-byte PNG signature ({!Rgb_png.signature}). *)

val png_dimensions : string -> (int * int) option
(** Read the positive dimensions from a PNG IHDR. *)

type embedded_png = private {
  data_uri : string;
  width : int;
  height : int;
}

val embedded_png_of_uri : string -> embedded_png option
(** Admit a base64 PNG data URI within the preview's transfer and pixel limits. *)

val document_png_pixel_budget : int
val document_png_transfer_budget : int
(** Aggregate limits for live document images. *)

val complete_document_png_dimensions : string -> (int * int) option
(** Check document pixel limits and the complete PNG chunk stream. *)

val decode_embedded_png : embedded_png -> string option

type graphics_protocol =
  | Kitty_protocol
  | ITerm2_protocol
  | Unsupported_protocol

val equal_graphics_protocol : graphics_protocol -> graphics_protocol -> bool

val in_multiplexer : getenv:(string -> string option) -> bool
(** [true] iff [TMUX] or [STY] is set to a non-empty value, indicating that
    terminal graphics escapes must be confirmed by an explicit probe reply
    rather than inferred from inherited [TERM_PROGRAM]. *)

val effective_term_program :
  getenv:(string -> string option) -> string option
(** Read [TERM_PROGRAM] only when [TERM] is set to a non-empty value other than
    ["dumb"] (case-insensitive) and the session is not inside [tmux]/[screen]
    ({!in_multiplexer}). When [TERM_PROGRAM] is unset or blank on a direct
    ["xterm-kitty"] or ["xterm-ghostty"] session, infers ["kitty"] / ["ghostty"]
    respectively. *)

val protocol_of_probe :
  graphics:Probe.graphics_reply option ->
  term_program:string option ->
  graphics_protocol
(** Derive the active graphics transport from observed startup {!Probe} output
    and [TERM_PROGRAM] fallback. Explicit {!Probe.Graphics_refused} never emits
    Kitty APC (allowing only iTerm2's independent OSC 1337 protocol). When
    [graphics = None], recognizes Kitty-graphics-native [TERM_PROGRAM] values
    (["ghostty"], ["wezterm"], ["kitty"], case-insensitive) as
    {!Kitty_protocol} and ["iTerm.app"] as {!ITerm2_protocol}. *)

val iterm2_place : data:string -> placement -> string
(** Inline image placement using iTerm2 OSC 1337 with [preserveAspectRatio=1].
    Returns [""] when [data] is empty. *)

val tmux_wrapped : string -> string
(** Wrap terminal escape bytes in a tmux DCS passthrough envelope, doubling
    every internal [ESC] byte. *)

val maybe_tmux_wrapped : in_tmux:bool -> string -> string
(** Apply {!tmux_wrapped} when [in_tmux] is [true], else return [payload]
    unchanged. *)

val place_at_cursor : in_tmux:bool -> row:int -> col:int -> string -> string
(** Save cursor, move to 1-based [(row, col)], emit [payload] (wrapped in tmux
    passthrough when [in_tmux]), and restore cursor. Returns [""] when
    [payload] is empty. *)
