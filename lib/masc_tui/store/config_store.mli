(** Settings sub-store: [General & UI] via [/api/v1/tui/preferences] plus the
    grouped server TOML tabs from [/api/v1/config/schema], search filter, dirty
    field patch map, [dry_run]
    TOML diff preview state, [snapshot_id] save receipt, target switcher
    ([runtime | keeper:<name> | keeper_create]), and strict typed inline field
    editing (replacing all 16 [$EDITOR] traps). *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map : Map.S with type key = string
module String_set : Set.S with type elt = string

type settings_pane =
  | Pane_tree
  | Pane_inspector

type focus_mode =
  | Changed_and_active
  | All_incl_defaults

type field_counts = {
  visible_count : int;
  total_count : int;
  hidden_count : int;
  changed_count : int;
}

type settings_tree_section = {
  section_id : string;
  category : Wire_config.config_category;
  tab : Nav.settings_tab;
  title : string;
  subtitle : string;
  badge_count : int;
  changed_count : int;
  dirty_count : int;
  provenance : Wire_config.provenance;
  reload_scope : Wire_config.reload_scope;
  fields : Wire_config.schema_field list;
}

type settings_tree_row =
  | Tree_category of {
      category : Wire_config.config_category;
      tab : Nav.settings_tab;
      collapsed : bool;
      section_count : int;
      field_count : int;
      changed_count : int;
      dirty_count : int;
    }
  | Tree_section of settings_tree_section

type dry_run_state =
  | Dry_run_idle
  | Dry_run_loading
  | Dry_run_ready of Wire_config.patch_response
  | Dry_run_failed of string

type save_state =
  | Save_idle
  | Save_in_flight of Wire_config.patch_op String_map.t
      (** The edits the save sent, by [full_key]. *)
  | Save_succeeded of Wire_config.patch_response
  | Save_failed of { reason : string; invalid_field : string option }

type t = {
  active_tab : Nav.settings_tab;
  target : Wire_config.config_target;
  preferences : Wire_config.tui_preferences Observed.t;
  saved_board_sort : Wire_board.board_sort option;
      (** The order that is saved, as the server last said or Settings last
          set it. [preferences] can hold the one on screen instead. *)
  schema : Wire_config.config_schema Observed.t;
  field_meta : Wire_config.field_entity_meta String_map.t;
  search_query : string;
  dirty_fields : Wire_config.patch_op String_map.t;
  dirty_by_target :
    (Wire_config.config_target * Wire_config.patch_op String_map.t) list;
  discard_confirm_armed : bool;
  dry_run_preview : dry_run_state;
  preview_generation : int;
  dry_run_scroll_offset : int;
  save_state : save_state;
  last_snapshot_id : string option;
  new_keeper_name : string;
  focus_mode : focus_mode;
  settings_pane : settings_pane;
  selected_section_idx : int;
  tree_scroll_offset : int;
  collapsed_categories : String_set.t;
  selected_field_index : int;
  editing_field_key : string option;
  fields_at_rename : Wire_config.patch_op String_map.t;
  editing_buffer : string;
  editing_cursor : int;
  live_theme_fallback : string option;
  live_lang_fallback : Say.lang option;
}

val empty : t
val equal_config_target :
  Wire_config.config_target -> Wire_config.config_target -> bool
val equal_settings_pane : settings_pane -> settings_pane -> bool
val equal_focus_mode : focus_mode -> focus_mode -> bool
val is_two_pane_width : cols:int -> bool
(** [true] when the Settings modal's inner body width ([cols - 2]) reaches the
    [72]-column threshold for rendering the 2-pane Tree + Property Inspector. *)

val set_focus_mode : focus_mode -> t -> t
val toggle_focus_mode : t -> t
(** Switch between {!Changed_and_active} and {!All_incl_defaults}, preserving
    the currently selected section and field when visible. *)

val is_changed_field : t -> Wire_config.schema_field -> bool
(** [true] when the field is staged/dirty, [Written_unlike_shipped], or
    [Prov_env_override]. *)

val is_field_visible_in_focus : t -> Wire_config.schema_field -> bool
(** Pure visibility predicate for Settings focus mode. A non-empty
    [search_query] or {!All_incl_defaults} always shows every field. *)

val focus_counts : t -> field_counts
(** Total, focus-visible, focus-hidden, and changed field counts for the
    active target's loaded schema (ignoring [search_query]). *)

val set_tab : Nav.settings_tab -> t -> t
val cycle_tab : Keymap.cycle_dir -> t -> t
val set_target : Wire_config.config_target -> t -> t
val set_search_query : string -> t -> t

val set_pane : settings_pane -> t -> t
val toggle_pane : t -> t
(** Switch between [Pane_tree] and [Pane_inspector], preserving the inspector's
    selected row (clamped to the current section's field count). *)
val enter_inspector : t -> t
(** Focus [Pane_inspector] while preserving [selected_field_index] (clamped to
    the current section's field count). *)
val toggle_tree_node : t -> t
val collapse_or_leave : t -> t
val expand_or_enter : t -> t

val valid_board_sort_values : string list
(** Canonical Board sort orders accepted by [/api/v1/tui/preferences] and
    [Board_dispatch.sort_order_of_string_opt]. *)

val apply_preferences :
  observed_at:Clock.Mono.t -> Wire_config.tui_preferences -> t -> t
val apply_schema :
  ?field_meta:(string * Wire_config.field_entity_meta) list ->
  observed_at:Clock.Mono.t ->
  Wire_config.config_schema ->
  t ->
  t
(** Store the decoded schema, normalizing known [tui.*] fields into their
    canonical {!Wire_config.Field_enum} and {!Wire_config.Hot_reload} forms and
    syncing live preference values. A [tui.*] key this terminal does not read
    stays as the server declared it. *)
val sync_live_tui_values :
  ?theme_preset:Theme.preset ->
  ?lang:Say.lang ->
  ?board_sort:string ->
  t ->
  t
(** Sync the current live TUI theme/language/board-sort values into the
    in-memory schema fields (for non-dirty keys) so stepping starts from the
    live state even if [runtime.toml] held an older value. *)

val mark_dry_run_loading : t -> t
val awaits_preview : generation:int -> Wire_config.patch_request -> t -> bool
val mark_save_in_flight : t -> t
val clear_in_flight : t -> t
(** Reset in-flight [Save_in_flight] and [Dry_run_loading] states back to idle
    when leaving an epoch whose replies are abandoned, preserving staged
    [dirty_fields]. *)

val patch_diff_rows :
  Wire_config.patch_response -> Masc_tui_ui.Diff.numbered list
(** What the patch changes, a row for every line of its hunks. A hunk line has
    one mark in front of the file's own text, so ["--- x"] is a removed
    ["-- x"]. *)

val apply_patch_response :
  ?target:Wire_config.config_target ->
  dry_run:bool ->
  ops:Wire_config.patch_op list ->
  Wire_config.patch_response ->
  t ->
  t
(** [ops] are the edits the request carried. A save unstages those and keeps
    an edit staged or changed while the save was out. *)
val apply_patch_error :
  patch:Wire_config.patch_request -> invalid_field:string option -> string -> t -> t

val section_title_say : settings_tree_section -> Say.t
(** Localized display title for a settings tree section. *)

val tree_sections : t -> settings_tree_section list
(** The loaded fields in groups, by the server's entity or by table, filtered
    live by [search_query]. *)

val visible_tree_rows : t -> settings_tree_row list
(** Flattened Left-Pane tree rows for 2-pane Settings rendering & navigation. *)

val selected_section : t -> settings_tree_section option

val field_label : lang:Say.lang -> Wire_config.schema_field -> string
(** Localized human-readable leaf label for a property row (never raw dotted
    [full_key]). *)

val unread_value_notice : t -> Wire_config.schema_field -> Say.t option
(** The value a row's file holds when the row's kind cannot read it, as it was
    written. [None] once a new value is staged. *)

val visible_fields : t -> Wire_config.schema_field list
val keeper_visible_fields : ?lang:Say.lang -> t -> Wire_config.schema_field list
(** All fields flattened across every section of [schema.sections] (never
    filtered by [active_tab]) and filtered by [search_query] using the single
    shared predicate matching localized label, [full_key], [label], and
    [description]. Returns [[]] when the schema is unloaded or belongs to a
    different target. *)

val keeper_selected_field : ?lang:Say.lang -> t -> Wire_config.schema_field option
(** Currently focused field in {!keeper_visible_fields}. *)

val inspector_fields : t -> Wire_config.schema_field list
(** Exact fields displayed in the Right-Pane Property Inspector, including
    synthesized [tui.*] preference fallback rows when [General & UI] has no
    server schema section and [search_query = ""]. *)
val is_tui_pref_key : string -> bool
val selected_field : t -> Wire_config.schema_field option
val apply_tui_pref_op :
  observed_at:Clock.Mono.t ->
  full_key:string ->
  Wire_config.patch_op ->
  t ->
  t

val stage_patch : full_key:string -> Wire_config.patch_op -> t -> t
val unstage_patch : full_key:string -> t -> t
val clear_dirty : t -> t
val dirty_count : t -> int
val arm_discard_confirm : t -> t
val disarm_discard_confirm : t -> t

val step_field :
  delta:int -> Wire_config.schema_field -> t -> (t * bool, string) result
(** Step a writable discrete/numeric field by [delta] ([Field_enum] wrap-cycles,
    entering at the first choice from the right key or the last from the left
    when no listed choice is selected,
    [Field_bool] toggles, [Field_int] steps by [delta] clamped to bounds,
    [Field_float] steps by [delta *. 0.1] stopping on an end the value may
    sit on, unstaging when returning to the original schema value). A float
    step onto or past an end the value must stay inside is [Error reason]. Returns [Ok (t, false)] for
    non-steppable string/list fields and [Error reason] for read-only, secret,
    or structured fields. *)

val step_selected_field : delta:int -> t -> (t * bool, string) result
(** {!step_field} applied to {!selected_field} in Settings [Pane_inspector]. *)

val step_keeper_field :
  ?lang:Say.lang -> delta:int -> t -> (t * bool, string) result
(** {!step_field} applied to {!keeper_selected_field} in [Keeper_config]. *)

val build_patch_request :
  dry_run:bool -> t -> (Wire_config.patch_request, string) result

val is_editing_field : t -> bool

val focus_correction : full_key:string -> t -> t option
(** Select the editable field named by the server, leaving searches and ongoing edits alone. *)

val is_editing_new_keeper_name : t -> bool
val begin_edit_new_keeper_name : t -> t
val begin_edit_field :
  ?step_enum:bool -> Wire_config.schema_field -> t -> (t, string) result
(** Begin editing or immediately toggle/step [field]. [Field_bool] always
    toggles immediately; [Field_enum] steps [+1] when [step_enum = true]
    (default) or opens inline text edit when [step_enum = false]; scalar/list
    fields open [editing_field_key]/[editing_buffer]. *)

val begin_edit_selected : t -> (t, string) result
val begin_edit_keeper_selected : ?lang:Say.lang -> t -> (t, string) result
val stage_remove_selected : t -> (t, string) result
(** Stage (or unstage if already staged) a {!Wire_config.Remove_key} patch op
    for the currently selected writable field. *)
val stage_remove_keeper_selected : ?lang:Say.lang -> t -> (t, string) result
val update_edit_buffer : string -> t -> t
val edit_field : Masc_tui_term.Text_cursor.edit -> t -> t
(** Edits the value being typed. An edit that changes nothing leaves the
    question about dropping the changes as it is. *)

val cancel_edit_field : t -> t
val commit_edit_field : t -> (t, string) result
(** Strictly parse [editing_buffer] against the selected field's
    {!Wire_config.field_kind} (never silently defaulting invalid ints, floats,
    bools, or enum choices) and stage the resulting {!Wire_config.patch_op}. *)

val move_selection : tree_rows:int -> delta:int -> t -> t
(** Move in the pane that has the keys. [tree_rows] is how many rows of the tree
    the screen shows at once. *)

val move_keeper_selection :
  ?lang:Say.lang ->
  ?fallback_count:int ->
  delta:int ->
  t ->
  t
(** Move [selected_field_index] across all {!keeper_visible_fields} (or
    [fallback_count], default [5], while the target keeper's schema is still
    unloaded). *)
val move_dry_run_scroll : max_scroll:int -> delta:int -> t -> t
val mark_stale_all : t -> t
