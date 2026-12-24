(** What a finished turn wrote last
    (RFC connector-activity-is-read-as-posts-and-threads §3.1).

    The last text block the model wrote after its last tool call, as the turn's
    journal holds it. A turn says what it found and did there; what it wrote
    between calls is on the way to it.

    The journal is read from its end back to that block. Measured 2026-12-23
    over 413 journals of two days, the block starts a median of 51 rows and at
    most 998 rows before the end, while a journal can hold 11 MB. *)

type t =
  | Text of string  (** As the model wrote it: not trimmed, not redacted. *)
  | Nothing_written
      (** The turn ended without text after its last tool call, or the text is
          only white space. A block the stream never finished is not text the
          turn wrote. *)
  | No_journal
      (** No journal is at the turn's path. Retention removed it, or the turn
          ran for a chat operation and its events are under that operation. *)

val read :
  base_path:string ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (t, string) result
(** Reads a file, so the caller runs it off the serving fiber. A row that does
    not decode, or a journal cut or replaced under the read, is an [Error] with
    the reason, which can hold a path of this server. A turn that is still
    running answers what it wrote so far. The answer is kept in memory while the
    file stays the same, so a caller that shows it redacts it each time. *)
