(** Keeper_chat_store — JSONL-based persistence for keeper direct
    messages.

    Each keeper owns an append-only file at
    [<base_dir>/.masc/keeper_chat/<sanitized-name>.jsonl]. Lines are
    JSON objects of the form
    {v {"id":"msg-...","role":"user","content":"hello","ts":1774000000.0} v}

    Tool-call lines persisted between a turn's user and assistant lines
    additionally carry provider [tool_call_id], canonical [execution_id], and
    [tool_call_name] when each identity is available; every line of a turn may
    carry the originating connector as a typed [surface].
    Connector rows may also carry [conversation_id] /
    [external_message_id], opaque route
    coordinates used by dashboards to group platform channels/threads
    without giving this store platform-specific knowledge.

    @since 2.145.0 *)

(** {1 Types} *)

type attachment = Keeper_chat_types.attachment = {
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
type tool_call = Keeper_chat_types.tool_call = {
  call_id : string;
  execution_id : Ids.Execution_id.t option;
      (** Canonical execution identity after the tool-call log commit. [None]
          when the producer cannot prove an exact join, including malformed or
          ambiguous provider streams. Distinct from provider [call_id]. *)
  call_name : string;
  args : string;
}

(** Assign transcript slots to the exact, already filtered tool list supplied
    to the chat append boundary. Streaming observers must not reconstruct these
    ordinals from START counts, provider IDs, or presentation traces. The
    resulting bindings describe the append input; durability requires a
    successful append acknowledgement. *)
val tool_transcript_bindings :
  tool_call list -> (tool_call * Keeper_chat_delivery_identity.transcript_slot) list

(** A tool call whose canonical execution identity is proven, with the position
    its row takes in the append input. Calls without an execution identity
    have a delivery slot only and no ownership. *)
type tool_ownership =
  { execution_id : Ids.Execution_id.t
  ; ordinal : int
  }

(** Ownership of the calls that have an execution identity. [ordinal] counts
    the whole supplied list, so it equals the ordinal of the call's
    {!tool_transcript_bindings} slot. *)
val tool_ownerships : tool_call list -> tool_ownership list

(** Closed transcript row classification. Assistant is Keeper speech;
    Request_failure is a server-owned request result and cannot acknowledge
    input or enter conversation memory. Unknown labels are refused. *)
module Role = Keeper_chat_types.Role

(** Closed, durable names for AG-UI lifecycle events recorded by the direct
    Keeper chat stream. This is server lifecycle provenance, not a
    client-delivery receipt. *)
type stream_lifecycle_event = Keeper_chat_types.stream_lifecycle_event =
  | Run_started
  | Text_message_start
  | Text_message_end
  | Run_finished
  | Run_error

(** One durable row of an approval's lifecycle
    ({!Keeper_approval_lifecycle.approval_lifecycle_phase}). The store keeps
    and reads these rows; the phase vocabulary and its labels live in the
    HITL contract. *)
type approval_lifecycle = Keeper_chat_types.approval_lifecycle =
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
            later phase row copies it ({!approval_request_lifecycle}); a
            row then reads on its own when the pane loads a history window
            that does not include the request. [None] when the tool stated
            nothing or no request row exists to copy from. *)
  ; decided_by : Keeper_approval_lifecycle.decision_source option
        (** Who decided. A resolution row carries it when the store still held
            the decision as the row was written; no other phase has it. Like
            [call_summary] it takes no part in whether two rows agree. *)
  }

type append_once_result = Keeper_chat_types.append_once_result =
  | Appended of { row_id : string }
  | Already_present of { row_id : string }

(** Exact ownership of the accepted user transcript row. This provenance is
    shared by direct and queued delivery, while lifecycle authority remains in
    the owning request or queue store. *)
type user_row_origin = Keeper_chat_types.user_row_origin =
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
type speaker_authority = Keeper_chat_types.speaker_authority =
  | Owner
  | External
  | Keeper
  | Agent_session

val authority_label : speaker_authority -> string
val authority_of_label : string -> speaker_authority option

(** Rich chat block produced by the backend parser. Chat history rows
    carry them to the dashboard and the terminal UI, and the chat
    connectors project them for their channels. *)
type chat_block = Keeper_chat_types.chat_block

