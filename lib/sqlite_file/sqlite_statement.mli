(** SQL on one open connection: statements, their rows, and transactions.

    A store says once, in {!Make}, what a failed SQLite operation is in its own
    error type. Every [~operation] is the name of the step in that error.

    A statement is finalized whatever its body does, and the body's answer
    stands: SQLite destroys the statement also when finalize repeats the code of
    a failed step, which the body has already seen. {!Sqlite3.Error} and
    {!Sqlite3.SqliteError} become the store's error. Every other exception goes
    on to the caller unchanged. *)

type step =
  | Row  (** A row is ready to be read. *)
  | Done  (** The statement finished. *)
  | Failed of Sqlite3.Rc.t

val step : Sqlite3.stmt -> step

val finalize : Sqlite3.stmt -> unit
(** Ends a statement that {!S.prepare} gave. *)

(** What a transaction takes when it begins. *)
type transaction =
  | Read  (** [BEGIN]: every statement sees one state of the file. *)
  | Write  (** [BEGIN IMMEDIATE]: the write lock, before the first statement. *)

module type Error = sig
  type t

  val sqlite : operation:string -> detail:string -> t
end

module type S = sig
  type error

  val failure : Sqlite3.db -> operation:string -> Sqlite3.Rc.t -> error
  (** The error of an operation that ended with this code. Call it before
      another command on the connection, which replaces SQLite's message. *)

  val exec : Sqlite3.db -> operation:string -> string -> (unit, error) result
  (** Runs SQL that takes no values and gives no rows. *)

  val prepare : Sqlite3.db -> operation:string -> string -> (Sqlite3.stmt, error) result
  (** For a statement that outlives one call. The store ends it with
      {!finalize} before it closes the connection. *)

  val with_statement
    :  Sqlite3.db
    -> operation:string
    -> string
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a, error) result

  val bind
    :  Sqlite3.db
    -> operation:string
    -> Sqlite3.stmt
    -> Sqlite3.Data.t list
    -> (unit, error) result
  (** Binds the values to parameters 1, 2 and so on. *)

  val finish : Sqlite3.db -> operation:string -> Sqlite3.stmt -> (unit, error) result
  (** Steps once. A row, like a failure, is an [Error]. *)

  val run
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (unit, error) result
  (** One statement with its values, which gives no rows. *)

  val run_prepared
    :  Sqlite3.db
    -> operation:string
    -> Sqlite3.stmt
    -> Sqlite3.Data.t list
    -> (unit, error) result
  (** {!run} with a statement that is already prepared, and is ready for the
      next values afterwards. *)

  val run_each
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list Seq.t
    -> (unit, error) result
  (** One prepared statement, run once with each list of values. The first
      failure ends it. *)

  val fold
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> init:'acc
    -> ('acc -> Sqlite3.stmt -> ('acc, error) result)
    -> ('acc, error) result
  (** Reads every row in the order the query gives them. An [Error] from the
      function ends the read. *)

  val rows
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a list, error) result

  val first
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a option, error) result
  (** The first row. [None] when the query gives none. *)

  val int64 : Sqlite3.db -> operation:string -> string -> (int64, error) result
  (** The first column of the first row. No row is an [Error]. *)

  val table_exists : Sqlite3.db -> string -> (bool, error) result

  val transaction
    :  Sqlite3.db
    -> transaction
    -> (unit -> ('a, error) result)
    -> ('a, error) result
  (** Commits when the body answers [Ok]. When the body fails or raises, or
      SQLite refuses the COMMIT, the transaction is rolled back: a refused
      COMMIT leaves it open, and the connection could not begin another. *)
end

module Make (E : Error) : S with type error := E.t

(** For a store whose errors are text: ["<operation>: <detail>"]. *)
module Text : S with type error := string
