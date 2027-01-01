(** Strict durable payload for one Keeper chat operation. *)

type person_caller =
  { user_id : Authz_types.User_id.t
  ; stored_scope : Authz_types.Authorization_scope.t
  }

val equal_person_caller : person_caller option -> person_caller option -> bool

(** Verify live PAT / owner / keeper / runtime admission via
    {!Runtime_account_access.admit_by_engine_name} and capture the resulting
    [stored_scope] into a {!person_caller} for queue persistence. *)
val admit_person_caller
  :  engine_name:string
  -> user_id:Authz_types.User_id.t
  -> channel:Authz_types.Channel.t
  -> pat:Authz_types.Pat_binding.t
  -> (person_caller, Runtime_account_access.refusal) result

(** A file a person posted with a Slack message, as its event named it. The
    turn downloads it when it starts (RFC
    a-keeper-answers-slack-with-rich-blocks-and-files §3.5). [None] is a
    field the event did not carry. *)
type slack_file =
  { file_id : string
  ; name : string option
  ; mimetype : string option
  ; size : int option  (** Bytes. *)
  }

type connector_attachment =
  | Discord_file of { attachment_id : string }
  | Slack_file of slack_file

type discord_selection =
  { question_message_id : string
    (** Where to read the original message's mentions and quoted post.
        The confirmation message owns delivery and idempotency. *)
  ; preferred : Keeper_model_choice.t option
    (** [None] means the person explicitly chose automatic routing. *)
  }

