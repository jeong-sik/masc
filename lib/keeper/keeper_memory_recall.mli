(** Keeper_memory_recall — history/tail JSONL reading for memory surfaces.

    Disk history rows parse through [Keeper_context_core.message_of_json]:
    a row that fails (including old rows without content blocks) counts as
    unreadable rather than as empty text. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

(** {1 File Reading} *)

type tail_completion =
  | Complete
  | Partial_last_line
(** Whether the last returned line was newline-terminated in the file.
    [Partial_last_line] means an append was in flight during the read: the
    row is not lost, it is simply not finished yet. This is what separates a
    truncated write at the tail of an append-only log from real corruption,
    which [Read_drop_reason.Tail_partial_write] exists to classify. *)

type tail_lines = {
  lines : string list;  (** Oldest first. *)
  completion : tail_completion;
  from_file_start : bool;
      (** The read began at the file's first byte and kept every line, so the
          file held no line before [lines] when it was opened. *)
}

val read_file_tail_lines_with_completion :
  string -> max_bytes:int -> max_lines:int
  -> (tail_lines, Keeper_memory_recall_exn_class.t) result
(** As {!read_file_tail_lines_result}, and additionally reports both ends of
    the read: whether the final line was terminated, and whether the read
    reached the file's start.

    The read goes back from the file's end {!tail_chunk_bytes} at a time. It
    stops at the file's start, at [max_bytes] bytes, or once it has passed
    more than [max_lines] newlines, whichever comes first. A [max_bytes] of
    zero or less is no byte limit. A blank line's newline is counted like
    any other.

    A read that did not reach the file's start drops the first piece of what
    it read, up to the first newline: where the read stopped may have cut
    it. The read does not look at the byte before the first one it read, so
    when that first byte is a line's first, the whole line goes. Blank lines
    are passed over after the drop, so a line is in [lines] whenever the
    newline before it is among the bytes read and the line is one of the
    last [max_lines] that are not blank.

    A [max_lines] of zero or less is no read: the path is not opened and the
    answer is the empty tail. Otherwise the path is opened, read and closed
    as one job, and the open does not wait: a path that is not a regular
    file (a directory, a FIFO, a device, a socket) is [Error Io_error] and is
    not read. Under Eio, with the filesystem installed ({!Fs_compat.set_fs}),
    the job runs on a system thread and the calling fiber's domain is not
    held by the read; without it the job runs where it is called. Every such
    path is refused under the one class; which kind it was is not reported. *)

val tail_chunk_bytes : int
(** How many bytes a tail read goes back at a time. A read that stops before
    its byte limit stops at a multiple of this from the file's end. *)

type tail_of_file =
  | No_file
  | Tail of tail_lines

val read_tail_of_file :
  string -> max_bytes:int -> max_lines:int
  -> (tail_of_file, Keeper_memory_recall_exn_class.t) result
(** The tail of a file as {!read_file_tail_lines_with_completion} reads it,
    for a caller that keeps the answer. [No_file] is answered only when
    opening the path says there is no such file ([ENOENT]). A path that
    cannot be opened for any other reason, or that is not a regular file, or
    whose read fails with a system error, is [Error Io_error];
    {!read_file_tail_lines_with_completion}
    answers [Error Io_error] for the same paths. Only an absent path is
    "nothing to read".
    [max_lines] is positive. *)

val read_file_tail_lines_result :
  string -> max_bytes:int -> max_lines:int
  -> (string list, Keeper_memory_recall_exn_class.t) result
(** Result-returning tail reader.  [Ok []] covers both "no recorded
    memory" (file missing, or [max_lines <= 0]) and "empty file"; the
    caller cannot disambiguate at this entry point and should not try.
    [Error class] surfaces an IO/parse failure classified through the
    bounded {!Keeper_memory_recall_exn_class.t} closed sum so callers
    can branch on a typed value instead of inspecting a stringified
    exception.

    Use this entry point when the caller can produce a meaningful
    operator-visible signal on [Error] (e.g. propagate
    {b Memory_unavailable} up the chain instead of silently rendering
    an empty summary). *)

val record_memory_recall_read_error :
  site:string -> string -> Keeper_memory_recall_exn_class.t -> unit
(** Emit the bounded read-failure metric and WARN line for call sites
    that intentionally degrade after consuming
    {!read_file_tail_lines_result}.  This is logging only; callers must
    choose their own degraded value explicitly. *)

(** {1 What was said} *)

val user_messages_newest_first : Agent_core.Types.message list -> string list
(** Visible User-role text excluding runtime-context carriers;
    invalid or duplicate carrier provenance is omitted with a diagnostic. *)

type author =
  | Other_side
      (** What was said to this Keeper: by a person, by another Keeper, or by
          the server that woke it. *)
  | This_keeper  (** Its reply, or what it wrote in a turn of its own. *)

type said =
  { author : author
  ; text : string
  }

val author_to_string : author -> string

val find_last_said :
  path:string ->
  in_conversation:(Ids.Turn_ref.t option -> bool) ->
  (said -> 'a option) ->
  ('a option, Keeper_memory_recall_exn_class.t) result * int
(** [find_last_said ~path ~in_conversation find] is the first [Some] that
    [find] gives for what a row of one history file says, or [None] when it
    gives none. [find] is asked on the calling fiber, from the newest row to
    the oldest. [in_conversation] says from the turn a row names whether the
    row belongs to the running conversation ({!Keeper_session_record.holds_row});
    a row that does not is passed over before its message is decoded. Prompts
    this server wrote, tool observations and runtime-context carriers are passed
    over. Invalid or duplicate carrier provenance counts as an unreadable row
    rather than searchable text. A missing file is [Ok None]; other read
    failures are [Error class], also when [find] was already asked about some
    rows. The second value counts visited rows that could not be decoded,
    including those visited before a failure. *)
