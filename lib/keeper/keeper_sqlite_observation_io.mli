(** Private SQLite resource/statement mechanics shared by receiver journals.
    Schema, scope, sequence, admission and audit authority remain in each store. *)
val exec : error:(operation:string -> detail:string -> 'e) -> Sqlite3.db ->
  operation:string -> string -> (unit, 'e) result
type step = Row | Done | Failed of Sqlite3.Rc.t
(** One [Sqlite3.step]: a row is ready, the statement finished, or it failed with the given code. *)
val step : Sqlite3.stmt -> step
val failure : error:(operation:string -> detail:string -> 'e) -> Sqlite3.db ->
  operation:string -> Sqlite3.Rc.t -> 'e
(** The error [exec]/[bind]/[commit] build for a non-success code: ["<code>: <errmsg>"]. *)
val done_ : error:(operation:string -> detail:string -> 'e) -> Sqlite3.db ->
  Sqlite3.stmt -> operation:string -> (unit, 'e) result
(** Steps once; [Ok ()] only for DONE. A row or any other code is an [Error]. *)
val statement : error:(operation:string -> detail:string -> 'e) ->
  on_cleanup:(operation:string -> detail:string -> unit) ->
  Sqlite3.db -> operation:string -> string ->
  (Sqlite3.stmt -> ('a, 'e) result) -> ('a, 'e) result
(** Prepares [sql], passes the statement to [f], and finalizes it.
    [on_cleanup] reports cleanup-only finalize failures; it is not called when
    [Sqlite3.finalize] repeats the same error code that a failing body already
    surfaced. *)
val bind : error:(operation:string -> detail:string -> 'e) ->
  Sqlite3.db -> Sqlite3.stmt -> Sqlite3.Data.t list -> (unit, 'e) result
val with_database : ?open_writer:(string -> Sqlite3.db) -> label:string -> before_open:(unit -> (unit, 'e) result) ->
  error:(operation:string -> detail:string -> 'e) ->
  on_cleanup:(operation:string -> detail:string -> unit) ->
  close:(Sqlite3.db -> bool) -> journal:Sqlite_file.journal -> create:bool -> path:string ->
  (Sqlite3.db -> ('a, 'e) result) -> ('a, 'e) result
(** Runs blocking database work in a systhread, closes its exact handle, retains
    cleanup separately from the returned result and does not swallow cancellation.
    Caller supplies pre-open/path/scope validation, run inside the same systhread. No leaf-open continuity claim.
    [journal] is the mode the store's writer sets. [create:false] opens the
    existing file with [Sqlite_file.open_reader (Owned journal)]. *)
val commit : error:(operation:string -> detail:string -> 'e) ->
  unconfirmed:(string -> 'e) -> show_error:('e -> string) ->
  commit:(Sqlite3.db -> Sqlite3.Rc.t) -> Sqlite3.db -> (unit, 'e) result
val scalar : error:(operation:string -> detail:string -> 'e) ->
  on_cleanup:(operation:string -> detail:string -> unit) ->
  Sqlite3.db -> string -> (Sqlite3.Data.t, 'e) result
(** Runs a query that must return exactly one row; returns its first column. Zero rows, a second row or a failure is an [Error]. *)
val companions_absent : string -> (bool, string) result
(** Whether the database file at this path has none of SQLite's journal, WAL and
    shared-memory files beside it. *)

(** What a store makes of a failed SQLite operation. *)
module type Store_error = sig
  type t

  val sqlite : operation:string -> detail:string -> t
end

(** The statement helpers of a store that has one error for every failed
    operation and says nothing about a failed finalize. The string after the
    database names the operation in that error. *)
module Statements (E : Store_error) : sig
  val failure : Sqlite3.db -> string -> Sqlite3.Rc.t -> E.t
  val exec : Sqlite3.db -> string -> string -> (unit, E.t) result

  val with_statement :
    Sqlite3.db -> string -> string -> (Sqlite3.stmt -> ('a, E.t) result) -> ('a, E.t) result

  val bind : Sqlite3.db -> string -> Sqlite3.stmt -> Sqlite3.Data.t list -> (unit, E.t) result
  val table_exists : Sqlite3.db -> string -> (bool, E.t) result

  val int64_pragma : Sqlite3.db -> string -> (int64, E.t) result
  (** The value of the pragma of this name. *)
end
