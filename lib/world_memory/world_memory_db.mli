(** The World Memory database ([<base_path>/.masc/world_memory.db]): its file,
    its schema and its transactions.

    Every function here does blocking file work. A caller runs it off the main
    Eio domain ({!Domain_pool_ref.submit_io_or_inline}). A reader takes no lock:
    in WAL mode it neither blocks a writer nor waits for one. *)

type error =
  | Db_unavailable of string
  | Invalid_state of string

val error_to_string : error -> string

val invalid : ('a, string) result -> ('a, error) result
(** A refusal in words becomes {!Invalid_state}. *)

val database_filename : string
val db_path : base_path:string -> string

val subscribe_commits : base_path:string -> (unit -> unit) -> (unit -> unit)
(** An in-process [update] or [write] at this path has committed, possibly
    without changing anything the reader uses. Subscribe before checking.
    The callback must not block. The result removes the subscription.
    External writers or other spellings of the path need an explicit read. *)

(** Whether the database file is there to read. [Absent] is no file, or one
    that was created and never written. [Unreadable] is a path that cannot be
    looked at (permission, I/O) or is not a plain file; the reason is in the
    string. *)
type presence =
  | Absent
  | Present
  | Unreadable of string

val presence : base_path:string -> presence

(** Statements on an open connection. A failed one is {!Db_unavailable}. *)
module Sql : Sqlite_statement.S with type error := error

val int : int -> Sqlite3.Data.t
(** An integer to bind. *)

val with_search_table : (Sqlite3.db -> ('a, error) result) -> ('a, error) result
(** One private, in-memory copy of the empty World search schema. The
    connection closes at the end of the call, including on failure. *)

val read
  :  base_path:string
  -> (Sqlite3.db -> ('a, error) result)
  -> ('a option, error) result
(** One read transaction, so every statement sees the same state. [Ok None]
    when there is no database. *)

val update
  :  base_path:string
  -> now:float
  -> actor:string
  -> (Sqlite3.db -> ('a, error) result)
  -> ('a option, error) result
(** One write transaction on the database that is there. [Ok None], and no file,
    when there is none. *)

val write
  :  base_path:string
  -> now:float
  -> actor:string
  -> (Sqlite3.db -> ('a, error) result)
  -> ('a, error) result
(** One write transaction, on a new database when there is none. A time or an
    actor that history cannot read back is refused before any file is made. *)

val cursor : Sqlite3.db -> (int, error) result
(** The sequence that the next change will take. *)

val next_seq : Sqlite3.db -> (int, error) result
(** Takes the next sequence of the change log, inside a write transaction. *)

val cached_reader
  :  load:(Sqlite3.db -> ('a, error) result)
  -> cacheable:('a -> bool)
  -> base_path:string
  -> ('a option, error) result
(** Like {!read}, with the answer kept until another connection commits. An
    answer that is not [cacheable] is read again next time. Build the reader
    once: the partial application [cached_reader ~load ~cacheable] holds the
    cache. *)
