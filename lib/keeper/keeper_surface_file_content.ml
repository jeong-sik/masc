module History = Agent_core.History
module Media = Keeper_media_reading
module Tool = Keeper_tool_execution
module Writer = Outside_text_writer

type source =
  | Slack of { sender : Outside_text_writer.identity }
  | Discord of { channel_id : string; route : Keeper_continuation_channel.t option }

type presentation =
  | As_uploaded
  | Video_poster of (Attachment_store.t -> meta:Attachment_store.meta -> raw_bytes:string ->
      (string * string, Attachment_store.derivative_error) result)

let video_poster store ~meta ~raw_bytes =
  let blocking : Attachment_store.blocking_runner =
    { run_blocking = (fun f -> Systhread_host.run ~label:__FUNCTION__ f) } in
  try Attachment_store.get_video_poster ~blocking store ~meta ~raw_bytes with
  | Sys_error _ | Unix.Unix_error _ ->
    Error (Attachment_store.Transform_failed "Video poster storage unavailable")
;;

let presentation_of_fields fields =
  match List.assoc_opt "video_poster" fields with
  | None | Some (`Bool false) -> Ok As_uploaded
  | Some (`Bool true) -> Ok (Video_poster video_poster)
  | Some _ -> Error "video_poster must be a boolean"
;;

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

let content ~presentation ~base_path ~keeper_name ~observe ~resolve ~fields (file : Keeper_chat_store.attachment) =
  let open Result.Syntax in
  let store = Attachment_store.create ~base_path in
  let invalid = Tool_args.Precondition_failed, "The attachment is no longer readable" in
  let* sha256 = Attachment_store.parse_id file.id |> Result.map_error (fun _ -> invalid) in
  let* meta = Keeper_chat_attachment.verified_meta ~store ~keeper:keeper_name ~sha256 file
    |> Result.map_error (fun _ -> invalid) in
  let file = Keeper_chat_attachment.of_meta ~name:(Some file.name) meta in
  let* source = History.stored ~sha256 ~bytes:file.size |> Result.map_error (fun _ -> invalid) in
  let media_store = single_file store source in
  let descriptor = Keeper_chat_attachment.visible_fields ~include_handle:true file in
  let data reading = fields @ ["attachment", `Assoc descriptor; "reading", reading] in
  let unavailable message body =
    let code = Tool_args.Precondition_failed in
    let error = Tool_args.error_assoc
      (("error_code", `String (Tool_args.error_code_to_string code)) ::
       ("message", `String message) :: body) in
    Ok (Tool.failure_data ~class_:(Tool_args.failure_class_of_error_code code)
          ~message:(Yojson.Safe.to_string error) error)
  in
  let extracted kind =
    (* An ordinary read cannot start a separate declared reader on the
       lane's behalf. Observe its retained evidence before any built-in. *)
    let projector = Media.projector ~media_store ~keeper_name ~resolve
        ~source_reader:(observe media_store) () in
    let outcome = Media.read_stored projector ~kind ~media_type:file.mime_type source in
    let body = data (Media.outcome_to_json outcome) in
    match outcome with
    | Media.Read _ | Pending _ -> Ok (Tool.success_data (Tool_args.ok_assoc body))
    | Unavailable reason -> unavailable (Media.failure_to_string reason) body
  in
  let image_result ~reading image =
    let text = Yojson.Safe.to_string (Tool_args.ok_assoc (data reading)) in
    let block = Llm_provider.Types.image_block
        ~media_type:(Image_format.wire_mime image.Keeper_vision_tool.format)
        ~source:(Llm_provider.Types.Base64 (Base64.encode_exn image.bytes)) in
    Ok (Tool.success_with_blocks ~content_blocks:(Some [Llm_provider.Types.Text text; block]) text)
  in
  let raw () = media_store.get source |> Result.map_error (fun _ -> invalid) in
  match presentation, file.att_type with
  | As_uploaded, Document -> extracted Media.Document
  | As_uploaded, Audio -> extracted Media.Audio
  | As_uploaded, Video ->
    Ok (Tool.success_data (Tool_args.ok_assoc
      (data (`Assoc [ "status", `String "reference_only"
                    ; "reason", `String "video_playback_unavailable" ]))))
  | As_uploaded, Image ->
    let* bytes = raw () in
    let* image = Keeper_vision_tool.readable_image bytes
      |> Result.map_error (fun refusal ->
           Tool_args.Precondition_failed, Keeper_vision_tool.image_refusal_to_string refusal) in
    image_result ~reading:(`Assoc ["status", `String "image"]) image
  | Video_poster _, (Document | Image | Audio) ->
    Error (Tool_args.Validation_error, "video_poster requires a video upload")
  | Video_poster extract, Video ->
    (* Reading and hashing the stored video may occupy a domain for a
       large upload. The renderer itself runs on the requesting fiber. *)
    let* raw_bytes = Systhread_host.run ~label:__FUNCTION__ raw in
    let no_frame reason =
      (* A converter error may contain a private path or stderr. Keep
         diagnostics on the host and give the caller the stable reason. *)
      Log.Keeper.warn ~keeper_name "video poster unavailable: %s"
        (Keeper_request_failure.sanitize_person_text reason);
      unavailable "A first frame could not be read from this video"
        (data (`Assoc ["status", `String "unavailable"; "reason", `String "video_poster_unavailable"]))
    in
    match extract store ~meta ~raw_bytes with
    | Error error -> no_frame (Attachment_store.derivative_error_to_string error)
    | Ok (mime, bytes) ->
      match Keeper_vision_tool.readable_image bytes with
      | Ok image when String.equal mime (Image_format.wire_mime image.format)
                      && String.equal mime "image/png" ->
        image_result ~reading:(`Assoc ["status", `String "poster"; "frame", `String "first"]) image
      | Ok _ -> no_frame "poster output was not a PNG of the declared type"
      | Error error -> no_frame (Keeper_vision_tool.image_refusal_to_string error)
;;

let respond ~presentation ~source ~base_path ~keeper_name ~observe ~resolve ~standing ~bound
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
      let* answer = content ~presentation ~base_path ~keeper_name ~observe ~resolve ~fields file in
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
