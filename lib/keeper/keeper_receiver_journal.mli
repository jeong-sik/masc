(** Append-only SQLite stores of what one provider receiver observed.

    A receiver is one process generation and session of an official client,
    and for some journals one invocation in it. Each receiver has a store of its
    own, whose metadata names the workspace, the Keeper and the receiver, so a
    copied file is rejected. A store does not extend the receiver's lifetime,
    and no journal says that all provider events were persisted. *)

type error =
  | Invalid_scope of string
  | Invalid_observation of string
  | Missing_store
  | Corrupt of
      { seq : int
      ; detail : string
      }  (** [seq] is 0 when the damage is not one row's. *)
  | Conflicting_observation of string
      (** Another observation is stored under this key. *)
  | Sequence_exhausted
  | Cursor_store_mismatch
  | Cursor_ahead
  | Io_failed of exn
  | Directory_prepare_failed of Keeper_fs_durable_directory.failure
  | Store_unavailable of
      { operation : string
      ; detail : string
      }
  | Commit_unconfirmed of string

type cleanup_failure =
  { operation : string
  ; detail : string
  }

val cleanup_failure_to_string : cleanup_failure -> string

type 'a outcome =
  { result : ('a, error) result
  ; cleanup_failure : cleanup_failure list
  }
(** Cleanup diagnostics never replace a known committed receipt or a primary
    error. *)

val problem : 'a outcome -> (error option * cleanup_failure list) option
(** The error and the cleanup failures, when there is any. *)

type cursor = private
  { store_id : string
  ; after_sequence : int
  }

val cursor : store_id:string -> after_sequence:int -> (cursor, error) result
(** Strict nonempty incarnation and JSON-safe nonnegative sequence. A store ID
    is minted once, with the store's metadata. The cursor is checked against the
    actual store inside the read snapshot. *)

type validation = private
  { store_id : string
  ; through_sequence : int
  }
(** One exact fully audited snapshot, not later live state. *)

type change_hint = private
  { store_id : string
  ; through_sequence : int
  }
(** An unchecked change observation: only the schema, the exact metadata and
    the agreement of the sequence with the last row were read. Equal hints do
    not establish unchanged history or integrity, and a hint does not clear a
    prior audit failure. *)

type keeper = private
  { base_path : string
  ; keeper_name : string
  }
(** The authenticated workspace, by its canonical path, and the Keeper. *)

val keeper : base_path:string -> keeper_name:string -> (keeper, error) result

(** How the parts of a receiver are read back from its path: a directory for
    each part and a store file for the last. *)
type 'receiver layout =
  | Store of (string -> 'receiver)
  | Directory of (string -> 'receiver layout)

(** What one journal keeps. The strings are part of its files. *)
module type Subject = sig
  type observation
  type receiver

  val label : string
  (** Names the subject in errors and logs, such as ["native task"]. *)

  val directory : string
  (** The journal's place in the [.masc] directory. *)

  val schema : string
  val application_id : int
  val version : int

  val key_column : string
  val key : observation -> string
  (** An observation's own name. The same key with the same observation is a
      replay; with another one it is a conflict. *)

  val receiver_columns : (string * (receiver -> string)) list
  (** The metadata columns that name the receiver, in the order of [layout]. *)

  val layout : receiver layout

  val origin : observation -> string * receiver
  (** The Keeper's name and the receiver the observation came from. *)

  val to_json : observation -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (observation, string) result

  val announce : keeper_name:string -> unit
  (** Tells readers that a record was appended. *)
end

module type S = sig
  type observation
  type receiver

  type record = private
    { seq : int
    ; recorded_at : float
    ; observation : observation
    }
  (** [recorded_at] is the local append clock, not provider reception time or an
      ordering proof against other events. The sequence is local to the store. *)

  type commit =
    | Appended of record
    | Replayed of record

  type audits
  (** The store incarnations one collector has audited in full. *)

  val audits : unit -> audits

  type reader
  type publication

  val publication : audits -> keeper -> observation -> publication
  (** An observation for the store of the receiver it came from. Its Keeper has
      to be this one. *)

  val reader_of_publication : publication -> reader

  val append : publication -> commit outcome
  (** One SQLite transaction derives the sequence and replay or conflict from
      disk. The first transaction with these [audits] for a store incarnation
      audits the full history; later ones validate the addressed row, the
      schema, the metadata and the last row only, so damage to an unrelated
      older row can remain undetected until a full read. There is no stat-based
      trust cache. SQLite busy is an immediate typed refusal. A failed COMMIT is
      unconfirmed, not proof that nothing was committed: append the same
      publication again to reconcile. *)

  val publish : (publication, error) result -> commit outcome
  (** {!append}, and announce a record that is new. *)

  val report : keeper_name:string -> commit outcome -> unit
  (** Logs the error and the cleanup failures. *)

  val open_reader :
    base_path:string -> keeper_name:string -> receiver -> (reader, error) result
  (** The caller captures the authenticated workspace and Keeper; a public
      payload cannot select them. Every part of the receiver must match the
      store's immutable metadata. *)

  val receiver : reader -> receiver
  val path : reader -> string

  type snapshot = private
    { validation : validation
    ; records : record list
    ; keeper_name : string
    ; receiver : receiver
    }
  (** [keeper_name] and [receiver] are the opened store's own scope. An empty
      suffix has no row to carry it, so a projection labels a page from here. *)

  val read : ?after:cursor -> reader -> snapshot outcome
  (** Opens with [Sqlite_file.open_reader (Owned Delete)]: read-write with
      [PRAGMA query_only=1], and never creates a missing store. Every row in one
      SQLite read transaction is validated before any selected row is returned.
      No sequence gap is not proof that all provider events persisted. *)

  val next_cursor : snapshot -> cursor

  val read_hint : reader -> change_hint outcome
  (** Opens like {!read}. It waits for a writer's lock as
      [Sqlite_file.open_reader] does; no stat cache or other retry. *)

  type 'state entry =
    { receiver : receiver
    ; state : ('state, error) result
    }

  val discover : base_path:string -> keeper_name:string -> validation entry list outcome
  (** Read-only descriptor-owned enumeration of the journal's directories, each
      store read in full. Every workspace root and ancestor, including empty
      directories, must have the effective UID and lack group and other write
      permission; final descriptor and path validation repeats those checks.
      Cold absence is allowed only below a freshly validated workspace root; a
      directory that disappears after it was enumerated is an error. Unknown
      filenames are ignored, never deleted. The outer error means that the
      enumeration failed; an entry's means that this receiver could not be
      validated. Neither an empty result nor a valid file proves historical
      completeness. Directory enumeration and later SQLite pathname opens are
      independent: this does not establish owned leaf-open continuity. *)

  val discover_hints : base_path:string -> keeper_name:string -> change_hint entry list outcome
  (** The same enumeration, with {!read_hint} for each store. *)

  val error_to_string : error -> string

  module For_testing : sig
    val append_with_io :
      commit:(Sqlite3.db -> Sqlite3.Rc.t) ->
      close:(Sqlite3.db -> bool) ->
      publication ->
      commit outcome
    (** The actual append transaction with injected COMMIT and close operations. *)

    val discover :
      before_read:(string -> unit) ->
      after_read:(string -> unit) ->
      base_path:string ->
      keeper_name:string ->
      validation entry list outcome
    (** Fault callbacks after actual directory binding and after enumeration. *)

    val discover_hints :
      before_read:(string -> unit) ->
      after_read:(string -> unit) ->
      base_path:string ->
      keeper_name:string ->
      change_hint entry list outcome
  end
end

module Make (Subject : Subject) :
  S with type observation := Subject.observation and type receiver := Subject.receiver
