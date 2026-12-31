(** The Keeper list: grouping, order, filter, selection, and the reads that fill it. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val next_group_axis : Fleet_state.group_axis -> Fleet_state.group_axis
val group_key_of_keeper : Fleet_state.t -> Wire_keepers_roster.keeper_summary -> string

val runtime_say : Wire_keepers_roster.keeper_runtime -> Say.t
(** The id of the runtime a Keeper runs on, or why it runs on none. *)

val fleet_health_counts : Wire_keepers_roster.keeper_summary list -> Fleet_live_state.fleet_health_counts
(** Compute {!fleet_health_counts} over a keeper list. *)

type companies_nav_row =
  | Nav_company_collapsed of string
  | Nav_keeper of Wire_keepers_roster.keeper_summary
val filtered_keepers : Fleet_state.t -> Wire_keepers_roster.keeper_summary list
val companies_nav_rows : Fleet_state.t -> companies_nav_row list
val company_groups :
  ?attention:Keeper_companies.attention_item list ->
  ?now_unix:float ->
  Fleet_state.t ->
  Keeper_companies.company_group list
val company_groups_with_costs :
  ?attention:Keeper_companies.attention_item list ->
  ?now_unix:float ->
  keeper_costs_24h:Keeper_companies.daily_costs ->
  Fleet_state.t ->
  Keeper_companies.company_group list
val grouped_keepers :
  ?attention:Keeper_companies.attention_item list ->
  ?now_unix:float ->
  ?keeper_costs_24h:Keeper_companies.daily_costs ->
  Fleet_state.t ->
  Keeper_companies.company_group list
(** Group filtered keepers along [t.group_axis] (company, status, sandbox, or
    runtime). Delegates to {!company_groups_with_costs} when [group_axis =
    Group_by_company]. *)

val sandbox_profile_of : keeper:string -> Fleet_state.t -> Wire_keepers_roster.keeper_sandbox_profile option
val fleet_infra_counts : Fleet_state.t -> int * int * int
(** [(microvm_count, remote_ssh_count, docker_count)] derived from keeper
    [meta.sandbox_profile]. *)

val set_wall_unix : float -> Fleet_state.t -> Fleet_state.t
(** Advance the fleet store's wall clock used to anchor 24h pulse windows and
    activity ordering. *)

val sparkline_24h : now_unix:float -> keeper:string -> Fleet_state.t -> float list
(** 48 half-hour slots ending at the slot holding [now_unix] for [keeper]'s
    turn pulse, or [[]] when the reading is stale or incomplete. *)

val aggregate_sparkline_24h :
  now_unix:float -> keepers:string list -> Fleet_state.t -> float list
(** The selected Keepers' combined slots. A stale or truncated roster, or
    any missing or partial pulse, leaves the whole series unavailable. *)

val keeper_turns_24h : now_unix:float -> keeper:string -> Fleet_state.t -> int option
(** Executed turns ([ok + failed]) in the 24h window ending at [now_unix] for
    [keeper], or [None] when the reading is stale or incomplete. *)

val tasks_done_24h_by : Fleet_state.t -> (string -> int) option
(** How many Tasks a name finished in the last 24 hours, from the count behind
    [scorecard_24h.tasks_done_24h]; 0 for a name that finished none. [None]
    while the server has given no count. Each call builds the table, so a
    screen keeps the answer for one draw. *)

val selected_keeper_summary : Fleet_state.t -> Wire_keepers_roster.keeper_summary option
val selected_company_keeper : Fleet_state.t -> Wire_keepers_roster.keeper_summary option
(** Resolve the selected keeper across {!company_groups} regardless of
    [collapsed_companies] (for Pulse company-row highlight and dive). *)

val apply_shell :
  observed_at:Clock.Mono.t -> Wire_dashboard_shell.dashboard_shell -> Fleet_state.t -> Fleet_state.t
val apply_keepers :
  observed_at:Clock.Mono.t -> Wire_keepers_roster.keeper_summary list -> Fleet_state.t -> Fleet_state.t
val apply_roster :
  observed_at:Clock.Mono.t -> Wire_keepers_roster.keepers_roster -> Fleet_state.t -> Fleet_state.t
(** [apply_keepers] for the readable rows; replaces [unreadable_keepers] and
    [declared_keepers]. *)

val apply_roster_extras : Wire_keepers_roster.keeper_roster_extras -> Fleet_state.t -> Fleet_state.t

val clear_roster_read_order : Fleet_state.t -> Fleet_state.t
val roster_observer_instance_id : Fleet_state.t -> string option
(** Owner of the current roster, absent until a scoped full reply in this epoch. *)

val can_read_roster_member : keeper:string -> Fleet_state.t -> bool
(** A named read can replace a member of a fully accounted Gate roster. *)

val require_roster_read : since:Clock.Mono.t -> Fleet_state.t -> Fleet_state.t
val roster_refresh_required : Fleet_state.t -> bool
val current_roster_read : started_at:Clock.Mono.t -> Fleet_state.t -> bool
val current_keeper_row_read : keeper:string -> started_at:Clock.Mono.t -> Fleet_state.t -> bool
val applied_keeper_row : keeper:string -> started_at:Clock.Mono.t -> before:Fleet_state.t -> Fleet_state.t -> bool
(** This transition installed the named read, including a fresh observation of
    the same value. A rejected read or a required full roster has no receipt. *)

val observe_roster : observer_instance_id:string option -> started_at:Clock.Mono.t -> observed_at:Clock.Mono.t ->
  Wire_keepers_roster.keepers_roster -> Wire_keepers_roster.keeper_roster_extras option -> Fleet_state.t -> Fleet_state.t
val observe_keeper_row : keeper:string -> started_at:Clock.Mono.t ->
  Wire_keepers_roster.named_roster_row * Wire_keepers_roster.candle_observation option -> Fleet_state.t -> Fleet_state.t
(** Changes to membership or Gate projection require a new full roster. *)

val diagnostics_for :
  keeper:string -> Fleet_state.t -> Wire_keeper_diagnostics.keeper_diagnostics option

(** How a Keeper stands, by its roster row. *)
type standing =
  | Stopped  (** Paused or offline. *)
  | Failing  (** It runs, and its health reads failing, degraded or recovering. *)
  | Running

val standing : Wire_keepers_roster.keeper_summary -> standing

val path_rest_for :
  keeper:Wire_keepers_roster.keeper_summary -> Fleet_state.t -> Wire_keeper_diagnostics.runtime_path_rest option
(** Return [Some rest] only when [keeper] is not {!Stopped} and its walk is
    actively resting ([rest.status = "resting"]). *)

val roster_priority_rank :
  has_attention:bool ->
  ?path_rest:Wire_keeper_diagnostics.runtime_path_rest ->
  Wire_keepers_roster.keeper_summary ->
  int
(** Single SSOT priority tier for ordering Keepers inside fleet roster groups:
    [0] attention-blocked, [1] failing, [2] degraded/recovering/runnable
    [path_rest], [3] working/booting/active turn, [4] healthy, [5] idle/paused,
    [6] offline. *)

val sort_roster_keepers :
  ?attention_names:Fleet_state.String_set.t ->
  Fleet_state.t ->
  Wire_keepers_roster.keeper_summary list ->
  Wire_keepers_roster.keeper_summary list
(** Stably sort Keepers by {!roster_priority_rank} ascending, then name
    ascending. Defaults to [t.attention_names] when [~attention_names] is
    omitted. Shared by {!grouped_keepers}, {!companies_nav_rows},
    {!filtered_keepers}, {!visual_row_for_selection}, {!move_selection}, and
    {!Masc_tui_screens_ops.Screen_keepers}. *)

val set_attention_names : Fleet_state.String_set.t -> Fleet_state.t -> Fleet_state.t
(** Replace [t.attention_names] and re-sync selection while keeping the
    currently selected Keeper name and scroll offset where possible. *)

val set_fleet_mode : Nav.keepers_fleet_mode -> Fleet_state.t -> Fleet_state.t
val cycle_fleet_mode : Keymap.cycle_dir -> Fleet_state.t -> Fleet_state.t
val set_group_axis : Fleet_state.group_axis -> Fleet_state.t -> Fleet_state.t
val cycle_group_axis : Fleet_state.t -> Fleet_state.t
val set_keeper_dive_tab : Nav.keeper_tab -> Fleet_state.t -> Fleet_state.t
val cycle_keeper_dive_tab : Keymap.cycle_dir -> Fleet_state.t -> Fleet_state.t

val toggle_company_collapsed : string -> Fleet_state.t -> Fleet_state.t
val select_keeper : string -> Fleet_state.t -> Fleet_state.t
val move_selection : ?viewport_rows:int -> delta:int -> Fleet_state.t -> Fleet_state.t
val move_company_selection : ?viewport_rows:int -> delta:int -> Fleet_state.t -> Fleet_state.t
(** Step strictly [±delta] company rows in {!company_groups} (for Pulse
    Companies navigation), updating [pulse_scroll_offset] and selecting the
    target company's lead keeper. *)

val set_filter : string -> Fleet_state.t -> Fleet_state.t
val mark_keeper_details_stale : Fleet_state.t -> Fleet_state.t
val mark_keepers_stale : Fleet_state.t -> Fleet_state.t
(** Also marks every keeper's [turn_records] stale. *)

val has_persisted_op_match : (Wire_chat_history.chat_message -> String.t option) -> Wire_chat_history.chat_message list -> String.t list -> bool

val keeper_idle_status : Glyph.t * Theme.status_token * Say.t

val keeper_status :
  Wire_keepers_roster.keeper_summary -> Glyph.t * Theme.status_token * Say.t
(** The mark, the tone and the word for the state a Keeper is in. An offline and
    an idle Keeper have the same mark and tone, and only the word tells them
    apart, so draw the word wherever you draw the mark. *)
