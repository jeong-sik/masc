(** Reuse read results only on the SQLite connection that observed them.
    Each checked-out connection belongs to one caller. Neither waiting on
    SQLite nor loading, projecting or closing a result holds the pool lock. *)

type ('key, 'value) t

val create :
  storage:Sqlite_file.t ->
  capacity:int ->
  max_idle_per_path:int ->
  configure:(Sqlite3.db -> unit) ->
  ('key, 'value) t
(** [capacity] bounds retained results across all files. Each idle connection
    accounts for at least one place. [configure] runs once per cold reader. *)

val read :
  ('key, 'value) t ->
  path:string ->
  follow:bool ->
  present:(Sqlite_database_file.t -> bool) ->
  key:'key ->
  valid:('value -> bool) ->
  cacheable:('value -> bool) ->
  error:(string -> 'err) ->
  load:(Sqlite3.db -> ('value, 'err) result) ->
  ('value option, 'err) result
(** Resolve the selected file on each call. A missing file or one for
    which [present] is false returns [Ok None]. [key] is immutable and structurally comparable. [valid] checks any
    non-database constraints, such as moving window bounds. [load] must
    consume one consistent snapshot and leave no transaction open.
    A changing database or a partial result can be returned without
    remembering it. Errors retire the reader. *)

val clear : ('key, 'value) t -> unit
(** Close idle readers and retire concurrent checkouts on return. *)

val data_version : Sqlite3.db -> (int, string) result
(** Compare only on a single connection. Its own commits do not increment
    this value. *)
