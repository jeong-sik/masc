(** Keeper_context_layers — the keeper world-state user message as an ordered
    set of typed context layers.

    Each layer owns exactly one observation signal and renders to [Some text]
    when its signal is present this turn, [None] when it carries nothing. The
    render order is the order {!layer_id} declares them in, not the implicit
    order of imperative buffer writes, so reordering or adding a section is a
    typed, reviewable change instead of an edit buried in a long procedure.

    The build is a pure fold: {!assemble} concatenates, in {!ordered} order, the
    [Some] renderings produced by a caller-supplied [content_of]. [content_of]
    is written as an exhaustive match on {!layer_id} at the call site, so adding
    a layer fails to compile until the producing site renders it. *)

type layer_id =
  | Active_goals
      (** Goal ids and titles. Changes when a Goal is created, renamed,
          reprioritized or closed. *)
  | Direct_input_source
      (** The original admitted operation id and typed input source.
          Promoted from its producer-issued partition to a separate immutable
          System observation after [Active_goals]; never an authority grant. *)
  | Goal_observations
      (** The criterion, latest review and measurement of the Goals this
          keeper's held Tasks are linked to, and the proof state of the others.
          These change without a Goal event, so they stay out of the System
          prompt that precedes the history. *)
  | Goals_awaiting_proof
      (** The ids of the Goals in [Verifying] with the proof-pending mark.
          Agent Core carries this turn's state in System; official clients
          receive it through their turn-scoped input. *)
  | Current_task
  | Approval_authority
  | Connected_surfaces
  | Namespace_state
  | Workspace_memory
  | Wiki
  | Shared_storage
  | Lane_updates
  | Autonomous_trigger
  | Scheduled_automation
  | Completion_authority
  | Task_cancellations
  | Work_events
      (** Events patchbay cables delivered to this Keeper for this turn: one
          sentence per event, naming the Task or Goal it is about, what
          happened and who did it, and beside the end of a deliberation or of
          a check the words it ended with. The names come from callers and
          the words from a model or a check, so it is {!Outside_text}. No
          cable, jack or patch is rendered. A webhook
          delivery's sentence names the Add-on output and the event id its
          body is read by. *)
  | Pending_mentions
  | Own_board_posts
  | Board_activity
  | Own_recent_actions
  | Recent_work
  | Fleet_messages

val ordered : layer_id list
(** The canonical render order: larger, more stable sections first so providers
    can reuse a longer shared prefix across cycles (prefix-cache ordering);
    highly volatile reactive signals stay later. It is every {!layer_id} in
    declaration order, which [Stdlib.compare] follows too. *)

(** Who authored the bytes in a context layer (RFC
    [a-request-part-sits-where-its-change-rate-fits] §3.4). Exhaustive over
    {!layer_id}, so adding a new layer forces an explicit authorship decision
    at compile time. *)
type author =
  | Host_state
      (** Rendered exclusively from host-owned store state (ids, counts,
          revisions, surface presence, schedules). Zero bytes authored by
          outside speakers, other keepers, or external text ledgers. *)
  | Outside_text
      (** Contains at least one byte authored by another keeper, a person, an
          external service, or a text ledger (goals, tasks, wiki, recall,
          board, mentions, fleet, or tool-call arguments/errors). *)

val author_of_layer : layer_id -> author

type unattributed =
  | World_frame | Host_workspace_recall | Connector_personal_memory
  | Direct_turn
      (** A direct turn's Lane references and approval authority. Present even
          when empty. [Workspace_memory] and [Wiki] identify the shared memory
          notice and the wiki paragraph on both direct and autonomous turns. *)
  | Direct_task  (** The Task a direct turn holds, as its observation renders it. *)
  | Direct_conversation
      (** The recent conversation a dashboard direct turn shows
          ({!Keeper_world_observation_message_scope.render_recent_direct_conversation_context}). *)
  | Direct_host_notes  (** The telemetry feedback. *)
  | Direct_turn_instructions  (** The turn instructions the request carried. *)
  | Unprojected_input

(** What one span of a rendered world state came from: a typed layer, or text
    the renderer adds around the layers. *)
