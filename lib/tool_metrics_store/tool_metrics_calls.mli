(** The stored tool calls, held in memory.

    A chart of the last day counts about 80,000 calls and one of the last month
    a million. Each comes from four tables, and a new call lands about once a
    second. So a read takes from the database only the rows added since the
    read before it. The database stays the authority: what is held is dropped
    and read again when it no longer continues the same table. *)

(** The calls of one database snapshot. Later reads do not change it. *)
type t

(** A stored row this version cannot read, such as one with a failure class that
    only a later version knows. It is kept with what places it, so that it fails
    the questions that select it and no others. *)
type unreadable = { ts : float; tool_name : string; error : string }

val read
  :  file:Sqlite_database_file.t
  -> Sqlite3.db
  -> since:float
  -> (t, string) result
(** Every stored call from [since] on. [file] is the file the connection has
    open, and no transaction may be open on it. The first read of a file, and
    one that reaches further back than the ones before, reads every row from
    [since]. It blocks its thread.

    A row it cannot read is handed to {!iter}. Only one without a finite time,
    which no window can place, is an [Error] here.

    Held calls that no read asked for during a whole hour are dropped by the
    read that finds the next hour's first call. Without reads they stay: a
    month of a million calls holds about 150 MB. *)

val iter
  :  t
  -> since:float
  -> f:(Tool_metrics_series.sample -> (unit, string) result)
  -> unreadable:(unreadable -> (unit, string) result)
  -> (unit, string) result
(** Calls [f] for each call at or after [since], and [unreadable] for each row
    there that could not be read, hour by hour. It stops at the first [Error].
    [since] is not before the one given to {!read}. *)

val caller_of_statement : Sqlite3.stmt -> int -> (string option, string) result
(** The caller in a result column. [None] is a call whose caller was not
    recorded. *)

val forget : unit -> unit
(** Drops what is held. *)
