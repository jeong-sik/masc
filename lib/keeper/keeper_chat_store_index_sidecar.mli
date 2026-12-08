(** The provenance index of one transcript, kept in a SQLite file beside it.

    The file holds what an index in memory holds and no row content: the six
    tables of {!Keeper_chat_store_provenance_index}, folded by the same rules,
    and one end, the place in the transcript up to which its rows are folded.
    A lookup asks the tables by key, so an update reads only the rows after
    the end and the memory it uses does not grow with the transcript.

    The file is derived from the transcript. A file this build cannot use is
    removed and made again empty; an empty file has no end, and its first
    fold starts from the transcript's first row. Nothing is read from a file
    of another schema version.

    One update opens the file, folds, answers its lookups and closes it,
    under the transcript's lock. The caller serializes the updates of one
    file. Every function here runs in the caller's thread and performs no Eio
    effect. *)

val schema_version : int64
(** [PRAGMA user_version] of a file this build reads. A file outlives the
    build that folded it, so a change to what the folding rules of
    {!Keeper_chat_store_provenance_index} keep ([add_scanned_provenance]) or
    to how a table stores a value raises this number. *)

type transcript_end =
  { device : int
  ; inode : int
  ; end_offset : int (** The rows before this byte are folded. *)
  ; row_count : int (** Newlines before [end_offset]. *)
  ; prefix_sha256 : string (** Lowercase hex sha256 of the bytes before [end_offset]. *)
  }

type t

type opened =
  { sidecar : t
  ; remade : string option
    (** Why the file at the path was removed and made again, when it was. *)
  }

val open_index : string -> (opened, string) result
(** Opens the file at the path, making it and its directory when missing.
    [Error] when no usable file can be made there. *)

val close : t -> unit
(** Closes the file. Later calls do nothing. *)

val read_end : t -> (transcript_end option, string) result
(** [None] for a file with no rows folded. *)

val fold :
  t ->
  from_start:bool ->
  Keeper_chat_store_provenance_index.scanned_provenance list ->
  transcript_end ->
  (unit, string) result
(** In one transaction: with [from_start], forgets every row and the end;
    adds the rows in order; records [transcript_end]. A fold that fails keeps
    nothing of itself. *)

val index : t -> Keeper_chat_store_provenance_index.provenance_index
(** The tables as lookups and folds see them. Each [find] and [replace] is one
    statement on the open file. *)

val read_failed : t -> bool
(** Whether a [find] through {!index} could not read a stored value or found
    one this build does not write. Such a file answers nothing reliable. *)

val remove : string -> (unit, string) result
(** Removes the file at the path and its [-wal] and [-shm] files. A missing
    file is not an error. *)
