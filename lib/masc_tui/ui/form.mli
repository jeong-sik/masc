(** Generalized typed in-TUI form engine powering the 2-Pane Settings
    Property Inspector and inline configuration editing.

    Features:
    - Typed field values: text, multiline, int, float, bool toggle, enum
      stepper, and masked secret fields.
    - Provenance pills ([Default], [Global TOML], [Keeper TOML], [Env], [TUI])
      and [reload_scope] badges ([Hot_reload], [Next_turn], [Restart_required]).
    - Section Property Inspector mode ({!section_header}): paints a single
      elevated [surface_2] section provenance/reload header band, suppresses
      redundant per-row badges (rendering exception-only micro-chips), uses
      calm [selection_bg] + {!Masc_tui_core.Glyph.Left_rail} ([▎]) focus, and
      pins a Tier-4 italic focused-field help & diff strip at the bottom.
    - Pure validation producing bilingual {!Masc_tui_core.Say.t} errors.
    - Secret-safe inline unified diff preview via {!Diff}. *)

module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Cell_grid = Masc_tui_term.Cell_grid

type provenance =
  | Prov_default
  | Prov_global_toml
  | Prov_keeper_toml of string
  | Prov_env of string
  | Prov_tui_pref

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

type section_header = {
  title : Say.t;
  canonical_prefix : string option;
  provenance : provenance;
  reload_scope : reload_scope;
}

type field_value =
  | Text_val of string
  | Multiline_val of string
  | Int_val of { raw : string; parsed : int option }
  | Float_val of { raw : string; parsed : float option }
  | Bool_val of bool
  | Enum_val of { selected : int; options : (string * Say.t) array }
  | Secret_val of { raw : string; revealed : bool }

type validator =
  | Required
  | Int_range of { min : int option; max : int option }
  | Float_range of {
      lower : Shared_types.Config_field_kind.bound option;
      upper : Shared_types.Config_field_kind.bound option;
    }
  | Min_length of int
  | Max_length of int
  | Custom of (field_value -> Say.t option)

type field = {
  key : string;
  label : Say.t;
  help : Say.t option;
  value : field_value;
  initial : field_value;
  provenance : provenance;
  reload_scope : reload_scope;
  validators : validator list;
  read_only : bool;
  error : Say.t option;
}

type state = {
  fields : field array;
  focused : int;
  editing : bool;
}

type footer = {
  note : Say.t;
      (** What a person can do here. It gives way to the change they made. *)
  sample : (Rect.t -> unit) option;
      (** Draws what the value of the focused field looks like, in one row, where
          its help would be. *)
}
(** The rows under the fields tell of the focused one: its key; its error, sample or
    help; and its change. *)

val int_val : int -> field_value
val int_val_of_raw : string -> field_value
val float_val : float -> field_value
val float_val_of_raw : string -> field_value
val enum_val : selected:int -> (string * Say.t) list -> field_value
val enum_val_of_raw : string list -> string -> field_value
(** Display the stored choice, keeping its text when it is no longer offered. *)

val secret_val : ?revealed:bool -> string -> field_value

val equal_provenance : provenance -> provenance -> bool
val equal_reload_scope : reload_scope -> reload_scope -> bool
val equal_field_value : field_value -> field_value -> bool

val make_field :
  key:string ->
  label:Say.t ->
  ?help:Say.t ->
  ?provenance:provenance ->
  ?reload_scope:reload_scope ->
  ?validators:validator list ->
  ?read_only:bool ->
  field_value ->
  field

val create : field list -> state

val masked_display : string -> string
(** Render a secret string safely without leaking any character of its contents. *)

val masked_display_localized : lang:Say.lang -> string -> string
(** Like {!masked_display}, localizing empty secrets via {!Say.Common.empty}. *)

val provenance_label : provenance -> Say.t
val reload_scope_label : reload_scope -> Say.t
val reload_scope_token : reload_scope -> Theme.status_token

val validate_field : field -> Say.t option
val diff_preview : state -> Diff.numbered list
(** Compute an inline unified diff of all modified fields against their initial
    values. Secret fields always render as ["[redacted]"] in diffs. *)

val inline_text_rows : string -> int
(** Visible height of a focused inline multiline editor before clipping. *)

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  lang:Say.lang ->
  ?pad_x:int ->
  ?label_width:int ->
  ?section_header:section_header ->
  ?show_row_badges:bool ->
  ?footer:footer ->
  ?focused:bool ->
  ?elevated:bool ->
  ?edit_cursor:int ->
  state ->
  int
(** Paint fields, calm [selection_bg] + [▎] focus indicator, optional
    [surface_2] section provenance header band, exception-only or per-row
    provenance/reload badges, Tier-4 italic help/descriptions, validation
    errors, and inline diff preview onto [Cell_grid.t]. Returns visible field
    count drawn.

    Optional arguments and their defaults when omitted:
    - [?pad_x] defaults to 2 (same as [Card.pad_inner] and the composer
      content indent), so headerless and headed forms share side padding.
    - [?label_width] defaults to a width-derived value (see [draw]).
    - [?show_row_badges] defaults to true without [section_header] and
      false with it.
    - [?footer] is left out of a rectangle under 10 rows tall. Without it the help
      of the focused field stands under that field.
    - [?focused] defaults to true and [?elevated] to false. *)
