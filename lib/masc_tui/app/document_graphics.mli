(** Prepares visible Markdown diagrams, HTML artifact workspace images
    ({!Masc_tui_ui.Html_doc}), and inline raster images across Kitty,
    iTerm2, and pure-OCaml Unicode half-block fallback terminals.

    - Kitty: PNG transmission ([f=100]); requests [?format=png] for non-PNG
      [/api/v1/attachments/<id>] and [/api/v1/media/<sha|id>] images.
    - iTerm2: inline OSC 1337 placement natively supporting PNG/JPEG/WebP/GIF.
    - Standard / tmux / non-graphics terminals: requests [?format=png&max_px=240]
      and paints 24-bit truecolor Unicode half-block (['▀']) previews directly
      onto {!Masc_tui_term.Cell_grid.t}. *)

type t
type placement

val is_safe_retained_path : string -> bool
(** Fail-closed transport guard: [true] only for canonical workspace
    [/api/v1/attachments/...] and [/api/v1/media/...] paths containing no [..]
    traversal segments and no ASCII control, whitespace, or backslash bytes. *)

type unavailable = {
  rect : Masc_tui_core.Rect.t;
  reason : string;
      (** Why the image is not drawn, as its source answered: for a Pele
          diagram, the helper's diagnostic, which names the install script
          when the helper is missing or too old. *)
}
(** An image in view that will not be drawn. A Mermaid text diagram is left
    as drawn and has none. *)

type prepared = {
  placements : placement list;
  unavailable : unavailable list;
}

val create : unit -> t
val next_retry_deadline : t -> Masc_tui_core.Clock.Mono.t option
val take_dirty : t -> now:Masc_tui_core.Clock.Mono.t -> bool

val prepare :
  t ->
  sw:Eio.Switch.t ->
  now:Masc_tui_core.Clock.Mono.t ->
  ?base_path:string ->
  endpoint:Masc_tui_net.Http_client.endpoint ->
  fetch_retained:(Masc_tui_net.Http_client.endpoint -> path:string -> max_body_bytes:int ->
    (string, Masc_tui_net.Http_client.limited_body_error) result) ->
  on_ready:(unit -> unit) ->
  ?term_program:string option ->
  ?in_tmux:bool ->
  probe:Masc_tui_term.Probe.observation ->
  theme:Masc_tui_core.Theme.t ->
  Masc_tui_term.Cell_grid.t ->
  prepared

val paint_unavailable :
  Masc_tui_term.Cell_grid.t ->
  style:Masc_tui_term.Style.t ->
  unavailable ->
  unit
(** Write the reason on the last rows of the image's space, wrapped to its
    width. The first row is never covered, so a chart keeps its first source
    line in view. A reason longer than the remaining rows keeps its start. *)

val mask_fallback :
  ?bg_rgb:int ->
  Masc_tui_term.Cell_grid.t ->
  style:Masc_tui_term.Style.t ->
  placement ->
  unit

type before_present_effect = {
  escape_bytes : string;
  invalidate_screen : bool;
      (** [true] when any iTerm2 inline placement was removed or moved, so the
          caller must invalidate the presenter to clear stale OSC 1337 cells. *)
}

val cancel_pending : t -> unit
val clear : t -> in_tmux:bool -> string
val before_present : t -> in_tmux:bool -> placement list -> before_present_effect
val after_present : t -> in_tmux:bool -> full_repaint:bool -> placement list -> string
