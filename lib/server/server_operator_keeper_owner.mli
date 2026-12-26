(** The owner record of an operator Keeper, written before its definition.

    The engine runs an operator Keeper only when the authorization log names
    it as one. The lifecycle [up] route and the dashboard's Keeper creation
    (a committed [keeper_create] config patch) record that owner through
    {!ensure_registered} before they write a definition. A definition written
    without the record is a Keeper the engine refuses to run. *)

type registration =
  | Upsert
  | Create_only of Workspace.config
      (** Check both files with the manifest lock held through registration. *)
  | Create_under_manifest_lock of Workspace.config
      (** Config commit has locked the manifest and checked its absence.
          Check the metadata without acquiring the same lock again. *)

type refusal =
  | Server_starting  (** No authorization zone is published yet. *)
  | No_caller  (** No authenticated caller is bound to the request. *)
  | Person_keeper  (** A person's Keeper already has this engine name. *)
  | Not_admin_session
      (** The log names no owner and the caller is not an active Admin browser
          session, the only caller that may register one. *)
  | Invalid_name of string  (** The name is not an engine name. *)
  | Already_exists  (** Creation would adopt a declaration or a snapshot. *)
  | Not_recorded of string  (** A store could not be read or the log write failed. *)

(** A read-only preview. Commit checks this again under the manifest lock. *)
val check_creation_snapshot : Workspace.config -> string -> (unit, refusal) result

(** [Ok ()] when the log names [engine_name] as an operator Keeper: either it
    already did, or this call wrote the record with [caller] as its author.
    The caller is passed in because a request's work can run on a pool domain
    where {!Server_auth_context.current} answers [None]. *)
val ensure_registered
  :  registration:registration
  -> Server_auth_context.caller_context option
  -> string
  -> (unit, refusal) result
