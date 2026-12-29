module History = Agent_core.History
module Media = Keeper_media_reading
module Tool = Keeper_tool_execution
module Writer = Outside_text_writer

type source =
  | Slack of { sender : Outside_text_writer.identity }
  | Discord of { channel_id : string; route : Keeper_continuation_channel.t option }

(* Discord has no link to a MASC person. Its gateway records who opened
   this conversation. Equality only permits this user's own upload in
   that room, never a change in trust for the text or subsequent actions. *)
let may_read source identity ~standing =
  match source with
  | Slack {sender} ->
    (match identity with
     | Outside_text_laws.Slack_account (Some _, _) -> identity = sender && standing () = Writer.Principal
     | Slack_account (None, _) | Discord_account _ | Masc_person _ | Bot_app _
     | Operator_console | Workspace | Unknown_writer | Web_domain _ | Addon_output _ -> false)
  | Discord { channel_id; route = Some (Keeper_continuation_channel.Discord route) } ->
    String.equal route.channel_id channel_id
    && Option.fold ~none:false ~some:Discord_wire.Snowflake.is_valid route.reply_to_message_id
    && identity = Outside_text_laws.Discord_account route.user_id
  | Discord { route = (None | Some (Dashboard _ | Slack _ | Telegram _ | Imessage _
                                  | Gate _ | Keeper _ | Unrouted _)); _ } -> false
;;

(* The producer has already verified and stored these bytes. Use that
   exact reference for both reader selection and the actual read. A lookup
   must not make a second durable copy of an ephemeral attachment. *)
let single_file store (source : History.stored) : History.media_store =
  let get (requested : History.stored) =
    if requested <> source then Error (History.Missing_bytes requested)
    else
      match Attachment_store.get_bytes_by_sha256 store ~sha256:source.sha256 with
      | Ok (Some bytes) when String.length bytes = source.bytes -> Ok bytes
      | Ok (Some bytes) ->
        Error (History.Digest_mismatch { expected = source; actual = History.stored_of_raw bytes })
      | Ok None -> Error (History.Missing_bytes source)
      | Error error ->
        Error (History.Store_failed { detail = Keeper_chat_attachment.read_diagnostic error })
  in
  { get; put = (fun ~media_type:_ ~raw:_ ->
      Error (History.Store_failed { detail = "Read-only connector attachment" })) }
;;

let fail (code, detail) = Keeper_surface_call.discord_tool_error ~code detail

let content ~base_path ~keeper_name ~observe ~resolve ~fields (file : Keeper_chat_store.attachment) =
  let open Result.Syntax in
  let store = Attachment_store.create ~base_path in
  let invalid = Tool_args.Precondition_failed, "The attachment is no longer readable" in
  let* sha256 = Attachment_store.parse_id file.id |> Result.map_error (fun _ -> invalid) in
  let* file = Keeper_chat_attachment.restore ~store ~keeper:keeper_name ~sha256 file
    |> Result.map_error (fun _ -> invalid) in
  let* source = History.stored ~sha256 ~bytes:file.size |> Result.map_error (fun _ -> invalid) in
  let media_store = single_file store source in
  let descriptor = Keeper_chat_attachment.visible_fields ~include_handle:true file in
  let data reading = fields @ ["attachment", `Assoc descriptor; "reading", reading] in
  let extracted kind =
    (* An ordinary read cannot start a separate declared reader on the
       lane's behalf. Observe its retained evidence before any built-in. *)
    let projector = Media.projector ~media_store ~keeper_name ~resolve
        ~source_reader:(observe media_store) () in
    let outcome = Media.read_stored projector ~kind ~media_type:file.mime_type source in
    let body = data (Media.outcome_to_json outcome) in
    match outcome with
    | Media.Read _ | Pending _ -> Ok (Tool.success_data (Tool_args.ok_assoc body))
    | Unavailable reason ->
      let code = Tool_args.Precondition_failed in
      let error = Tool_args.error_assoc
        (("error_code", `String (Tool_args.error_code_to_string code)) ::
         ("message", `String (Media.failure_to_string reason)) :: body) in
      Ok (Tool.failure_data ~class_:(Tool_args.failure_class_of_error_code code)
            ~message:(Yojson.Safe.to_string error) error)
  in
  match file.att_type with
  | Document -> extracted Media.Document
  | Audio -> extracted Media.Audio
  | Video ->
    Ok (Tool.success_data (Tool_args.ok_assoc
      (data (`Assoc [ "status", `String "reference_only"
                    ; "reason", `String "video_playback_unavailable" ]))))
  | Image ->
    let* bytes = media_store.get source |> Result.map_error (fun _ -> invalid) in
    let* image = Keeper_vision_tool.readable_image bytes
      |> Result.map_error (fun refusal ->
           Tool_args.Precondition_failed, Keeper_vision_tool.image_refusal_to_string refusal) in
    let text = Yojson.Safe.to_string (Tool_args.ok_assoc (data (`Assoc ["status", `String "image"]))) in
    let block = Llm_provider.Types.image_block ~media_type:(Image_format.wire_mime image.format)
        ~source:(Llm_provider.Types.Base64 (Base64.encode_exn image.bytes)) in
    Ok (Tool.success_with_blocks ~content_blocks:(Some [Llm_provider.Types.Text text; block]) text)
;;

let respond ~source ~base_path ~keeper_name ~observe ~resolve ~standing ~bound
      ~identity ~coordinates ~metadata ~download =
  let withdrawn = Tool_args.Permission_denied, "The conversation or file access changed" in
  let result =
    let open Result.Syntax in
    let* () = if bound () then Ok () else Error withdrawn in
    let writer = standing () in
    let fields = coordinates @ ["writer", `String (Writer.writer_label writer); "file", metadata] in
    if not (may_read source identity ~standing:(Fun.const writer)) then
      if not (bound ()) then Error withdrawn
      else Ok (Tool.success_data (Tool_args.ok_assoc
        (fields @ ["reading", `Assoc [ "status", `String "metadata_only"
                                      ; "reason", `String "different_or_unverified_author" ]])))
    else
      (* The connector already checks its current installation and channel
         during transfer. Re-read account facts only when a Slack principal
         is part of the decision. Discord checks the admitted sender/room. *)
      let authorize_writer () = may_read source identity ~standing in
      let authorize () = bound () && authorize_writer () in
      let* file = download ~authorize_writer in
      let* () = if authorize () then Ok () else Error withdrawn in
      let* answer = content ~base_path ~keeper_name ~observe ~resolve ~fields file in
      if authorize () then Ok answer else Error withdrawn
  in
  match result with
  | Error failure -> fail failure
  | Ok answer ->
    let writers =
      match source with
      | Slack {sender} when sender <> identity -> [sender; identity]
      | Slack _ | Discord _ -> [identity]
    in
    Tool.with_read_writers writers answer
;;