type source = Layer of layer_id | Unattributed of unattributed

val source_name : source -> string
(** The stable name of a source, unique across layers and unattributed text. *)

val source_of_name : string -> source option
(** Inverse of {!source_name}. An unknown name is [None]. *)

(** How a resumed official-client session that already holds a section's exact
    bytes from an earlier turn is sent that section again
    ({!Keeper_official_client_host.resume_prompt}). A new source declares its
    class in {!resend_on_resume}'s exhaustive match. *)
type resend_on_resume =
  | Sent_when_changed
      (** Standing state and repeated unacked lists (including
          {!Pending_mentions} and {!Fleet_messages} via {!Head_and_rows}). The
          same bytes add nothing the session does not already hold, so they are
          left out and named as unchanged. *)
  | Sent_every_resume
      (** What arrived for this turn only: its trigger and per-turn inbox
          events (Board activity, completion authority, cancellations, schedule
          attention, work events). The same bytes on a later turn are a new
          arrival, as an operator repeating a note is a new utterance, so they
          are always sent. *)
  | Sent_with_other_sections
      (** The frame that heads the sections and says the runtime assembled
          them. It goes out whenever any section does and is left out only
          when every section is. *)

val resend_on_resume : source -> resend_on_resume

(** How a section's text divides for a resume that may already hold part of
    it ({!Keeper_official_client_host.resume_prompt}). *)
type section_rows =
  | Whole_section
      (** One text: a resume holds all of it or none of it. *)
  | Head_and_rows of { head : string; rows : string list; tail : string }
      (** [head ^ String.concat "" rows ^ tail], byte for byte. The rows are
          entries the renderer adds to, one per recorded turn, so a later turn
          repeats most of them. A resume that holds some rows sends [head], the
          rows it lacks, and [tail] (#45131). *)

type prepared_content
(** Immutable text and the SHA-256 computed from those exact UTF8 bytes. *)
val prepare_content : string -> prepared_content
(** A {!Whole_section}. *)
val prepare_rows : head:string -> rows:string list -> tail:string -> prepared_content
(** [head ^ String.concat "" rows ^ tail] as {!Head_and_rows}; with no rows it is
    a {!Whole_section}. *)
type rendered
val text : rendered -> string
val unattributed : unattributed -> string -> rendered
val singleton : layer_id -> string -> rendered
(** One producer-owned typed layer, with its exact byte span. *)
val partition_layer : layer_id -> rendered -> rendered * rendered
val contains_source : source -> rendered -> bool
val partition_source : source -> rendered -> rendered * rendered
(** Split one typed layer from the other spans, preserving each side's source
    order, bytes and row divisions. Both partitions get fresh offsets. *)
val partition_by_author : rendered -> rendered * rendered
(** Split a rendered world state into [(host_state, outside_text)] using
    {!author_of_layer}, preserving source order and exact bytes on each side. *)
val append_layer : rendered -> layer_id -> string -> rendered
(** Append a layer in a direct turn's render order. Its span covers exactly
    the bytes supplied, just as in {!assemble}. *)
val append_unattributed : rendered -> unattributed -> string -> rendered
val prepend_unattributed : unattributed -> string -> rendered -> rendered
val prepend_prepared_unattributed : unattributed -> prepared_content -> rendered -> rendered
val receipt_to_json : rendered -> Yojson.Safe.t
(** Renderer-issued raw UTF8 spans, not a prepared or delivered IPC claim. *)
type section = { section_source : source; section_text : string; section_rows : section_rows }

val sections : rendered -> section list
(** Every span's source, exact text and division, in render order. The texts
    concatenate to {!text} byte for byte. *)
val assemble : content_of:(layer_id -> string option) -> rendered
(** [assemble ~content_of] renders each layer in {!ordered} via [content_of]
    and concatenates the [Some] results in order; a [None] layer contributes
    nothing. The concatenation is byte-exact — each [content_of] result is
    expected to carry its own header and trailing separators. *)
val assemble_prepared : content_of:(layer_id -> prepared_content option) -> rendered
(** Same canonical fold and fresh offsets as {!assemble}, reusing each exact
    immutable content's digest. Content identities grant no delivery claim. *)
