(** The owner record of an operator Keeper, written before its definition.

    The engine runs an operator Keeper only when the authorization log names
    it as one. The lifecycle [up] route and the dashboard's Keeper creation
    (a committed [keeper_create] config patch) record that owner through
    {!ensure_registered} before they write a definition. A definition written
    without the record is a Keeper the engine refuses to run. *)

type refusal =
  | Server_starting  (** No authorization zone is published yet. *)
  | No_caller  (** No authenticated caller is bound to the request. *)
  | Person_keeper  (** A person's Keeper already has this engine name. *)
  | Not_admin_session
      (** The log names no owner and the caller is not an active Admin browser
          session, the only caller that may register one. *)
  | Invalid_name of string  (** The name is not an engine name. *)
  | Not_recorded of string  (** The authorization log did not write the record. *)

(** [Ok ()] when the log names [engine_name] as an operator Keeper: either it
    already did, or this call wrote the record with [caller] as its author.
    The caller is passed in because a request's work can run on a pool domain
    where {!Server_auth_context.current} answers [None]. *)
val ensure_registered
  :  Server_auth_context.caller_context option
  -> string
  -> (unit, refusal) result