(** Identity of the user-line author. [speaker_id] / [speaker_name] are
    absent when the route supplies none (the dashboard is a single
    authenticated operator and carries no per-user identity). *)
type audio_clip = Keeper_chat_types.audio_clip = {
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

val audio_clip_of_synthesized_file :
  audio_file:string ->
  message_text:string ->
  device_id:string option ->
  audio_clip option
(** The clip record announcing a file the synthesis side has just written.
    [None], with a line in the log, when the path is not one masc serves --
    the reply is still recorded, without audio.

    Both [token] and [mime] are read off the same path, which is the point:
    taking them separately is how every [say] reply came to be announced as
    MP3 while being WAVE. [expired] is [false] by construction; a clip is
    only reaped later. *)

type speaker = Keeper_chat_types.speaker = {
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

(** See {!Keeper_chat_types.reaction}. *)
type reaction = Keeper_chat_types.reaction =
  { emoji : string
  ; reacted_message_id : string
  }

(** See {!Keeper_chat_types.disposition}. *)
type disposition = Keeper_chat_types.disposition =
  | Conversation
  | Passive_row
  | Fork_exchange
  | Reaction_row of reaction

(** See {!Keeper_chat_types.passive_quote}. *)
type passive_quote = Keeper_chat_types.passive_quote =
  { earlier_row_ids : string list
  ; through_row_id : string
  ; omitted_older : int
  }

type chat_message = Keeper_chat_types.chat_message = {
  id : string;
      (** R3: producer-assigned stable message id, minted once at append by
          the sole writer ({!encode_line}) and read back verbatim, so the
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
      (** Authorship in the Slack message envelope. Does not confer access. *)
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
          that produced this row.  Stamped by {!append_turn} /
          {!append_assistant_message_result} when the caller supplies it; [None]
          on inbound user lines (no turn yet) and rows written before this
          field.  A malformed persisted value is reported as a persistence
          read drop and reads as [None]; the row stays valid. *)
  reply_capture : Keeper_reply_capture.availability option;
      (** Producer receipt on a durable terminal assistant row. [None] means
          no receipt was written or its metadata could not be trusted. *)
  failure_kind : Keeper_request_failure.Failure_kind.t option;
      (** Closed typed failure classification for [Request_failure] rows.
          [None] on non-failure rows, legacy failure rows, or rows whose
          persisted label fails to decode. *)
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
          by the idempotent append-once paths ({!append_user_message_once} /
          {!append_assistant_message_once}).  [None] on rows written by the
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
      (** See {!Keeper_chat_types.chat_message}. *)
}

(** Append one system-owned approval lifecycle row exactly once. The delivery
    identity is [approval_id + phase family] so retries and restart recovery
    converge without turning the row into Keeper speech. *)
val append_approval_lifecycle_once :
  base_dir:string ->
  keeper_name:string ->
  lifecycle:approval_lifecycle ->
  (append_once_result, string) result

(** Reconcile the canonical durable replay outcome with its append-only chat
    receipt. An identical original row remains idempotent. If an older replay
    row conflicts, the canonical outcome is appended once in a distinct typed
    correction slot; neither historical evidence nor the original row is
    overwritten. Resolution and continuation phases are rejected. *)
val reconcile_approval_replay_lifecycle_once :
  base_dir:string ->
  keeper_name:string ->
  lifecycle:approval_lifecycle ->
  (append_once_result, string) result

val approval_continuation_settled :
  base_dir:string ->
  keeper_name:string ->
  approval_id:string ->
  bool
(** Whether the approval's continuation slot has its row, recorded or failed.
    The append-once index answers. [false] when the index was not read, which
    is logged. *)

val approval_request_lifecycle :
  base_dir:string ->
  keeper_name:string ->
  approval_id:string ->
  approval_lifecycle option
(** The approval's request row, as stored (redacted). It is the one row
    written with the request in hand; every later phase row of the same
    approval copies [call_summary] and [held_tool] from it, so each reads on
    its own. [None] when no request row exists for the approval or the row was
    not read, which is logged. *)

(** {1 I/O} *)

(** [append_turn ~base_dir ~keeper_name ~user_content ~user_attachments
    ?tool_calls ?surface ?conversation_id ?external_message_id ?speaker
    ~assistant_content ()] appends one
    completed turn as consecutive lines — user, one line per tool call,
    assistant — sharing a single timestamp, in one write. [speaker]
    identifies the user-line author and is written on the user line
    only. [conversation_id] identifies the external conversation/thread
    coordinate and is written on all lines of the turn; [external_message_id]
    belongs to the inbound user line only. The assistant line is Keeper
    speech. Server-owned failures use {!append_request_failure_once}.
    Write failures are logged but
    never raised except for {!Eio.Cancel.Cancelled}. *)

val append_turn :
  base_dir:string ->
  keeper_name:string ->
  user_content:string ->
  user_attachments:attachment list ->
  ?tool_calls:tool_call list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?speaker:speaker ->
  ?extra_mentions:Keeper_identity.Keeper_id.t list ->
  ?blocks:chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  assistant_content:string ->
  unit ->
  unit

(** Persist one or more tool rows with no assistant terminal. *)
val append_tool_calls_result :
  base_dir:string ->
  keeper_name:string ->
  tool_calls:tool_call list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?turn_ref:Ids.Turn_ref.t ->
  unit ->
  (unit, string) result

(** [append_assistant_message_result ~base_dir ~keeper_name ~content ?surface
    ?conversation_id ?posted_message_id ()]
    appends one keeper-initiated assistant line with no paired user
    turn (the kind [keeper_surface_post] writes). [posted_message_id] is
    the connector's receipt for this message, persisted as [external_message_id].
    Omit it when the connector returned no message id. A thread, an approval
    and an uploaded file do not identify the message. A write failure is counted +
    warn-logged and returned as [Error msg]. [Ok] carries the new row's id, the [id] a later read returns for it. *)
val append_assistant_message_result :
  base_dir:string ->
  keeper_name:string ->
  content:string ->
  ?tool_calls:tool_call list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?posted_message_id:string ->
  ?audio:audio_clip ->
  ?blocks:chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  unit ->
  (string, string) result

(** Idempotent terminal assistant append. The per-Keeper lookup and append are
    serialized, so callback re-entry and restart recovery converge on one row
    for the exact typed delivery slot. A malformed persisted provenance row is
    an explicit [Error], never treated as absence. Duplicate provenance/tool
    ordinals quarantine their whole delivery key, and one canonical
    [execution_id] cannot authorize a different delivery or tool ordinal.
    A supplied capture receipt must name the row's exact turn. A duplicate
    append leaves the first committed receipt intact. *)
val append_assistant_message_once :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  content:string ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?tool_calls:tool_call list ->
  ?blocks:chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?reply_capture:Keeper_reply_capture.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  unit ->
  (append_once_result, string) result

(** Append, once per [operation_id], the reply an operator wrote and sent to
    a Keeper's channel on the Keeper's account: an assistant row whose speaker
    is the [Owner] and whose delivery key is [Operator_reply]. [operator] is
    the person who wrote it; a service credential names none. It carries no
    turn, so it answers no pending line and opens no turn. A replay answers
    with the row already there. *)
val append_operator_reply_once :
  base_dir:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  ?operator:Authz_types.User_id.t ->
  content:string ->
  surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?blocks:chat_block list ->
  unit ->
  (append_once_result, string) result

(** The connector surface and conversation coordinate written on a row. *)
module Row_route : sig
  type t =
    { surface : Surface_ref.t option
    ; conversation_id : string option
    }

  val none : t
  (** No surface and no conversation coordinate. *)
end

(** Append a server-owned failed-request result exactly once. It shares the
    terminal result slot with an assistant reply, preserves completed output,
    and never acknowledges an input or becomes Keeper conversation memory.
    [route] (default {!Row_route.none}) is forced under the store lock only
    when the row is written, so a caller that derives it from a stored record
    does no work for a row that is already present. It is forced in a system
    thread while the chat file's lock is held, so it must be a pure
    computation: no Eio effect and no I/O on this keeper's chat store. *)
val append_request_failure_once :
  base_dir:string -> keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key -> content:string ->
  ?failure_kind:Keeper_request_failure.Failure_kind.t ->
  ?route:Row_route.t Lazy.t -> ?tool_calls:tool_call list ->
  ?blocks:chat_block list -> ?turn_ref:Ids.Turn_ref.t ->
  ?stream_lifecycle:stream_lifecycle_event list -> unit ->
  (append_once_result, string) result

val tool_calls_without_row_elsewhere :
  base_dir:string -> keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  tool_call list -> (tool_call list, string) result
(** The calls, in order, without those whose execution already has a row under
    another delivery. A second row of one execution would quarantine both
    deliveries. A row under [delivery_key] itself does not take its call out,
    so an append that is repeated with the answer finds its own slots. *)

val append_settled_failure_once :
  base_dir:string -> keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key -> content:string ->
  ?failure_kind:Keeper_request_failure.Failure_kind.t ->
  ?turn_ref:Ids.Turn_ref.t ->
  route:Row_route.t Lazy.t -> tool_calls:tool_call list Lazy.t -> unit ->
  (append_once_result, string) result
(** Record the Owner's failure under [Settled_failure], or reuse an existing
    failed [Terminal_result] for the same delivery. An earlier assistant
    result remains visible alongside its own settlement row.

    [tool_calls] are the calls of the request, in the order they opened, as
    its journal holds them. A turn whose process died wrote no tool rows, so
    each call with an [execution_id] that no row names yet gets its row before
    the failure row, in the same durable write
    ({!Tool_dispatch_laws.rows_owed}). A call without an execution gets
    none. [tool_calls] is forced as [route] is, only when the failure row is
    written: an existing failure row was written with the tool rows of its
    turn. *)

module Settled_failure : sig
  type t =
    { delivery_key : Keeper_chat_delivery_identity.delivery_key
    ; content : string
    ; failure_kind : Keeper_request_failure.Failure_kind.t option
    ; turn_ref : Ids.Turn_ref.t option
    ; route : Row_route.t Lazy.t
          (** Forced under the transcript lock in a systhread, so it must
              belong to this one append and never be forced concurrently. *)
    ; tool_calls : tool_call list Lazy.t
          (** Forced where [route] is. It may read a file, but not this
              Keeper's transcript, and performs no Eio effect. *)
    }
end

val append_settled_failures_once :
  base_dir:string -> keeper_name:string -> ('tag * Settled_failure.t) list ->
  (('tag * (append_once_result, string) result) list, string) result
(** {!append_settled_failure_once} for each failure, in order, against one
    read of the transcript under one lock, with every missing row appended in
    one durable write. Each failure is answered beside its caller's tag, so a
    quarantined key refuses only that failure. A key that appears twice answers
    the second time with the row the first added, and an execution that two
    failures name gets its row with the first. Each failure takes its own
    time, as the single append does, and its tool rows share it. The outer
    [Error] is a transcript that could not be read, indexed or written, or an
    exception while building a row; then nothing was appended, unless rolling
    back a failed write also failed. *)

(** Idempotently append the ordered tool-call rows for a durable request that
    has no assistant message. This is the only valid representation of a
    tool-only continuation; callers must not write an empty assistant row.
    The same delivery-key quarantine and canonical [execution_id] uniqueness
    checks as {!append_assistant_message_once} apply. *)
val append_tool_calls_once :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  tool_calls:tool_call list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?turn_ref:Ids.Turn_ref.t ->
  unit ->
  (append_once_result, string) result

val append_autonomous_tool_calls_once :
  base_dir:string -> keeper_name:string -> turn_ref:Ids.Turn_ref.t ->
  input_binding:Keeper_chat_delivery_identity.approval_input_binding list ->
  tool_calls:tool_call list -> unit ->
  (append_once_result * tool_ownership list, string) result
(** Internal prepared-input binding and common tool rows in one durable chat
    update. The actual turn owns them. Binding conflicts preserve old bytes.
    The receipt contains only newly added canonical execution ownerships. *)

val project_user_input :
  base_dir:string -> keeper_name:string ->
  content:string -> attachments:attachment list ->
  string * attachment list
(** Apply the user-row writer's current redaction to a caption and file
    names before constructing connector model blocks. Writes no row. *)

(** [append_user_message ~base_dir ~keeper_name ~content ?attachments
    ?surface ?conversation_id ?external_message_id ?speaker ()] appends one
    inbound user line with no paired assistant turn. Written at delivery time by the inbound
    recorder. Same failure policy as {!append_turn}. Connector gateways
    use {!append_user_message_once} for rows with a delivery key. *)
val append_user_message :
  base_dir:string ->
  keeper_name:string ->
  content:string ->
  ?attachments:attachment list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?speaker:speaker ->
  ?extra_mentions:Keeper_identity.Keeper_id.t list ->
  unit ->
  unit

type mention_policy = Parse_mentions | Supplied_mentions | Passive_context
(** [Parse_mentions] parses persisted content and includes explicit mentions.
    [Supplied_mentions] uses only the IDs supplied in [extra_mentions].
    [Passive_context] persists an empty mention list, even for literal @names or
    supplied extra mentions. A row written with disposition [Passive_row] also
    persists an empty mention list, whichever policy is given. An
    already-present row keeps its original metadata. *)

val accepted_user_row_id :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (string option, string) result
(** Exact accepted-user slot lookup using the incremental append-once index.
    A conflicting or unreadable slot is an error. *)

type user_row_delivery = Keeper_chat_store_provenance_index.user_row_delivery =
  | Accepted_for of Keeper_chat_delivery_identity.delivery_key
  (** The row is the accepted user row of this delivery. *)
  | No_accepted_delivery
  (** The row has no provenance: its writer records no delivery, as for an
      older ambient connector message. A user row in any other slot poisons its
      key instead. *)

type user_row = Keeper_chat_store_provenance_index.user_row =
  { delivery : user_row_delivery
  ; content_sha256 : string
    (** Of the content as stored: redacted with the redaction of its write. *)
  }

val user_row :
  base_dir:string -> keeper_name:string -> row_id:string -> (user_row option, string) result
(** The user row [row_id], from the same index, whoever wrote it, so the
    lookup reads no history page: [Ok None] when no user row has that id. Two
    user rows with the id, a poisoned or quarantined delivery key, or an
    unreadable transcript is an error. *)

val accepted_user_row :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (user_row option, string) result
(** The accepted user row of [delivery_key], found and read in one read of
    the index, so no writer can change the transcript between the two:
    [Ok None] when the delivery has no user row. A row the index names but
    does not hold, a row of another delivery, and every error of
    [user_row] are errors. *)

val user_text_sha256 : base_dir:string -> keeper_name:string -> string -> string
(** The sha256 a user row written now with this text would keep: the text
    redacted with the Keeper's current redaction, then hashed. A row written
    before the redaction changed (a secret added or rotated) can keep another
    digest for the same text. *)

(** Idempotent accepted-user append for a direct/queued delivery identity. *)
val append_user_message_once :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  content:string ->
  ?attachments:attachment list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?workspace_id:string ->
  ?sender_workspace_id:string ->
  ?slack_bot_id:Authz_types.Slack_bot_id.t ->
  ?slack_secondary_content:bool ->
  ?dashboard_sender:Authz_types.User_id.t ->
  ?speaker:speaker ->
  ?mention_policy:mention_policy ->
  ?disposition:disposition ->
  ?passive_quote:passive_quote ->
  ?extra_mentions:Keeper_identity.Keeper_id.t list ->
  unit ->
  (append_once_result, string) result

val confirm_user_append :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  append_once_result -> (unit, string) result
(** [Appended] is already durable. For [Already_present], check under the
    transcript lock that the same row ID still names a unique user row of
    this delivery, then sync it before acting on the connector receipt. *)

(** [chat_dir base_dir] is the directory holding one transcript file per
    keeper. *)
val chat_dir : string -> string

(** [transcript_provenance_readable contents] runs, over a whole transcript,
    the read that an append-once delivery makes over the rows it has not read
    yet before it writes. [Error] names the first line that read refuses; a
    transcript with such a line rejects every later delivery to its keeper.
    Reads only. *)
val transcript_provenance_readable : string -> (unit, string) result

(** [chat_path ~base_dir ~keeper_name] is the on-disk JSONL path backing
    this keeper's chat history. Read-side cache freshness must include file
    identity and absence as well as its size/timestamps; a retained transcript
    can be replaced independently of its normal append writer. *)
val chat_path : base_dir:string -> keeper_name:string -> string

(** [purge_transcript path ~remove] runs [remove path] for the transcript at
    [path] while no append-once delivery to it is in flight, and forgets the
    provenance index of the append-once writers with its file at
    {!chat_index_path}, whatever [remove] answers or raises. A transcript
    removed any other way leaves the index behind. The index file keeps
    the sha256 of the bytes it folded, and the first update of each process
    compares it, so a later process reads a new file there from its first
    row. *)
val purge_transcript : string -> remove:(string -> 'a) -> 'a

(** [load ~base_dir ~keeper_name] returns the most recent messages in
    chronological order: the last 100 user/assistant messages plus the
    newest 300 tool lines and receipts among them, so the window never
    exceeds 400 lines and a tool-heavy turn trims older tool lines, never
    the conversation. Missing files return [[]]. Unparseable lines are
    skipped. *)
val load :
  base_dir:string -> keeper_name:string -> chat_message list

val load_result :
  base_dir:string -> keeper_name:string ->
  (chat_message list, Keeper_chat_history_page.error) result
(** Strict version of the same 100-primary/300-secondary tail selection.
    Reuses the descriptor-bound 4 MiB physical reader. Missing files are empty;
    unreadable, malformed, incomplete or replaced files are errors. No cursor
    or exact-snapshot claim is made for this transcript projection. *)

val load_selected_result :
  select:(at:int -> chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (chat_message list, Keeper_chat_history_page.error) result
(** {!load_result} over the rows [select] picks: the others take no place in
    the selection. [at] is the byte a row starts at, as in {!fold_back}. *)

(** [load_all ~base_dir ~keeper_name] returns every valid persisted row in
    source order. It reads and parses the whole file, which took 2.4 s at the
    median for files of 50 to 80 MB (2026-12-23), so it is for a reader that has
    to see every row. One whose answer lies near the end asks {!fold_back} or
    {!find_back}. *)
val load_all :
  base_dir:string -> keeper_name:string -> chat_message list

val load_all_or_read_error :
  base_dir:string -> keeper_name:string -> (chat_message list, string) result
(** The rows [load_all] returns, or [Error] when the file is there and could not
    be read, which [load_all] shows as an empty transcript. A row that does not
    decode is left out of both. *)

(** One transcript file as it stood when it was opened: its first row, which
    names the file, the end of its complete rows, and the policy its rows are
    redacted under. *)
type transcript = private
  { path : string
  ; first_row : string
  ; rows_end : int
  ; redaction : Keeper_secret_redaction.t
  }

val open_transcript :
  base_dir:string -> keeper_name:string -> (transcript option, string) result
(** [None] when the file has no complete row, or is missing. *)

val continues : transcript -> earlier:transcript -> bool
(** Whether the two openings are of one file, under one redaction policy, with
    every row of [earlier] still there. Rows are only added at the end, so what
    a reader took from the rows of [earlier] then still holds. *)

val fold_back :
  ?from:int ->
  ?on_unreadable:('acc -> at:int -> ('acc, 'stop) Private_jsonl_scan.step) ->
  transcript ->
  init:'acc ->
  f:('acc -> at:int -> chat_message -> ('acc, 'stop) Private_jsonl_scan.step) ->
  (('acc, 'stop) Private_jsonl_scan.folded, string) result
(** The rows of [transcript], the last one first, until [f] stops. [at] is the
    byte a row starts at. With [from], the [rows_end] of an earlier opening that
    [transcript] continues, only the rows added since then. A row that does not
    decode is reported and left out, as in {!load_all}. For a reader that
    needs to know whether two rows were adjacent, [on_unreadable] receives
    a dropped nonblank row's position in the same reverse order as [f].
    [Error] when a read failed, or the file was cut or replaced since it
    was opened. *)

val find_back :
  base_dir:string -> keeper_name:string -> (chat_message -> 'a option) ->
  ('a option, string) result
(** What the function answers for the newest row it answers for. A question no
    row answers reads the whole file. *)

type strict_decode_cause =
  | Invalid_surface of string
  | Unknown_speaker_authority of string
  | Missing_speaker_authority
  | Invalid_row_contract of string
  | Unreadable_file of string

(** A strict read failure. [location] is the [path:line] (or byte offset) of
    the offending row, or the file path for file-level failures. *)
type strict_decode_error =
  { location : string
  ; cause : strict_decode_cause
  }

(** Renders with the same wording the strict reader has always used,
    e.g. ["<path>:2 unreadable chat row"]. *)
val strict_decode_error_to_string : strict_decode_error -> string

(** Original complete row bytes and the typed projection from that same strict
    read, including its then-current redaction. No current secret lookup occurs
    on codec restoration. Raw bytes may contain private source data; this is an
    internal capture, not a Dashboard projection or an effect capability. Every
    source row is strictly read; only [select]ed rows are captured. *)
type captured_row
val load_captured_result : select:(chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (captured_row list, strict_decode_error) result
val load_captured_with_source_result :
  select:(chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (captured_row list * Keeper_chat_history_page.source option, strict_decode_error) result
(** Strict captured rows with the identity of the file they came from. The
    source is absent only when the file was missing. *)
val captured_row_message : captured_row -> chat_message
val captured_row_to_json : captured_row -> Yojson.Safe.t
val captured_row_of_json : Yojson.Safe.t -> (captured_row, string) result

val load_for_audit :
  base_dir:string -> keeper_name:string ->
  (chat_message list * (string * string) option, strict_decode_error) result
(** All readable complete rows and, if a row was rejected, its first
    location and the file fingerprint from that same read. Incomplete tails
    and file-level errors refuse the read. Only for non-mutating comparisons. *)

val load_all_result :
  base_dir:string -> keeper_name:string ->
  (chat_message list, strict_decode_error) result
(** Fail-closed whole-transcript reader for consumers whose durable cursor
    advances past the returned rows. Unlike {!load_all}, one unreadable row,
    a [surface] that does not decode, an invalid row contract, an unknown typed [speaker_authority],
    speaker identity without its authority, an incomplete final row, or a
    store read failure is an error rather than a silently shorter history.
    Row decode failures carry [Invalid_row_contract]; an incomplete tail or a
    store read failure carries [Unreadable_file]. Missing authority remains
    valid only for rows written without any speaker provenance. *)

type page = { messages : chat_message list; has_more : bool }

(** [load_page ~base_dir ~keeper_name ?before ()] is the paged form of
    {!load}: with [before] (a message [ts]) it returns
    the window of messages strictly older than that stamp; without it,
    the tail window. [has_more] reports whether rows older than the
    returned window remain — walk backward by passing the oldest
    returned [ts] as the next [before]. Bounded I/O per call:
    binary-search probes plus one window slice, never a full scan.
    Legacy rows without [ts] are unreachable through paging (the tail
    window still serves them).

    [max_total] caps the window's rows, at most the default of 400. It scales
    only the user/assistant share (a quarter of it); the budget for tool rows
    and receipts stays at the default's, so a smaller page never drops a tool
    row that no later page reads. The same history takes more, smaller pages;
    [has_more] and the cursor are unchanged. *)
val load_page :
  base_dir:string -> keeper_name:string -> ?before:float -> ?max_total:int ->
  unit -> page

type history_page =
  { history_messages : chat_message list
  ; next_cursor : Keeper_chat_history_page.cursor option
  }

val project_history_page_result :
  base_dir:string -> keeper_name:string -> Keeper_chat_history_page.page ->
  (history_page, Keeper_chat_history_page.error) result
(** Strictly decode a physical page read for this Keeper with the current
    chat redaction policy, keeping its physical continuation cursor. *)

val load_history_page_result :
  base_dir:string -> keeper_name:string ->
  ?cursor:Keeper_chat_history_page.cursor -> ?max_total:int -> unit ->
  (history_page, Keeper_chat_history_page.error) result
(** Exact direct-conversation paging in file append order. Unlike the role-based
    memory/tail window, this returns a consecutive prefix slice and never filters
    by timestamp. Every returned row is strictly decoded before its next cursor
    can be published; malformed rows fail the whole page. *)

val load_placed_page_result :
  base_dir:string -> keeper_name:string ->
  ?cursor:Keeper_chat_history_page.cursor -> ?max_total:int -> unit ->
  ((int * chat_message) list * Keeper_chat_history_page.cursor option,
   Keeper_chat_history_page.error) result
(** {!load_history_page_result} with the byte each row starts at, as in
    {!fold_back}. *)

val is_unaddressed_broadcast : chat_message -> bool
(** A fleet broadcast row that names no Keeper: its [surface] is [Broadcast]
    and its [mentions] are empty. The server writes one into every Keeper as
    passive context. A broadcast that names this Keeper stores its id in
    [mentions] and is not one. *)

(** {1 Serialisation} *)

(** JSON array of messages. Every entry carries [ts];
    [tool_call_id] / [tool_call_name] /
    [conversation_id] / [external_message_id] / [workspace_id] /
    [speaker_id] / [speaker_name] / [speaker_authority] appear only
    when present. [surface] is the sole lane identity. [delivery_key] appears
    only on rows persisted by the idempotent append-once paths, verbatim as the
    typed delivery identity object. When [base_dir] is supplied, the history
    endpoint marks audio clips as [expired] when the underlying MP3 file is
    gone. [omit_stream_contract] drops the per-row [stream_contract] object
    compact page readers do not require. *)
val conversation_rows : chat_message list -> chat_message list
(** The rows a reader of the conversation sees, in order: every row but those
    in an internal transcript slot. {!to_json_array} and the AG-UI
    [MESSAGES_SNAPSHOT] both read these. *)

val to_json_array :
  ?base_dir:string ->
  ?tool_made_attachments:(Ids.Execution_id.t -> Agent_core_sha256.t list) ->
  ?trace_block_by_turn_ref:(Ids.Turn_ref.t -> chat_block option) ->
  ?omit_stream_contract:bool ->
  chat_message list ->
  Yojson.Safe.t

(** {1 Turn transcript} *)

(** A keeper turn's transcript. The terminal assistant row is selected by
    exact persisted [turn_ref]; an accepted-user row may join either by that
    same [turn_ref] or by the assistant's exact typed delivery provenance.
    [assistant] includes utterances and typed transport-failure markers. Tool
    rows are excluded — their full I/O is surfaced by the tool-call store keyed
    on [execution_id]. Both lists are empty when the supplied messages select
    no user/assistant lines. The strict reader below establishes retained
    history coverage; the pure projection alone does not. *)
type turn_transcript = Keeper_chat_projection.turn_transcript = {
  user : chat_message list;
  assistant : chat_message list;
}

val transcript_of_messages :
  chat_message list -> turn_ref:Ids.Turn_ref.t -> turn_transcript
(** [transcript_of_messages msgs ~turn_ref] selects keeper [assistant] lines
    whose persisted [turn_ref] equals [turn_ref], then includes operator [user]
    lines carrying either that [turn_ref] or the same typed delivery key in an
    [Accepted_user] provenance slot. Input order is preserved. There is no
    timestamp/text fallback. Pass {!load}-produced messages so the content
    is already the redacted view; this function does not re-redact. *)

val turn_transcript_to_json :
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  turn_transcript ->
  Yojson.Safe.t
(** [turn_transcript_to_json ~keeper ~turn_ref t] renders the dashboard
    versioned turn-transcript payload: [schema], [keeper], [turn_ref], [found] (false when
    both line lists are empty), [source], and the [user]/[assistant]
    line arrays. Each line carries [role]/[content]/[ts]; failed requests
    have the server-owned [request_failure] role. *)

val load_turn_replies_result :
  base_dir:string ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (chat_message list, Keeper_chat_history_page.error) result
(** Redacted assistant rows of the exact turn, in one pass. A unique,
    canonical reference to another turn excludes a row before its content
    is decoded. Ambiguous row identities and unreadable input still fail. *)

val load_turn_transcript_result :
  base_dir:string ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (turn_transcript, Keeper_chat_history_page.error) result
(** Strictly scan the retained direct transcript without a recent-row cutoff.
    Keep only target rows and accepted-user rows joined by canonical delivery
    provenance, reusing the captured first page/cursor boundary for a second
    pass. Append after that boundary does not extend the reading; replacement,
    truncation, malformed rows and unavailable storage remain errors.

    Raw slices use the existing history-reader byte window. Memory retains
    the first page, one current page and selected turn rows, not all history.
    Page boundaries yield in Eio so cancellation can settle the entered read.
    A single row exceeding the existing page window remains an explicit error.
    Two passes may read the whole transcript; no latency improvement is implied.
    Redaction is captured once for both passes. *)

val chat_dirname : string
(** The directory {!chat_dir} names below [<base>/.masc]. *)

val chat_index_dirname : string
(** The directory below [<base>/.masc] that holds, for each transcript, the
    SQLite file of its provenance index. The files are derived from the
    transcripts and reference no blob. *)

val chat_index_path : string -> string
(** [chat_index_path path] is the index file of the transcript at [path]. *)
