(** Correlate a server dispatch and the exact channel handed to a VM.
    A ticket has no authority. It cannot open a channel or select a Keeper. *)
type t
type call = private
  { tool : string
  ; task : Keeper_id.Task_id.t option
  ; turn_kind : Turn_record.turn_kind option
  }
type receipt = private { at : float; call : call option }

val create : unit -> t
(** One per fully bound SSH identity, including workspace and Keeper. *)

val with_tool :
  base_path:string -> keeper_name:string -> tool:string ->
  source:Keeper_tool_call_log_context.turn_context option ->
  (unit -> 'a) -> 'a
(** Use the invocation's immutable context, never the Keeper's current Task or a tool input. *)

val with_channel :
  t -> base_path:string -> keeper_name:string ->
  (ticket:string -> writing:(unit -> unit) -> 'a) -> 'a
(** Retain the correlation from the request write boundary until the channel
    closes and the most recent write until a later one supersedes it. *)

val find : t -> ticket:string -> receipt option
