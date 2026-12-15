(** One enabled, already attached Keeper account. Never accepts an endpoint,
    credential, tool name or arguments from the dashboard. *)

type target
val parse : string -> target option
val keeper : target -> string

val check :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  caller:Auth_gate.authenticated ->
  target -> Yojson.Safe.t option
(** [None] for a caller without authority over the selected Keeper. Only
    closed verdicts and aggregate counts cross the response boundary. *)
