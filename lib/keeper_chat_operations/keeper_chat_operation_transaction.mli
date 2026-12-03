(** SQLite commands and the writer transaction shared by chat-store schema and
    domain writes. Callers publish effects only after [with_immediate] returns
    [Ok]. *)

val sqlite_error : Sqlite3.db -> string -> Sqlite3.Rc.t -> string

val exec :
  Sqlite3.db -> operation:string -> error:(string -> 'error) -> string ->
  (unit, 'error) result

val with_immediate :
  Sqlite3.db -> begin_operation:string -> error:(string -> 'error) ->
  (unit -> ('a, 'error) result) -> ('a, 'error) result
(** Rolls back an acquired transaction on error or exception. A commit error
    may mean SQLite committed but its acknowledgement was lost. *)

type commit_fault = Fail_before_commit | Fail_after_commit
val fail_next_commit : commit_fault -> unit
val clear_commit_fault : unit -> unit
