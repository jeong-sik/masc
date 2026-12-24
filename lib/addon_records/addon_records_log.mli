(** The append-only log at [<directory>/log.jsonl].

    One JSON line per event, written as Python's [json.dumps] with compact
    separators and the codec's own key order. A write always ends with a
    newline, so a last segment without one is a write the process did not
    finish: reading skips it and the next append cuts it off first. Every
    complete line before it must decode; a log that cannot be read refuses
    every write. *)

(** The package's event codec. *)
module type EVENT = sig
  type t

  val name : t -> string
  (** The event's name in a refusal, as Python's class name was:
      ["Posed reads back differently"]. *)

  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, Addon_records_errors.log_error) result

  val equal : t -> t -> bool
  (** Whether an event read back is the one written. *)
end

type error = [ Addon_records_errors.log_error | Addon_records_errors.io_error ]

module Make (Event : EVENT) : sig
  type t

  val create : string -> t
  (** The log in this folder of the worker's state folder. Nothing is read or
      created until used. *)

  val create_in : state:string -> string list -> t
  (** The log in the folder that these names lead to from the worker's state
      folder. A write syncs each folder on the way: one that a restarted worker
      finds may be there although its own entry was never synced. *)

  val directory : t -> string
  val path : t -> string

  val unreadable : Event.t -> string option
  (** Why this event would not read back as written, or [None]. It is
      checked through the bytes it would be written as: a float that is not
      finite, text that is not UTF-8 (Python's lone surrogate), an object
      that names a key twice, a line [of_json] refuses, or an event [equal]
      does not take back. *)

  val read : t -> (Event.t list, [> error ]) result
  (** Every event of the complete lines, oldest first. An absent file is an
      empty log. Lines decoded before are kept and only the bytes after
      them are read: the worker is the log's only writer. A shorter file,
      or a last line that is no longer where it was, is decoded again
      whole. A line that is not UTF-8 JSON, or that [of_json] refuses, is
      an error naming its number. *)

  val confirm : ?writes:Addon_records_writes.t -> t -> (unit, [> error ]) result
  (** Before returning an earlier action's result, sync the recovered
      log and its entry without creating, appending or truncating it. *)

  val append : ?writes:Addon_records_writes.t -> t -> Event.t list -> (unit, [> error ]) result
  (** Appends the events after the history decodes, syncs the file
      and confirms its directory entry before returning. A reopened log
      syncs that entry again on the next write or [confirm]. An event that
      {!unreadable} refuses is refused before anything is written, so the
      log stays readable. An unfinished last write is cut off first.

      The batch goes out in [write] calls of at most 64 KiB. A process
      killed between two calls leaves the lines of the batch that were
      written whole; the next append cuts off the torn rest, so the log
      stays readable but may keep the first lines of an unfinished batch,
      as the Python worker's write loop could. *)
end
