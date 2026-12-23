(** A Keeper chat request: its body, who sent it, and the instructions its turn is given. *)

(** {1 Request record} *)

type user_media_block = Keeper_multimodal_input.user_media_block = {
  attachment_id : string;
  name : string;
  mime_type : string;
  size : int option;
}
(** Media user input block carried by the dashboard stream request.
    [attachment_id] points at an entry in [attachments]; raw media stays
    in the attachment payload for the current dashboard contract and is
    not mixed into the text [message]. *)

type user_image_reference = Keeper_multimodal_input.user_image_reference = {
  value : string;
  mime_type : string option;
}

type user_image_source = Keeper_multimodal_input.user_image_source =
  | Attached of user_media_block
  | Url_ref of user_image_reference
  | File_id_ref of user_image_reference

type user_input_block = Keeper_multimodal_input.user_input_block =
  | User_text of string
  | User_image of user_image_source
  | User_document of user_media_block
  | User_audio of user_media_block
  | User_attachment of user_media_block
(** Semantic user-input blocks accepted from the dashboard.  This is a
    MASC request-boundary type, intentionally distinct from the rich chat
    blocks the server produces ([Keeper_chat_blocks.chat_block]) and from
    AGENT_CORE provider blocks. *)

type admission_intent = Queue_only | Interactive of {
  control_token : string; target : Keeper_owner_registry.interactive_target option }

(** Who sent a request besides the route's own speaker. Only a durable
    operation source names one; the HTTP body cannot: the parser always yields
    [Route_speaker]. *)
type request_sender =
  | Route_speaker
      (** The route speaks for itself: the operator, or the connector person
          in [channel_user_id]. *)
  | Sender_keeper of Keeper_identity.Keeper_id.t
      (** A Keeper's own turn sent it ([Keeper_dispatch_ref.Turn_caller]). A
          caller over MCP or HTTP never does, whatever name it gives. *)
  | Agent_session of string
      (** A tool call on the agent channel that is not a Keeper's own turn:
          an MCP client or an HTTP tool route, carrying the name it gave or
          its route resolved. Nothing verified that name. *)

type keeper_chat_stream_request = {
  admission_intent : admission_intent;
  request_id : Keeper_owner.Chat_operation.Operation_id.t;
  name : string;
  message : string;
  user_blocks : user_input_block list;
  turn_instructions : string option;
  surface_context : Yojson.Safe.t option;
  channel : string;
  channel_user_id : string;
  channel_user_name : string;
  channel_workspace_id : string;
  sender : request_sender;
      (** Carried from the durable operation source by
          {!request_sender_of_source}. *)
  attachments : Keeper_chat_store.attachment list;
  direct_message : Keeper_invocation_contract.direct_message;
  since_seq : Server_keeper_chat_replay.resume;
      (** Where a re-POST of the same [request_id] asks the replay to start:
          at the journal seq of the last frame the client received, that
          event included, or the whole turn — which is also what an absent
          field, a first submit, says. When the owner already holds the
          operation the handler replays the journal from there before the
          live sink attaches.
          Decoded by {!Server_keeper_chat_replay.resume_of_wire}: absent
          or an integer [>= 0]; anything else fails the parse. *)
}

val request_sender_of_source :
  Keeper_chat_operation_payload.decoded_source -> request_sender
(** Who sent a durable operation, read from its typed source. A sender Keeper
    wins. The Agent surface without one was written by a tool caller that is
    not a Keeper's own turn ([Keeper_tool_surface_ops.Named_caller]), named by
    [submitted_by]. Every other surface is the route's own speaker. *)

(** {1 Parsing} *)

val parse_keeper_chat_stream_request :
  ?base_path:string ->
  media_store:Agent_core.History.media_store ->
  string -> (keeper_chat_stream_request, string) result
(** Parses the HTTP body string into a
    {!keeper_chat_stream_request}.  Returns
    [Error reason] on JSON shape mismatches, missing
    [name] / content, unknown or duplicate fields, wrong field types,
    malformed [user_blocks] / [attachments], or partial connector context. *)

(** {1 Error envelope} *)

val keeper_chat_stream_error_json : string -> Yojson.Safe.t
(** [{ "error": { "message": "…" } }] envelope for
    parse / handler errors. *)

val surface_context_to_instructions : Yojson.Safe.t -> string option

val has_connector_context : keeper_chat_stream_request -> bool

val has_external_speaker : keeper_chat_stream_request -> bool

val message_for_request : keeper_chat_stream_request -> string

val chat_surface_of_request : keeper_chat_stream_request -> Masc.Surface_ref.t

val chat_speaker_of_request : keeper_chat_stream_request -> Masc.Keeper_chat_store.speaker

val approval_gate_for_speaker : Masc.Keeper_chat_store.speaker -> create:(unit -> 'a) -> 'a option

val input_person_of_parts : chat_writer:Masc.Keeper_chat_writer.t -> sender:request_sender -> channel:string -> channel_user_id:string -> channel_user_name:string -> Masc.Keeper_input_speaker.person

val input_speaker_of_request : chat_writer:Masc.Keeper_chat_writer.t -> keeper_chat_stream_request -> Masc.Keeper_input_speaker.t

val combined_turn_instructions : turn_instructions:string option -> surface_context:Yojson.Safe.t option -> string option

val turn_instructions_for_request : keeper_chat_stream_request -> string option

val direct_message_of_request : keeper_chat_stream_request -> Masc.Keeper_invocation_contract.direct_message
