(** How far a long task has come, sent to SSE readers as JSON-RPC
    [notifications/progress]. *)

val set_sse_callback : (about:Sse_about.t -> Yojson.Safe.t -> unit) -> unit
(** Where notifications go. Until it is set they go nowhere. *)

val notify :
  task_id:string ->
  about:Sse_about.t option ->
  progress:float ->
  ?message:string ->
  ?estimated_remaining:float ->
  unit ->
  unit
(** [progress] runs from 0 to 1, and [estimated_remaining] is in seconds. Sends
    nothing when [about] is [None]: the producer could not name what the task
    is about and has logged that (RFC keeper-events-reach-their-readers D1). *)

(** Counts the steps of one task. The caller holds it, and nothing else does:
    a task that ends early just stops reporting. *)
module Tracker : sig
  type t

  val create : task_id:string -> about:Sse_about.t option -> total_steps:int -> t
  val step : t -> ?message:string -> unit -> unit
  val complete : t -> ?message:string -> unit -> unit
end
