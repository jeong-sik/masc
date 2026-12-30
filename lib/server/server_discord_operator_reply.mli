(** Operator-authored replies anchored to a verified Discord transcript row.
    The request binds an operation ID to one origin and one body. A later lookup
    reads the original outcome, including a Discord message ID when delivered.

    A body is text, files with or without text, or one voice message, which
    carries no text. Files are named by [attachment_ids], with
    [as_voice_message] for a voice message, as in
    {!Keeper_surface_post.discord_files_of_fields}. Each file must be one the
    answered Keeper may read. A file refused before admission answers 400
    and records nothing. After admission the receipt distinguishes a local
    refusal ([local_request_refused]) from Discord's rejection
    ([discord_rejected]). One reply creates one Discord message.

    A delivered reply is written once into the answered Keeper's
    conversation, beside the row it answers, as
    {!Keeper_chat_store.append_operator_reply_once} writes it, with the person
    the request's credential names as its writer. Its activity record is a
    [reply] whose source is that row. The row is written after the send
    returned; when writing it fails, the record has no source and the reply
    was still delivered.

    When an accepted send ends, the workspace's observers get a
    [discord_reply] observation scoped to the Keeper and the operation. It
    carries no outcome or text; the admitting actor reads the receipt on it. *)

val receipts_dirname : string
(** The directory of the receipts below [<base>/.masc]. *)

val handle_send :
  sw:Eio.Switch.t -> clock:_ Eio.Time.clock ->
  state:Mcp_server.server_state -> actor:string ->
  Httpun.Request.t -> Http_reqd.t -> unit

val handle_status :
  state:Mcp_server.server_state -> actor:string ->
  Httpun.Request.t -> Http_reqd.t -> unit

module For_testing : sig
  val origin_from_chat :
    chat_id:string -> Keeper_chat_store.chat_message -> (string * string * string option) option

  val reply_place :
    chat_id:string -> Keeper_chat_store.chat_message -> (Surface_ref.t * string option) option
  (** Where a delivered reply to that row is written: the row's own surface,
      thread fields included, and its conversation id. *)

  val submit :
    sw:Eio.Switch.t -> root:string -> base_path:string -> actor:string ->
    ?operator:Authz_types.User_id.t -> ?conversation_id:string ->
    resolve_origin:(keeper_name:string -> chat_id:string ->
      (string * string * string option, string) result) ->
    binding_allows:(keeper_name:string -> channel_id:string -> bool) ->
    send:(channel_id:string -> message_id:string -> content:string ->
      attachments:Channel_gate_discord_state.post_attachments option ->
      (string, Discord_rest_client.error) result) ->
    Yojson.Safe.t -> Httpun.Status.t * Yojson.Safe.t

  val status : root:string -> actor:string -> Yojson.Safe.t -> Httpun.Status.t * Yojson.Safe.t
end