type decoded_source =
  { submitted_by : string
  ; thread_id : string
  ; continuation_channel : Keeper_continuation_channel.t
  ; surface : Surface_ref.t
  ; channel : string
  ; channel_user_id : string
  ; channel_user_name : string
  ; channel_workspace_id : string
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; connector_attachments : connector_attachment list
  ; model_choice : discord_selection option
      (** A connector's verified choice for this operation only. It cannot
          override account authorization, a saved continuation or a later
          change to the Keeper's assignment. *)
  ; extra_mentions : Keeper_identity.Keeper_id.t list
      (** For Slack and Discord this is the complete set, including mentions from the
          authored text. The displayed message also contains non-addresses. *)
  ; sender_keeper : Keeper_identity.Keeper_id.t option
      (** The Keeper whose own turn sent this operation, decided where the
          operation was submitted from the typed submitter
          ([Keeper_tool_surface_ops.submitter]), never from a name. [None]
          for the operator, for any caller over MCP or HTTP and for
          connector speakers. On the Agent surface [None] means an agent
          session named by [submitted_by]
          ([Keeper_request_speaker.sender_of_source]).
          Written as ["sender_keeper"] (string or null); the field is
          required on read. *)
  ; user_row_origin : Keeper_chat_store.user_row_origin
  ; person_caller : person_caller option
      (** Authenticated human caller and [stored_scope] captured at admission
          time for multi-account person Keeper turns (RFC §6.4). Written as
          ["person_caller"] (object or null); the field is required on read. *)
  ; dashboard_sender : Authz_types.User_id.t option
      (** The masc person the route's gate verified as the one who wrote a
          dashboard message (RFC
          a-turn-that-read-others-text-asks-before-acting-outward §3.2).
          [None] for a service credential, for an operation no HTTP route
          submitted, and for any message with another speaker: a sender
          Keeper, a connector speaker or an agent session. Only a source
          with a Dashboard continuation carries one. Written as
          ["dashboard_sender"] (string or null); the field is required on
          read. *)
  ; origin_turn_ref : Ids.Turn_ref.t option
      (** Originating {!Ids.Turn_ref.t} of the parent Keeper turn that
          submitted a delegated or agent-channel message. Optional on disk:
          legacy chat operations without ["origin_turn_ref"] decode cleanly
          with [None]. *)
  }

type guidance = Ordinary of string option | Side_question

type decoded_input =
  { message : string
  ; user_blocks : Keeper_multimodal_input.user_input_block list
  ; guidance : guidance
  ; surface_context : Yojson.Safe.t option
  ; attachments : Keeper_chat_store.attachment list
  }

val mention_policy : Surface_ref.t -> Keeper_chat_store.mention_policy
(** Shared by connector admission and single or batched row writers.
    Slack and Discord record mentions in [extra_mentions] before display-only
    additions can reach a text parser. *)

val source_to_json :
  submitted_by:string ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  surface:Surface_ref.t ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  conversation_id:string option ->
  external_message_id:string option ->
  workspace_id:string option ->
  extra_mentions:Keeper_identity.Keeper_id.t list ->
  sender_keeper:Keeper_identity.Keeper_id.t option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  (Yojson.Safe.t, string) result

val dashboard_writer : decoded_source -> Authz_types.User_id.t option
(** The person who wrote a dashboard message, as the route admitted them: a
    person Keeper's [person_caller], else the [dashboard_sender] an Operator
    Keeper's message names. The message's chat row keeps it. *)

val source_to_json_with_dashboard_sender :
  dashboard_sender:Authz_types.User_id.t option ->
  submitted_by:string ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  surface:Surface_ref.t ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  conversation_id:string option ->
  external_message_id:string option ->
  workspace_id:string option ->
  extra_mentions:Keeper_identity.Keeper_id.t list ->
  sender_keeper:Keeper_identity.Keeper_id.t option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  (Yojson.Safe.t, string) result
(** {!source_to_json} for a message an HTTP route received, naming the person
    its gate verified as the writer. [Some] is refused beside another speaker
    and outside a Dashboard continuation. *)

val source_to_json_with_person_caller :
  person_caller:person_caller option ->
  submitted_by:string ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  surface:Surface_ref.t ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  conversation_id:string option ->
  external_message_id:string option ->
  workspace_id:string option ->
  extra_mentions:Keeper_identity.Keeper_id.t list ->
  sender_keeper:Keeper_identity.Keeper_id.t option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  (Yojson.Safe.t, string) result

val guidance_of_fields :
  mode:Yojson.Safe.t option -> instructions:string option -> (guidance, string) result
(** A side question has an explicit mode. Text instructions on existing
    operations and on custom clients are always ordinary messages. *)

val render_guidance : guidance -> (string option, string) result
(** Resolve the answer style when preparing the turn. No rendered template
    or wording is needed to identify a queued request. *)

val encode_input : decoded_input -> Yojson.Safe.t
(** Includes the mode in the durable operation and thus its identity. *)

val input_to_json :
  message:string ->
  user_blocks:Keeper_multimodal_input.user_input_block list ->
  turn_instructions:string option ->
  surface_context:Yojson.Safe.t option ->
  attachments:Keeper_chat_store.attachment list ->
  Yojson.Safe.t

val discord_files : string list -> connector_attachment list
(** Canonical Discord attachment IDs, once each, in upload order. *)

val with_connector_attachments :
  source:Yojson.Safe.t -> connector_attachment list -> (Yojson.Safe.t, string) result
(** Retain a Discord source's attachment IDs, or a Slack source's file
    metadata, on a source matching its original message. Sources without
    attachments retain their existing wire version. *)

val with_model_choice :
  source:Yojson.Safe.t -> discord_selection -> (Yojson.Safe.t, string) result
(** Preserve the verified text request's choice on its durable source. *)

val with_origin_turn_ref :
  source:Yojson.Safe.t -> Ids.Turn_ref.t -> (Yojson.Safe.t, string) result
(** Attach the originating parent Keeper's {!Ids.Turn_ref.t} to an encoded
    durable source object without changing its schema version. *)

val discord_context_message_id : decoded_source -> string option
(** For a confirmed menu read the original message's quote, never the menu. *)

val source_of_json : Yojson.Safe.t -> (decoded_source, string) result
val input_of_json : Yojson.Safe.t -> (decoded_input, string) result
