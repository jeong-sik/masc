(** Shared chat data and closed wire vocabularies. No storage or runtime effects. *)

type attachment = {
  id : string;
  att_type : Attachment_store.media_kind;
  name : string;
  size : int;
  mime_type : string;
  data : string;
  (** Pixel dimensions measured before externalizing the attachment payload.
      [None] when the supported image headers do not provide dimensions.
      Persisted [data] is a canonical blob marker; the retained blob contains
      the original wire payload (base64 or data URI). *)
  width : int option;
  height : int option;
}

(** One executed tool call within a turn. [args] holds the accumulated
    argument JSON; empty arguments are persisted as ["{}"]. *)
type tool_call = {
  call_id : string;
  execution_id : Ids.Execution_id.t option;
      (** Canonical execution identity after the tool-call log commit. [None]
          when the producer cannot prove an exact join, including malformed or
          ambiguous provider streams. Distinct from provider [call_id]. *)
  call_name : string;
  args : string;
}

(** Closed transcript row classification. Assistant is Keeper speech;
    Request_failure is a server-owned request result and cannot acknowledge
    input or enter conversation memory. Unknown labels are refused. *)
module Role : sig
  type t =
    | User
    | Assistant
    | System
    | Request_failure
    | Tool

  val to_label : t -> string
  val of_label : string -> t option
  val equal : t -> t -> bool
end

(** Closed, durable names for AG-UI lifecycle events recorded by the direct
    Keeper chat stream. This is server lifecycle provenance, not a
    client-delivery receipt. *)
type stream_lifecycle_event =
  | Run_started
  | Text_message_start
  | Text_message_end
  | Run_finished
  | Run_error

(** One durable row of an approval's lifecycle
    ({!Keeper_approval_lifecycle.approval_lifecycle_phase}). The store keeps
    and reads these rows; the phase vocabulary and its labels live in the
    HITL contract. *)
type approval_lifecycle =
  { approval_id : string
  ; tool_name : string option
  ; held_tool : string option
        (** When [tool_name] is a review that holds another tool's call, that
            tool ({!Keeper_gate.held_tool}). Every later phase row copies it
            from the request row, like [call_summary], and like it the field
            takes no part in whether two rows agree. *)
  ; phase : Keeper_approval_lifecycle.approval_lifecycle_phase
  ; artifact_ref : Tool_output.artifact_ref option
  ; call_summary : string option
        (** The one line the producing tool stated for its call, from its
            typed input ({!Keeper_gate.request.call_summary}), whole: fitting
            it to a pane is the renderer's decision. About the approval, not
            the phase, so the request row carries the statement and every
            later phase row copies it ([approval_request_lifecycle]); a
            row then reads on its own when the pane loads a history window
            that does not include the request. [None] when the tool stated
            nothing or no request row exists to copy from. *)
  ; decided_by : Keeper_approval_lifecycle.decision_source option
        (** Who decided. A resolution row carries it when the store still held
            the decision as the row was written; no other phase has it. Like
            [call_summary] it takes no part in whether two rows agree. *)
  }

type append_once_result =
  | Appended of { row_id : string }
  | Already_present of { row_id : string }

(** Exact ownership of the accepted user transcript row. This provenance is
    shared by direct and queued delivery, while lifecycle authority remains in
    the owning request or queue store. *)
type user_row_origin =
  | Needs_append
  | Already_persisted_upstream

(** Authority class of the human (or agent) whose message opened a
    turn. Derived structurally from the arrival route, never from
    message content: the authenticated dashboard route is [Owner];
    anything carrying connector context is [External]; a sender that the
    producing site matched exactly against the Keeper registry is [Keeper],
    with the Keeper's id in [speaker_id]; a tool call on the agent channel
    that is not a Keeper's own turn (an MCP client, an HTTP tool route) is
    [Agent_session], with the name the caller gave in [speaker_id]. That
    name is a claim nothing verified. Persisted as
    ["owner"] / ["external"] / ["keeper"] / ["agent_session"] in
    [speaker_authority]. *)
type speaker_authority =
  | Owner
  | External
  | Keeper
  | Agent_session

val authority_label : speaker_authority -> string
val authority_of_label : string -> speaker_authority option

(** Rich chat block produced by the backend parser. Chat history rows
    carry them to the dashboard and the terminal UI, and the chat
    connectors project them for their channels. *)
type chat_block = Keeper_chat_blocks.chat_block

(** Identity of the user-line author. [speaker_id] / [speaker_name] are
    absent when the route supplies none (the dashboard is a single
    authenticated operator and carries no per-user identity). *)
