(** Model availability is separate from owner/auth/store readiness. *)
type reason =
  | No_model  (** Nobody has connected one yet, as in a new workspace. *)
  | Config_missing
  | Config_unreadable of { detail : string }
  | Config_invalid of { detail : string }
(** [detail] is the read or validation diagnostic as produced, e.g. the
    runtime binding that resolves no context window. {!message} carries it so
    the operator sees what to fix, not only that something is wrong. *)

type t = Not_initialized | Available | Setup_required of reason
val get : unit -> t
val set : t -> unit
val requires_setup : unit -> bool
val message : reason -> string
val to_json : unit -> Yojson.Safe.t

val note_runtime_loaded : unit -> unit
(** A loaded file does not end [Setup_required] by itself: the commit that
    loaded it sets [Available] after the exact-output registry, which the
    services that wait read. *)

val await_available : unit -> unit
(** What a service calls that boot could not start: it goes on once the server
    has models. *)
