(** Volatile record of mismatched receipt identities for one sender. *)
type t
val create : unit -> t

val observe :
  t -> Radio_store.Database.t -> string -> settled:bool -> Radio_calls_laws.outcome -> (unit, string) result
(** Called after the transport outcome commits. Never retries or settles a call. *)

val count :
  t -> Radio_store.Database.t -> current:(Radio_store.Signal.kept -> (bool, string) result) ->
  (int, string) result
(** The reader already owns a snapshot. Check the present assignment
    of each waiting call. Never publish internal ids. *)
