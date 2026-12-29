(** One input a Keeper turn takes, as the model reads it (RFC
    every-keeper-input-lands-in-one-inbox §4.7).

    Every chat input goes through {!render}: one input or a batch, typed on
    the dashboard or posted on a connector. The turn's inputs are one user
    message. Each input starts with a tag line: its place in the turn, who
    sent it, where it came in, when it was received and where the reply
    goes. Every runtime is handed these same blocks. *)

(** Who wrote an input's own text and media (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.1, §3.5). *)
type writer =
  | Spoken of Outside_text_writer.identity
      (** A person's message, or an agent session's ([Unknown_writer]:
          nobody verified the name it gave). {!speaker_writer}. *)
  | Keeper_row
      (** Another Keeper's message. Its queue row carries no session record
          yet, so it enters as a row without that field: anyone. *)

(** One line the host puts between an input's tag and its text. *)
type quoted =
  | Host_note of string
      (** A line the host wrote itself: a heading, a count, a notice that
          something could not be read. *)
  | Speaker_line of string
      (** A line that restates the input's own text, such as the accounts it
          mentions. Its writer is the input's. *)
  | Written_by of Outside_text_writer.identity * string
      (** A line that carries someone's words, such as the message the input
          answers or an earlier message in the room. *)

val quoted_text : quoted -> string
val map_quoted_text : (string -> string) -> quoted -> quoted

type t =
  { speaker : Keeper_input_speaker.t
  ; writer : writer
  ; surface : Surface_ref.t  (** Where the input came in. *)
  ; received_at : float
      (** When the Owner admitted the input, in Unix seconds: the
          operation's [created_at]. A stored fact, so a turn that starts
          again renders the same bytes. *)
  ; reply_to : Keeper_continuation_channel.t
  ; quoted : quoted list
      (** Lines the host read for this input, such as the message it
          answers. They sit between the tag and the input's text. *)
  ; blocks : Keeper_multimodal_input.user_input_block list
      (** The input's own blocks, its text first
          ({!Keeper_chat_operation_batch.member_blocks}). *)
  }

val speaker_writer :
  ?slack_bot_id:Authz_types.Slack_bot_id.t ->
  accounts_off:(unit -> bool) ->
  dashboard_sender:Authz_types.User_id.t option ->
  surface:Surface_ref.t ->
  reply_to:Keeper_continuation_channel.t ->
  Keeper_input_speaker.person ->
  writer
(** Who wrote a message, from who spoke and where it came in.
    - A request with no other speaker ([Owner]) is the masc person the route
      verified ([dashboard_sender]). Without one it is the console's when
      the installation runs without accounts ([accounts_off], asked only
      then) and [Unknown_writer] otherwise.
    - A Slack bot speaks as the app recorded on its message. An ordinary
      Slack speaker is the Slack account in the writer's workspace the
      gateway judged the sender in
      ({!Keeper_continuation_channel.slack_sender_team_id}). A Discord
      speaker is the Discord account of its user id. A speaker of another
      connector, or one without a user id, is [Unknown_writer]: no identity
      names that account.
    - An agent session is [Unknown_writer]. A Keeper is [Keeper_row]. *)

val undelivered_reply : Keeper_chat_operation.t -> quoted option
(** The line that tells the Keeper that the reply of this operation is
    recorded as not delivered. [None] unless the operation failed with
    [Delivery_failed]: the Keeper's history can then hold the reply as if it
    had been sent. The line names the operation as the input's own tag did, by
    when it was received and where its reply went. It gives the recorded reason
    without server paths or secrets, because the turn may answer a guest. *)

val earlier_run_cut_off : Keeper_chat_tool_trail.cut_call list -> quoted list
(** What the Keeper hears when the server stopped during an earlier run of this
    input and the input runs again from its start: a line that says so and, when
    calls of that run were cut, a line that names them. The arguments of a call
    are what the Keeper's own model wrote in the run that was cut, so the caller
    puts them on the session record first
    ({!Keeper_session_record.enter_read_back}). *)

val writers : t list -> Outside_text_writer.identity list
(** Everyone whose words the inputs carry: each input's writer, then the
    writers of its quoted lines, through {!Outside_text_laws.entry_writers}
    ([Spoken], [Carried_row None], [Embedded]). In order, each once. The
    [host_preface] of {!render} is not an input: the names of the place it
    carries (server, channel, thread) are not counted. *)

val render :
  marker:Keeper_input_marker.t ->
  ?host_preface:string list -> t list -> Keeper_multimodal_input.user_input_block list
(** The turn's user blocks, inputs in list order, tagged [1/n] to [n/n].

    - An input opens with its tag and quoted lines: in front of its first
      block when that is text, else in a text block of their own.
    - Every line the host writes opens with [marker] and a space: each line
      of [host_preface], each tag and each quoted line. One element of
      [host_preface] and one quoted line are one line each, so a writer's
      words inside them (a channel name, a quoted message) stay on that
      line; an empty preface element stays an empty line. A writer's text is left as it is, so
      a line in it cannot open with the marker unless the writer knew it.
    - The speaker [Owner] is written [local_request], the word the admitted
      request source uses: a request with no other speaker, not a proven
      operator.
    - Every tag value is quoted, ids included, so no value can end the tag
      or start a line.
    - [host_preface] is connector guidance for the whole turn. In its
      absence, when every input comes from and replies to the same Keeper,
      the host explains how the answer reaches that Keeper. Either kind of
      guidance comes once, before the first input.
    - Text blocks that touch are joined with a blank line. A turn without
      media is therefore one text block, and every runtime sends it as the
      same bytes. *)

val text : Keeper_multimodal_input.user_input_block list -> string
(** The text blocks of {!render}, joined with a blank line: the turn's input
    as one string, for the copy of the user message the host keeps. *)

val prompt_and_blocks :
  Keeper_multimodal_input.user_input_block list ->
  string * Keeper_multimodal_input.user_input_block list
(** The prompt and explicit blocks a turn is sent with. A turn of one text
    block goes as its prompt with no explicit blocks: every runtime sends a
    prompt as that one text, and the text-only turn keeps its own handling
    (Gate approval admission).
    A turn with media goes as blocks, with {!text} as its prompt.

    Attachments must already be blocks of an input. An attachment passed to
    the turn beside a text-only render would become the turn's only explicit
    block, and every runtime would then send it in place of the prompt, so
    the tags and text would be lost. *)
