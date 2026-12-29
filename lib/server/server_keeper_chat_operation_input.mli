(** What a durable chat operation holds, and the request its turn reads back from it. *)

(** Who a dashboard message is from, for the Keeper it goes to. *)
type dashboard_person =
  | Person_keeper_caller of Keeper_chat_operation_payload.person_caller
      (** A person Keeper's owner, admitted as its caller with the scope of
          the PAT they came with. The turn works for them. *)
  | Writer of Authz_types.User_id.t
      (** The person the gate verified, writing to an Operator Keeper (RFC
          a-turn-that-read-others-text-asks-before-acting-outward §3.1). *)
  | No_person  (** A service credential, or a sender Keeper's message. *)

val dashboard_person :
  keeper_name:string ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  Server_keeper_chat_request.request_sender ->
  (dashboard_person, Runtime_account_access.refusal) result
(** A person writing to a person Keeper is admitted as its caller by
    {!Runtime_account_access.admit_by_engine_name} before anything is queued,
    so someone who is not its owner, or an owner who may not run it now, is
    refused at submit. A person writing to any other Keeper is its
    [Writer]; a Keeper the zone does not name is refused when the turn
    opens. *)

val source_encoder_of_person :
  dashboard_person ->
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
(** The source encoder for that person: the person Keeper's caller as
    [person_caller], an Operator Keeper's writer as [dashboard_sender]
    ({!Keeper_chat_operation_payload.source_to_json_with_person_caller},
    {!Keeper_chat_operation_payload.source_to_json_with_dashboard_sender}). *)

type operation_payload =
  { payload : Server_keeper_chat_request.keeper_chat_stream_request
  ; source : Keeper_chat_operation_payload.decoded_source
  ; entry : Keeper_input_entry.t  (* This operation as one tagged input. *)
  ; input_writers : Outside_text_writer.identity list
      (* Whose words the turn's rendered input carries
         ({!Keeper_input_entry.writers}). *)
  ; input_marker : Keeper_input_marker.t
      (* The mark the rendered input's host lines open with. *)
  ; slack_bot_id : Authz_types.Slack_bot_id.t option
  ; slack_secondary_content : bool option
      (* The same observation as the turn's quoted writers. *)
  ; passive_quote : Keeper_chat_store.passive_quote option
      (* What the prompt quotes from the conversation's passive rows; the
         turn's user row records it. *)
  ; chat_writer : Keeper_chat_writer.t
      (* The judgment this operation's speaker was built from. *)
  }

type batch
(** The ordered inputs and their head's Slack observation, prepared together
    for one Keeper and operation by {!persist_batch_user_rows}. *)

val operation_input_of_payload : Server_keeper_chat_request.keeper_chat_stream_request -> Yojson.Safe.t

val operation_source_of_payload : thread_id:string -> principal:Authz_types.Principal.t -> person:dashboard_person -> user_row_origin:Masc.Keeper_chat_store.user_row_origin -> Server_keeper_chat_request.keeper_chat_stream_request -> (Yojson.Safe.t, string) result

type operation_payload_error =
  | Operation_input_invalid of string
  | Operation_source_unavailable of string

val operation_payload_error_to_string : operation_payload_error -> string

val operation_payload_failure : operation_payload_error -> Keeper_chat_operation.failure_kind * string

val operation_chat_writer : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> keeper_name:string -> Yojson.Safe.t -> (Keeper_continuation_channel.t * Masc.Keeper_chat_writer.t, operation_payload_error) result

val operation_payload_of_json : ?base_path:string -> ?connector_source:string * [> float Eio.Time.clock_ty ] Eio.Resource.t -> ?batch:batch -> media_store:Agent_core.History.media_store -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> input_marker:Masc.Keeper_input_marker.t -> chat_writer:Masc.Keeper_chat_writer.t -> received_at:float -> after_cut_run:Masc.Keeper_chat_tool_trail.cut_call list option -> source:Yojson.Safe.t -> input:Yojson.Safe.t -> unit -> (operation_payload, operation_payload_error) result
(** [after_cut_run]: the end of the process cut an earlier run of the operation,
    and this one takes the input again. It holds the calls that were cut
    ({!Keeper_input_entry.earlier_run_cut_off}). *)

val input_marker_of_operation : base_path:string -> Keeper_chat_operation.Operation_id.t -> (Masc.Keeper_input_marker.t, string) result

val persist_batch_user_rows :
  base_dir:string -> keeper_name:string -> input_marker:Masc.Keeper_input_marker.t ->
  chat_writer:Masc.Keeper_chat_writer.t -> Keeper_chat_operation.t list ->
  (batch option, operation_payload_error) result
(** Single operations return [Ok None]. For a batch, check all sources and
    read the Slack originals before appending a line. Preserve the same input
    and storage failure kinds as a single operation. A failure to append
    an input is a storage failure before the turn has produced a reply. *)
