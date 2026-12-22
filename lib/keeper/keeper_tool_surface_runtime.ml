open Keeper_meta_contract

module String_set = Set.Make (String)

type connector_post_replay = Keeper_connector_post_replay.connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; document : Discord_document.t option
      ; files : Keeper_surface_post.discord_files
      ; approved : Keeper_post_uploads.t
      ; reply_to_message_id : string option
      }
  | Replay_discord_ask_post of
      { input : Yojson.Safe.t
      ; ask_id : string
      ; channel_id : string
      ; content : string
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; ask_id : string option
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      ; approved : Keeper_post_uploads.t
      }

include
  (Keeper_connector_post_replay :
    module type of Keeper_connector_post_replay
      with type connector_post_replay := connector_post_replay)

module type GATE = sig
  val with_external_gate_execution :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    operation:string ->
    input:Yojson.Safe.t ->
    call_summary:string option ->
    (Keeper_gate.authorization_source -> Keeper_tool_execution.t) ->
    Keeper_tool_execution.t
end

module Make (Gate : GATE) = struct
  let with_external_gate_execution = Gate.with_external_gate_execution

  type surface_read_mode =
    | Local_lane
    | Discord_channel
    | Messages  (* a Discord channel's or a Slack channel's, by [surface] *)
    | Discord_members
    | Discord_member
    | Emojis  (* a Discord server's or the Slack workspace's, by [surface] *)
    | Discord_roles
    | Discord_channels
    | Slack_thread

  let surface_read_mode_of_args args =
    let raw_mode =
      match args with
      | `Assoc fields ->
        (match List.assoc_opt "mode" fields with
         | None -> Ok None
         | Some (`String value) -> Ok (Some value)
         | Some _ -> Error "mode must be a string")
      | _ -> Error "tool arguments must be a JSON object"
    in
    match raw_mode with
    | Error message -> Error message
    | Ok None -> Ok Local_lane
    | Ok (Some raw) ->
      (match raw with
       | "local" -> Ok Local_lane
       | "channel" -> Ok Discord_channel
       | "messages" -> Ok Messages
       | "members" -> Ok Discord_members
       | "member" -> Ok Discord_member
       | "emojis" -> Ok Emojis
       | "roles" -> Ok Discord_roles
       | "channels" -> Ok Discord_channels
       | "thread" -> Ok Slack_thread
       | other ->
         Error
           (Printf.sprintf
              "mode %S is invalid; expected local, channel, messages, members, member, \
               emojis, roles, channels, or thread"
              other))
  ;;

  let strict_string_opt key args =
    match args with
    | `Assoc fields ->
      (match List.assoc_opt key fields with
       | None -> Ok None
       | Some (`String value) -> Ok (Some value)
       | Some _ -> Error (Printf.sprintf "%s must be a string" key))
    | _ -> Error "tool arguments must be a JSON object"
  ;;

  let strict_int_opt key args =
    match args with
    | `Assoc fields ->
      (match List.assoc_opt key fields with
       | None -> Ok None
       | Some (`Int value) -> Ok (Some value)
       | Some _ -> Error (Printf.sprintf "%s must be an integer" key))
    | _ -> Error "tool arguments must be a JSON object"
  ;;

  let discord_tool_error ~code message =
    Keeper_tool_execution.failure
      ~class_:(Tool_args.failure_class_of_error_code code)
      (Tool_args.error_response_typed ~code message)
  ;;

  let discord_rest_error (error : Discord_rest_client.error) =
    let code =
      match error with
      | Request_refused _ -> Tool_args.Validation_error
      | Delivery_withdrawn -> Tool_args.Permission_denied
      | Delivery_unverified -> Tool_args.Internal_error
      | Network _ -> Tool_args.External_service_unavailable
      | Rate_limited _ -> Tool_args.Rate_limited
      | Http_status { code = status; _ }
      | Discord_api { http_status = status; _ } ->
        (match status with
         | 400 -> Tool_args.Validation_error
         | 401 -> Tool_args.Auth_required
         | 403 -> Tool_args.Permission_denied
         | 404 -> Tool_args.Not_found
         | 409 -> Tool_args.Conflict
         | 408 | 504 -> Tool_args.Timeout
         | 429 -> Tool_args.Rate_limited
         | status when status >= 500 && status <= 599 ->
           Tool_args.External_service_unavailable
         | _ -> Tool_args.Internal_error)
      | Other _ -> Tool_args.Internal_error
    in
    discord_tool_error
      ~code
      (Format.asprintf "Discord read failed: %a" Discord_rest_client.pp_error error)
  ;;

  type channel_selection_error =
    | Invalid_channel_request of string
    | Binding_lookup_failed of string
    | No_channel_binding of string

  let channel_selection_cause = function
    | Invalid_channel_request message -> Tool_args.Validation_error, message
    | Binding_lookup_failed message -> Tool_args.Internal_error, message
    | No_channel_binding message -> Tool_args.Precondition_failed, message
  ;;

  let channel_selection_failure error =
    let code, message = channel_selection_cause error in
    discord_tool_error ~code message
  ;;

  (* For a write: the same refusal, marked as made before any effect. *)
  let channel_selection_refusal error =
    let code, message = channel_selection_cause error in
    Keeper_tool_execution.failure
      ~class_:(Tool_args.failure_class_of_error_code code)
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Tool_args.error_response_typed ~code message)
  ;;

  let discord_binding_failure detail =
    Log.Keeper.warn "Discord binding lookup: %s"
      (Channel_gate_discord_state.binding_lookup_error_to_string detail);
    "the Discord channel binding could not be verified"
  ;;

  (* A thread is allowed when its parent is bound, whether the gateway has
     registered the thread or [conversation] says (thread, parent). A channel
     of a bound server is allowed once Discord has named its guild. *)
  let discord_bound_channel_of ?conversation ~(meta : keeper_meta) requested =
    match
      Channel_gate_discord_state.bound_targets_result ~keeper_name:meta.name
    with
    | Error detail ->
      Error
        (Binding_lookup_failed
           (discord_binding_failure detail))
    | Ok { Channel_gate_discord_state.channels = bound_channels; servers } ->
      let in_server channel_id =
        Channel_gate_discord_state.server_covers ~servers ~channel_id
      in
      let bound parent = List.mem parent bound_channels || in_server parent in
      let allowed channel_id =
        bound channel_id
        || (match Channel_gate_discord_state.parent_channel_of_thread ~channel_id with
            | Some parent -> bound parent
            | None -> false)
        ||
        match conversation with
        | Some (thread_id, parent) -> String.equal thread_id channel_id && bound parent
        | None -> false
      in
      (match requested with
       | Some channel_id when channel_id <> "" ->
         if allowed channel_id then Ok channel_id
         else
           Error
             (Invalid_channel_request
                (Printf.sprintf
                   "channel_id %S is not bound to keeper %s"
                   channel_id meta.name))
       | Some _ -> Error (Invalid_channel_request "channel_id must not be empty")
       | None ->
         (match bound_channels, servers with
          | [ channel_id ], [] -> Ok channel_id
          | [], [] -> Error (No_channel_binding "this keeper has no bound Discord channel")
          | [], _ :: _ ->
            Error
              (Invalid_channel_request
                 "this keeper is bound to a Discord server, which names no \
                  default channel; channel_id is required")
          | channels, _ ->
            Error
              (Invalid_channel_request
                 (Printf.sprintf
                    "channel_id is required; this keeper has %d bound Discord channels: %s"
                    (List.length channels)
                    (String.concat ", " channels)))))
  ;;

  let discord_bound_channel ~meta ~args =
    match strict_string_opt "channel_id" args with
    | Error message -> Error (Invalid_channel_request message)
    | Ok requested -> discord_bound_channel_of ~meta requested
  ;;

  let discord_token () =
    match Env_config_discord.bot_token_opt () with
    | Some token -> Ok token
    | None -> Error "DISCORD_BOT_TOKEN is unset or empty"
  ;;

  let discord_snowflake ~field value =
    match Discord_rest_client.snowflake_of_string value with
    | Ok value -> Ok value
    | Error message -> Error (Printf.sprintf "%s: %s" field message)

  let discord_optional_snowflake ~field = function
    | None -> Ok None
    | Some value ->
      (match discord_snowflake ~field value with
       | Ok value -> Ok (Some value)
       | Error message -> Error message)

  let discord_validate_unique_fields ~context fields =
    let rec loop seen = function
      | [] -> Ok ()
      | (key, _) :: rest ->
        if String_set.mem key seen then
          Error (Printf.sprintf "%s contains duplicate field %S" context key)
        else loop (String_set.add key seen) rest
    in
    loop String_set.empty fields

  let discord_validate_unique_object ~context = function
    | `Assoc fields -> discord_validate_unique_fields ~context fields
    | _ -> Error (Printf.sprintf "%s is not an object" context)
  ;;

  let discord_object_field_string key = function
    | `Assoc fields ->
      (match
         discord_validate_unique_fields ~context:"Discord response object" fields
       with
       | Error message -> Error message
       | Ok () ->
         (match List.assoc_opt key fields with
          | Some (`String value) when value <> "" -> Ok value
          | Some `Null | None ->
            Error (Printf.sprintf "Discord response has no %s" key)
          | Some _ ->
            Error (Printf.sprintf "Discord response field %s is not a string" key)))
    | _ -> Error "Discord channel response is not an object"
  ;;

  let discord_required_snowflake_field ~field key = function
    | `Assoc fields ->
      (match
         discord_validate_unique_fields ~context:"Discord response object" fields
       with
       | Error message -> Error message
       | Ok () ->
         (match List.assoc_opt key fields with
          | Some (`String value) -> discord_snowflake ~field value
          | Some _ ->
            Error (Printf.sprintf "Discord response field %s is not a string" key)
          | None -> Error (Printf.sprintf "Discord response has no %s" key)))
    | _ -> Error "Discord response item is not an object"

  let discord_channel_guild_id json =
    match discord_required_snowflake_field ~field:"id" "id" json with
    | Error message -> Error ("Discord channel response: " ^ message)
    | Ok _ -> discord_object_field_string "guild_id" json

  let discord_member_user_id json =
    match json with
    | `Assoc fields ->
      (match
         discord_validate_unique_fields ~context:"Discord member object" fields
       with
       | Error message -> Error message
       | Ok () ->
         (match List.assoc_opt "user" fields with
          | Some (`Assoc user_fields) ->
            (match
               discord_validate_unique_fields
                 ~context:"Discord member user object" user_fields
             with
             | Error message -> Error message
             | Ok () ->
               (match List.assoc_opt "id" user_fields with
                | Some (`String value) -> discord_snowflake ~field:"user.id" value
                | Some _ -> Error "Discord member user.id is not a string"
                | None -> Error "Discord member user has no id"))
          | Some _ -> Error "Discord member user is not an object"
          | None -> Error "Discord member has no user"))
    | _ -> Error "Discord member response item is not an object"

  let discord_require_items ~kind validate = function
    | `List items ->
      let rec loop index = function
        | [] -> Ok ()
        | item :: rest ->
          (match validate item with
           | Ok _ -> loop (index + 1) rest
           | Error message ->
             Error (Printf.sprintf "Discord %s item %d: %s" kind index message))
      in
      loop 0 items
    | _ -> Error (Printf.sprintf "Discord %s response is not an array" kind)

  let discord_require_shape mode json =
    match mode with
    | Discord_channel ->
      (match json with
       | `Assoc _ ->
         (match discord_required_snowflake_field ~field:"id" "id" json with
          | Ok _ -> Ok ()
          | Error message -> Error ("Discord channel response: " ^ message))
       | _ -> Error "Discord channel response is not an object")
    | Discord_member ->
      (match json with
       | `Assoc _ ->
         (match discord_member_user_id json with
          | Ok _ -> Ok ()
          | Error message -> Error ("Discord member response: " ^ message))
       | _ -> Error "Discord member response is not an object")
    | Messages ->
      discord_require_items ~kind:"message"
        (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
        json
    | Discord_members ->
      discord_require_items ~kind:"member" discord_member_user_id json
    | Emojis ->
      discord_require_items ~kind:"emoji"
        (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
        json
    | Discord_roles ->
      discord_require_items ~kind:"role"
        (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
        json
    | Discord_channels ->
      discord_require_items ~kind:"channel"
        (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
        json
    | Local_lane | Slack_thread -> Ok ()
  ;;

  (* The server lists carry far more than a name for an id (a channel's
     permission overwrites, a role's permission bits). The Keeper reads these
     lists to join ids and names, so only those fields are returned. *)
  let discord_catalog_view mode (json : Yojson.Safe.t) =
    let keep names = function
      | `Assoc fields ->
        `Assoc (List.filter (fun (name, _) -> List.mem name names) fields)
      | other -> other
    in
    let project names =
      match json with
      | `List items -> `List (List.map (keep names) items)
      | other -> other
    in
    match mode with
    | Emojis -> project [ "id"; "name"; "animated"; "available" ]
    | Discord_roles -> project [ "id"; "name"; "mentionable"; "managed" ]
    | Discord_channels -> project [ "id"; "name"; "type"; "parent_id" ]
    | Local_lane | Discord_channel | Messages | Discord_members | Discord_member
    | Slack_thread ->
      json
  ;;

  let surface_read_mode_label = function
    | Local_lane -> "local"
    | Discord_channel -> "channel"
    | Messages -> "messages"
    | Discord_members -> "members"
    | Discord_member -> "member"
    | Emojis -> "emojis"
    | Discord_roles -> "roles"
    | Discord_channels -> "channels"
    | Slack_thread -> "thread"
  ;;

  let discord_result_count (data : Yojson.Safe.t) =
    match data with
    | `List values -> Some (List.length values)
    | `Assoc _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ -> None
  ;;

  let discord_success ~mode ~resource ~(channel_id : Discord_rest_client.snowflake)
      ?guild_id
      (data : Yojson.Safe.t) =
    let fields : (string * Yojson.Safe.t) list =
      [ "mode", `String (surface_read_mode_label mode)
      ; "resource", `String resource
      ; "scope", `String "bound_channel"
      ; "channel_id", `String (Discord_rest_client.snowflake_to_string channel_id)
      ; "data", data
      ]
      @ match guild_id with
        | Some id ->
          [ "guild_id", `String (Discord_rest_client.snowflake_to_string id) ]
        | None -> []
      @ match discord_result_count data with
        | Some count -> [ "data_count", `Int count ]
        | None -> []
    in
    Keeper_tool_execution.success (Yojson.Safe.to_string (Tool_args.ok_assoc fields))
  ;;

  let handle_discord_surface_read ~meta ~args ~mode =
    match strict_string_opt "surface" args with
    | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
    | Ok (Some "discord") ->
      (match discord_bound_channel ~meta ~args, discord_token () with
       | Error message, _ ->
         channel_selection_failure message
       | _, Error message -> discord_tool_error ~code:Tool_args.Auth_required message
       | Ok raw_channel_id, Ok token ->
         (match discord_snowflake ~field:"channel_id" raw_channel_id with
          | Error message ->
            discord_tool_error ~code:Tool_args.Validation_error message
          | Ok channel_id ->
            let clock = Eio_context.get_clock_opt () in
            let rest ?guild_id call resource =
              match call () with
              | Error error ->
                Log.Keeper.warn
                  ~keeper_name:meta.name
                  "discord_surface_read failed mode=%s resource=%s channel=%s: %s"
                  (surface_read_mode_label mode)
                  resource
                  (Discord_rest_client.snowflake_to_string channel_id)
                  (Format.asprintf "%a" Discord_rest_client.pp_error error);
                discord_rest_error error
              | Ok data ->
                (match discord_require_shape mode data with
                 | Error message ->
                   Log.Keeper.warn
                     ~keeper_name:meta.name
                     "discord_surface_read invalid response mode=%s resource=%s channel=%s: %s"
                     (surface_read_mode_label mode)
                     resource
                     (Discord_rest_client.snowflake_to_string channel_id)
                     message;
                   discord_tool_error ~code:Tool_args.Internal_error message
                 | Ok () ->
                   Log.Keeper.info
                     ~keeper_name:meta.name
                     "discord_surface_read mode=%s resource=%s channel=%s guild=%s count=%s"
                     (surface_read_mode_label mode)
                     resource
                     (Discord_rest_client.snowflake_to_string channel_id)
                     (match guild_id with
                      | Some value -> Discord_rest_client.snowflake_to_string value
                      | None -> "-")
                     (match discord_result_count data with
                      | Some count -> string_of_int count
                      | None -> "-");
                   discord_success ~mode ~resource ~channel_id ?guild_id
                     (discord_catalog_view mode data))
            in
            match mode with
            | Local_lane | Slack_thread ->
              discord_tool_error ~code:Tool_args.Internal_error
                "invalid Discord read mode"
            | Discord_channel ->
              rest
                (fun () ->
                   Discord_rest_client.get_channel ?clock ~token ~channel_id ())
                "channel"
            | Messages ->
              (match
                 strict_int_opt "limit" args,
                 strict_string_opt "discord_before" args,
                 strict_string_opt "discord_after" args
               with
               | Error message, _, _
               | _, Error message, _
               | _, _, Error message ->
                 discord_tool_error ~code:Tool_args.Validation_error message
               | Ok limit, Ok before_raw, Ok after_raw ->
                 if Option.is_some before_raw && Option.is_some after_raw then
                   discord_tool_error
                     ~code:Tool_args.Validation_error
                     "discord_before and discord_after are mutually exclusive"
                 else
                   (match
                      discord_optional_snowflake ~field:"discord_before" before_raw,
                      discord_optional_snowflake ~field:"discord_after" after_raw
                    with
                    | Error message, _ | _, Error message ->
                      discord_tool_error ~code:Tool_args.Validation_error message
                    | Ok before, Ok after ->
                      let limit =
                        match limit with
                        | Some value -> value
                        | None -> Keeper_surface_read.default_limit
                      in
                      if limit < 1 || limit > 100 then
                        discord_tool_error
                          ~code:Tool_args.Validation_error
                          "limit for Discord messages must be between 1 and 100"
                      else
                        rest
                          (fun () ->
                             Discord_rest_client.get_channel_messages
                               ?clock ~token ~channel_id ~limit ?before ?after ())
                          "messages"))
            | Discord_members | Discord_member | Emojis | Discord_roles
            | Discord_channels ->
              (match
                 Discord_rest_client.get_channel ?clock ~token ~channel_id ()
               with
               | Error error ->
                 Log.Keeper.warn
                   ~keeper_name:meta.name
                   "discord_surface_read failed mode=%s resource=channel channel=%s: %s"
                   (surface_read_mode_label mode)
                   (Discord_rest_client.snowflake_to_string channel_id)
                   (Format.asprintf "%a" Discord_rest_client.pp_error error);
                 discord_rest_error error
               | Ok channel ->
                 (match discord_channel_guild_id channel with
                  | Error message ->
                    discord_tool_error ~code:Tool_args.Not_found message
                  | Ok raw_guild_id ->
                    (match discord_snowflake ~field:"guild_id" raw_guild_id with
                     | Error message ->
                       discord_tool_error ~code:Tool_args.Internal_error message
                     | Ok guild_id ->
                       match mode with
                       | Discord_members ->
                         (match
                            strict_string_opt "query" args,
                            strict_int_opt "limit" args,
                            strict_string_opt "discord_after" args
                          with
                          | Error message, _, _
                          | _, Error message, _
                          | _, _, Error message ->
                            discord_tool_error ~code:Tool_args.Validation_error message
                          | Ok query, Ok limit, Ok after_raw ->
                            let searching =
                              match query with
                              | Some value -> value <> ""
                              | None -> false
                            in
                            if searching && Option.is_some after_raw then
                              discord_tool_error
                                ~code:Tool_args.Validation_error
                                "discord_after cannot be combined with a member search query"
                            else
                              (match
                                 discord_optional_snowflake
                                   ~field:"discord_after" after_raw
                               with
                               | Error message ->
                                 discord_tool_error
                                   ~code:Tool_args.Validation_error message
                               | Ok after ->
                                 let limit =
                                   match limit with
                                   | Some value -> value
                                   | None -> Keeper_surface_read.default_limit
                                 in
                                 if limit < 1 || limit > 1000 then
                                   discord_tool_error
                                     ~code:Tool_args.Validation_error
                                     "limit for Discord members must be between 1 and 1000"
                                 else
                                   rest
                                     (fun () ->
                                        Discord_rest_client.get_guild_members
                                          ?clock ~token ~guild_id ?query ~limit
                                          ?after ())
                                     ~guild_id
                                     "members"))
                       | Discord_member ->
                         (match strict_string_opt "user_id" args with
                          | Error message ->
                            discord_tool_error
                              ~code:Tool_args.Validation_error message
                          | Ok None | Ok (Some "") ->
                            discord_tool_error
                              ~code:Tool_args.Validation_error
                              "user_id is required for mode='member'"
                          | Ok (Some user_id) ->
                            (match discord_snowflake ~field:"user_id" user_id with
                             | Error message ->
                               discord_tool_error
                                 ~code:Tool_args.Validation_error message
                             | Ok user_id ->
                               rest
                                 (fun () ->
                                    Discord_rest_client.get_guild_member
                                      ?clock ~token ~guild_id ~user_id ())
                                 ~guild_id
                                 "member"))
                       | Emojis ->
                         rest
                           (fun () ->
                              Discord_rest_client.get_guild_emojis
                                ?clock ~token ~guild_id ())
                           ~guild_id
                           "emojis"
                       | Discord_roles ->
                         rest
                           (fun () ->
                              Discord_rest_client.get_guild_roles
                                ?clock ~token ~guild_id ())
                           ~guild_id
                           "roles"
                       | Discord_channels ->
                         rest
                           (fun () ->
                              Discord_rest_client.get_guild_channels
                                ?clock ~token ~guild_id ())
                           ~guild_id
                           "channels"
                       | Local_lane | Discord_channel | Messages | Slack_thread ->
                         discord_tool_error ~code:Tool_args.Internal_error
                           "invalid Discord read mode")))))
    | Ok _ ->
      discord_tool_error
        ~code:Tool_args.Validation_error
        (match mode with
         | Emojis -> "mode='emojis' requires surface='slack' or surface='discord'"
         | Messages -> "mode='messages' requires surface='slack' or surface='discord'"
         | Local_lane | Discord_channel | Discord_members | Discord_member
         | Discord_roles | Discord_channels | Slack_thread ->
           "Discord live read modes require surface='discord'")
  ;;



  let connector_post_gate_operation = Keeper_gate.connector_post_gate_operation

  let with_connector_post_gate_execution
        ~config
        ~(meta : keeper_meta)
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ~input
        ~call_summary
        continue
    =
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation:connector_post_gate_operation
      ~input
      ~call_summary
      continue
  ;;

  let normalize_discord_continuation_channel = function
    | Keeper_continuation_channel.Discord
        { channel_id; parent_channel_id = None; thread_id = None; _ } as channel ->
      (match Channel_gate_discord_state.parent_channel_of_thread ~channel_id with
       | Some parent_channel_id ->
         Keeper_continuation_channel.discord_thread_parent
           channel
           ~parent_channel_id
       | None -> channel)
    | ( Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Dashboard _
      | Keeper_continuation_channel.Slack _
      | Keeper_continuation_channel.Telegram _
      | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _
      | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ ) as channel ->
      channel
  ;;

  let discord_conversation_id_for ~guild_id ~is_dm ~channel_id =
    match guild_id with
    | Some guild_id when String.trim guild_id <> "" ->
      Some (Keeper_discord_conversation.id ~guild_id:(Some guild_id) ~channel_id)
    | Some _ | None ->
      if is_dm then Some (Keeper_discord_conversation.id ~guild_id:None ~channel_id) else None
  ;;

  let discord_post_chat_route
        ~base_dir
        ~keeper_name
        ?continuation_channel
        ~channel_id
        ()
    =
    let continuation_channel =
      Option.map normalize_discord_continuation_channel continuation_channel
    in
    let registered_parent =
      Channel_gate_discord_state.parent_channel_of_thread ~channel_id
    in
    let history =
      Keeper_chat_store.load ~base_dir ~keeper_name |> List.rev
    in
    let find_discord_row predicate =
      List.find_map
        (fun (row : Keeper_chat_store.chat_message) ->
           match row.surface with
           | Some
               (Surface_ref.Discord
                  { guild_id
                  ; channel_id = row_channel_id
                  ; channel_name = _
                  ; parent_channel_id
                  ; thread_id
                  })
             when predicate ~guild_id ~row_channel_id ~parent_channel_id ~thread_id ->
             Some (guild_id, parent_channel_id, thread_id, row.conversation_id)
           | Some
               ( Surface_ref.Discord _
               | Surface_ref.Dashboard _
               | Surface_ref.Slack _
               | Surface_ref.Webhook _
               | Surface_ref.Agent
               | Surface_ref.Broadcast
               | Surface_ref.Gate _ )
           | None ->
             None)
        history
    in
    let exact_row =
      find_discord_row
        (fun ~guild_id:_ ~row_channel_id ~parent_channel_id:_ ~thread_id:_ ->
           String.equal row_channel_id channel_id)
    in
    let parent_channel_id =
      match continuation_channel with
      | Some
          (Keeper_continuation_channel.Discord
             { channel_id = cont_channel_id
             ; parent_channel_id = Some _ as cont_parent
             ; _
             })
        when String.equal cont_channel_id channel_id ->
        cont_parent
      | Some
          ( Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None ->
        (match registered_parent with
         | Some _ as parent -> parent
         | None ->
           (match exact_row with
            | Some (_, (Some _ as parent), _, _) -> parent
            | Some (_, None, _, _) | None -> None))
    in
    let thread_id =
      match continuation_channel with
      | Some
          (Keeper_continuation_channel.Discord
             { channel_id = cont_channel_id; thread_id = Some _ as cont_thread; _ })
        when String.equal cont_channel_id channel_id ->
        cont_thread
      | Some
          ( Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None ->
        (match exact_row with
         | Some (_, _, (Some _ as row_thread), _) -> row_thread
         | Some (_, _, None, _) | None ->
           Option.map (fun _ -> channel_id) parent_channel_id)
    in
    let guild_id, conversation_id =
      match continuation_channel with
      | Some
          (Keeper_continuation_channel.Discord
             { guild_id = cont_guild; channel_id = cont_channel_id; _ })
        when String.equal cont_channel_id channel_id ->
        ( cont_guild
        , discord_conversation_id_for
            ~guild_id:cont_guild
            ~is_dm:(Option.is_none cont_guild)
            ~channel_id )
      | Some
          (Keeper_continuation_channel.Discord
             { guild_id = Some guild as cont_guild
             ; channel_id = cont_channel_id
             ; parent_channel_id = cont_parent
             ; _
             })
        when Option.equal String.equal parent_channel_id (Some cont_channel_id)
             || Option.equal String.equal cont_parent (Some channel_id)
             || (Option.is_some parent_channel_id
                 && Option.equal String.equal parent_channel_id cont_parent) ->
        ( cont_guild
        , Some (Printf.sprintf "discord:%s:channel:%s" guild channel_id) )
      | Some
          ( Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None ->
        (match exact_row with
         | Some (row_guild, _, _, row_conversation) ->
           let conversation_id =
             match row_conversation with
             | Some _ as cid -> cid
             | None ->
               discord_conversation_id_for
                 ~guild_id:row_guild
                 ~is_dm:false
                 ~channel_id
           in
           row_guild, conversation_id
         | None ->
           let parent_guild =
             match parent_channel_id with
             | None -> None
             | Some parent_id ->
               (match
                  find_discord_row
                    (fun ~guild_id ~row_channel_id ~parent_channel_id:row_parent ~thread_id:_ ->
                       Option.is_some guild_id
                       && (String.equal row_channel_id parent_id
                           || Option.equal String.equal row_parent (Some parent_id)))
                with
                | Some (Some guild, _, _, _) -> Some guild
                | Some (None, _, _, _) | None -> None)
           in
           let resolved_guild =
             match parent_guild with
             | Some _ as guild -> guild
             | None ->
               (match Channel_gate_discord_state.current_guild_ids () with
                | [ single_guild ] ->
                  if String.trim single_guild <> "" then Some single_guild else None
                | [] | _ :: _ :: _ -> None)
           in
           ( resolved_guild
           , discord_conversation_id_for
               ~guild_id:resolved_guild
               ~is_dm:false
               ~channel_id ))
    in
    let surface =
      Surface_ref.Discord
        { guild_id
        ; channel_id
        (* Recalled, not fetched: the inbound path already asked and wrote the
           answer down. Without this the pane reads [#일반] on the message that
           arrived and an id on our own reply to it -- the same room, named
           twice over. *)
        ; channel_name =
            Keeper_connector_names.recall
              ~base_dir
              ~connector:Channel_gate_discord_state.channel
              ~scope:Keeper_connector_names.Channel
              ~id:channel_id
        ; parent_channel_id
        ; thread_id
        }
    in
    surface, conversation_id
  ;;

  let slack_post_chat_route
        ~base_dir
        ~keeper_name
        ?continuation_channel
        ~channel_id
        ~thread_ts
        ()
    =
    let history =
      Keeper_chat_store.load ~base_dir ~keeper_name |> List.rev
    in
    let exact_row =
      List.find_map
        (fun (row : Keeper_chat_store.chat_message) ->
           match row.surface with
           | Some
               (Surface_ref.Slack
                  { team_id
                  ; channel_id = row_channel_id
                  ; channel_name = _
                  ; thread_ts = _
                  })
             when String.equal row_channel_id channel_id ->
             Some (team_id, row.conversation_id)
           | Some
               ( Surface_ref.Slack _
               | Surface_ref.Dashboard _
               | Surface_ref.Discord _
               | Surface_ref.Webhook _
               | Surface_ref.Agent
               | Surface_ref.Broadcast
               | Surface_ref.Gate _ )
           | None ->
             None)
        history
    in
    let team_id =
      match continuation_channel with
      | Some
          (Keeper_continuation_channel.Slack
             { team_id = Some _ as cont_team; channel_id = cont_channel_id; _ })
        when String.equal cont_channel_id channel_id ->
        cont_team
      | Some
          ( Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None ->
        (match exact_row with
         | Some ((Some _ as row_team), _) -> row_team
         | Some (None, _) | None ->
           (match Slack_apps.workspace_id_for ~keeper_name with
            | Some _ as ws -> ws
            | None ->
              (match continuation_channel with
               | Some (Keeper_continuation_channel.Slack { team_id = Some _ as cont_team; _ }) ->
                 cont_team
               | Some
                   ( Keeper_continuation_channel.Slack _
                   | Keeper_continuation_channel.Dashboard _
                   | Keeper_continuation_channel.Discord _
                   | Keeper_continuation_channel.Telegram _
                   | Keeper_continuation_channel.Imessage _
                   | Keeper_continuation_channel.Gate _
                   | Keeper_continuation_channel.Keeper _
                   | Keeper_continuation_channel.Unrouted _ )
               | None -> None)))
    in
    let conversation_id =
      match exact_row with
      | Some (_, (Some _ as row_cid)) -> row_cid
      | Some (_, None) | None -> Some (Printf.sprintf "slack:channel:%s" channel_id)
    in
    let surface =
      Surface_ref.Slack
        { team_id
        ; channel_id
        ; channel_name =
            Keeper_connector_names.recall
              ~base_dir
              ~connector:Channel_gate_slack_state.channel
              ~scope:Keeper_connector_names.Channel
              ~id:channel_id
        ; thread_ts
        }
    in
    surface, conversation_id
  ;;

  let slack_files_held ~base_path ~keeper = function
    | Keeper_surface_post.Slack_text_only -> Ok ()
    | Keeper_surface_post.Slack_files (first, rest) ->
      Keeper_discord_post_files.held ~base_path ~keeper
        (Keeper_surface_post.Files (first, rest))

  let slack_files_promoted ~base_path = function
    | Keeper_surface_post.Slack_text_only -> Ok ()
    | Keeper_surface_post.Slack_files (first, rest) ->
      Keeper_discord_post_files.promoted ~base_path
        (Keeper_surface_post.Files (first, rest))

  (* Approval, replay and the chat receipt must see the same generated blocks
     as chat.postMessage, including any omission notice. *)
  let slack_text_blocks ~mention_user_ids content =
    Keeper_chat_slack.message_blocks_of_text ~mention_user_ids content
    |> Keeper_chat_slack.limit_blocks_for_slack

  (* The blocks a Slack post carries. A message that shares files has no text
     of its own, so beside custom blocks its mentions and content go first as
     blocks; without custom blocks it carries none and they go in its comment.
     chat.postMessage keeps content as the fallback text of custom blocks. *)
  let slack_post_blocks ~mention_user_ids ~content slack_files blocks =
    match slack_files, blocks with
    | Keeper_surface_post.Slack_files _, None -> []
    | Keeper_surface_post.Slack_files _, Some blocks ->
      Keeper_chat_slack.message_blocks_of_text ~mention_user_ids content @ blocks
    | Keeper_surface_post.Slack_text_only, Some blocks -> blocks
    | Keeper_surface_post.Slack_text_only, None ->
      slack_text_blocks ~mention_user_ids content

  (* Only a message that shares files is counted here: chat.postMessage keeps
     49 blocks and says how many it left out (Keeper_chat_slack). *)
  let slack_post_blocks_fit ~mention_user_ids ~content slack_files blocks =
    match slack_files with
    | Keeper_surface_post.Slack_text_only -> Ok ()
    | Keeper_surface_post.Slack_files _ ->
      Keeper_surface_post.slack_file_message_blocks_fit
        (slack_post_blocks ~mention_user_ids ~content slack_files blocks)

  let slack_upload_of_attachment ~approved ~index store id =
    let open Result.Syntax in
    let* file = Keeper_post_uploads.load approved ~index store ~id in
    Ok
      { Slack_rest_client.filename = file.filename
      ; title = Some file.filename
      ; content_type = file.mime_type
      ; bytes = file.bytes
      }

  let slack_files_prepare ~base_path ~approved = function
    | Keeper_surface_post.Slack_text_only -> Ok []
    | Keeper_surface_post.Slack_files (first, rest) ->
      let store = Attachment_store.create ~base_path in
      let rec collect index acc = function
        | [] -> Ok (List.rev acc)
        | id :: more ->
          Result.bind (slack_upload_of_attachment ~approved ~index store id) (fun spec ->
            collect (index + 1) (spec :: acc) more)
      in
      collect 1 [] (first :: rest)

  (* Whether a question's approved post is still wanted. The question record is
     the authority: only an open question is posted, and a record that cannot be
     read, or that does not hold the question, posts nothing. *)
  let open_question ~base_path ~keeper_name ~ask_id =
    match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Error err ->
      Log.Keeper.warn "question record read failed: %s" (Keeper_ask_store.read_error_to_string err);
      Error (Discord_rest_client.Unverifiable, "the question record could not be read")
    | Ok Keeper_ask_store.Missing_log ->
      Error (Discord_rest_client.Withdrawn, Printf.sprintf "question %s is not recorded; nothing was posted" ask_id)
    | Ok (Keeper_ask_store.Stored_rows rows) ->
      (match List.assoc_opt ask_id rows with
       | None -> Error (Discord_rest_client.Withdrawn, Printf.sprintf "question %s is not recorded; nothing was posted" ask_id)
       | Some (ask, Keeper_ask.Open) -> Ok ask
       | Some (_, Keeper_ask.Answered_by _) ->
         Error (Discord_rest_client.Withdrawn, Printf.sprintf "question %s was answered before its post was approved; nothing was posted" ask_id)
       | Some (_, Keeper_ask.Withdrawn_because _) ->
         Error (Discord_rest_client.Withdrawn, Printf.sprintf "question %s was withdrawn before its post was approved; nothing was posted" ask_id))

  let discord_recipient ~base_path ~keeper_name ~continuation_channel ~channel_id () =
    match continuation_channel with
    | Some (Keeper_continuation_channel.Discord route)
      when String.equal channel_id route.channel_id ->
      Channel_gate_discord_state.check_recipient ~base_path ~keeper_name ~channel_id
        ~parent_channel_id:route.parent_channel_id ~guild_id:route.guild_id
    | Some (Discord _ | Slack _ | Dashboard _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _)
    | None ->
      Channel_gate_discord_state.check_post_location ~base_path ~keeper_name ~channel_id
      |> Result.map ignore
  ;;

  let discord_question_valid ~base_path ~keeper_name ~ask_id ~channel_id ~reply_to_message_id ~input =
    let open Result.Syntax in
    let* ask = open_question ~base_path ~keeper_name ~ask_id in
    let* () =
      match ask.continuation with
      | Discord route when String.equal route.channel_id channel_id
                           && route.reply_to_message_id = reply_to_message_id ->
        Channel_gate_discord_state.check_recipient ~base_path ~keeper_name
          ~channel_id ~parent_channel_id:route.parent_channel_id ~guild_id:route.guild_id
        |> Result.map_error (function
          | Discord_rest_client.Withdrawn as why ->
            why, "the Discord question channel is no longer bound"
          | Unverifiable as why -> why, "the Discord question binding could not be verified")
      | Discord _ | Dashboard _ | Slack _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
        Error (Discord_rest_client.Withdrawn, "the approved question belongs to a different Discord conversation")
    in
    let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
    (* Preserve an existing dashboard-only approval. Never add a component
       that was absent from the reviewed request. *)
    let question =
      if Option.is_some (Connector_choice.Wire.items "components" input)
      then Keeper_ask_discord_message.interactive ~redaction ask
      else None
    in
    let content = match question with
      | Some q -> Discord_question.body q
      | None -> Keeper_secret_redaction.redact_text redaction (Keeper_ask_prompt.fallback ask)
    in
    let expected = Keeper_connector_post_replay.discord_ask_post_gate_input
      ~ask_id ~channel_id ~content ?reply_to_message_id ?question () in
    if Yojson.Safe.equal input expected then Ok (Option.map (fun q -> ask_id, q) question)
    else Error (Discord_rest_client.Withdrawn, "the Discord question content or controls no longer match the approval")

  (* Dashboard text still reveals the question. Only a current owner can
     receive it, even when native controls cannot represent the question or
     the Person Keeper cannot wake on a Slack answer. *)
  let slack_question ~redaction ~app_team_id ~channel_id ~thread_ts (ask : Keeper_ask.ask) =
    match ask.continuation with
    | Slack { sender_team_id; user_id; registration; _ }
      when Keeper_ask_slack_message.same_conversation ~app_team_id ~channel_id ~thread_ts
             ask.continuation ->
      let { Slack_sender_access.decision; operator_keeper } =
        Slack_sender_access.decide_saved_presser (Runtime_account_access.keeper_access_environment ())
          ~registration
          ~keeper:ask.keeper_name ~sender_team_id ~sender_user_id:user_id
      in
      if not (Connector_laws.may_answer (SlackActor (Slack_sender_access.role decision))) then
        Error ("Slack question owner check failed: " ^ Slack_sender_access.decision_code decision)
      else
        (match if operator_keeper then Keeper_ask_slack_message.interactive ~redaction ask else None with
         | Some message -> Ok message
         | None ->
           let text = Keeper_secret_redaction.redact_text redaction (Keeper_ask_slack_message.text ask) in
           Ok (text, slack_text_blocks ~mention_user_ids:[] text))
    | Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
      Error "the Slack question no longer matches the app's workspace or conversation"

  (* Recheck the coordinates, open question and exact approved controls after a
     wait. Use the token from the same app snapshot as the workspace check. *)
  let slack_question_target ~base_path ~keeper_name ~ask_id ~channel_id ~thread_ts ~content ~blocks =
    match ask_id with
    | None -> Ok None
    | Some ask_id ->
      let open Result.Syntax in
      let* ask = open_question ~base_path ~keeper_name ~ask_id |> Result.map_error snd in
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      (match Slack_apps.open_keeper_bot ~keeper_name with
       | None -> Error "the Keeper's Slack app is unavailable for this question"
       | Some (bot, token) ->
         let* expected_text, expected_blocks =
           slack_question ~redaction ~app_team_id:bot.team_id ~channel_id ~thread_ts ask
         in
         if String.equal expected_text content && List.equal Yojson.Safe.equal expected_blocks blocks
         then Ok (Some (token, ask.continuation))
         else Error "the approved Slack question no longer matches its text or controls")

  (* Tools invoked outside Slack are authorized by the external action gate.
     For a Slack turn the originating owner's access must also still be live. *)
  let authorize_slack_tool ?(check = Slack_sender_access.authorize_reply)
      ~keeper ~token ~continuation_channel () =
    match continuation_channel with
    | Some (Keeper_continuation_channel.Slack _ as route) ->
      check ~keeper ~token route ()
    | None
    | Some (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
      Slack_apps.permits_delivery ~keeper_name:keeper ~token (fun ~app_workspace:_ -> true)
  ;;

  (* Only a gated post can use an operator observation. Its mention lookup
     and the post itself require the same authority. *)
  let slack_post_check = function
    | None -> Slack_sender_access.authorize_action
    | Some _ -> Slack_sender_access.authorize_reply
  ;;

  (* A one-shot decision is evidence only inside the callback that spent
     it. Compare the actual post, including its target, thread, files and
     blocks, with the stored request. Never trust the wake's route alone. *)
  type slack_post_review =
    | Ordinary_post
    | Reviewed_elsewhere of { reviewer : string; origin : Keeper_continuation_channel.t }
    | Review_without_registration
    | Review_mismatch

  let slack_post_review ~base_path ~keeper_name ~continuation_channel ~channel_id ~ask_id
      ~actual_input (authority : Keeper_gate.authorization_source) =
    match authority with
    | One_shot_resolution id ->
      let stored =
        Option.bind (Result.to_option (Keeper_gate_authorization.canonical_base_path base_path))
          (fun base_path ->
            Keeper_approval_queue.consumed_resolution_origin ~base_path ~id ~keeper_name
              ~tool_name:connector_post_gate_operation ~input:(actual_input ()))
      in
      (match stored with
       | None -> Review_mismatch
       (* A pending post predating app registration cannot borrow the
          installation that happens to be open when the decision arrives. *)
       | Some (Slack { registration = None; _ }, _) -> Review_without_registration
       | Some ((Slack { channel_id = source; registration = Some _; _ } as origin), reviewer) ->
         if not (Option.fold ~none:false ~some:(Keeper_continuation_channel.same_route origin)
                   continuation_channel)
         then Review_mismatch
         else
           (match reviewer, ask_id with
            | Some reviewer, None when not (String.equal source (String.trim channel_id)) ->
              Reviewed_elsewhere { reviewer; origin }
            | (Some _ | None), (Some _ | None) -> Ordinary_post)
       | Some ((Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _) ->
         Ordinary_post)
    | Exact_always_rule _ | Keeper_always_allow | Workspace_always_allow | Readonly_sandbox
    | Local_output | Observed_in_box _ -> Ordinary_post
  ;;

  let authorize_slack_post ~keeper ~continuation_channel ~ask_id review token =
    let ordinary () =
      authorize_slack_tool ~check:(slack_post_check ask_id) ~keeper ~token ~continuation_channel ()
    in
    match review with
    | Review_without_registration | Review_mismatch -> false
    | Ordinary_post -> ordinary ()
    | Reviewed_elsewhere { reviewer; origin } ->
      ordinary ()
      || Slack_apps.permits_delivery ~keeper_name:keeper ~token (fun ~app_workspace ->
           Slack_sender_access.current_guest_of_reviewer
             (Runtime_account_access.keeper_access_environment ())
             ~keeper ~app_workspace ~reviewer origin)
  ;;

  type discord_delivery =
    | Ordinary of string * Channel_gate_discord_state.post_attachments option
    | Presentation of Discord_rest_client.document * (string * Discord_rest_client.upload) list

  let prepare_discord_delivery ~base_path ~channel_id ~reply_to_message_id
      ~content ~files replay =
    let open Result.Syntax in
    match replay with
    | Replay_discord_post { document = Some document; _ } ->
      let* request, uploads = Keeper_discord_post_files.prepare_document
        ~base_path ~channel_id ?reply_to_message_id document in
      Ok (Presentation (request, uploads))
    | Replay_discord_post { document = None; mention_user_ids; approved; _ } ->
      let* attachments = Keeper_discord_post_files.prepare ~approved ~base_path files in
      let text, attachments = Keeper_discord_post_files.with_figures ?reply_to_message_id ~mention_user_ids ~content attachments in
      Ok (Ordinary (text, attachments))
    | Replay_discord_ask_post _ -> Ok (Ordinary (content, None))
    | Replay_slack_post _ | Replay_native_post _ -> Error "not a Discord post"
  ;;

  let replay_connector_post_with_senders
        ~config
        ~(meta : keeper_meta)
        ?turn_ref
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ?discord_document_send
        ?discord_send
        ?slack_send
        ?slack_question_edit
        ?slack_files_send
    =
    let continuation_channel =
      Option.map normalize_discord_continuation_channel continuation_channel
    in
    let succeed connector ?message_id () =
      Keeper_tool_execution.success
        (Keeper_surface_post.ok_json ~surface:connector ?message_id ())
    in
    (* [row] is the conversation row a send wrote: the timeline reads the post
       from there. *)
    let post ?(uploads = fun () -> []) channel =
      let observe = External_activity_capture.chat
          ~base_path:config.Workspace.base_path ~keeper:meta.name channel in
      fun ?row outcome ->
        observe ~uploads:(uploads ())
          ?source:(Option.map (fun message_id -> External_activity.Posted_message { message_id }) row)
          (External_activity.Post outcome)
    in
    (* A turn already stopped sends nothing. One stopped during the send may
       have sent the message, so [stopped] records what is known of it. *)
    let sending ~stopped send =
      Eio.Fiber.check ();
      try send () with
      | Eio.Cancel.Cancelled _ as exn ->
        Eio.Cancel.protect stopped;
        raise exn
    in
    (* The message is in the channel by now. A stop waits for the Keeper's
       conversation and the timeline to have it. *)
    let record_sent ~(observe : ?row:string -> External_activity.outcome -> unit) outcome append =
      Eio.Cancel.protect (fun () ->
        let row = append () in
        observe ?row:(Result.to_option row) outcome;
        Result.map ignore row)
    in
    (* The provider may already have delivered the message. Persist its
       receipt and its chat row independently, and always publish the row
       that succeeded. Neither failure is a reason to repost. *)
    let record_post ?(on_missing_receipt = ignore) ~ask_id ~message_id ~observe append =
      let delivery, history = Eio.Cancel.protect (fun () ->
        let delivery =
          match ask_id, message_id with
          | Some ask_id, Some message_id ->
            (try Keeper_ask_store.remember_delivery ~base_path:config.Workspace.base_path
                   ~keeper_name:meta.name ~ask_id ~message_id
             with exn ->
               Llm_provider.Reserved_exn.reraise_if_reserved exn;
               Error "question message receipt unavailable")
          | Some _, None -> Error "missing question message id"
          | None, (Some _ | None) -> Ok ()
        in
        delivery, record_sent ~observe Confirmed append)
      in
      match delivery, history with
      | Ok (), Ok () -> Ok ()
      | Ok (), Error detail -> Error ("message sent, but local chat persistence failed: " ^ detail)
      | Error _, history ->
        on_missing_receipt ();
        let fallback = "Question receipt unavailable. Answer on the dashboard and do not repost." in
        Error (if Result.is_ok history then fallback else fallback ^ " The chat row is also unavailable.")
    in
    (* A long message goes out in parts. Those in the channel when it fails or
       is stopped go into the conversation, or the Keeper posts them again.
       [parts] is newest first. *)
    let record_unfinished ~(observe : ?row:string -> External_activity.outcome -> unit)
        ~between ~append parts =
      match List.rev parts with
      | [] -> observe Unconfirmed; Ok ()
      | parts ->
        record_sent ~observe Unconfirmed (fun () -> append (String.concat between parts))
    in
    (* [effect_disposition] decides whether the keeper may correct and retry
       inside the same provider turn ({!Keeper_runtime_failure_route}: a proven
       pre-effect rejection must never reach the terminal effect boundary), so
       each connector supplies what its transport actually proves instead of
       defaulting every failure to "outcome unknown". *)
    let fail connector ~effect_disposition detail =
      Keeper_tool_execution.failure
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition
        (Keeper_surface_post.error_json
           (Printf.sprintf "%s send failed: %s" connector detail))
    in
    let fail_after_effect connector detail =
      Keeper_tool_execution.failure
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_post_effect
        (Keeper_surface_post.error_json
           (Printf.sprintf "%s send applied: %s" connector detail))
    in
    (* Part of a post is in the channel and the rest is not, or may not be.
       "Applied" would tell the Keeper it all went through, and "not applied"
       would invite a repost of the posted part, so the outcome is unknown and
       the detail names what is there. *)
    let fail_partial connector detail =
      Keeper_tool_execution.failure
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Effect_outcome_unknown
        (Keeper_surface_post.error_json
           (Printf.sprintf "%s send partly applied: %s" connector detail))
    in
    fun replay ->
    let discord_post ~still_wanted ~input ~channel_id ~content
        ~mention_user_ids ~files ~reply_to_message_id =
      with_connector_post_gate_execution
        ~config
        ~meta
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ~input
        ~call_summary:(connector_post_call_summary replay)
      @@ fun _ ->
      let planned = Keeper_post_uploads.discord_ids files in
      (* A voice post requires one upload even if transcoding fails. Its
         source ID counts here but cannot link the outgoing clip in chat. *)
      let pending =
        match files with
        | Keeper_surface_post.Voice_message id -> [id]
        | Text_only | Files _ -> planned
      in
      let uploads = ref (Connector_upload.before_post Discord ~files:pending) in
      let observe = post ~uploads:(fun () -> !uploads)
          (External_activity_capture.post_channel `Discord ~channel_id continuation_channel) in
      match still_wanted () with
      | Error (why, detail) ->
        observe Not_sent;
        let class_ = match why with
          | Discord_rest_client.Withdrawn -> Tool_result.Workflow_rejection
          | Unverifiable -> Tool_result.Runtime_failure in
        Keeper_tool_execution.failure ~class_
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json detail)
      | Ok question ->
      (* Read after approval: the bytes sent are the bytes stored now. A
         missing or unreadable file, or audio that does not transcode, stops
         the post before anything is sent. *)
      (match prepare_discord_delivery ~base_path:config.Workspace.base_path
         ~channel_id ~reply_to_message_id ~content ~files replay with
      | Error detail ->
        observe Not_sent;
        fail Keeper_surface_post.discord_label
          ~effect_disposition:Tool_result.Proven_pre_effect detail
      | Ok delivery ->
      (* A multipart request is the final part. A confirmed text prefix
         cannot confirm the files. Count the approved request, including
         spoilers, without storing the hidden attachment identifiers. *)
      let report =
        let required = true in
        match delivery with
        | Presentation _ ->
          Connector_upload.discord_reports ~required ~files:planned
        | Ordinary (_, attachments) ->
          let files = Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments in
          Connector_upload.discord_reports ~required ~files
      in
      (* Until the final request starts, a text prefix may be in flight.
         Only a response from that request can rule out the whole post. *)
      let final_request = ref None in
      uploads := report Connector_laws.Unshared;
      let on_file_post status =
        final_request := Some status;
        uploads := report status
      in
      (* The text in the channel goes into the Keeper's conversation, with the
         files when the whole message went out. *)
      let record_posted_text ?blocks content =
        let surface, conversation_id =
          discord_post_chat_route
            ~base_dir:config.Workspace.base_path
            ~keeper_name:meta.name
            ?continuation_channel
            ~channel_id
            ()
        in
        Keeper_chat_store.append_assistant_message_result
          ~base_dir:config.Workspace.base_path
          ~keeper_name:meta.name
          ~content
          ~surface
          ?conversation_id
          ?turn_ref
          ?blocks
          ()
      in
      let parts = ref [] in
      let on_posted text = parts := text :: !parts in
      let record_unfinished () =
        record_unfinished ~observe ~between:"\n" ~append:(fun text -> record_posted_text text)
          !parts
      in
      let stopped () =
        match !parts, !final_request with
        | [], Some Connector_laws.Unshared -> observe Not_sent
        | [], (None | Some (Share_unknown | Shared _)) | _ :: _, _ ->
          ignore (record_unfinished () : (unit, string) result)
      in
      let send_result =
        sending ~stopped @@ fun () ->
        let authorize =
          match replay with
          | Replay_discord_post _ ->
            discord_recipient ~base_path:config.Workspace.base_path ~keeper_name:meta.name
              ~continuation_channel ~channel_id
          | Replay_discord_ask_post _ ->
            (fun () -> still_wanted () |> Result.map ignore |> Result.map_error fst)
          | Replay_slack_post _ | Replay_native_post _ -> (fun () -> Error Discord_rest_client.Withdrawn)
        in
        let module Channel = Channel_gate_discord_state in
        let single result = Result.map_error (fun e -> Channel.Send_failed e) result in
        (* Check the clock before the first write, including any caption
           preceding an upload or plain text for a dashboard-only question. *)
        let timed send =
          match Eio_context.get_clock_opt () with
          | Some clock -> send clock
          | None ->
            let reason = Discord_rest_client.Request_refused "Discord request clock unavailable" in
            Error (Channel.Send_failed (Channel.Rest_error reason))
        in
        match delivery, discord_send with
        | Presentation (request, _), _ ->
          (match discord_document_send with
           | Some send -> single (send ~on_file_post request)
           | None ->
             timed (fun clock ->
               single (Channel.send_document ~on_file_post ~authorize ~clock request)))
        | Ordinary (content, attachments), Some send ->
          send ~channel_id ~content ~reply_to_message_id ~mention_user_ids ~attachments
            ~on_posted ~on_file_post
        | Ordinary (content, None), None ->
          timed (fun clock ->
            single @@ match question with
            | Some (_, question) ->
              Channel.send_question ~authorize ~clock ~channel_id ?reply_to_message_id question
            | None ->
              Channel.send_message ~authorize ~clock ~channel_id ~content
                ?reply_to_message_id ~mention_user_ids ~on_posted ())
        | Ordinary (content, Some (Channel.Uploads (first, rest))), None ->
          timed (fun clock ->
            Channel.send_files ~on_file_post ~authorize ~clock ~channel_id ~content
              ?reply_to_message_id ~mention_user_ids ~on_posted ~files:(first, rest) () |> single)
        | Ordinary (content, Some (Channel.Voice clip)), None ->
          timed (fun clock ->
            Channel.send_voice_message ~on_file_post ~authorize ~clock ~channel_id ~content
              ?reply_to_message_id ~mention_user_ids ~on_posted ~clip ())
      in
      (match send_result with
       | Error (Channel_gate_discord_state.Send_failed send_error) ->
         let detail =
           Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
         in
         let failed disposition =
           observe (match disposition with
             | Tool_result.Proven_pre_effect -> Not_sent
             | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
           fail Keeper_surface_post.discord_label ~effect_disposition:disposition detail
         in
         (match send_error with
          | Channel_gate_discord_state.Missing_token -> failed Tool_result.Proven_pre_effect
          | Channel_gate_discord_state.Rest_error error ->
            (* A 4xx is Discord declining to create the message; anything else
               may have committed, so a repost could show it twice. *)
            failed
              (if Discord_rest_client.rejected_before_effect error
               then Tool_result.Proven_pre_effect
               else Tool_result.Effect_outcome_unknown)
          | Channel_gate_discord_state.Partially_posted _ ->
            (match record_unfinished () with
             | Error persist_detail ->
               fail_partial Keeper_surface_post.discord_label
                 (detail ^ "; local chat persistence of the posted part also failed: "
                  ^ persist_detail)
             | Ok () -> fail_partial Keeper_surface_post.discord_label detail))
       | Error (Channel_gate_discord_state.Voice_failed_after_text _ as post_error) ->
         (* Discord returned the text's id, so the text is in the channel: the
            Keeper is told so and the conversation records it, or posting the
            text again would show it twice. *)
         let detail =
           Format.asprintf "%a" Channel_gate_discord_state.pp_post_error post_error
         in
         (match record_sent ~observe Unconfirmed (fun () -> record_posted_text content) with
          | Error persist_detail ->
            fail_partial Keeper_surface_post.discord_label
              (detail ^ "; local chat persistence of the text also failed: " ^ persist_detail)
          | Ok () -> fail_partial Keeper_surface_post.discord_label detail)
       | Ok message_id ->
         let attachment_ids, uploads = match delivery with
           | Presentation (_, visible) -> List.split visible
           | Ordinary (_, attachments) ->
             planned,
             Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments
         in
         let sent =
           uploads |> List.map (fun upload ->
             Keeper_chat_blocks.sent_file
               ~name:(Discord_rest_client.upload_filename upload)
               ~mime_type:(Discord_rest_client.upload_media_type upload)
               ~size_bytes:(Discord_rest_client.upload_byte_size upload))
         in
         (match
            record_post ~ask_id:(Option.map fst question) ~message_id:(Some message_id)
              ~observe (fun () ->
              record_posted_text
                ?blocks:(Keeper_chat_blocks.with_sent_files ~attachment_ids content sent) content)
          with
          | Error detail ->
            fail_after_effect Keeper_surface_post.discord_label detail
          | Ok () -> succeed Keeper_surface_post.discord_label ~message_id ())))
    in
    match replay with
    | Replay_native_post {input;route;content} ->
      with_connector_post_gate_execution ~config ~meta ?continuation_channel
        ?gate_context ?gate_grant ~input
        ~call_summary:(connector_post_call_summary replay)
      @@ fun _ ->
      let observe =
        let observe = post (match Keeper_native_origin_reply.protocol route with
          | `Telegram -> Telegram | `Imessage -> Imessage) in
        (* The timeline reads no text for these two services. *)
        fun ?row:_ outcome -> observe outcome in
      let connector = Keeper_native_origin_reply.connector route in
      (match Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route with
       | Error detail -> observe Not_sent; fail connector
           ~effect_disposition:Tool_result.Proven_pre_effect detail
       | Ok () ->
         match Eio_context.get_clock_opt () with
         | None -> observe Not_sent; fail connector
             ~effect_disposition:Tool_result.Proven_pre_effect "native reply requires the runtime clock"
         | Some clock ->
           let append content =
             Keeper_chat_store.append_assistant_message_result
               ~base_dir:config.Workspace.base_path ~keeper_name:meta.name ~content
               ~conversation_id:(Keeper_native_origin_reply.conversation_id route)
               ~surface:(Keeper_native_origin_reply.surface route) ?turn_ref () in
           let parts = ref [] in
           let record_unfinished () = record_unfinished ~observe ~between:"" ~append !parts in
           match
             sending ~stopped:(fun () -> ignore (record_unfinished () : (unit, string) result))
               (fun () ->
                 Keeper_native_origin_reply.send ~clock route ~content
                   ~on_posted:(fun text -> parts := text :: !parts))
           with
           | Error detail ->
             (match record_unfinished (), !parts with
              | Error persist_detail, _ ->
                fail_partial connector
                  (detail ^ "; local chat persistence of the posted part also failed: "
                   ^ persist_detail)
              | Ok (), _ :: _ -> fail_partial connector detail
              | Ok (), [] ->
                fail connector ~effect_disposition:Tool_result.Effect_outcome_unknown detail)
           | Ok () ->
             match record_sent ~observe Confirmed (fun () -> append content) with
             | Error detail -> fail_after_effect connector
                 ("message sent, but local chat persistence failed: " ^ detail)
             | Ok () -> succeed connector ())
    | Replay_discord_post
        { input; channel_id; content; document; mention_user_ids; files; reply_to_message_id; approved = _ } ->
      let content = Option.fold ~none:content ~some:Discord_document.text document in
      discord_post ~still_wanted:(fun () -> Ok None) ~input ~channel_id ~content ~mention_user_ids
        ~files ~reply_to_message_id
    (* A question post goes out as a Keeper's Discord post does, with no one
       named and no file, and only while the question is still open: the
       approval can come after the question was answered or withdrawn on the
       dashboard, and the question record is the authority. *)
    | Replay_discord_ask_post
        { input; ask_id; channel_id; content; reply_to_message_id } ->
      discord_post
        ~still_wanted:(fun () ->
          discord_question_valid ~base_path:config.Workspace.base_path
            ~keeper_name:meta.name ~ask_id ~channel_id ~reply_to_message_id ~input)
        ~input ~channel_id ~content ~mention_user_ids:[]
        ~files:Keeper_surface_post.Text_only ~reply_to_message_id
    | Replay_slack_post
        { input; ask_id; channel_id; thread_ts; content; blocks; mention_user_ids; files; approved } ->
      with_connector_post_gate_execution
        ~config
        ~meta
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ~input
        ~call_summary:(connector_post_call_summary replay)
      @@ fun authority ->
      let review =
        slack_post_review ~base_path:config.Workspace.base_path ~keeper_name:meta.name
          ~continuation_channel ~channel_id ~ask_id authority
          ~actual_input:(fun () ->
            connector_post_gate_input ~connector:Keeper_surface_post.slack_label ~channel_id
              ~content ~mention_user_ids ?thread_ts ?ask_id ~blocks ~slack_files:files ~approved ())
      in
      let permitted = authorize_slack_post ~keeper:meta.name ~continuation_channel ~ask_id review in
      let planned = Keeper_post_uploads.slack_ids files in
      let uploads = ref (Connector_upload.before_post Slack ~files:planned) in
      let observe = post ~uploads:(fun () -> !uploads)
          (External_activity_capture.post_channel `Slack ~channel_id continuation_channel) in
      (* Re-validate the Slack target after approval: a Keeper whose own app
         closed, or whose app file went away, while approval waited does not
         post, and the token is the Keeper's own app's. *)
      let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
      (match
         let open Result.Syntax in
         let* () =
           match review, continuation_channel with
           | Review_without_registration, _ ->
             Error (Tool_result.Policy_rejection,
                    "The original Slack app registration is missing. Start a new post request in Slack.")
           | Review_mismatch, _ ->
             Error (Tool_result.Policy_rejection, "The Slack post does not match the approved request.")
           | (Reviewed_elsewhere _ | Ordinary_post),
             Some (Keeper_continuation_channel.Slack { registration = Some _; _ }) ->
             (match Slack_apps.bot_token_for ~keeper_name:meta.name with
              | Ok token when permitted token -> Ok ()
              | Ok _ -> Error (Tool_result.Policy_rejection, "This request may no longer post to Slack.")
              | Error error -> Error (Tool_result.Dependency_unavailable, Slack_app.token_error_to_string error))
           | (Reviewed_elsewhere _ | Ordinary_post),
             (None | Some (Slack { registration = None; _ } | Dashboard _ | Discord _ | Telegram _
                          | Imessage _ | Gate _ | Keeper _ | Unrouted _)) -> Ok ()
         in
         let workflow message = Tool_result.Workflow_rejection, message in
         let* _target = Keeper_surface_post.resolve_target
           ~surface:Keeper_surface_post.slack_label
           ~channel_id:(Some channel_id)
           ?continuation_channel
           ?requested_thread_ts:thread_ts
           ~slack_reach
           () |> Result.map_error workflow
         in
         slack_question_target ~base_path:config.Workspace.base_path
           ~keeper_name:meta.name ~ask_id ~channel_id ~thread_ts ~content ~blocks
         |> Result.map_error workflow
       with
       | Error (class_, message) ->
         observe Not_sent;
         Keeper_tool_execution.failure
           ~class_
           ~effect_disposition:Tool_result.Proven_pre_effect
           (Keeper_surface_post.error_json message)
       | Ok question_target ->
            (match slack_files_prepare ~approved ~base_path:config.Workspace.base_path files with
             | Error detail ->
               observe Not_sent;
               fail Keeper_surface_post.slack_label
                 ~effect_disposition:Tool_result.Proven_pre_effect detail
             | Ok prepared_files ->
               let validated_token () =
                 Result.map_error Slack_app.token_error_to_string
                   (Slack_apps.bot_token_for ~keeper_name:meta.name)
               in
               (* A Slack question can close while its approval or a retry
                  is waiting. Verify its current content, then the live app
                  and the writer of the originating Slack turn. *)
               let authorize token () =
                 let question_open =
                   match ask_id with
                   | None -> true
                   | Some _ ->
                     match slack_question_target ~base_path:config.Workspace.base_path
                             ~keeper_name:meta.name ~ask_id ~channel_id ~thread_ts ~content ~blocks with
                     | Ok (Some (live, _)) -> String.equal live token
                     | Error _ | Ok None -> false
                 in
                 question_open
                 && Channel_gate_slack_state.of_keeper ~keeper_name:meta.name = slack_reach
                 && permitted token
               in
               let flight = ref false in
               let on_post = function
                 | Slack_rest_client.In_flight -> flight := true
                 | Rejected_429 -> flight := false
               in
               let set_upload status =
                 match prepared_files with
                 | [] -> ()
                 | first :: rest -> uploads := [status (first, rest)]
               in
               let mark_unfinished () =
                 set_upload (fun files ->
                   Connector_upload.interrupted Slack ~required:true ~files ~in_flight:!flight)
               in
               let stopped () =
                 mark_unfinished ();
                 observe (if !flight then Unconfirmed else Not_sent)
               in
               let send_result =
                 sending ~stopped @@ fun () ->
                 match prepared_files with
                 | [] ->
                   (match slack_send, question_target with
                    | Some send, _ ->
                      on_post Slack_rest_client.In_flight;
                      Ok (send ~thread_ts ~channel:channel_id ~content ~blocks ~mention_user_ids)
                    | None, Some (token, _) ->
                      Ok (Keeper_chat_slack.post_message_with_blocks_ts ~on_post ~authorize:(authorize token)
                            ?clock:(Eio_context.get_clock_opt ()) ?thread_ts ~token
                            ~channel:channel_id ~content ~blocks ()
                          |> Result.map Option.some)
                    | None, None ->
                      Result.map
                        (fun token ->
                           Keeper_chat_slack.send_message_with_blocks ~on_post ~authorize:(authorize token)
                             ?clock:(Eio_context.get_clock_opt ())
                             ?thread_ts
                             ~allow_subteam:true
                             ~token
                             ~channel:channel_id
                             ~content
                             ~blocks
                             ~mention_user_ids
                             ())
                        (validated_token ()))
                 | _ :: _ ->
                   (* The approved blocks are the whole message, mentions and
                      content included; without them the comment carries both. *)
                   let message =
                     match blocks with
                     | first :: rest -> Slack_rest_client.Blocks (first, rest)
                     | [] ->
                       Slack_rest_client.Comment
                         (Keeper_chat_slack.file_comment_text ~mention_user_ids
                            content)
                   in
                   let settle result =
                     set_upload (fun files -> Connector_upload.slack ~required:true ~files result);
                     match result with
                     | Error (Slack_rest_client.Staging_failed error) ->
                       Error (Keeper_chat_slack.keeper_reason error)
                     | Error (Sharing_failed error) -> Ok (Error error)
                     | Ok ids -> Ok (Ok (List.nth_opt ids 0))
                   in
                   (match slack_files_send with
                    | Some send ->
                      on_post Slack_rest_client.In_flight;
                      send ~channel_id ~thread_ts ~message ~files:prepared_files
                      |> Result.map_error (fun error -> Slack_rest_client.Sharing_failed error)
                      |> settle
                    | None ->
                      Result.bind (validated_token ()) (fun token ->
                        Slack_rest_client.upload_files ~authorize:(authorize token)
                          ~on_sharing:on_post ?clock:(Eio_context.get_clock_opt ())
                          ~timeout_sec:(Env_config_slack.upload_timeout_sec ())
                          ~token ~channel_id ?thread_ts ~message ~files:prepared_files ()
                        |> settle))
               in
               (match send_result with
                | Error detail ->
                  observe Not_sent;
                  Keeper_tool_execution.failure
                    ~class_:Tool_result.Runtime_failure
                    ~effect_disposition:Tool_result.Proven_pre_effect
                    (Keeper_surface_post.error_json detail)
                | Ok (Error send_error) ->
                  observe (match Keeper_chat_slack.effect_disposition send_error with
                    | Tool_result.Proven_pre_effect -> Not_sent
                    | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
                  fail
                    Keeper_surface_post.slack_label
                    ~effect_disposition:(Keeper_chat_slack.effect_disposition send_error)
                    (Keeper_chat_slack.keeper_reason send_error)
                | Ok (Ok message_id) ->
                  (* The only safe target is the ts just returned by this
                     post. Never substitute the thread root or a file ID. *)
                  let on_missing_receipt () =
                    match question_target, message_id, files with
                    | Some (token, route), Some ts, Keeper_surface_post.Slack_text_only
                      when String.trim ts <> ""
                        && Option.is_some (Slack_ask_choice.first_action_id (`List blocks)) ->
                      (* Use the verified route retained across the send. The
                         receipt store may be down or the ask already closed. *)
                      let authorize = Slack_sender_access.authorize_reply ~keeper:meta.name ~token route in
                      if not (Keeper_ask_slack_message.retire_controls ?edit:slack_question_edit
                                ?clock:(Eio_context.get_clock_opt ()) ~token ~authorize
                                ~channel_id ~ts ~body:content
                                ~notice:"Slack에서 답할 수 없습니다. 대시보드에서 질문을 확인해 주세요."
                                ~on_failure:ignore ()) then
                        Log.Keeper.warn "Slack question controls could not be removed keeper=%s" meta.name
                    | (Some _ | None), (Some _ | None), (Slack_text_only | Slack_files _) -> ()
                  in
                  (* A top-level chat.postMessage opens its own thread.
                     An upload returns file IDs, never a thread root. *)
                  let thread_ts =
                    match thread_ts, files with
                    | None, Keeper_surface_post.Slack_text_only -> message_id
                    | Some _, _ | None, Slack_files _ -> thread_ts
                  in
                  let sent =
                    List.map (fun (file : Slack_rest_client.upload_file_spec) ->
                      Keeper_chat_blocks.sent_file ~name:file.filename ~mime_type:file.content_type
                        ~size_bytes:(String.length file.bytes))
                      prepared_files
                  in
                  (match
                     record_post ~on_missing_receipt ~ask_id ~message_id ~observe (fun () ->
                       let surface, conversation_id =
                         slack_post_chat_route
                           ~base_dir:config.Workspace.base_path
                           ~keeper_name:meta.name
                           ?continuation_channel
                           ~channel_id
                           ~thread_ts
                           ()
                       in
                       let stored_blocks =
                         let attachment_ids = planned in
                         match Keeper_chat_slack.posted_document blocks, sent with
                         | "", _ -> Keeper_chat_blocks.with_sent_files ~attachment_ids content sent
                         | document, [] -> Some (Keeper_chat_blocks.parse_text_to_blocks document)
                         | document, _ :: _ ->
                           Keeper_chat_blocks.with_sent_files ~attachment_ids document sent
                       in
                       Keeper_chat_store.append_assistant_message_result
                         ~base_dir:config.Workspace.base_path
                         ~keeper_name:meta.name
                         ~content
                         ~surface
                         ?conversation_id
                         ?turn_ref
                         ?blocks:stored_blocks
                         ())
                   with
                   | Error detail ->
                     fail_after_effect Keeper_surface_post.slack_label detail
                   | Ok () -> succeed Keeper_surface_post.slack_label ?message_id ()))))
  ;;

  let replay_connector_post_with_outcome
        ~config
        ~(meta : keeper_meta)
        ?turn_ref
        ?continuation_channel
        ?gate_context
        ?gate_grant
        replay
    =
    replay_connector_post_with_senders
      ~config
      ~meta
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      replay
  ;;

  (* The channel a reaction goes to: the one asked for, else the Discord channel
     of the conversation in hand, else the only bound one. *)
  let discord_reaction_channel ~meta ?continuation_channel requested =
    let conversation_channel, conversation =
      match continuation_channel with
      | Some
          (Keeper_continuation_channel.Discord { channel_id; parent_channel_id; _ }) ->
        ( Some channel_id
        , Option.map (fun parent -> channel_id, parent) parent_channel_id )
      | Some
          ( Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None -> None, None
    in
    let requested =
      match requested with
      | Some _ -> requested
      | None -> conversation_channel
    in
    discord_bound_channel_of ?conversation ~meta requested
  ;;

  (* A direct post would skip the answer cable and its review of the
     complete reply, including files (RFC connector-requests-and-human-approval
     §3.5). Check the whole source channel at tool time. A different thread
     is still in that channel, and Slack can resolve a reply to its root. *)
  let channel_takes_text ~(meta : keeper_meta) ~continuation_channel channel_id =
    let refuse ~class_ message =
      Error
        (Keeper_tool_execution.failure
           ~class_
           ~effect_disposition:Tool_result.Proven_pre_effect
           (Keeper_surface_post.error_json message))
    in
    let in_hand =
      match (continuation_channel : Keeper_continuation_channel.t option) with
      | Some (Keeper_continuation_channel.Slack here) -> String.equal channel_id here.channel_id
      | Some
          ( Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None -> false
    in
    if not in_hand then Ok ()
    else
      match Keeper_chat_writer.takes_posts ~keeper_name:meta.name continuation_channel with
      | Ok () -> Ok ()
      | Error Keeper_chat_writer.To_a_guest ->
        refuse ~class_:Tool_result.Policy_rejection
          "Answer this guest in the final reply, including any tables and files. \
           A separate post to this channel was not sent."
      | Error Keeper_chat_writer.To_someone_refused ->
        refuse ~class_:Tool_result.Policy_rejection
          "This Keeper does not answer the person it is talking with in this channel. Nothing \
           was sent."
      | Error Keeper_chat_writer.To_someone_unread ->
        refuse ~class_:Tool_result.Runtime_failure
          "Whether this Keeper answers the person it is talking with in this channel could not \
           be read. Nothing was sent."
  ;;

  (* The Slack channel a reaction goes to: the one asked for, else the channel
     of the Slack conversation in hand. The Keeper reaches any channel or DM id
     its own app belongs to, and Slack enforces membership (RFC
     a-keeper-has-its-own-slack-app §3.6). *)
  let slack_reaction_channel ~(meta : keeper_meta) ?continuation_channel requested =
    let conversation_channel =
      match continuation_channel with
      | Some (Keeper_continuation_channel.Slack { channel_id; _ }) -> Some channel_id
      | Some
          ( Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None -> None
    in
    match Channel_gate_slack_state.of_keeper ~keeper_name:meta.name with
    | Channel_gate_slack_state.Unreachable reason ->
      Error (No_channel_binding (Slack_app.unreachable_to_string reason))
    | Channel_gate_slack_state.Through_own_app _ ->
      let requested =
        match requested with
        | Some _ -> requested
        | None -> conversation_channel
      in
      (match requested with
       | None ->
         Error
           (Invalid_channel_request
              "channel_id is required; this keeper uses its own Slack app")
       | Some "" -> Error (Invalid_channel_request "channel_id must not be empty")
       | Some channel_id ->
         let channel_id = String.trim channel_id in
         if Keeper_surface_post.valid_slack_channel_id channel_id then Ok channel_id
         else
           Error
             (Invalid_channel_request
                (Printf.sprintf
                   "channel_id %S is not a Slack channel or DM id; pass an id \
                    (C…, G…, or D…) from this turn's context or keeper_surface_read"
                   channel_id)))
  ;;

  (* [keeper_surface_read] with mode "thread": one Slack thread, read from Slack
     when the Keeper asks (RFC a-keeper-reads-a-slack-thread-from-slack). The
     channel is chosen as for a reaction: the Keeper names any channel or DM id
     its own app belongs to and Slack enforces membership. Slack's own error
     text reaches the Keeper unchanged, and no Slack error code decides anything
     here. *)
  let slack_read_error ~what (error : Slack_rest_client.error) =
    discord_tool_error
      ~code:(Keeper_slack_thread_read.error_code_of_rest_error error)
      (Format.asprintf "Slack %s read failed: %a" what Slack_rest_client.pp_error error)
  ;;

  (* The REST callback only reports a boolean. The read guard distinguishes
     an expired verification from withdrawal when it returns to the Keeper. *)
  let pp_slack_read_diagnostic fmt (error : Slack_rest_client.error) =
    match error with
    | Delivery_withdrawn -> Format.pp_print_string fmt "Slack read access could not be confirmed"
    | Network _ | Http_status _ | Slack_api _ | Other _ -> Slack_rest_client.pp_error fmt error
  ;;

  (* Check the originating turn and token at every request and after
     rendering the page, which can wait on additional user lookups. *)
  let with_slack_read ~keeper ~continuation_channel ~what read =
    match continuation_channel with
    | Some (Keeper_continuation_channel.Slack _ as route) ->
      (match Slack_sender_access.with_verified_read ~keeper ~clock:(Eio_context.get_clock_opt ())
               route read with
       | Ok result -> result
       | Error Read_withdrawn -> slack_read_error ~what Slack_rest_client.Delivery_withdrawn
       | Error Read_verification_timed_out ->
         discord_tool_error ~code:Tool_args.Timeout
           "Slack app verification did not finish before the read deadline."
       | Error Read_unavailable ->
         discord_tool_error ~code:Tool_args.External_service_unavailable
           "Slack access could not be verified. Try again when the app and accounts are available.")
    | None
    | Some (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
      match Slack_apps.bot_token_for ~keeper_name:keeper with
      | Error (Slack_app.App_unreachable reason) ->
        channel_selection_failure (No_channel_binding (Slack_app.unreachable_to_string reason))
      | Error ((Slack_app.Slack_disabled | Slack_config_invalid _) as token_error) ->
        discord_tool_error
          ~code:Tool_args.Auth_required
          ("no Slack bot token: " ^ Slack_app.token_error_to_string token_error)
      | Ok token ->
        let authorize = authorize_slack_tool ~keeper ~token ~continuation_channel in
        let withdrawn () = slack_read_error ~what Slack_rest_client.Delivery_withdrawn in
        if not (authorize ()) then withdrawn ()
        else
          let result = read ~token ~authorize in
          if authorize () then result else withdrawn ()
  ;;

  let names_slack = function
    | Some word ->
      Keeper_continuation_channel.kind_of_channel_word word
      = Keeper_continuation_channel.Kind_slack
    | None -> false
  ;;

  (* The writer's workspace of a thread message that names none, from
     [users.info]. All lookups of one read share one Slack call's time limit,
     so a thread of many writers adds at most that much to the read; a writer
     asked after it runs out, or whose lookup fails, keeps no workspace and no
     link can find them. [unfilled] lists those writers with the reason. *)
  let slack_writer_team_lookup ~base_dir ~token ~authorize =
    let clock = Eio_context.get_clock_opt () in
    let deadline =
      Option.map
        (fun clock -> clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
        clock
    in
    let missed = ref [] in
    let reported_miss : (string, unit) Hashtbl.t = Hashtbl.create 8 in
    let info_cache : (string, (Slack_rest_client.user_info_ok, string) result) Hashtbl.t =
      Hashtbl.create 8
    in
    let miss user_id reason =
      if not (Hashtbl.mem reported_miss user_id) then (
        Hashtbl.replace reported_miss user_id ();
        missed := (user_id, reason) :: !missed);
      None
    in
    let lookup_user_info ~user_id =
      match Hashtbl.find_opt info_cache user_id with
      | Some cached -> cached
      | None ->
        let time_left =
          Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
        in
        (match time_left with
         | Some left when left <= 0. -> Error "the lookup time ran out"
         | Some _ | None ->
           (match
              Slack_rest_client.users_info ~authorize ?clock ?timeout_sec:time_left ~token ~user_id ()
            with
            | Error error ->
              let reason =
                "users.info: " ^ Format.asprintf "%a" pp_slack_read_diagnostic error
              in
              Hashtbl.replace info_cache user_id (Error reason);
              Error reason
            | Ok info ->
              Hashtbl.replace info_cache user_id (Ok info);
              Ok info))
    in
    let team_of ~user_id =
      match lookup_user_info ~user_id with
      | Error reason -> miss user_id reason
      | Ok info ->
        (match Slack_user_kind.of_user_info info with
         | Slack_user_kind.Person { team_id } -> Some team_id
         | Slack_user_kind.Bot -> None
         | Slack_user_kind.Unknown ->
           miss user_id "users.info left out is_bot or team_id")
    in
    let user_name_of ~user_id =
      let user_id = String.trim user_id in
      if not (Keeper_surface_post.valid_slack_user_id user_id) then None
      else
        let connector = Channel_gate_slack_state.channel in
        let scope = Keeper_connector_names.Person in
        let live =
          match lookup_user_info ~user_id with
          | Ok info -> Slack_user_directory.label_of_user_info info
          | Error _ -> None
        in
        match live with
        | Some name ->
          Keeper_connector_names.remember ~base_dir ~connector ~scope ~id:user_id
            ~name ();
          live
        | None ->
          (* The name seen before stands in where this lookup names no one. *)
          Keeper_connector_names.recall ~base_dir ~connector ~scope ~id:user_id
    in
    team_of, user_name_of, fun () -> List.rev !missed
  ;;

  (* One page of Slack messages for a Keeper: the channel chosen as for a
     reaction, the bot token of the Keeper's own app, the writers' workspaces
     filled in,
     each writer's standing to the turn's [principal], and [fields] of the page.
     [what] names the read in the log and in the error; [scope] adds what the
     log line needs beyond the channel. *)
  let slack_page_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal
      ~what ~scope ~requested_channel ~limit ~fetch ~fields =
    with_slack_read ~keeper:meta.name ~continuation_channel ~what @@ fun ~token ~authorize ->
    match slack_reaction_channel ~meta requested_channel with
    | Error selection_error -> channel_selection_failure selection_error
    | Ok channel_id ->
      (* The page is read with the Keeper's own app's token, so mentions read
         by that app's channel names. *)
         let limit =
           Keeper_surface_read.normalize_limit
             (Option.value limit ~default:Keeper_surface_read.default_limit)
         in
         (match fetch ~authorize ~token ~channel_id ~limit with
          | Error error ->
            Log.Keeper.warn
              ~keeper_name:meta.name
              "slack_%s_read failed channel=%s%s: %s"
              what
              channel_id
              scope
              (Format.asprintf "%a" pp_slack_read_diagnostic error);
            slack_read_error ~what error
          | Ok page ->
            Keeper_surface_post.record_observed_slack_channel_users
              ~keeper_name:meta.name ~channel_id
              (Keeper_slack_thread_read.observed_user_ids page);
            let team_of, user_name_of, unfilled =
              slack_writer_team_lookup ~base_dir ~token ~authorize
            in
            let page = Keeper_slack_thread_read.with_writer_teams ~team_of page in
            let read_writers = Keeper_slack_thread_read.page_writers ~team_of page in
            (match unfilled () with
             | [] -> ()
             | (user_id, reason) :: _ as missed ->
               Log.Keeper.warn
                 ~keeper_name:meta.name
                 "slack_%s_read channel=%s: %d writer(s) without a workspace, \
                  first user=%s: %s"
                 what
                 channel_id
                 (List.length missed)
                 user_id
                 reason);
            Log.Keeper.info
              ~keeper_name:meta.name
              "slack_%s_read channel=%s%s count=%d"
              what
              channel_id
              scope
              (List.length page.Slack_rest_client.messages);
            let facts =
              Outside_text_writer.read_facts
                (Runtime_account_access.keeper_access_environment ())
                ~keeper:meta.name
            in
            let writer message =
              Outside_text_writer.writer_label
                (Outside_text_writer.writer
                   facts
                   principal
                   (Keeper_slack_thread_read.message_writer message))
            in
            Keeper_tool_execution.success
              (Yojson.Safe.to_string
                 (Tool_args.ok_assoc
                    (fields
                       ~channel_id
                       ~writer
                       ~user_name:user_name_of
                       ~usergroup:(fun ~usergroup_id ->
                         Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id)
                       ~channel:(fun ~channel_id ->
                         Keeper_slack_channel_names.recall ~keeper_name:meta.name ~channel_id)
                       page)))
            |> Keeper_tool_execution.with_read_writers read_writers)
  ;;

  (* What a Slack read of a thread or a channel takes besides its own field:
     the channel, the page size and the cursor of the page before. *)
  let slack_read_args ~mode args =
    match
      ( strict_string_opt "surface" args
      , strict_string_opt "channel_id" args
      , strict_int_opt "limit" args
      , strict_string_opt "cursor" args )
    with
    | Error message, _, _, _
    | _, Error message, _, _
    | _, _, Error message, _
    | _, _, _, Error message -> Error message
    | Ok surface, Ok channel_id, Ok limit, Ok cursor ->
      if not (names_slack surface)
      then Error (Printf.sprintf "mode='%s' reads Slack and requires surface='slack'" mode)
      else if cursor = Some ""
      then Error "cursor must not be empty; leave it out to read the first page"
      else Ok (channel_id, limit, cursor)
  ;;

  let handle_slack_thread_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
    match slack_read_args ~mode:"thread" args, strict_string_opt "thread_ts" args with
    | Error message, _ | _, Error message ->
      discord_tool_error ~code:Tool_args.Validation_error message
    | Ok (requested_channel, limit, cursor), Ok thread_ts ->
      (match Option.map Slack_ts.of_string thread_ts with
       | None ->
         discord_tool_error
           ~code:Tool_args.Validation_error
           "thread_ts is required for mode='thread'"
       | Some (Error message) ->
         discord_tool_error ~code:Tool_args.Validation_error ("thread_ts: " ^ message)
       | Some (Ok thread_ts) ->
         let thread_ts_raw = Slack_ts.to_string thread_ts in
         slack_page_read
           ~base_dir
           ~meta
           ~continuation_channel
           ~principal
           ~what:"thread"
           ~scope:(" thread_ts=" ^ thread_ts_raw)
           ~requested_channel
           ~limit
           ~fetch:(fun ~authorize ~token ~channel_id ~limit ->
             Slack_rest_client.conversations_replies ~authorize
               ?clock:(Eio_context.get_clock_opt ())
               ~token
               ~channel_id
               ~thread_ts:thread_ts_raw
               ~limit
               ?cursor
               ())
           ~fields:(fun ~channel_id ~writer ~user_name ~usergroup ~channel page ->
             Keeper_slack_thread_read.result_fields ~channel_id ~thread_ts ~writer
               ~user_name ~usergroup ~channel page))
  ;;

  (* [keeper_surface_read] with mode "messages" on Slack: a channel's recent
     messages, newest first, read from Slack when the Keeper asks, as a
     thread is. A thread's replies stay out of a channel's page; the Keeper
     reads them with mode "thread". *)
  let handle_slack_channel_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
    match slack_read_args ~mode:"messages" args with
    | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
    | Ok (requested_channel, limit, cursor) ->
      slack_page_read
        ~base_dir
        ~meta
        ~continuation_channel
        ~principal
        ~what:"channel"
        ~scope:""
        ~requested_channel
        ~limit
        ~fetch:(fun ~authorize ~token ~channel_id ~limit ->
          Slack_rest_client.channel_messages ~authorize
            ?clock:(Eio_context.get_clock_opt ())
            ~token
            ~channel_id
            ~limit
            ?cursor
            ())
        ~fields:(fun ~channel_id ~writer ~user_name ~usergroup ~channel page ->
          Keeper_slack_thread_read.channel_result_fields ~channel_id ~writer
            ~user_name ~usergroup ~channel page)
  ;;

  let handle_slack_emoji_read ~(meta : keeper_meta) ~continuation_channel ~args =
    match strict_string_opt "query" args with
    | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
    | Ok query ->
      with_slack_read ~keeper:meta.name ~continuation_channel ~what:"emoji" (fun ~token ~authorize ->
         (match
            Slack_rest_client.emoji_list ~authorize ?clock:(Eio_context.get_clock_opt ()) ~token ()
          with
          | Error error ->
            Log.Keeper.warn
              ~keeper_name:meta.name
              "slack_emoji_read failed: %s"
              (Format.asprintf "%a" pp_slack_read_diagnostic error);
            slack_read_error ~what:"emoji" error
          | Ok emojis ->
            Log.Keeper.info
              ~keeper_name:meta.name
              "slack_emoji_read count=%d"
              (List.length emojis);
            Keeper_tool_execution.success
              (Yojson.Safe.to_string
                 (Tool_args.ok_assoc (Keeper_slack_emoji_read.result_fields ?query emojis)))))
  ;;

  (* A [surface] that is no string is left to the Discord read, which refuses it. *)
  let asks_slack args =
    match strict_string_opt "surface" args with
    | Ok surface -> names_slack surface
    | Error _ -> false
  ;;

  (* Local history can already contain messages from the next installation.
     A Slack turn keeps its original registration even for this offline read.
     Other sources can consult their own history while the connector is down. *)
  let with_local_read ~keeper ~continuation_channel ~args read =
    match continuation_channel with
    | Some (Keeper_continuation_channel.Slack _) ->
      if asks_slack args then
        with_slack_read ~keeper ~continuation_channel ~what:"history"
          (fun ~token:_ ~authorize:_ -> read ())
      else read ()
    | None
    | Some (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
      read ()
  ;;

  let handle_surface_read_with_outcome ~config ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
    match
      discord_validate_unique_object ~context:"keeper_surface_read arguments" args
    with
    | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
    | Ok () ->
      (match surface_read_mode_of_args args with
       | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
       | Ok Emojis when asks_slack args -> handle_slack_emoji_read ~meta ~continuation_channel ~args
       | Ok Messages when asks_slack args ->
         handle_slack_channel_read ~base_dir:config.Workspace.base_path ~meta ~continuation_channel ~principal ~args
       | Ok
           (( Discord_channel | Messages | Discord_members | Discord_member
            | Emojis | Discord_roles | Discord_channels ) as mode) ->
         handle_discord_surface_read ~meta ~args ~mode
       | Ok Slack_thread ->
         handle_slack_thread_read ~base_dir:config.Workspace.base_path ~meta ~continuation_channel ~principal ~args
       | Ok Local_lane ->
         with_local_read ~keeper:meta.name ~continuation_channel ~args @@ fun () ->
         let cursor =
           if Option.is_some (Json_util.assoc_member_opt "before" args) then
             Error "local history uses cursor from the previous response, not before"
           else
             match strict_string_opt "cursor" args with
             | Error _ as error -> error
             | Ok None -> Ok None
             | Ok (Some encoded) ->
               Keeper_chat_history_page.cursor_of_string encoded
               |> Result.map Option.some
               |> Result.map_error Keeper_chat_history_page.error_to_string
         in
         (match cursor with
         | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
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
             Keeper_chat_store.load_history_page_result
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
             discord_tool_error ~code (Keeper_chat_history_page.error_to_string error)
           | Ok page ->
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
                Keeper_tool_execution.success body
                |> Keeper_tool_execution.with_read_writers
                     (Keeper_surface_read.lane_writers ~surface page @ replay_writers)
              | Error refusal ->
                Keeper_tool_execution.failure
                  ~class_:Tool_result.Policy_rejection
                  (Keeper_tool_shared_runtime.error_json refusal))))
  ;;

  (* Both reactions and session controls carry the REST client's evidence
     when the transport fails, including a veto before a send or a retry. *)
  let slack_reaction_disposition = function
    | Slack_rest_client.Rate_limited _ | Slack_rest_client.Rejected _ ->
      Tool_result.Proven_pre_effect
    | Slack_rest_client.Server_error _ -> Tool_result.Effect_outcome_unknown
    | Slack_rest_client.Transport error -> Keeper_chat_slack.effect_disposition error
  ;;

  (* Whether Discord applied a request that answered with an error. A reaction
     and a thread start are one request each, so nothing is applied in parts. *)
  let discord_single_request_disposition = function
    | Channel_gate_discord_state.Missing_token -> Tool_result.Proven_pre_effect
    | Channel_gate_discord_state.Rest_error error ->
      if Discord_rest_client.rejected_before_effect error
      then Tool_result.Proven_pre_effect
      else Tool_result.Effect_outcome_unknown
    | Channel_gate_discord_state.Partially_posted _ -> Tool_result.Effect_outcome_unknown
  ;;

  let discord_react ~authorize ~channel_id ~message_id ~emoji =
    Channel_gate_discord_state.add_reaction ~authorize ?clock:(Eio_context.get_clock_opt ())
      ~channel_id ~message_id ~emoji ()
  ;;

  (* Both entry points capture the conversation's parent before the Gate. A
     retry must check that same route even if the gateway registry changes. *)
  let replay_connector_reaction
        ~config
        ~(meta : keeper_meta)
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ~discord_react
        (reaction : Keeper_surface_reaction.reaction)
    =
    let fail ~class_ ~effect_disposition message =
      Keeper_tool_execution.failure
        ~class_
        ~effect_disposition
        (Keeper_surface_post.error_json message)
    in
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation:Keeper_gate.connector_reaction_gate_operation
      ~input:(Keeper_surface_reaction.gate_input reaction)
      ~call_summary:(Some (Keeper_surface_reaction.call_summary reaction))
    @@ fun _ ->
    (* The binding is read again after approval: a channel unbound while the
       approval waited gets no reaction. *)
    match reaction with
    | Keeper_surface_reaction.Discord { channel_id; message_id; emoji } ->
      let requested = Discord_rest_client.snowflake_to_string channel_id in
      (match discord_reaction_channel ~meta ?continuation_channel (Some requested) with
       | Error selection_error -> channel_selection_refusal selection_error
       | Ok (_ : string) ->
         (match
            discord_react
              ~authorize:(discord_recipient ~base_path:config.Workspace.base_path
                ~keeper_name:meta.name ~continuation_channel ~channel_id:requested)
              ~channel_id
              ~message_id
              ~emoji
          with
          | Ok () ->
            Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
          | Error send_error ->
            let detail =
              Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
            in
            fail
              ~class_:Tool_result.Runtime_failure
              ~effect_disposition:(discord_single_request_disposition send_error)
              ("discord reaction failed: " ^ detail)))
    | Keeper_surface_reaction.Slack { channel_id; message_ts; emoji } ->
      (match slack_reaction_channel ~meta ?continuation_channel (Some channel_id) with
       | Error selection_error -> channel_selection_refusal selection_error
       | Ok (_ : string) ->
         (match Slack_apps.bot_token_for ~keeper_name:meta.name with
          | Error token_error ->
            fail
              ~class_:Tool_result.Runtime_failure
              ~effect_disposition:Tool_result.Proven_pre_effect
              ("slack reaction failed: no Slack bot token: "
               ^ Slack_app.token_error_to_string token_error)
          | Ok token ->
            (match
               Slack_rest_client.add_reaction
                 ~authorize:(authorize_slack_tool ~check:Slack_sender_access.authorize_action
                                ~keeper:meta.name ~token ~continuation_channel)
                 ?clock:(Eio_context.get_clock_opt ())
                 ~token
                 ~channel_id
                 ~timestamp:message_ts
                 ~name:emoji
                 ()
             with
             | Ok
                 (Slack_rest_client.Reaction_added
                 | Slack_rest_client.Reaction_already_present) ->
               Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
             | Error reaction_error ->
               let detail = Slack_rest_client.add_reaction_error_reason reaction_error in
               fail
                 ~class_:Tool_result.Runtime_failure
                 ~effect_disposition:(slack_reaction_disposition reaction_error)
                 ("slack reaction failed: " ^ detail))))
  ;;

  let replay_connector_reaction_with_sender
        ~config ~meta ?continuation_channel ?gate_context ?gate_grant ~discord_react reaction =
    let continuation_channel = match reaction with
      | Keeper_surface_reaction.Discord _ ->
        Option.map normalize_discord_continuation_channel continuation_channel
      | Keeper_surface_reaction.Slack _ -> continuation_channel
    in
    replay_connector_reaction ~config ~meta ?continuation_channel ?gate_context ?gate_grant
      ~discord_react reaction
  ;;

  let replay_connector_reaction_with_outcome =
    replay_connector_reaction_with_sender ~discord_react
  ;;

  let resolve_reaction ~meta ~continuation_channel ~args =
    let refuse message =
      Error (Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
               ~effect_disposition:Tool_result.Proven_pre_effect
               (Keeper_surface_post.error_json message))
    in
    match Keeper_surface_reaction.request_of_args args with
    | Error message -> refuse message
    | Ok (Keeper_surface_reaction.Discord_request { channel_id; message_id; emoji }) ->
      let continuation_channel = Option.map normalize_discord_continuation_channel continuation_channel in
      (match discord_reaction_channel ~meta ?continuation_channel channel_id with
       | Error selection_error -> Error (channel_selection_refusal selection_error)
       | Ok channel_id ->
         (match Discord_rest_client.snowflake_of_string channel_id with
          | Error message -> refuse ("channel_id: " ^ message)
          | Ok channel_id ->
            Ok (Keeper_surface_reaction.Discord { channel_id; message_id; emoji })))
    | Ok (Keeper_surface_reaction.Slack_request { channel_id; message_ts; emoji }) ->
      (match slack_reaction_channel ~meta ?continuation_channel channel_id with
       | Error selection_error -> Error (channel_selection_refusal selection_error)
       | Ok channel_id ->
         Ok (Keeper_surface_reaction.Slack { channel_id; message_ts; emoji }))
  ;;

  let handle_surface_react_with_outcome ~config ~meta ?continuation_channel
        ?gate_context ?gate_grant ~args () =
    match resolve_reaction ~meta ~continuation_channel ~args with
    | Error refusal -> refusal
    | Ok reaction ->
      replay_connector_reaction_with_outcome ~config ~meta ?continuation_channel
        ?gate_context ?gate_grant reaction
  ;;

  (* The channel a thread starts in: the one asked for, else the channel of the
     conversation in hand, else the only bound one. A thread starts from a message
     in a channel, never inside another thread. *)
  let discord_thread_start_channel ~meta ?continuation_channel requested =
    let conversation_channel, conversation_thread =
      match Option.map normalize_discord_continuation_channel continuation_channel with
      | Some
          (Keeper_continuation_channel.Discord { channel_id; parent_channel_id; _ }) ->
        Some channel_id, Option.map (fun _ -> channel_id) parent_channel_id
      | Some
          ( Keeper_continuation_channel.Dashboard _
          | Keeper_continuation_channel.Slack _
          | Keeper_continuation_channel.Telegram _
          | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _
          | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ )
      | None -> None, None
    in
    let target =
      match requested with
      | Some _ -> requested
      | None -> conversation_channel
    in
    match target with
    | Some channel_id
      when Option.equal String.equal conversation_thread (Some channel_id)
           || Option.is_some
                (Channel_gate_discord_state.parent_channel_of_thread ~channel_id) ->
      Error
        (Invalid_channel_request
           (Printf.sprintf
              "channel_id %S is a thread; a thread cannot start inside a thread"
              channel_id))
    | Some _ | None -> discord_bound_channel_of ~meta target
  ;;

  let replay_connector_thread_with_outcome
        ~config
        ~(meta : keeper_meta)
        ?continuation_channel
        ?gate_context
        ?gate_grant
        (thread : Keeper_surface_thread.thread)
    =
    let fail ~class_ ~effect_disposition message =
      Keeper_tool_execution.failure
        ~class_
        ~effect_disposition
        (Keeper_surface_post.error_json message)
    in
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation:Keeper_gate.connector_thread_gate_operation
      ~input:(Keeper_surface_thread.gate_input thread)
      ~call_summary:(Some (Keeper_surface_thread.call_summary thread))
    @@ fun _ ->
    (* The binding is read again after approval: a channel unbound while the
       approval waited gets no thread. *)
    let channel_id = Discord_rest_client.snowflake_to_string thread.channel_id in
    match discord_thread_start_channel ~meta ?continuation_channel (Some channel_id) with
    | Error selection_error -> channel_selection_refusal selection_error
    | Ok (_ : string) ->
      let authorize () =
        let open Result.Syntax in
        let* () = discord_recipient ~base_path:config.Workspace.base_path ~keeper_name:meta.name
            ~continuation_channel ~channel_id () in
        Discord_rest_client.permission (not (Channel_gate_discord_state.is_known_thread ~channel_id))
      in
      (match
         Channel_gate_discord_state.start_thread ~authorize
           ?clock:(Eio_context.get_clock_opt ())
           ~channel_id:thread.channel_id
           ~message_id:thread.message_id
           ~name:thread.name
           ()
       with
       | Ok thread_id ->
         Keeper_tool_execution.success (Keeper_surface_thread.result_json thread ~thread_id)
       | Error send_error ->
         let detail =
           Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
         in
         fail
           ~class_:Tool_result.Runtime_failure
           ~effect_disposition:(discord_single_request_disposition send_error)
           ("discord thread start failed: " ^ detail))
  ;;

  let handle_surface_start_thread_with_outcome
        ~config
        ~(meta : keeper_meta)
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ~args
        ()
    =
    let refuse ~class_ message =
      Keeper_tool_execution.failure
        ~class_
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    in
    (* The name reaches Discord and the approval record, so secrets are masked
       before the Gate input is built, as for post content. *)
    let redacted_name name =
      let redaction =
        Keeper_secret_redaction.snapshot
          ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name
      in
      Discord_rest_client.thread_name_of_string
        (Keeper_secret_redaction.redact_text
           redaction
           (Discord_rest_client.thread_name_to_string name))
    in
    match Keeper_surface_thread.request_of_args args with
    | Error message -> refuse ~class_:Tool_result.Policy_rejection message
    | Ok { Keeper_surface_thread.channel_id; message_id; name } ->
      (match
         ( redacted_name name
         , discord_thread_start_channel ~meta ?continuation_channel channel_id )
       with
       | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
       | Ok _, Error selection_error -> channel_selection_refusal selection_error
       | Ok name, Ok channel_id ->
         (match Discord_rest_client.snowflake_of_string channel_id with
          | Error message ->
            refuse ~class_:Tool_result.Policy_rejection ("channel_id: " ^ message)
          | Ok channel_id ->
            replay_connector_thread_with_outcome
              ~config
              ~meta
              ?continuation_channel
              ?gate_context
              ?gate_grant
              { Keeper_surface_thread.channel_id; message_id; name }))
  ;;

  let slack_stream_disposition = function
    | Slack_chat_stream.Not_in_streaming_state
    | Slack_chat_stream.Stopped_by_user
    | Slack_chat_stream.Streaming_mode_mismatch
    | Slack_chat_stream.Rate_limited _
    | Slack_chat_stream.Rejected _ ->
      Tool_result.Proven_pre_effect
    | Slack_chat_stream.Server_error _ -> Tool_result.Effect_outcome_unknown
    | Slack_chat_stream.Transport error -> Keeper_chat_slack.effect_disposition error
  ;;

  let slack_session_thread_ts ?continuation_channel ~channel_id requested =
    match requested with
    | Some thread_ts ->
      let trimmed = String.trim thread_ts in
      if String.equal trimmed "" then Error "thread_ts must not be empty"
      else Ok trimmed
    | None ->
      (match continuation_channel with
       | Some
           (Keeper_continuation_channel.Slack
              { channel_id = cont_channel_id; thread_ts = Some cont_thread_ts; _ })
         when String.equal cont_channel_id channel_id
              && not (String.equal (String.trim cont_thread_ts) "") ->
         Ok cont_thread_ts
       | Some
           ( Keeper_continuation_channel.Slack _
           | Keeper_continuation_channel.Dashboard _
           | Keeper_continuation_channel.Discord _
           | Keeper_continuation_channel.Telegram _
           | Keeper_continuation_channel.Imessage _
           | Keeper_continuation_channel.Gate _
           | Keeper_continuation_channel.Keeper _
           | Keeper_continuation_channel.Unrouted _ )
       | None ->
         Error
           "thread_ts is required when not acting on the active Slack session thread")
  ;;

  let default_slack_session_exec ~authorize ~token (control : Keeper_surface_slack_session.session_control) =
    let clock = Eio_context.get_clock_opt () in
    match control.action with
    | Keeper_surface_slack_session.Rename { title } ->
      Slack_chat_stream.rename_session ~authorize ?clock ~wait:Slack_chat_stream.Wait_once
        ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts ~title ()
    | Keeper_surface_slack_session.Close ->
      Slack_chat_stream.set_session_status ~authorize ?clock ~wait:Slack_chat_stream.Wait_once
        ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts
        ~status:Slack_chat_stream.Session_closed ()
  ;;

  let replay_connector_slack_session_impl
        ~config
        ~(meta : keeper_meta)
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ?exec
        (control : Keeper_surface_slack_session.session_control)
    =
    let fail ~class_ ~effect_disposition message =
      Keeper_tool_execution.failure
        ~class_
        ~effect_disposition
        (Keeper_surface_post.error_json message)
    in
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation:Keeper_gate.connector_slack_session_gate_operation
      ~input:(Keeper_surface_slack_session.gate_input control)
      ~call_summary:(Some (Keeper_surface_slack_session.call_summary control))
    @@ fun _ ->
    (* Re-check reachability after Gate approval so a Keeper whose own app
       closed while approval waited makes no Slack session change. *)
    match
      slack_reaction_channel ~meta ?continuation_channel (Some control.channel_id)
    with
    | Error selection_error -> channel_selection_refusal selection_error
    | Ok (_ : string) ->
      (match Slack_apps.bot_token_for ~keeper_name:meta.name with
       | Error token_error ->
         fail
           ~class_:Tool_result.Runtime_failure
           ~effect_disposition:Tool_result.Proven_pre_effect
           ("slack session control failed: no Slack bot token: "
            ^ Slack_app.token_error_to_string token_error)
       | Ok token ->
         let exec =
           match exec with
           | Some send -> send
           | None ->
             default_slack_session_exec
               ~authorize:(authorize_slack_tool ~check:Slack_sender_access.authorize_action
                                ~keeper:meta.name ~token ~continuation_channel)
         in
         let send () = exec ~token control in
         let result =
           match control.action with
           | Keeper_surface_slack_session.Close ->
             Slack_session_turn.close ~keeper_name:meta.name ~token
               ~channel_id:control.channel_id ~thread_ts:control.thread_ts send
           | Keeper_surface_slack_session.Rename _ -> send ()
         in
         (match result with
          | Ok () ->
            Keeper_tool_execution.success
              (Keeper_surface_slack_session.result_json control)
          | Error stream_error ->
            let detail = Slack_chat_stream.keeper_reason stream_error in
            fail
              ~class_:Tool_result.Runtime_failure
              ~effect_disposition:(slack_stream_disposition stream_error)
              ("slack session control failed: " ^ detail)))
  ;;

  let replay_connector_slack_session_with_outcome
        ~config
        ~meta
        ?continuation_channel
        ?gate_context
        ?gate_grant
        control
    =
    replay_connector_slack_session_impl
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      control
  ;;

  let resolve_slack_session ~config ~(meta : keeper_meta) ~continuation_channel ~args =
    let refuse ~class_ message =
      Error (Keeper_tool_execution.failure ~class_
               ~effect_disposition:Tool_result.Proven_pre_effect
               (Keeper_surface_post.error_json message))
    in
    let redact_action = function
      | Keeper_surface_slack_session.Close -> Ok Keeper_surface_slack_session.Close
      | Keeper_surface_slack_session.Rename { title } ->
        let redaction =
          Keeper_secret_redaction.snapshot
            ~base_path:config.Workspace.base_path
            ~keeper_name:meta.name
        in
        Result.map
          (fun title -> Keeper_surface_slack_session.Rename { title })
          (Keeper_surface_slack_session.normalize_title
             (Keeper_secret_redaction.redact_text redaction title))
    in
    match Keeper_surface_slack_session.request_of_args args with
    | Error message -> refuse ~class_:Tool_result.Policy_rejection message
    | Ok { Keeper_surface_slack_session.channel_id; thread_ts; action } ->
      (match
         ( redact_action action
         , slack_reaction_channel ~meta ?continuation_channel channel_id )
       with
       | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
       | Ok _, Error selection_error -> Error (channel_selection_refusal selection_error)
       | Ok action, Ok channel_id ->
         (match slack_session_thread_ts ?continuation_channel ~channel_id thread_ts with
          | Error message -> refuse ~class_:Tool_result.Policy_rejection message
          | Ok thread_ts ->
            (* A title is text the person sees; closing writes none. *)
            let taken =
              match action with
              | Keeper_surface_slack_session.Close -> Ok ()
              | Keeper_surface_slack_session.Rename { title = (_ : string) } ->
                channel_takes_text ~meta ~continuation_channel channel_id
            in
            Result.map
              (fun () -> { Keeper_surface_slack_session.channel_id; thread_ts; action })
              taken))
  ;;

  let handle_surface_slack_session_with_outcome ~config ~meta ?continuation_channel
        ?gate_context ?gate_grant ~args () =
    match resolve_slack_session ~config ~meta ~continuation_channel ~args with
    | Error refusal -> refusal
    | Ok control ->
      replay_connector_slack_session_with_outcome ~config ~meta ?continuation_channel
        ?gate_context ?gate_grant control
  ;;

  (* Only a host question post supplies the recorded [ask]. A Keeper cannot
     supply [ask_id] or inject its own controls through tool arguments. *)
  let with_surface_post
        ~reject
        ~resolved
        ~config
        ~(meta : keeper_meta)
        ?turn_ref
        ?continuation_channel
        ?gate_context
        ?gate_grant
        ?ask
        ~args
        ()
    =
    let fail ~class_ ~effect_disposition payload =
      reject (Keeper_tool_execution.failure ~class_ ~effect_disposition payload)
    in
    let surface = String.trim (Safe_ops.json_string ~default:"" "surface" args) in
    let content = Safe_ops.json_string ~default:"" "content" args in
    let continuation_channel =
      Option.map normalize_discord_continuation_channel continuation_channel
    in
    let redaction =
      Keeper_secret_redaction.snapshot
        ~base_path:config.Workspace.base_path
        ~keeper_name:meta.name
    in
    let ask_id = Option.map (fun (a : Keeper_ask.ask) -> a.ask_id) ask in
    let safe_content = Keeper_secret_redaction.redact_text redaction content in
    let channel_id =
      match String.trim (Safe_ops.json_string ~default:"" "channel_id" args) with
      | "" -> None
      | id -> Some id
    in
    let supplied field =
      match args with
      | `Assoc fields -> List.mem_assoc field fields
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
    in
    if supplied Keeper_post_uploads.field then
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json (Keeper_post_uploads.field ^ " is assigned by MASC"))
    else if supplied Keeper_connector_post_replay.ask_id_field then
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json
           (Printf.sprintf
              "%s is not an argument: only masc's own question post carries it."
              Keeper_connector_post_replay.ask_id_field))
    else if surface = "" then
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json
           "surface is required. Good: surface='dashboard'.")
    else if String.trim content = "" then
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json "content is required and must be non-empty.")
    else if Keeper_continuation_channel.kind_of_channel_word surface
            = Keeper_continuation_channel.Kind_discord
            && not (String.is_valid_utf_8 content) then
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json "Discord content must be valid UTF-8")
    else match Keeper_surface_post.user_mentions_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok mention_user_ids ->
      match Keeper_surface_post.thread_ts_of_args ~surface args with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok requested_thread_ts ->
      match Keeper_surface_post.blocks_of_args ~surface args with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok requested_blocks ->
      let requested_blocks =
        Option.map
          (List.map (Keeper_secret_redaction.redact_json redaction))
          requested_blocks
      in
      let files_result =
        if
          Keeper_continuation_channel.kind_of_channel_word surface
          = Keeper_continuation_channel.Kind_slack
        then
          Result.map
            (fun slack_files -> (Keeper_surface_post.Text_only, slack_files))
            (Keeper_surface_post.slack_files_of_args ~surface args)
        else
          Result.map
            (fun discord_files -> (discord_files, Keeper_surface_post.Slack_text_only))
            (Keeper_surface_post.discord_files_of_args ~surface args)
      in
      match files_result with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok (discord_files, slack_files) ->
      match
        slack_post_blocks_fit ~mention_user_ids ~content:safe_content slack_files
          requested_blocks
      with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok () ->
      match Keeper_surface_post.reply_to_message_id_of_args ~surface args with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok reply_to_message_id ->
      (* Check permissions and document layout before approval or promotion.
         Projection never reads files not explicitly named by this post. *)
      let base_path = config.Workspace.base_path in
      match
        let open Result.Syntax in
        let* document = discord_document_of_args ~surface ~content:safe_content
          ~mention_user_ids ~files:discord_files ~question:(Option.is_some ask)
          ~redact:(Keeper_secret_redaction.redact_json redaction) args in
        let* () = Keeper_discord_post_files.held ~base_path ~keeper:meta.name discord_files in
        let* () = slack_files_held ~base_path ~keeper:meta.name slack_files in
        let ids = match document with
          | Some _ -> []
          | None -> Keeper_post_uploads.discord_ids discord_files @ Keeper_post_uploads.slack_ids slack_files
        in
        let* approved = Keeper_post_uploads.capture ~base_path
          ~redact:(Keeper_secret_redaction.redact_text redaction) ids in
        Ok (document, approved)
      with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok (document, approved) ->
      match
        (if (Keeper_continuation_channel.kind_of_channel_word surface = Keeper_continuation_channel.Kind_discord) then
           Channel_gate_discord_state.bound_targets_result ~keeper_name:meta.name
         else Ok { Channel_gate_discord_state.channels = []; servers = [] })
      with
      | Error detail ->
        fail
          ~class_:Tool_result.Runtime_failure
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json
             (discord_binding_failure detail))
      | Ok { Channel_gate_discord_state.channels = bound_discord_channels
           ; servers = bound_discord_servers } ->
        (* Only a Keeper with a server row has a coverage question to ask. *)
        let discord_server_covers =
          match bound_discord_servers with
          | [] -> None
          | servers ->
            Some
              (fun channel_id ->
                Channel_gate_discord_state.server_covers ~servers ~channel_id)
        in
        let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
        (* A Discord channel reference may arrive as the bound channel's name
            instead of its id. Resolve it here, before target resolution and
            before the gate input is built, so the approved effect and its
            replay both pin the resolved id. Names come from the
            connector_names projection; a keeper's bound channel is in it once
            its first inbound event has arrived. A Keeper posts to Slack
            through its own app by channel id only (RFC
            a-keeper-has-its-own-slack-app §3.6), so a Slack name is not
            resolved. *)
         let channel_id =
           match channel_id with
           | Some requested
             when (match Keeper_continuation_channel.kind_of_channel_word surface with
                   | Keeper_continuation_channel.Kind_discord -> true
                   | Keeper_continuation_channel.Kind_slack
                   | Keeper_continuation_channel.Kind_dashboard
                   | Keeper_continuation_channel.Kind_telegram
                   | Keeper_continuation_channel.Kind_imessage
                   | Keeper_continuation_channel.Kind_keeper
                   | Keeper_continuation_channel.Kind_gate_label _
                   | Keeper_continuation_channel.Kind_blank -> false) ->
             let names =
               Keeper_connector_names.entries
                 ~base_dir:config.Workspace.base_path
                 ~connector:surface
                 ~scope:Keeper_connector_names.Channel
             in
             (* A named channel of a bound server resolves too. *)
             let bound =
               match discord_server_covers with
               | None -> bound_discord_channels
               | Some covers ->
                 bound_discord_channels
                 @ List.filter_map
                     (fun (id, _name) ->
                        if List.mem id bound_discord_channels || not (covers id)
                        then None
                        else Some id)
                     names
             in
             (match
                Keeper_surface_post.resolve_bound_channel_reference
                  ~names ~bound requested
              with
             | Some id -> Some id
             | None -> Some requested)
           | other -> other
         in
         let native_reply =
           match surface, continuation_channel with
           | "telegram", Some (Keeper_continuation_channel.Telegram _ as channel) ->
             Result.map Option.some (Keeper_native_origin_reply.of_continuation channel)
           | "imessage", Some (Keeper_continuation_channel.Imessage {chat_guid;_} as channel) ->
             Result.bind (Channel_gate_imessage_state.reply_target ~chat_guid) (fun destination ->
               Result.map Option.some (Keeper_native_origin_reply.of_continuation
                 ~imessage_destination:destination channel))
           | _, Some (Keeper_continuation_channel.Dashboard _
               | Keeper_continuation_channel.Discord _ | Keeper_continuation_channel.Slack _
               | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
               | Keeper_continuation_channel.Gate _
               | Keeper_continuation_channel.Keeper _ | Keeper_continuation_channel.Unrouted _)
           | _, None -> Ok None in
         match native_reply with
         | Error detail -> fail ~class_:Tool_result.Workflow_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
         | Ok native_reply ->
         let binding = match native_reply with None -> Ok () | Some route ->
           Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route in
         match binding with
         | Error detail -> fail ~class_:Tool_result.Workflow_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
         | Ok () ->
         match
           Keeper_surface_post.resolve_target ~surface ~channel_id ?native_reply
             ?continuation_channel
             ?requested_thread_ts
             ~discord_thread_parent:(fun channel_id ->
               Channel_gate_discord_state.parent_channel_of_thread ~channel_id)
             ?discord_server_covers
             ~slack_reach
             ~bound_discord_channels ()
         with
        (* One string covers a surface this tool does not post to and two
           bound channels with no channel_id (the caller's to correct) as well
           as a surface with no binding (state). Workflow_rejection until
           resolve_target returns a typed reason. *)
        | Error message ->
          fail
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            (Keeper_surface_post.error_json message)
        | Ok target ->
          let taken =
            match target with
            | Keeper_surface_post.To_slack
                { channel_id
                ; thread_ts = (_ : string option)
                ; blocks = (_ : Keeper_surface_post.rich_block list option)
                } -> channel_takes_text ~meta ~continuation_channel channel_id
            | Keeper_surface_post.To_native (_ : Keeper_native_origin_reply.t)
            | Keeper_surface_post.To_dashboard
            | Keeper_surface_post.To_discord { channel_id = (_ : string) } -> Ok ()
          in
          match taken with
          | Error refusal -> reject refusal
          | Ok () ->
          let target = Keeper_surface_post.set_blocks target requested_blocks in
          (* Reading a roster can contact the connector. Only dispatch
             may continue past the resolved, validated destination. *)
          resolved target (fun () ->
          let succeed target payload =
            Keeper_tool_execution.success payload
            |> Keeper_tool_execution.with_surface_post_receipt target
          in
          let fail ~class_ ~effect_disposition payload =
            Keeper_tool_execution.failure ~class_ ~effect_disposition payload
          in
          let messages =
            Keeper_chat_store.load
              ~base_dir:config.Workspace.base_path
              ~keeper_name:meta.name
          in
          let additional_user_ids, slack_channel_members =
            match target with
            | Keeper_surface_post.To_slack { channel_id; _ } ->
              (* Members are read with the Keeper's own app's token, the one
                 the post goes out with. All pages share one Slack call's time
                 limit, so a large channel adds at most that much to the post;
                 a read that runs out rejects the ids it has not found. *)
              let members_among wanted =
                match Slack_apps.bot_token_for ~keeper_name:meta.name with
                | Error token_error ->
                  Error (Slack_rest_client.Other (Slack_app.token_error_to_string token_error))
                | Ok token ->
                  let authorize =
                    authorize_slack_tool ~check:(slack_post_check ask_id)
                      ~keeper:meta.name ~token ~continuation_channel
                  in
                  let clock = Eio_context.get_clock_opt () in
                  let deadline =
                    Option.map
                      (fun clock ->
                         clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
                      clock
                  in
                  Keeper_slack_channel_members.among wanted ~fetch_page:(fun ~cursor ->
                    let time_left =
                      Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
                    in
                    match time_left with
                    | Some left when left <= 0. ->
                      Error (Slack_rest_client.Other "the members read time ran out")
                    | Some _ | None ->
                      Slack_rest_client.conversations_members ~authorize ?clock ?timeout_sec:time_left
                        ~token ~channel_id ~cursor ())
              in
              ( Keeper_external_attention.slack_attention_user_ids ~channel_id
                  (Keeper_external_attention.load_recent_events
                     ~base_path:config.Workspace.base_path ~keeper_name:meta.name)
                @ Keeper_surface_post.observed_slack_channel_users
                    ~keeper_name:meta.name ~channel_id
              , Some members_among )
            | Keeper_surface_post.To_native _
            | Keeper_surface_post.To_dashboard
            | Keeper_surface_post.To_discord _ ->
              [], None
          in
          (match
             Keeper_surface_post.validate_user_mentions_against_roster
               ~additional_user_ids ?slack_channel_members ~target ~messages
               mention_user_ids
           with
           | Error (Keeper_surface_post.Outside_roster message) ->
             fail
               ~class_:Tool_result.Workflow_rejection
               ~effect_disposition:Tool_result.Proven_pre_effect
               (Keeper_surface_post.error_json message)
           | Error (Member_lookup_failed Slack_rest_client.Delivery_withdrawn) ->
             fail
               ~class_:Tool_result.Policy_rejection
               ~effect_disposition:Tool_result.Proven_pre_effect
               (Keeper_surface_post.error_json "This turn cannot verify Slack channel members. Nothing was sent.")
           | Error (Member_lookup_failed ((Network _ | Http_status _ | Slack_api _ | Other _) as error)) ->
             let reason = Format.asprintf "%a" Slack_rest_client.pp_error error in
             Log.Keeper.warn ~keeper_name:meta.name "keeper_surface_post: members not read: %s" reason;
             fail
               ~class_:Tool_result.Runtime_failure
               ~effect_disposition:Tool_result.Proven_pre_effect
               (Keeper_surface_post.error_json ("The Slack channel's members could not be read: " ^ reason))
           | Ok () ->
           match target with
           | Keeper_surface_post.To_native route ->
             let input = `Assoc [
               "connector", `String (Keeper_native_origin_reply.connector route);
               "channel_id", `String (Keeper_native_origin_reply.channel_id route);
               "content", `String safe_content; "mention_user_ids", `List [];
               "native_route", Keeper_native_origin_reply.to_yojson route] in
             replay_connector_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel
               ?gate_context ?gate_grant (Replay_native_post {input;route;content=safe_content})
             |> Keeper_tool_execution.with_surface_post_receipt target
           | Keeper_surface_post.To_dashboard ->
          (match
             Keeper_chat_store.append_assistant_message_result
               ~base_dir:config.Workspace.base_path
               ~keeper_name:meta.name
               ~content:safe_content
               ~surface:(Surface_ref.Dashboard { session_id = None })
               ?turn_ref
               ()
           with
           | Error detail ->
             fail
               ~class_:Tool_result.Runtime_failure
               ~effect_disposition:Tool_result.Effect_outcome_unknown
               (Keeper_surface_post.error_json detail)
           | Ok _ ->
             succeed
               Keeper_surface_post.To_dashboard
               (Keeper_surface_post.ok_json ~surface ()))
           | Keeper_surface_post.To_discord { channel_id } ->
        (match
          let open Result.Syntax in
          let* () = match document with
            | Some doc ->
              Keeper_discord_post_files.validate_document ~base_path ~channel_id
                ?reply_to_message_id doc
            | None ->
              Keeper_discord_post_files.validate_uploads ~approved ~base_path ~content:safe_content
                ?reply_to_message_id ~mention_user_ids discord_files
          in
          Keeper_discord_post_files.promoted ~base_path discord_files
        with
        | Error message ->
          fail
            ~class_:Tool_result.Policy_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            (Keeper_surface_post.error_json message)
        | Ok () ->
        let replay =
          match ask with
          | Some ask ->
            let ask_id = ask.Keeper_ask.ask_id in
            let question = Keeper_ask_discord_message.interactive ~redaction ask in
            let content = match question with None -> safe_content | Some q -> Discord_question.body q in
            Replay_discord_ask_post
              { input =
                  Keeper_connector_post_replay.discord_ask_post_gate_input ~ask_id
                    ~channel_id ~content ?reply_to_message_id ?question ()
              ; ask_id
              ; channel_id
              ; content
              ; reply_to_message_id
              }
          | None ->
            Replay_discord_post
              { input =
                  connector_post_gate_input
                    ~connector:surface
                    ~channel_id
                    ~content:safe_content
                    ~mention_user_ids
                    ?reply_to_message_id
                    ~discord_files
                    ~approved
                    ?document
                    ()
              ; channel_id
              ; content = safe_content
              ; mention_user_ids
              ; document
              ; files = discord_files
              ; approved
              ; reply_to_message_id
              }
        in
        replay_connector_post_with_outcome
          ~config
          ~meta
          ?turn_ref
          ?continuation_channel
          ?gate_context
          ?gate_grant
          replay
        |> Keeper_tool_execution.with_surface_post_receipt target)
           | Keeper_surface_post.To_slack { channel_id; thread_ts; blocks } ->
        (match
           let open Result.Syntax in
           let* () = slack_files_promoted ~base_path:config.Workspace.base_path slack_files in
           match ask, slack_reach with
           | Some ask, Channel_gate_slack_state.Through_own_app { team_id } ->
             slack_question ~redaction ~app_team_id:team_id ~channel_id ~thread_ts ask
           | Some _, Unreachable reason -> Error (Slack_app.unreachable_to_string reason)
           | None, _ ->
             Ok (safe_content, slack_post_blocks ~mention_user_ids ~content:safe_content slack_files blocks)
         with
         | Error message ->
           fail
             ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json message)
         | Ok (safe_content, slack_blocks) ->
           let input =
             connector_post_gate_input
               ~connector:surface
               ~channel_id
               ~content:safe_content
               ~mention_user_ids
               ?thread_ts
               ?ask_id
               ~blocks:slack_blocks
               ~slack_files
               ~approved
               ()
           in
           replay_connector_post_with_outcome
             ~config
             ~meta
             ?turn_ref
             ?continuation_channel
             ?gate_context
             ?gate_grant
             (Replay_slack_post
                { input
                ; ask_id
                ; channel_id
                ; thread_ts
                ; content = safe_content
                ; blocks = slack_blocks
                ; mention_user_ids
                ; files = slack_files
                ; approved
                })
           |> Keeper_tool_execution.with_surface_post_receipt target)))
  ;;

  let surface_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel
        ?gate_context ?gate_grant ?ask ~args () =
    with_surface_post ~reject:Fun.id ~resolved:(fun _ send -> send ())
      ~config ~meta ?turn_ref ?continuation_channel ?gate_context ?gate_grant ?ask ~args ()
  ;;

  let handle_surface_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel
      ?gate_context ?gate_grant ~args () =
    surface_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel ?gate_context
      ?gate_grant ~args ()
  ;;

  let surface_target ~config ~meta ~continuation_channel ~args action =
    let open Result.Syntax in
    match action with
    | `Post ->
      with_surface_post ~reject:Result.error
        ~resolved:(fun target _ -> Ok (`Target target))
        ~config ~meta ?continuation_channel ~args ()
    | `Reaction ->
      let* reaction = resolve_reaction ~meta ~continuation_channel ~args in
      (match reaction with
       | Keeper_surface_reaction.Discord { channel_id; _ } ->
         let channel_id = Discord_rest_client.snowflake_to_string channel_id in
         Ok (`Target (Keeper_surface_post.To_discord { channel_id }))
       | Keeper_surface_reaction.Slack { channel_id; message_ts; _ } ->
         Ok (`Slack_message (channel_id, message_ts)))
    | `Slack_session ->
      let* control = resolve_slack_session ~config ~meta ~continuation_channel ~args in
      Ok (`Target (Keeper_surface_post.To_slack
        { channel_id = control.channel_id; thread_ts = Some control.thread_ts; blocks = None }))
  ;;

  module For_testing = struct
    let replay_connector_reaction_with_sender = replay_connector_reaction_with_sender

    let discord_live_read_view ~mode data =
      match surface_read_mode_of_args (`Assoc [ "mode", `String mode ]) with
      | Error message -> Error message
      | Ok mode ->
        Result.map
          (fun () -> discord_catalog_view mode data)
          (discord_require_shape mode data)

    let slack_files_held = slack_files_held
    let slack_files_promoted = slack_files_promoted
    let slack_post_blocks = slack_post_blocks

    let replay_connector_post_with_senders
          ~config
          ~meta
          ?turn_ref
          ?continuation_channel
          ?gate_grant
          ?discord_document_send
          ?discord_send
          ?slack_send
          ?(slack_question_edit = fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ ->
              Error Slack_rest_client.Delivery_withdrawn)
          ?slack_files_send
          replay
      =
      replay_connector_post_with_senders
        ~config
        ~meta
        ?turn_ref
        ?continuation_channel
        ?gate_grant
        ?discord_document_send
        ?discord_send
        ?slack_send
        ~slack_question_edit
        ?slack_files_send
        replay
    ;;

    let replay_connector_slack_session_with_exec
          ~config
          ~meta
          ?continuation_channel
          ~exec
          control
      =
      replay_connector_slack_session_impl
        ~config
        ~meta
        ?continuation_channel
        ~exec
        control
    ;;
  end
end
