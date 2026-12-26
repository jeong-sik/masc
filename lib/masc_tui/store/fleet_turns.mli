(** Active turns: the read that owns them, their previews, and what an observer event changes. *)

open Masc_tui_core
open Masc_tui_protocol

val chat_control_token_for : keeper:string -> Fleet_state.t -> string option
val update_chat_control_token : keeper:string -> token:string -> Fleet_state.t -> Fleet_state.t
val owner_turn_for : keeper:string -> Fleet_state.t -> Wire_keeper_turns.active_turn option
(** The running turn as the Owner published it in [Query.keeperTurns],
    or [None] when that row is idle, unavailable or absent. Unlike
    {!Fleet_state.active_turn_for} it never falls back to the Keeper listing, so its
    [interrupt_token] is the Owner's own and may name the turn to cut. *)

val has_active_chat_stream : keeper:string -> Fleet_state.t -> bool

val turn_pulse : Fleet_state.t -> string -> Wire_turn_pulse.turn_pulse option
(** The named keeper's turn pulse, [None] when the last roster read sent none. *)

val enrich_scorecard :
  (Wire_dashboard_shell.daily_scorecard -> Wire_dashboard_shell.daily_scorecard) -> Fleet_state.t -> Fleet_state.t
val observe_worked : keeper:string -> at_unix:float -> elapsed_ms:int -> Fleet_state.t -> Fleet_state.t
val apply_turns :
  ?observer_instance_id:string -> observed_at:Clock.Mono.t ->
  Wire_keeper_turns.keeper_turn_row list -> Fleet_state.t -> Fleet_state.t
val observe_turn_preview :
  keeper:string -> Wire_keeper_turns.turn_preview_update -> Fleet_state.t -> Fleet_state.t
(** Reconcile a preview only with the matching observed Owner slot. A preview
    received first is available to the next matching turns response. *)

val clear_turn_preview_updates : Fleet_state.t -> Fleet_state.t
(** [turn_preview_updates] revisions are meaningful within one observer
    process and workspace. *)

val clear_turns_scope : since:Clock.Mono.t -> Fleet_state.t -> Fleet_state.t
(** Drops current-turn data owned by the previous Observer instance. *)

val current_turns_scope : started_at:Clock.Mono.t -> Fleet_state.t -> bool
val turns_owner_changed : observer_instance_id:string option -> Fleet_state.t -> bool
val apply_fleet_stream_event :
  observed_at:Clock.Mono.t -> Wire_fleet_stream.fleet_stream_event -> Fleet_state.t -> Fleet_state.t

val mark_fleet_reading_stale : Fleet_state.t -> Fleet_state.t
(** The fleet's reading may be old. The server tells it once per connection
    and then only when it changes, so nothing but the next connection says
    that it still stands. *)

val apply_heartbeat :
  keeper:string ->
  in_turn:bool option ->
  at_unix:float ->
  Fleet_state.t ->
  Fleet_state.t

val overlay_turn_on_keeper : Masc_tui_protocol.Wire_keeper_turns.keeper_turn_row list -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary

val apply_keeper_preview : Masc_tui_protocol.Wire_keeper_turns.turn_preview_update -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary

val retire_pending_tool : Fleet_state.active_tool_call -> Fleet_state.active_tool_call

val retire_pending_tools : Fleet_state.active_tool_call list -> Fleet_state.active_tool_call list

val suspend_pending_tools : Fleet_state.active_tool_call list -> Fleet_state.active_tool_call list

val reopen_suspended_tools : Fleet_state.active_tool_call list -> Fleet_state.active_tool_call list
