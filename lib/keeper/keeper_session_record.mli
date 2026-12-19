(** The session record of RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.3: who wrote the text a Keeper session has read, since its stored
    conversation was last empty.

    One file per Keeper session, [session-record.jsonl] in the session's own
    directory ([<sessions>/<trace_id>/]). The trace id is made once, when the
    Keeper is created, and names the session for both runtimes; an
    official client's provider session is not the key, because a new
    provider session continues the same history. Deleting the session
    removes the directory, and the record with the history it describes.

    Lines are only appended. The record is
    {!Outside_text_laws.session_run} over them, so a summary, which writes
    no line, never takes a writer out of it. It starts at a [Started] line:
    a session whose record does not begin with one had text enter it that no
    line names. *)

type line =
  | Started
      (** The session's stored conversation is empty from here: a history
          clear kept no message and reset what the Keeper's name carries
          into its next turn (the official-client binding and the turn
          store). Text that comes back into a later turn from elsewhere
          (recent work, the official-client bridge) enters with its own
          line. *)
  | Entered of Outside_text_writer.identity list
      (** Text these writers wrote entered the session. *)

val path : session_dir:string -> string

val append : session_dir:string -> line -> (unit, string) result
(** Appends one line durably, under the session lock that deleting the
    session takes. [Ok] only once the line is on disk: text whose writers are
    not on record must not enter the session. *)

val read_lines : session_dir:string -> ((int * (line, string) result) list, string) result
(** Every complete line, numbered from 1, each decoded. No file is no line.
    A last fragment without a newline is an append that never returned and is
    not a line. [Error] when the file cannot be read. *)

val record :
  session_dir:string ->
  (Outside_text_writer.person, string) Outside_text_laws.record_state
(** [Recorded] when the first line is [Started] and every line decodes.
    [Unrecorded] when there is no file, the file cannot be read, a line does
    not decode, or the first line is not [Started]: a session no clear has
    started yet. *)

val enter : session_dir:string -> Outside_text_writer.identity list -> (unit, string) result
(** Text these writers wrote is about to enter the session. Under the session
    lock it reads the record and appends one [Entered] line with the writers
    the record does not hold yet. It writes nothing when the record holds them
    all, and nothing when its lines read but do not start a record (no
    [Started] first, a line that does not decode): that record reads as text
    from anyone for good. [Error] when the file cannot be read or the line was
    not written: the caller must not let the text in. *)
