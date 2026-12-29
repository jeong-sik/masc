module Call = Keeper_surface_call
module Channel = Keeper_surface_channel
module Slack = Keeper_slack_inbound_files
module Discord = Keeper_discord_inbound_media
module Thread = Keeper_slack_thread_read
module Writer = Outside_text_writer

type location = Discord_message | Slack_message of { thread_ts : Slack_ts.t; message_ts : Slack_ts.t }
type selection =
  { location : location
  ; channel_id : string
  ; message_id : string
  ; file_id : string
  }

let request args =
  let open Result.Syntax in
  let* surface = Call.strict_string_opt "surface" args in
  let* required =
    let common = ["surface"; "mode"; "channel_id"; "message_id"; "file_id"] in
    match surface with
    | Some "slack" -> Ok ("thread_ts" :: common)
    | Some "discord" -> Ok common
    | Some _ | None -> Error "mode='file' requires surface='slack' or surface='discord'"
  in
  let* _ = Json_decode_fields.object_fields ~context:"mode='file'" ~required args in
  let id key =
    let* value = Call.strict_string_opt key args in
    match value with
    | Some s when s <> "" && String.trim s = s -> Ok s
    | Some _ | None -> Error (key ^ " must be a non-empty, unpadded ID")
  in
  let* channel_id = id "channel_id" in
  let* message_id = id "message_id" in
  let* file_id = id "file_id" in
  let* location =
    match surface with
    | Some "slack" ->
      let timestamp key value =
        Slack_ts.of_string value |> Result.map_error (fun _ -> key ^ " must be a Slack message ts")
      in
      let* thread = id "thread_ts" in
      let* thread_ts = timestamp "thread_ts" thread in
      let* message_ts = timestamp "message_id" message_id in
      if not (Keeper_surface_post.valid_slack_channel_id channel_id)
      then Error "channel_id must be the Slack channel or DM ID"
      else if not (Slack_file_object.valid_id file_id)
      then Error "file_id must name one Slack upload"
      else if Slack_ts.compare message_ts thread_ts < 0
      then Error "The message cannot predate its thread"
      else Ok (Slack_message { thread_ts; message_ts })
    | Some _ | None ->
      let* _ = Call.discord_snowflake ~field:"channel_id" channel_id in
      let* _ = Call.discord_snowflake ~field:"message_id" message_id in
      let* _ = Call.discord_snowflake ~field:"file_id" file_id in
      Ok Discord_message
  in
  Ok { location; channel_id; message_id; file_id }
;;

let slack_failure failure =
  let code = match failure with
    | Slack.Deadline_exceeded -> Tool_args.Timeout
    | Login_page | Token_unavailable _ -> Auth_required
    | Download_failed _ | Details_unavailable _ -> External_service_unavailable
    | No_download_url | Invalid_file | Unreadable_format | Stored_format_conflict | Encrypted_document
    | No_preview_image | Over_message_budget _ | Size_mismatch -> Precondition_failed
    | Same_bytes_as _ | Not_stored _ | Not_a_slack_turn -> Internal_error
  in
  code, Slack.reason failure
;;

let discord_failure failure =
  let code = match failure with
    | Discord.Binding_changed -> Tool_args.Permission_denied
    | Discord_unconfigured -> Auth_required
    | Original_unavailable | Download_failed -> External_service_unavailable
    | Original_mismatch | Attachment_missing -> Not_found
    | Invalid_attachment | Unsupported_format | Stored_format_conflict | Byte_budget_exceeded -> Precondition_failed
    | Duplicate_file _ | Store_unavailable -> Internal_error
    | Deadline_exceeded -> Timeout
  in
  code, Discord.reason failure
;;

