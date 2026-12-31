(** The command palette: what it offers, and which entries a query finds. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val fuzzy_score : query:string -> string -> int option

type palette_section =
  | Pal_sec_commands
  | Pal_sec_workspaces
  | Pal_sec_keepers
  | Pal_sec_companies
  | Pal_sec_goals_tasks
  | Pal_sec_board_wiki
  | Pal_sec_sandboxes
  | Pal_sec_settings
  | Pal_sec_slash
  | Pal_sec_global_search

type keeper_lifecycle_op =
  | Op_wake_or_online
  | Op_pause
  | Op_resume
  | Op_shutdown

type palette_action =
  | Pal_keymap_action of Keymap.action
  | Pal_create_keeper_group
  | Pal_keeper_lifecycle of {
      keeper : string;
      op : keeper_lifecycle_op;
    }
  | Pal_menu_target of Nav.menu_target
  | Pal_dive_keeper of string
  | Pal_select_company of string
  | Pal_dive_goal of string
  | Pal_dive_task of string
  | Pal_dive_thread of string
  | Pal_dive_comment of {
      post_id : string;
      comment_id : string;
    }
  | Pal_dive_wiki of string
  | Pal_dive_global_goal of string
  | Pal_dive_global_task of string
  | Pal_dive_code_location of {
      repository_id : string;
      path : string;
      line : int option;
      memo_author : string option;
    }
  | Pal_dive_sandbox of string
  | Pal_open_infra_sandboxes of string
  | Pal_open_setting of {
      full_key : string;
      tab : Nav.settings_tab;
    }
  | Pal_slash_spec of Slash.spec

type palette_entry = {
  section : palette_section;
  badge : string;
  title : string;
  meta : string;
  tone : Theme.status_token option;
  action : palette_action;
}

val palette_entries : Model.t -> palette_entry list

val palette_entries_with_overflow :
  Model.t -> palette_entry list * (palette_section * int) list

val discord_sources_in_history : keeper:string -> Model.t -> Model.discord_source list

val palette_discord_sources : Model.t -> Model.discord_source list

val entry_id : palette_entry -> string
(** Deterministic stable identifier for ID-pinned palette selection across
    async search updates and query edits. *)

val equal_palette_section : palette_section -> palette_section -> bool

type notice_tone =
  | Notice_info
  | Notice_warning
  | Notice_error

type notice = {
  tone : notice_tone;
  text : string;
}

val pinned_notices : Model.t -> notice list
(** Non-scrolling status notices rendered above the scrollable palette list in
    [Palette_commands] (loading, waiting for auth, unsearched sandboxes
    ["찾아보지 않음"], degraded-bucket warnings, errors, bare-prefix hints, and
    genuine empty-scoped notices). Always empty when the palette has an empty
    query, slash input, or is in keeper/Discord mode. *)

val pinned_notice_height : inner_h:int -> Model.t -> int
(** Rows reserved at the top of the palette list area for {!pinned_notices}. *)

type command_row =
  | Row_header of palette_section
  | Row_overflow of int
  | Row_entry of {
      selectable_idx : int;
      entry : palette_entry;
    }

val command_rows : Model.t -> command_row list
(** Visual row sequence for [Palette_commands], interleaving section headers
    and per-section overflow rows with selectable entries. Shared SSOT between
    scroll math and {!Masc_tui_screens_core.Overlay_palette}. *)

val show_mode_bar : inner_h:int -> Model.palette_mode -> bool
(** Whether the palette modal renders the mode switcher bar inside [inner_h]. *)

val list_height_for_inner : inner_h:int -> Model.palette_mode -> int
(** Total list-area row capacity inside a palette card of inner height
    [inner_h], before subtracting {!pinned_notice_height}. *)

val list_height : Model.t -> int
(** Scrollable list row capacity derived from [m.viewport.rows],
    [m.palette.mode], and {!pinned_notice_height}, clamped to at least 1 for
    viewport scrolling. *)

type visual_bounds = {
  selectable_len : int;
  total_rows : int;
  selected_row_pos : int;
}

val visual_bounds : ?selected:int -> Model.t -> visual_bounds
(** Total selectable count, total visual row count, and 0-based visual row
    index of [selected] (defaults to [m.palette.selected]). *)

val compute_scroll_for_selection : selected:int -> Model.t -> int
(** Compute the next visual-row [palette_scroll_offset] for [selected] in
    visual-row coordinates matching {!Masc_tui_screens_core.Overlay_palette}. *)

val palette_len : Model.t -> int

val open_palette : Model.t -> Model.palette_mode -> Model.t * Cmd.t list

val edit_query :
  now:Clock.Mono.t -> (string -> string) -> Model.t -> Model.t
(** Apply a query edit in the open palette, scheduling debounced server global
    search in [Palette_commands] (with 0 fetch on empty/slash/bare prefix) and
    reconciling ID-pinned selection. *)

val pin_current_selection : selected:int -> Model.t -> Model.t
(** Move the palette selection to [selected], recompute scroll offset, and pin
    the highlighted entry's stable ID in [Palette_commands]. *)

val reconcile_selection : Model.t -> Model.t
(** Preserve the user's pinned entry ID after async global search results
    arrive; resets to index 0 and drops the pin if that entry is no longer
    present. *)

val palette_filtered_keepers : Model.t -> Wire_keepers_roster.keeper_summary list

val keeper_badge_tone_meta :
  lang:Say.lang ->
  Wire_keepers_roster.keeper_summary ->
  string * Theme.status_token * string
(** The badge, its tone and the text at the right of a Keeper's row. The text
    starts with the word for the Keeper's state. *)

