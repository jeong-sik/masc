(** Chat history wire codecs: stored messages, who said them, and their tool calls and images. *)

val keeper_chat_history_page_path :
  keeper:string -> ?limit:int -> ?cursor:string -> unit -> string

(** Optional human-readable connector location names projected by the server
    from stored metadata or [Keeper_connector_names]. Each field is [None]
    when absent, null, or blank; non-string wire values fail decoding. *)
type connector_location = {
  server_name : string option;
  channel_name : string option;
}

(** The route a [user] row arrived by: the server's [surface.kind]. *)
type chat_surface =
  | Surface_dashboard
  | Surface_agent  (** [masc_keeper_msg] and workspace @mention delivery *)
  | Surface_broadcast  (** a fleet broadcast copied into every Keeper *)
  | Surface_discord of {
      reply_origin : Wire_discord_reply.origin option;
      location : connector_location;
    }
  | Surface_slack of connector_location
  | Surface_telegram of connector_location
  | Surface_webhook
  | Surface_gate of {
      label : string;
      location : connector_location;
    }  (** another gate channel label and optional location *)

(** Who wrote a [user] row the operator did not write. The server sets
    [speaker_authority] from the arrival route, never from the text. *)
type chat_peer =
  | Peer_keeper of string  (** ["keeper"]: [speaker_name], else [speaker_id] *)
  | Peer_external of string
      (** ["external"]: a connector author; [speaker_name], else [speaker_id] *)
  | Peer_agent_session of string
      (** ["agent_session"]: a tool caller that is not a Keeper's own turn,
          under the name it gave, which the server did not verify;
          [speaker_name], else [speaker_id] *)
  | Peer_unresolved of string option
      (** No [speaker_authority], or neither name nor id: the [speaker_id]
          when the server sent one. *)

(** One step an approval has passed. *)
type approval_step = {
  tool_name : string option;
  held_tool : string option;
      (** When [tool_name] is a review that holds another tool's call, that
          tool. *)
  phase : Keeper_approval_lifecycle.approval_lifecycle_phase;
  decided_by : Keeper_approval_lifecycle.decision_source option;
      (** On a decision, who made it. [None] when the server did not know. *)
  call_summary : string option;
      (** What the call does, in the tool's own line. *)
}

type chat_role =
  | Role_user
      (** The operator wrote it: role ["operator"], or ["user"] with
          [speaker_authority] ["owner"]. *)
  | Role_peer of {
      peer : chat_peer;
      surface : chat_surface option;
    }
      (** Any other ["user"] row: a Keeper's message or broadcast, a connector
          author, an agent session, or an author the server did not record.
          The Keeper reads it as user input, but the operator did not write
          it. *)
  | Role_assistant
  | Role_system
  | Role_approval of approval_step
      (** A ["system"] row with [approval_lifecycle]. Its [content] is empty:
          the reader words the step. *)
  | Role_tool
  | Role_request_failure

type history_thinking =
  | Thinking_visible of string
  | Thinking_redacted
  | Thinking_partial of string

type retained_image = {
  media_path : string;
  caption : string option;
  mime_type : string option;
  attachment_id : string option;
  width : int option;
  height : int option;
  bytes : int option;
  filename : string option;
  kind : Wire_attachment.kind;
}

val retained_image_of_attachment : Wire_attachment.t -> retained_image

val retained_file : retained_image -> string
(** Which file a picture shows: the id of the stored attachment, given or read
    from its path, or else the path. Two pictures with the same answer show
    one file. *)

type trace_tool_status =
  | Trace_tool_pending
  | Trace_tool_ok
  | Trace_tool_err

type trace_tool_step = {
  name : string;
  tool_call_id : string option;
  execution_id : string option;
  status : trace_tool_status option;
  dur : string option;
  args : string option;
  result : string option;
}

type tool_step_meta = {
  status : trace_tool_status option;
  dur : string option;
  result : string option;
}

type chat_message = {
  id : string;
  role : chat_role;
  content : string;
  ts_unix : float;
  turn_ref : string option;
  model_used : string option;
  tool_call_id : string option;
  tool_call_name : string option;
  execution_id : string option;
  provenance : Keeper_chat_delivery_identity.delivery_provenance option;
  failure_kind : string option;
  thinking : history_thinking option;
  retained_images : retained_image list;
  tool_meta : tool_step_meta option;
  trace_tools : trace_tool_step list;
}

val reconcile_history_trace_tools : chat_message list -> chat_message list
(** Deduplicate [blocks[].trace[kind="tool"]] steps against sibling [Role_tool]
    rows sharing the same [execution_id] (enriching missing name/args/result/
    status/dur onto the [Role_tool] row) and collapse duplicate trace steps per
    [execution_id] so each execution renders once. *)

type chat_history_page = {
  messages : chat_message list;
  has_more : bool;
  next_cursor : string option;
}

val accepted_input_operation : chat_message -> string option

val terminal_operation : chat_message -> string option

val waiting_words_operation : chat_message -> string option
(** The operation whose Keeper said the row's words before it stopped for an
    approval. The operation goes on, so its answer has a row of its own. *)

val tool_operation : chat_message -> string option
(** Operation identity from the persisted delivery key, slot and row role. *)

val decode_chat_history : Yojson.Safe.t -> (chat_message list, string) result
(** Decode the bare JSON array returned by [GET /api/v1/keepers/:name/chat/history]. *)

val decode_chat_history_page : Yojson.Safe.t -> (chat_history_page, string) result
(** Decode the paginated envelope returned by
    [GET /api/v1/keepers/:name/chat/history/page]. *)