let coordinates { location; channel_id; message_id; file_id } =
  [ "mode", `String (Keeper_surface_read_mode.surface_read_mode_label Message_file)
  ; "channel_id", `String channel_id; "message_id", `String message_id; "file_id", `String file_id ]
  @ match location with
    | Discord_message -> ["surface", `String "discord"]
    | Slack_message { thread_ts; _ } ->
      ["surface", `String "slack"; "thread_ts", `String (Slack_ts.to_string thread_ts)]
;;

let with_slack_file_details ~describe ~respond (file : Slack_file_object.t) =
  let details =
    match file.if_creator, file.if_access with
    | Some _, (None | Some Slack_file_object.Visible) -> Ok file
    | None, (None | Some (Visible | Check_file_info | Unknown_access _))
    | Some _, Some (Check_file_info | Unknown_access _) -> describe ()
  in
  match details with
  | Ok file -> respond file
  | Error error -> Keeper_surface_slack_read.slack_read_error ~what:"file" error
;;

let read ~config ~(meta : Keeper_meta_contract.keeper_meta) ~continuation_channel
      ~principal ~clock ({ location; channel_id; message_id; file_id } as selection) =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let observe media_store =
    let producer = Keeper_media_reading_producer.create ~config ~meta ~turn_sandbox_factory:None
        ~media_store ~declarations:(Runtime.media_reader_declarations ())
        ~gate_context:None ~continuation_channel () in
    Keeper_media_reading_producer.observe producer
  in
  let respond ~source ~bound ~identity ~metadata ~download =
    let standing () =
      let facts = Writer.read_facts (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name in
      Writer.writer facts principal identity
    in
    Keeper_surface_file_content.respond ~source ~base_path ~keeper_name ~observe
      ~resolve:(Keeper_media_reading.production_readers ~base_path
        ~account_request:(Runtime_account_access.keeper_tool_request ~keeper_name))
      ~standing ~bound ~identity ~coordinates:(coordinates selection) ~metadata ~download
  in
  match location with
  | Slack_message { thread_ts; message_ts } ->
    Keeper_surface_slack_read.with_slack_read ~keeper:keeper_name ~continuation_channel
      ~what:"file" @@ fun ~token ~authorize ->
    (match Channel.slack_reaction_channel ~meta ?continuation_channel (Some channel_id) with
     | Error error -> Channel.channel_selection_failure error
     | Ok channel_id ->
       match Slack_rest_client.thread_message_at ~clock ~token ~authorize ~channel_id ~ts:message_id () with
       | Error error -> Keeper_surface_slack_read.slack_read_error ~what:"file" error
       | Ok page ->
         match Thread.file_on_message ~thread_ts ~message_ts ~file_id page with
         | Error Message_not_in_thread ->
           Call.discord_tool_error ~code:Tool_args.Not_found "No such message in that Slack thread"
         | Error File_not_on_message ->
           Call.discord_tool_error ~code:Tool_args.Not_found "No such upload on that Slack message"
         | Ok (_, listed_file) ->
           let describe () =
             Slack_rest_client.files_info ~clock ~token ~authorize ~file_id ()
           in
           with_slack_file_details listed_file ~describe ~respond:(fun file ->
             let identity = Keeper_surface_slack_read.file_writer ~base_dir:base_path
                 ~token ~authorize file in
             let download ~authorize_writer =
               let permitted () = authorize () && authorize_writer () in
               match file.if_creator with
               | None -> Error (Tool_args.Permission_denied, "The Slack file has no verified creator")
               | Some (created_by, _) ->
                 Slack.read_file ~base_path ~clock ~keeper_name ~token ~authorize:permitted ~created_by file
                 |> Result.map_error slack_failure
             in
             respond ~source:Slack ~bound:authorize ~identity ~metadata:(Thread.file_json file) ~download))
  | Discord_message ->
    match Channel.discord_read ~base_path ~meta ~continuation_channel ~requested:(Some channel_id),
          Call.discord_token () with
    | Error error, _ -> Channel.channel_selection_failure error
    | Ok _, Error detail -> Call.discord_tool_error ~code:Tool_args.Auth_required detail
    | Ok target, Ok token ->
      let channel_id = Discord_rest_client.snowflake_to_string target.channel_id in
      let authorize = target.authorize ~token in
      let is_bound () = Result.is_ok (authorize ()) in
      let result =
        match Discord.inspect ~base_path ~clock ~keeper_name ~token ~is_bound
                ~channel_id ~message_id ~file_id with
        | Error failure ->
          let code, detail = discord_failure failure in
          Call.discord_tool_error ~code detail
        | Ok upload ->
          respond ~source:(Discord {channel_id; route = continuation_channel})
            ~bound:is_bound ~identity:upload.identity ~metadata:upload.metadata
            ~download:(fun ~authorize_writer ->
              upload.read ~authorize:authorize_writer |> Result.map_error discord_failure)
      in
      match Discord_rest_client.if_authorized ~authorize (fun () -> Ok result) with
      | Ok answer -> answer
      | Error error -> Call.discord_rest_error error
;;

let handle ~config ~meta ~continuation_channel ~principal ~args =
  match request args with
  | Error detail -> Call.discord_tool_error ~code:Tool_args.Validation_error detail
  | Ok selection ->
    match Eio_context.get_clock_opt () with
    | None -> Call.discord_tool_error ~code:Tool_args.Internal_error "File read clock unavailable"
    | Some clock -> read ~config ~meta ~continuation_channel ~principal ~clock selection
;;
