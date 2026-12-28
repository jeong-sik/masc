(** The run of this server, as an observer names it.

    A server has one workspace for as long as it runs, so the run alone says
    which workspace and which event numbers an earlier answer came from. *)

val id : string
(** {!Build_identity.runtime_instance_id}. Clients send it back unread. *)

type refusal =
  | Required
  | Ambiguous
  | Changed

val admit : Httpun.Request.t -> (unit, refusal) result
(** Require exactly one instance header, and that it names this run. *)

val admit_if_named : Httpun.Request.t -> (unit, refusal) result
(** {!admit}, except that a request without the header passes: its caller
    learns the instance from the answer. *)

val refuse : refusal -> Http_reqd.t -> unit
(** A missing or repeated header answers 400, another run's instance 409. *)

val response_headers : unit -> Httpun.Headers.t
(** The headers of an event stream of this run: its instance and how long a
    quiet stream may stay silent. *)

val private_response_headers : unit -> Httpun.Headers.t
(** {!response_headers} with private no-store caching. *)

val replay_headers :
  Sse_wire.observer_handshake -> Sse.replay option -> (string * string) list
(** Describe the negotiated cursor and any gap in the retained replay window
    before opening the event stream. *)
