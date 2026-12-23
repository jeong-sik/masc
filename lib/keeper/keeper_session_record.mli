(** The session record of RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.3: who wrote the text a Keeper's conversation holds, since it was last
    empty.

    One file per Keeper, [session-record.jsonl] in the Keeper's own folder
    ([.masc/keepers/<name>/]), beside its official-client sessions. The
    conversation outlives its session folder: turns, summaries and official
    clients' sessions stay under the Keeper's name, and the next session with
    that name continues them. The record stays with them. Removing a session
    leaves it, a cleared history starts it again, and deleting the Keeper
    removes it with the conversation.

    Lines are only appended. The record is
    {!Outside_text_laws.session_run} over them, so a summary, which writes
    no line, never takes a writer out of it. It starts at a [Started] line, or
    at a [Started_midway] line when the conversation is older than its record.
    A file that begins with neither had text enter the conversation that no
    line names. *)

type place
(** Whose record it is. The one way to name the file, so no caller can hand in
    a session's folder. *)

val place : base_path:string -> keeper_name:string -> place

type line =
  | Started
      (** The stored conversation is empty. A history clear can establish
          this boundary, as can {!enter_turn} on a confirmed empty session.
          Text from before it can still come back into a later turn (recent
          work, the official-client bridge); RFC §7 item 8 holds that open. *)
  | Started_midway
      (** The record begins partway through a conversation, and nobody wrote
          down who wrote what was already in it: the session holds
          {!Outside_text_laws.Unknown_writer}. Whether that asks is for the
          operator's row to say, by naming [unknown] or not. *)
  | Entered of Outside_text_writer.identity list
      (** Text these writers wrote entered the session. *)

val path : place -> string

val append : place -> line -> (unit, string) result
(** Appends one line durably, under the record's lock. [Ok] only once the line is on disk: text whose writers are
    not on record must not enter the session. *)

val read_lines : place -> ((int * (line, string) result) list, string) result
(** Every complete line, numbered from 1, each decoded. No file is no line.
    A last fragment without a newline is an append that never returned and is
    not a line. [Error] when the file cannot be read. *)

val record :
  place ->
  (Outside_text_writer.person, string) Outside_text_laws.record_state
(** [Recorded] when the first line is a start line and every line decodes.
    [Unrecorded] when there is no file, the file cannot be read, a line does
    not decode, or the first line is not a start line. *)

val enter_turn :
  place ->
  trace_id:Keeper_id.Trace_id.t ->
  Outside_text_writer.identity list ->
  (unit, string) result
(** At creation or before a fresh input under the Keeper Owner. A missing
    record begins with [Started] when the matching checkpoint is empty and no
    history can be resumed by keeper name, and with [Started_midway]
    otherwise. Preserve every existing file, including partial and malformed
    records. Then enter the input writers under the same lock. *)

val enter_continuation :
  place -> Outside_text_writer.identity list -> (unit, string) result
(** Before a continuation of a turn runs. A missing record begins with
    [Started_midway]: the turn already read what came before. Then as
    {!enter}. *)

val enter : place -> Outside_text_writer.identity list -> (unit, string) result
(** Text these writers wrote is about to enter the conversation. Under the
    record's lock it reads the record and appends one [Entered] line with the
    writers the record does not hold yet. It starts no record: only an admitted
    turn can tell an empty conversation from an old one. It writes nothing when
    the record holds them all, and nothing when its lines read but do not start
    a record (no start line first, a line that does not decode): that record
    reads as text from anyone for good. [Error] when the file cannot be read
    or the line was not written: the caller must not let the text in. *)
