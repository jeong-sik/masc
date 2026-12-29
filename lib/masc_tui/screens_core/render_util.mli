(** Pure rendering and formatting helpers shared by {!Chrome}, {!Screen_pulse},
    and {!Overlays}. Zero global mutable state, zero I/O, zero SGR dim, and
    strict width-1 geometric glyphs. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

val turn_count :
  lang:Say.lang -> total:int Observed.t ->
  coverage:Wire_dashboard_shell.turn_coverage Observed.t -> string
(** Keep a subtotal distinct from a total even in a narrow cell. *)

val display_target_keeper_of_model : Model.t -> string
(** Human-facing target keeper label for UI chrome (localized ["미선택"] /
    ["none"] when no keeper is active — never leaks ["_default"]). *)

val composer_state_of_model : Model.t -> Composer.state

type sandbox_status = {
  tag : string;
  backend : string;
  label : string;
  state : string;
  glyph : Glyph.t option;
  tone : Theme.status_token;
}

val sandbox_status : lang:Say.lang -> Infra_store.sandbox_row -> sandbox_status
(** State describes guest presence, SSH reachability or a declaration.
    Neither a socket path nor a configured container implies liveness. *)

val guest_presence_label : lang:Say.lang -> Wire_infra.guest_presence -> string

val ssh_binding_label : lang:Say.lang -> Wire_infra.ssh_binding_state -> string

val sandbox_socket : lang:Say.lang -> Wire_infra.socket_status -> Glyph.t * Theme.status_token * string

val draw_sandbox_detail_notice :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  lang:Say.lang ->
  keeper:string ->
  infra:Infra_store.t ->
  fallback:Infra_store.sandbox_fallback_source option ->
  int
(** Draw the named read's status and the provenance of the displayed rows at
    the top of [rect]. Returns the number of body rows consumed. *)

val snapshot_age_str : model:Model.t -> Clock.Mono.t option -> string option
(** Elapsed time for an observation with a known monotonic timestamp. *)

val freshness_pill :
  model:Model.t ->
  compact:bool ->
  Glyph.t * string * Theme.status_token
(** The {!View_freshness.mode} of the view in front as one glyph, its label
    and its tone. *)

val attention_kind_tag : Health.attention_kind -> Say.t
val attention_kind_keeper : Health.attention_kind -> string option

val unread_board_note : Wire_board.board_feed Observed.t -> Say.t option
(** What stands beside a list of Board posts when the server could not read
    the whole Board: that posts can be missing, and which counts can be wrong.
    [None] when it read everything, and before a feed has arrived. *)

val format_hhmm_with_offset : tz_offset_sec:int -> float -> string option
(** Pure wall-clock [HH:MM] formatter from Unix epoch seconds shifted by
    [tz_offset_sec] ([None] when [<= 0.0] or non-finite). *)

val format_hhmm_utc : float -> string option
(** Pure UTC [HH:MM] formatter from Unix epoch seconds ([None] when [<= 0.0] or
    non-finite). *)

val format_milli_candles : string -> string
(** Format a decimal milli-candle ledger string (e.g. ["12450"]) as ["12.45 C"]
    without raising on malformed input. *)

val draw_pill :
  ?clip:Rect.t ->
  Cell_grid.t ->
  x:int ->
  y:int ->
  fg:Color.t ->
  bg:Color.t ->
  ?bold:bool ->
  string ->
  int
(** Draw a space-padded pill and return total terminal columns advanced. *)

val string_of_transport_error : lang:Say.lang -> Health.transport_error -> string

val draw_locked_panel :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  title:Say.t ->
  reason:Rbac.deny_reason ->
  unit
(** Render a truthful RBAC-locked card naming the required capability, current
    session mode/role/binding, and actionable guidance instead of empty tables
    or speculative 403 errors. *)

val int_s : int -> string

val sep_dot_space : string

val query_tail : max_w:int -> string -> string
(** Keep the trailing end of a search/filter query within [max_w] terminal
    columns so actively typed characters remain visible on narrow terminals.
    Prepends {!Masc_tui_core.Glyph.Ellipsis} on a grapheme cluster boundary
    when truncated; returns [""] when [max_w <= 0]. *)

val put_left_right : Masc_tui_term.Cell_grid.t -> clip:Masc_tui_core.Rect.t -> y:int -> left_text:string -> left_style:Masc_tui_term.Style.t -> right_text:String.t -> right_style:Masc_tui_term.Style.t -> unit
