(** The session record of RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.3: who wrote the text a Keeper's conversation holds, and where that
    conversation starts.

    One file per Keeper, [session-record.jsonl] in the Keeper's own folder
    ([.masc/keepers/<name>/]), beside its official-client sessions. The
    conversation outlives its session folder: turns, summaries and official
    clients' sessions stay under the Keeper's name, and the next session with
    that name continues them. The record stays with them. Removing a session
    leaves it, a history clear adds a line to it, and deleting the Keeper
    removes it with the conversation.

    Lines are only appended, and none takes a writer out of the file. What
    they say is decided by {!Conversation_start_laws}, proved in
    [proofs/conversation_start]: a summary writes no line and changes nothing,
    and only a [Cleared] line ends one conversation and starts the next. The
    file begins with a [Started] line and a [Cleared] one that keeps nobody, or
    with [Started_midway] when the conversation is older than its record. A
    file that begins with neither start line had text enter the conversation
    that no line names. *)

type place
(** Whose record it is. The one way to name the file, so no caller can hand in
    a session's folder. *)

val place : base_path:string -> keeper_name:string -> place

type mark = (string, int) Conversation_start_laws.mark
(** Where a clear left off: the first turn that had not run (its trace id and
    number), and the byte of the chat file where the next row goes. *)

type ('trace, 'number, 'writer) recorded_line =
  ('trace, 'number, 'writer) Conversation_start_laws.line =
  | Started
      (** Nothing was read before this line: {!enter_turn} found an empty
          stored conversation. The [Cleared] line written with it hides what a
          deleted Keeper of the same name left in a store that goes by the
          name, such as the tool-call log
          ({!Conversation_start_laws.first_lines}). *)
  | Started_midway
      (** The record begins partway through a conversation, and nobody wrote
          down who wrote what was already in it: the session holds
          {!Outside_text_laws.Unknown_writer}. Whether that asks is for the
          operator's row to say, by naming [unknown] or not. *)
  | Cleared of ('trace, 'number) Conversation_start_laws.mark * 'writer list
      (** The conversation is over. The one that starts here holds text of
          these writers, which the clear left in place. *)
  | Entered of 'writer list
      (** Text these writers wrote entered the session. *)

type line = (string, int, Outside_text_writer.identity) recorded_line

val path : place -> string

val read_lines : place -> ((int * (line, string) result) list, string) result
(** Every complete line, numbered from 1, each decoded. No file is no line.
    A last fragment without a newline is an append that never returned and is
    not a line. [Error] when the file cannot be read. *)

val record :
  place ->
  (Outside_text_writer.person, string) Outside_text_laws.record_state
(** Who wrote the text the running conversation holds: [Recorded] when the
    first line is a start line and every line decodes. [Unrecorded] when there
    is no file, the file cannot be read, a line does not decode, or the first
    line is not a start line. *)

(** {1 Where the conversation starts}

    A Keeper keeps its name when its history is cleared, and so do the saved
    messages, the chat and the tool-call log. These readers give the model a
    row of one of them as part of its own conversation, and ask here first:
    the recent work ({!Keeper_turn_fragments}), the history search
    ({!Keeper_tool_memory_runtime}), the status tail
    ({!Keeper_status_detail}), the failed calls ({!Keeper_own_recent_actions}),
    the recent chat ({!Keeper_world_observation_message_scope}) and the room of
    a channel fork ({!Keeper_fork_conversation}).

    Text can come from before a clear on two other roads. The clear itself cuts
    the stored turns, the summary and what the Librarian works on. A late
    result ({!enter_late}), a chat line nobody has answered, and what a tool
    reads from the chat record, Slack or Discord come in with their writers.
    The Keeper's own rows name none, so those of an earlier conversation in the
    chat record bring back everybody of the earlier ones ({!enter_read_back}). *)

type conversation
(** The running conversation: its trace, and where the last clear left off. *)

val conversation : place -> trace_id:Keeper_id.Trace_id.t -> (conversation, string) result
(** [trace_id] is the running trace. A Keeper without a record was never
    cleared, and neither was one whose file has no complete line. [Error] when
    the record cannot be read or does not read: nobody can say where the
    conversation starts, so no row of an earlier one may be taken for its
    own. *)

val holds_row : conversation -> turn:Ids.Turn_ref.t option -> chat_at:int option -> bool
(** Whether a stored row belongs to the running conversation
    ({!Conversation_start_laws.shown}): [turn] is the turn the row names, and
    [chat_at] the byte it starts at in the chat file. Every row does until a
    clear. After one, a row that names neither does not. *)

type written_at =
  { turn : Ids.Turn_ref.t option
  ; chat_at : int option
  }
(** What a stored row says of when it was written, as {!holds_row} takes it. *)

val record_with_row :
  place ->
  trace_id:Keeper_id.Trace_id.t option ->
  written_at ->
  (Outside_text_writer.person, string) Outside_text_laws.record_state
(** {!record} for a stored row of this Keeper that is handed to somebody else.
    A row that is not of the running conversation adds everybody of the earlier
    ones, as {!enter_read_back} does for the Keeper's own reads. [trace_id] is
    the running trace; with [None] the row counts as one of an earlier
    conversation. *)

val tool_turn_range : conversation -> Keeper_tool_call_index.turn_range
(** A lower bound for the reverse tool ledger read. Membership still comes
    from {!holds_row} for every selected turn. *)

val chat_start : conversation -> int
(** The byte of the chat file where the conversation's rows start. No row
    before it belongs to the conversation. *)

type clear_failure =
  | Does_not_read of { path : string }
      (** The file at [path] is there and is no record: a line does not decode,
          or the first is not a start line. A line more would not mend it, so
          clearing again fails the same way. No stored row is shown while it
          does not read ({!conversation}). *)
  | Line_not_written of string
      (** The file could not be read or took no line, and the cause may
          pass. *)

val clear :
  place ->
  next_turn:Ids.Turn_ref.t ->
  chat_end:int ->
  everything_went:(unit -> bool) ->
  (Outside_text_writer.identity list, clear_failure) result
(** The last write of a history clear. One [Cleared] line ends the
    conversation: from then on no stored row from before it is shown, and the
    record names the writers [Ok] gives, whose text the clear left in place.
    Nobody when [everything_went], which is asked under the record's lock: no
    message, no summary, no Librarian working state and no undelivered result
    of the ended conversation is left. A Keeper without a record, or whose
    file has no complete line, starts one midway first. After an [Error] the
    conversation goes on, with every writer. *)

(** {1 Entering writers} *)

val enter_turn :
  place ->
  trace_id:Keeper_id.Trace_id.t ->
  number:int ->
  made_in:Ids.Turn_ref.t option list ->
  Outside_text_writer.identity list ->
  (unit, string) result
(** At creation or before a fresh input under the Keeper Owner. [number] is
    the turn about to run in [trace_id], and 1 at creation. A missing record
    begins with [Started] when the matching checkpoint is empty, no history can
    be resumed by keeper name and no late text was stored before this turn, and
    with [Started_midway] otherwise. With [Started] the conversation starts at
    this turn and at the first byte of the chat file. Preserve every existing
    file, including partial and malformed records. Then enter the input writers
    under the same lock. [made_in] names each earlier turn whose model wrote
    text this turn takes up, [None] where nobody noted it; each adds the writers
    a {!Result_of_call} does. *)

val enter_continuation :
  place ->
  trace_id:Keeper_id.Trace_id.t ->
  made_in:Ids.Turn_ref.t option list ->
  Outside_text_writer.identity list ->
  (unit, string) result
(** Before a continuation of a turn runs. A missing record begins with
    [Started_midway]: the turn already read what came before. Then as
    {!enter}, with [made_in] as in {!enter_turn}. *)

val enter : place -> Outside_text_writer.identity list -> (unit, string) result
(** Text these writers wrote is about to enter the conversation. Under the
    record's lock it reads the record and appends one [Entered] line with the
    writers the record does not hold yet. It starts no record: only an admitted
    turn can tell an empty conversation from an old one. It makes no folder for
    a Keeper that was deleted. It writes nothing when
    the record holds them all, and nothing when its lines read but do not start
    a record (no start line first, a line that does not decode): that record
    reads as text from anyone for good. [Error] when the file cannot be read
    or the line was not written: the caller must not let the text in. *)

(** Text that is stored between turns, where the next turn finds it. *)
type late =
  | Result_of_call of { made_in : Ids.Turn_ref.t option; trace_id : Keeper_id.Trace_id.t }
      (** The result of a call the Keeper made in turn [made_in]; [trace_id]
          is the running trace. The arguments come back with it, and the model
          wrote those after it read its conversation. When that turn is not of
          the running conversation, or nobody noted it ([None]), the text can
          hold what everybody of the earlier conversations wrote
          ({!Conversation_start_laws.late_writers}). *)
  | Stored_row of
      { made_in : Ids.Turn_ref.t option list
      ; trace_id : Keeper_id.Trace_id.t option
      }
      (** A row that keeps no record of who wrote it
          ({!Outside_text_laws.Carried_row} [None]): a schedule's message.
          [made_in] is the turn of this Keeper whose model wrote it, as in
          {!enter_turn}, and empty when somebody else did. [trace_id] is
          [None] when the running trace cannot be read. Nobody can say then
          whether that turn is of the running conversation, and it counts as
          one that is not. *)

val enter_late : place -> late -> store:(unit -> (unit, string) result) -> (unit, string) result
(** Puts the writers of a late text on the record and then runs [store], both
    under the record's lock: a clear sees either the stored text or none, also
    while the Keeper has no record yet. Like {!enter} it starts no record, and
    {!enter_turn} finds the stored text and begins one midway. Without the
    Keeper's folder there is nothing to clear, and [store] runs alone. [Error]
    when the writers could not be recorded, and then nothing was stored, or
    when [store] failed. *)

val enter_read_back :
  place -> trace_id:Keeper_id.Trace_id.t -> written_at list -> (unit, string) result
(** A tool is about to give the model rows that this Keeper left in a store,
    of whichever conversation. A row keeps no record of whose text it was made
    from. Each one that is not of the running conversation ({!holds_row}) puts
    everybody of the earlier ones on the record, as a {!Result_of_call} of
    another conversation does. It starts no record. The caller must not give
    the rows after an [Error]. *)
