(** Admin-only durable Keeper event-queue control boundary. *)

module Http = Http_server_eio

val route : string -> string option

(** A successful reply carries the parsed [operation] address alongside
    its transition [result] and the independent [audit] result. A committed
    transition can require follow-up even when the HTTP status is 200. *)
val handle_post :
  Mcp_server.server_state ->
  actor:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  keeper_name:string ->
  string ->
  unit

module For_testing : sig
  val record_audit : (unit -> unit) -> Yojson.Safe.t
  (** The production audit receipt boundary. Exceptions never become public
      payload; cancellation still propagates. *)
end
