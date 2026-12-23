(** The open responses that watch one Keeper operation, and the events sent to them. *)

val register_operation_live_sink :
  base_path:string ->
  keeper_name:string ->
  operation_id:string ->
  (position:Chat_frame_position.t option -> Ag_ui.event -> unit) ->
  unit ->
  unit
(** Puts every event published for the operation from now on in the sink,
    with its journal position. The returned function removes the sink. *)

val ag_ui_terminal_event : Ag_ui.event -> bool

val publish_operation_live_event : base_path:string -> keeper_name:string -> operation_id:string -> position:Chat_frame_position.t option -> Ag_ui.event -> unit
