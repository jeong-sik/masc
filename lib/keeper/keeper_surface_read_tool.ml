open Keeper_meta_contract
open Keeper_surface_read_mode

(* A [surface] that is no string is left to the Discord read, which refuses it. *)
let asks_slack args =
  match Keeper_surface_call.strict_string_opt "surface" args with
  | Ok surface -> Keeper_surface_slack_read.names_slack surface
  | Error _ -> false
;;

(* Local history can already contain messages from the next installation.
   A Slack turn keeps its original registration even for this offline read.
   Other sources can consult their own history while the connector is down. *)
let with_local_read ~keeper ~continuation_channel ~args read =
  match continuation_channel with
  | Some (Keeper_continuation_channel.Slack _) ->
    if asks_slack args then
      Keeper_surface_slack_read.with_slack_read ~keeper ~continuation_channel ~what:"history"
        (fun ~token:_ ~authorize:_ -> read ())
    else read ()
  | None
  | Some (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
    read ()
;;

let handle_surface_read_with_outcome ~config ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
  match
    Keeper_surface_call.discord_validate_unique_object ~context:"keeper_surface_read arguments" args
  with
  | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
  | Ok () ->
    (match surface_read_mode_of_args args with
     | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
     | Ok Message_file ->
       Keeper_surface_file_read.handle ~config ~meta ~continuation_channel ~principal ~args
     | Ok _ when Option.is_some (Json_util.assoc_member_opt "video_poster" args) ->
       Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error
         "video_poster is available only in mode='file'"
     | Ok Emojis when asks_slack args -> Keeper_surface_slack_read.handle_slack_emoji_read ~meta ~continuation_channel ~args
     | Ok Messages when asks_slack args ->
       Keeper_surface_slack_read.handle_slack_channel_read ~base_dir:config.Workspace.base_path ~meta ~continuation_channel ~principal ~args
     | Ok
         (( Discord_channel | Messages | Discord_members | Discord_member
          | Emojis | Discord_roles | Discord_channels ) as mode) ->
       Keeper_surface_discord_read.handle_discord_surface_read
         ~base_path:config.Workspace.base_path ~continuation_channel ~meta ~args ~mode
     | Ok Slack_templates when asks_slack args ->
       Keeper_tool_execution.success
         (Yojson.Safe.to_string (Tool_args.ok_assoc (Keeper_slack_template_read.result_fields ())))
       |> Keeper_tool_execution.with_read_writers []
     | Ok Slack_templates ->
       Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error
         "mode='templates' requires surface='slack'"
     | Ok Slack_thread ->
       Keeper_surface_slack_read.handle_slack_thread_read ~base_dir:config.Workspace.base_path ~meta ~continuation_channel ~principal ~args
     | Ok Local_lane ->
       with_local_read ~keeper:meta.name ~continuation_channel ~args @@ fun () ->
       let cursor =
         if Option.is_some (Json_util.assoc_member_opt "before" args) then
           Error "local history uses cursor from the previous response, not before"
         else
           match Keeper_surface_call.strict_string_opt "cursor" args with
           | Error _ as error -> error
           | Ok None -> Ok None
           | Ok (Some encoded) ->
             Keeper_chat_history_page.cursor_of_string encoded
             |> Result.map Option.some
             |> Result.map_error Keeper_chat_history_page.error_to_string
       in
       (match cursor with
       | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
       | Ok cursor ->
         let surface = Safe_ops.json_string ~default:"" "surface" args in
         let limit =
           Safe_ops.json_int ~default:Keeper_surface_read.default_limit "limit" args
           |> Keeper_surface_read.normalize_limit
         in
         let replay =
           if String.equal (String.trim surface) "discord" then
             Keeper_discord_passive_inbox.replay
               ~base_path:config.Workspace.base_path ~keeper_name:meta.name ~scope:All
           else Ok ()
         in
         match
           Keeper_chat_store.load_placed_page_result
             ~base_dir:config.Workspace.base_path
             ~keeper_name:meta.name
             ?cursor
             ~max_total:limit
             ()
         with
         | Error error ->
           let code = match error with
             | Keeper_chat_history_page.Invalid_cursor _ -> Tool_args.Validation_error
             | Stale_cursor -> Tool_args.Precondition_failed
             | Invalid_row _ | Row_exceeds_window | Io_error _ -> Tool_args.Internal_error
           in
           Keeper_surface_call.discord_tool_error ~code (Keeper_chat_history_page.error_to_string error)
         | Ok (placed, next_cursor) ->
           let page =
             { Keeper_chat_store.history_messages = List.map snd placed; next_cursor }
           in
           (* Task-1596: hand the read the same binding knowledge post gets,
              so an unbound connector label or a label matching no lane is
              refused with an error instead of a silent zero-row page. A
              binding-store lookup failure degrades to the unverified
              projection — reads stay available, and only *provable* wrong
              labels are refused (writes still fail hard on lookup errors). *)
           let bindings =
             match
               Channel_gate_discord_state.bound_targets_result
                 ~keeper_name:meta.name
             with
             | Error _ -> None
             | Ok { Channel_gate_discord_state.channels = bound_discord_channels
                  ; servers = bound_discord_servers } ->
               Some
                 { Keeper_surface_read.slack =
                     Channel_gate_slack_state.of_keeper ~keeper_name:meta.name;
                   discord = bound_discord_channels;
                   discord_servers = bound_discord_servers }
           in
           let facts =
             Outside_text_writer.read_facts
               (Runtime_account_access.keeper_access_environment ())
               ~keeper:meta.name
           in
           (match
              Keeper_surface_read.respond ?bindings
                ?passive_replay_error:(match replay with Ok () -> None | Error detail -> Some detail)
                ~writer:(Keeper_surface_read.row_writer ~facts ~principal)
                ~surface ~cursor page
            with
            | Ok body ->
              (* A failed replay's text may quote the inbox row it could not
                 read. *)
              let replay_writers =
                match replay with
                | Ok () -> []
                | Error (_ : string) -> [ Outside_text_laws.Unknown_writer ]
              in
              (* A row this Keeper left before a clear can hold what others
                 wrote in the conversation that ended. *)
              (match
                 Keeper_session_record.enter_read_back
                   (Keeper_session_record.place
                      ~base_path:config.Workspace.base_path
                      ~keeper_name:meta.name)
                   ~trace_id:meta.runtime.trace_id
                   (Keeper_surface_read.own_rows ~keeper_name:meta.name ~surface placed)
               with
               | Ok () ->
                 Keeper_tool_execution.success body
                 |> Keeper_tool_execution.with_read_writers
                      (Keeper_surface_read.lane_writers ~surface page @ replay_writers)
               | Error detail ->
                 Keeper_surface_call.discord_tool_error ~code:Tool_args.Internal_error
                   ("the rows are withheld: the session record could not take the writers of \
                     the conversation they are from. " ^ detail))
            | Error refusal ->
              Keeper_tool_execution.failure
                ~class_:Tool_result.Policy_rejection
                (Keeper_tool_shared_runtime.error_json refusal))))
;;
