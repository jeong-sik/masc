(** The command palette: what it offers, and which entries a query finds. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val clamp_index : int -> int -> int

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

type keeper_lifecycle_op =
  | Op_wake_or_online
  | Op_pause
  | Op_resume
  | Op_shutdown

type palette_action =
  | Pal_keymap_action of Keymap.action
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
  | Pal_dive_wiki of string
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

val palette_len : Model.t -> int

val open_palette : Model.t -> Model.palette_mode -> Model.t * Cmd.t list

val palette_filtered_keepers : Model.t -> Wire_fleet.keeper_summary list

val contains_ci : needle:string -> string -> bool
