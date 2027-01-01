(** The station's file, [radio.sqlite3] in its state folder. *)

type t
(** While a transaction is suspended, another fiber or thread using this
    connection waits for commit or rollback. Only the caller that entered
    the transaction can read inside it or use its write handle. Do not
    wait inside a transaction for a child that needs this connection. *)

type writing
(** An open transaction, which {!change} needs, so that a change that belongs with
    others is not kept alone. After its {!transaction} it changes nothing. *)

val open_ : state:string -> (t, string) result
(** Opens the file, or makes the folder and the file for this user alone. A
    file with tables must have every table, column, index and trigger of
    [schema.sql] as it is there; the [CHECK], [UNIQUE] and [REFERENCES] of a table
    are not compared. Tables and columns of earlier radios may be there too, if a
    new row can leave them out. Nothing is upgraded, and a file that is refused is
    not changed. *)

val archive : state:string -> (t, string) result
(** A separate read-only handle to an initialized station. Missing
    files, foreign schemas and non-private folders are refused. *)

val close : t -> unit

val open_for_playout : state:string -> (t, string) result
(** Use full synchronization for decisions which must survive a stop
    sent to a second owner. [Radio_store.Stage.open_] also recovers
    incomplete handoffs before exposing the station. *)

val serialized : t -> (unit -> 'a) -> 'a
(** Hold the connection without starting a transaction. A short
    operation may run its own transaction and publish a corresponding
    in-memory change before another caller takes the connection.
    Do not wait for another fiber or perform network I/O inside. *)

val snapshot : t -> (t -> ('a, string) result) -> ('a, string) result
(** One consistent view across several queries. It acquires no writer lock. *)

val transaction : t -> (writing -> ('a, string) result) -> ('a, string) result
(** Takes the file's write lock at the start. What was written is kept only
    when the function ends in [Ok]. *)

(** {1 Questions}
    A question of [t] inside a transaction sees what the transaction wrote. The
    SQL of a question must not change the file. *)

val reading : writing -> t
(** The file, for the questions of a transaction itself. *)

val trial : writing -> (unit -> (('a, 'b) result, string) result) -> (('a, 'b) result, string) result
(** Inside [transaction], stage a recording and its receipts. An inner
    [Error] undoes just this attempt, leaving the writer usable for
    withdrawal. An outer [Error] or exception aborts the transaction. *)

val rows :
  t -> string -> Addon_database.value list -> (Addon_database.row -> ('a, string) result) -> ('a list, string) result

val change : writing -> string -> Addon_database.value list -> (int, string) result
(** How many rows changed. *)

(** {1 Observations on this connection} *)

module Request_pages : sig
  type lookup = {
    request : string;
    channel : string;
    presenter : string;
    programme : string;
    controller : int;
    query : string;
    created_at : float;
    updated_at : float;
  }
  type recording = {
    id : Radio_station.Track.t;
    address : string;
    artist : string;
    title : string;
    seconds : int;
    file : string option;
  }
  type choice = private { choice_id : string; recording : recording }
  val offer : t -> recording -> (choice, string) result
  (** Issue an opaque value for a single recording. No selection is recorded here. *)
  val controller : t -> int
  val delivered : t -> lookup -> choice list -> pending:string list -> unit
  (** Accept only for the controller that commissioned this search. A
      replacement page, even an empty one, supersedes its earlier choices. *)
  val confirms : t -> lookup -> choice_id:string -> recording -> bool
  (** Check the presenter's returned choice against the delivered recording. *)
end

val invitations : writing -> (Radio_store_unread.t -> Radio_store_unread.t) -> (unit, string) result
val edit_invitations :
  writing -> (Radio_store_unread.t -> Radio_store_unread.t * 'a) -> ('a, string) result
(** Apply a change to the station's unopened invitations only if the
    transaction commits. Do not run I/O in the update. *)

val observe : t -> (Radio_store_unread.t -> Radio_store_unread.t) -> unit
(** Serialize a host observation outside a transaction, after an
    authenticated connection or an editor's reply has reached the host. *)

(** {1 Single values by name} *)

val fresh_id : writing -> (string, string) result
(** 64 random hexadecimal digits. *)

val meta : t -> string -> (string option, string) result
val set_meta : writing -> string -> string -> (unit, string) result