type audio_clip = {
  token : string;
  audio_url : string option;
  mime : string;
  duration_sec : float option;
  message_text : string;
  device_id : string option;
  expired : bool;
}
(** Persistable audio clip. Written on an assistant line
    when the keeper synthesized a voice utterance; [token] is the
    [/api/v1/voice/audio/:token] capability, [message_text] doubles as
    the caption. [audio_url] and [device_id] carry transport routing hints
    so the dashboard can fetch and route the clip. [expired] is true when
    the clip has been reaped; the history endpoint stamps it by
    checking the audio directory. Same shape as
    {!Keeper_chat_broadcast}'s SSE payload so the two never drift. *)

type speaker = {
  speaker_id : string option;
  speaker_name : string option;
  speaker_authority : speaker_authority;
}

val keeper_speaker : Keeper_identity.Keeper_id.t -> speaker
(** The speaker of a line another registered Keeper sent. The caller has
    already matched the sender against the Keeper registry; the id is not
    read back from the shape of any string here. [speaker_id] and
    [speaker_name] both carry the Keeper id, since a Keeper has exactly one
    name. *)

val agent_session_speaker : string -> speaker
(** The speaker of a line an agent session sent through a Keeper tool
    without being a Keeper's own turn. [name] is the name the caller gave or
    its route resolved; [speaker_id] and [speaker_name] both carry it. It is
    not matched against any registry, so it names no Keeper even when it
    equals a Keeper's name. *)

(** A reaction someone put on a Discord message. The row that records it is
    not that message: it has no [external_message_id], so nothing replies to or
    reads it as the message. *)
type reaction =
  { emoji : string  (** One Unicode emoji, or a server emoji as [name:id]. *)
  ; reacted_message_id : string
  }

(** What a persisted row is for. [Passive_row] marks conversation a Keeper
    sits in but was not asked to answer, and [Reaction_row] a reaction on a
    message there. The writer never gives either a mention, and
    {!Keeper_world_observation_message_scope} leaves both out of the pending
    lanes and of the recent direct conversation. Transcript reads such as
    [keeper_surface_read] return them like any other row. A row with no
    persisted disposition is [Conversation]. [Fork_exchange] is a private
    channel exchange already handled by the fork journal. Both slots are
    visible as transcript evidence and are never input to the parent. *)
type disposition =
  | Conversation
  | Passive_row
  | Fork_exchange
  | Reaction_row of reaction

(** The passive rows a triggered turn quoted, recorded on its user row.
    [through_row_id] is the newest of them and [earlier_row_ids] are the others,
    oldest first. [omitted_older] counts the eligible rows older than those,
    which the preview limit left out. *)
type passive_quote =
  { earlier_row_ids : string list
  ; through_row_id : string
  ; omitted_older : int
  }

type chat_message = {
  id : string;
      (** R3: producer-assigned stable message id, minted once at append by
          the sole writer ([encode_line]) and read back verbatim, so the
          dashboard keys off a server identity rather than synthesising an
          index-derived id at render. Rows without a nonblank persisted id
          are rejected at the read boundary. *)
  role : Role.t;
  content : string;
  ts : float;
  attachments : attachment list option;
  tool_call_id : string option;
  execution_id : Ids.Execution_id.t option;
  tool_call_name : string option;
  surface : Surface_ref.t option;
      (** The typed surface.  [None] on rows written before this field
          and on rows whose persisted surface payload fails
          to decode (reported as a persistence read drop, row kept). *)
  conversation_id : string option;
  external_message_id : string option;
  workspace_id : string option;
      (** The connector workspace (guild/team) identity from the typed
          delivery. Written on connector-intake user lines; [None] on
          workspace-less deliveries (e.g. Discord DM), rows written before
          this field existed, and non-connector lines. *)
  sender_workspace_id : string option;
      (** The Slack workspace of the person who wrote the line, as the
          gateway found it for the sender check: the event's [user_team],
          else its [team] ({!Slack_writer_team.of_message}), else the
          writer's [users.info] [team_id]; a reaction row's is the
          reactor's. Through Slack Connect it differs from [workspace_id],
          the workspace the delivery named. [None] on other surfaces, when
          the gateway found none, and on rows written before this field. *)
  slack_bot_id : Authz_types.Slack_bot_id.t option;
      (** Bot that authored a Slack user row. The member stays on [speaker]. *)
  slack_secondary_content : bool option;
      (** Whether a Slack line includes secondary attachment text. [None]
          means its presence was unrecorded or could not be verified. *)
  dashboard_sender : Authz_types.User_id.t option;
      (** The masc person the chat or AG-UI route's gate verified as the one
          who wrote the line ([Keeper_chat_operation_payload.dashboard_writer]):
          an Operator Keeper's writer, or a person Keeper's admitted owner.
          Only an [Owner] line those routes received keeps one: a Dashboard
          line, or a Gate line a dashboard client sent with a channel label.
          [None] for a service credential, on every other line, and on rows
          written before this field. A stored value that is not a user id,
          or one on a line that is not an [Owner]'s, is reported and read as
          [None], and the fail-closed reads refuse the transcript. *)
  speaker : speaker option;
      (** Present on user lines; [None] on lines written before this
          field existed, tool/assistant lines, and lines whose persisted
          [speaker_authority] label fails to parse (reported as a
          persistence read drop, row otherwise kept). *)
  audio : audio_clip option;
      (** Present when this assistant line was a synthesized
          voice utterance (keeper_voice_speak). [None] on every other
          line and on rows written before voice transport; the dashboard
          renders a play button when present. *)
  blocks : chat_block list option;
      (** Rich chat blocks parsed from assistant reply text. Chat history
          reads return them to the dashboard and the terminal UI. [None] on
          rows written before this field and on non-assistant rows. *)
  mentions : Keeper_identity.Keeper_id.t list;
      (** Mention ids derived from the redacted authored text and explicit
          connector mentions. Display-only additions are excluded.
          [[]] on passive context, tool/assistant lines, mention-free lines,
          and rows written before this field.  Malformed persisted entries
          are reported as persistence read drops and skipped; the row stays
          valid. *)
  turn_ref : Ids.Turn_ref.t option;
      (** ["<trace_id>#<absolute_turn>"] join key for the turn
          that produced this row.  Stamped by [append_turn] /
          [append_assistant_message_result] when the caller supplies it; [None]
          on inbound user lines (no turn yet) and rows written before this
          field.  A malformed persisted value is reported as a persistence
          read drop and reads as [None]; the row stays valid. *)
  reply_capture : Keeper_reply_capture.availability option;
      (** Producer receipt on a durable terminal assistant row. [None] means
          no receipt was written or its metadata could not be trusted. *)
  failure_kind : Keeper_request_failure.Failure_kind.t option;
      (** Typed failure classification for [Request_failure] rows. [None] on
          non-failure rows, legacy failure rows without this field, or rows
          whose persisted value failed to decode (reported as a read drop, row
          kept). *)
  stream_lifecycle : stream_lifecycle_event list option;
      (** K1f: durable server lifecycle replay for the chat stream response
          represented by this row. [None] means the row predates this field or
          the writer could not prove lifecycle events. Malformed persisted
          values are reported as persistence read drops and read as [None];
          the row stays valid. *)
  approval_lifecycle : approval_lifecycle option;
      (** Present only on system-owned Gate lifecycle rows. The typed phase
          keeps "approved" separate from "effect applied" and carries the
          exact replay artifact reference when an effect has settled. *)
  delivery_provenance :
    Keeper_chat_delivery_identity.delivery_provenance option;
      (** The exact delivery identity and transcript slot persisted atomically
          by the idempotent append-once paths ([append_user_message_once] /
          [append_assistant_message_once]).  [None] on rows written by the
          plain append paths and on rows written before this pair existed.

          A malformed persisted value is reported as a persistence read drop
          and reads as [None] here; the row stays valid. That leniency is
          local to reading rows out. The append-once paths decode the same
          persisted pair to answer "is this delivery already on disk?", and
          there an undecodable row fails the whole append instead — skipping
          it would append a duplicate. So a row this field cannot decode is
          not merely cosmetic: it blocks every later append to that keeper's
          file until the row is repaired or removed. *)
  disposition : disposition;
      (** A [Fork_exchange] stays scoped to the channel. Rows written
          before dispositions are [Conversation]. A persisted value that is not a known
          disposition drops the row on the lenient read (reported as a
          persistence read drop) and fails the strict read with
          [Invalid_row_contract]: reading it as [Conversation] would show a
          passive row as ordinary conversation. *)
  passive_quote : passive_quote option;
      (** Present only on a [Conversation] user row of a delivery that quoted
          passive rows. {!Keeper_passive_context} derives from it, and from the
          operation ledger, how far the conversation's passive rows have been
          read. A
          persisted value that does not decode, or one on any other row, drops
          the row on the lenient read and fails the strict read with
          [Invalid_row_contract]. *)
}


val stream_lifecycle_event_to_label : stream_lifecycle_event -> string
val stream_lifecycle_event_of_label : string -> stream_lifecycle_event option
