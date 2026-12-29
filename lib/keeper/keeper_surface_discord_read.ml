open Keeper_surface_read_mode

let discord_object_field_string key = function
  | `Assoc fields ->
    (match
       Keeper_surface_call.discord_validate_unique_fields ~context:"Discord response object" fields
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
       Keeper_surface_call.discord_validate_unique_fields ~context:"Discord response object" fields
     with
     | Error message -> Error message
     | Ok () ->
       (match List.assoc_opt key fields with
        | Some (`String value) -> Keeper_surface_call.discord_snowflake ~field value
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
       Keeper_surface_call.discord_validate_unique_fields ~context:"Discord member object" fields
     with
     | Error message -> Error message
     | Ok () ->
       (match List.assoc_opt "user" fields with
        | Some (`Assoc user_fields) ->
          (match
             Keeper_surface_call.discord_validate_unique_fields
               ~context:"Discord member user object" user_fields
           with
           | Error message -> Error message
           | Ok () ->
             (match List.assoc_opt "id" user_fields with
              | Some (`String value) -> Keeper_surface_call.discord_snowflake ~field:"user.id" value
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
  | Local_lane | Message_file | Slack_thread | Slack_templates -> Ok ()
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
  | Messages ->
    (match json with
     | `List messages -> `List (List.map Discord_message_body.history messages)
     | _ -> json)
  | Local_lane | Message_file | Discord_channel | Discord_members | Discord_member
  | Slack_thread | Slack_templates ->
    json
;;

let discord_result_count (data : Yojson.Safe.t) =
  match data with
  | `List values -> Some (List.length values)
  | `Assoc _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ -> None
;;

(* Who wrote what each mode shows. Discord names the author of a message and
   the account of a member. A channel, a role and an emoji come without
   whoever named them. *)
let discord_read_writers mode (data : Yojson.Safe.t) =
  match mode with
  | Messages -> Keeper_discord_read_writers.messages data
  | Discord_members -> Keeper_discord_read_writers.members data
  | Discord_member -> [ Keeper_discord_read_writers.member data ]
  | Discord_channel | Emojis | Discord_roles | Discord_channels
  | Local_lane | Message_file | Slack_thread | Slack_templates ->
    [ Outside_text_laws.Unknown_writer ]
;;

let discord_success ~mode ~resource ~(channel_id : Discord_rest_client.snowflake)
    ?guild_id
    ~writers
    (data : Yojson.Safe.t) =
  let fields : (string * Yojson.Safe.t) list =
    [ "mode", `String (surface_read_mode_label mode)
    ; "resource", `String resource
    ; "scope", `String "bound_channel"
    ; "channel_id", `String (Discord_rest_client.snowflake_to_string channel_id)
    ; "data", data
    ]
    @ (match guild_id with
       | Some id -> [ "guild_id", `String (Discord_rest_client.snowflake_to_string id) ]
       | None -> [])
    @ match discord_result_count data with
      | Some count -> [ "data_count", `Int count ]
      | None -> []
  in
  Keeper_tool_execution.success (Yojson.Safe.to_string (Tool_args.ok_assoc fields))
  |> Keeper_tool_execution.with_read_writers writers
;;

let handle_discord_surface_read ~base_path ~continuation_channel ~(meta : Keeper_meta_contract.keeper_meta) ~args ~mode =
  match Keeper_surface_call.strict_string_opt "surface" args with
  | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (Some "discord") ->
    (match Keeper_surface_call.strict_string_opt "channel_id" args with
     | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
     | Ok requested ->
       (match Keeper_surface_channel.discord_read ~base_path ~meta ~continuation_channel ~requested,
              Keeper_surface_call.discord_token () with
        | Error error, _ -> Keeper_surface_channel.channel_selection_failure error
        | Ok _, Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Auth_required message
        | Ok target, Ok token ->
          let channel_id = target.channel_id in
          let clock = Eio_context.get_clock_opt () in
          let checked call = Keeper_surface_channel.checked_discord_read target ~token call in
          let rest ?guild_id call resource =
            match checked call with
            | Error error ->
              Log.Keeper.warn
                ~keeper_name:meta.name
                "discord_surface_read failed mode=%s resource=%s channel=%s: %s"
                (surface_read_mode_label mode)
                resource
                (Discord_rest_client.snowflake_to_string channel_id)
                (Format.asprintf "%a" Discord_rest_client.pp_error error);
              Keeper_surface_call.discord_rest_error error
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
                 Keeper_surface_call.discord_tool_error ~code:Tool_args.Internal_error message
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
                   ~writers:(discord_read_writers mode data)
                   (discord_catalog_view mode data))
          in
          match mode with
          | Local_lane | Message_file | Slack_thread | Slack_templates ->
            Keeper_surface_call.discord_tool_error ~code:Tool_args.Internal_error
              "invalid Discord read mode"
          | Discord_channel ->
            rest
              (fun () ->
                 Discord_rest_client.get_channel ?clock ~token ~channel_id ())
              "channel"
          | Messages ->
            (match
               Keeper_surface_call.strict_int_opt "limit" args,
               Keeper_surface_call.strict_string_opt "discord_before" args,
               Keeper_surface_call.strict_string_opt "discord_after" args
             with
             | Error message, _, _
             | _, Error message, _
             | _, _, Error message ->
               Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
             | Ok limit, Ok before_raw, Ok after_raw ->
               if Option.is_some before_raw && Option.is_some after_raw then
                 Keeper_surface_call.discord_tool_error
                   ~code:Tool_args.Validation_error
                   "discord_before and discord_after are mutually exclusive"
               else
                 (match
                    Keeper_surface_call.discord_optional_snowflake ~field:"discord_before" before_raw,
                    Keeper_surface_call.discord_optional_snowflake ~field:"discord_after" after_raw
                  with
                  | Error message, _ | _, Error message ->
                    Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
                  | Ok before, Ok after ->
                    let limit =
                      match limit with
                      | Some value -> value
                      | None -> Keeper_surface_read.default_limit
                    in
                    if limit < 1 || limit > 100 then
                      Keeper_surface_call.discord_tool_error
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
               checked (fun () -> Discord_rest_client.get_channel ?clock ~token ~channel_id ())
             with
             | Error error ->
               Log.Keeper.warn
                 ~keeper_name:meta.name
                 "discord_surface_read failed mode=%s resource=channel channel=%s: %s"
                 (surface_read_mode_label mode)
                 (Discord_rest_client.snowflake_to_string channel_id)
                 (Format.asprintf "%a" Discord_rest_client.pp_error error);
               Keeper_surface_call.discord_rest_error error
             | Ok channel ->
               (match discord_channel_guild_id channel with
                | Error message ->
                  Keeper_surface_call.discord_tool_error ~code:Tool_args.Not_found message
                | Ok raw_guild_id ->
                  (match Keeper_surface_call.discord_snowflake ~field:"guild_id" raw_guild_id with
                   | Error message ->
                     Keeper_surface_call.discord_tool_error ~code:Tool_args.Internal_error message
                   | Ok guild_id ->
                     match mode with
                     | Discord_members ->
                       (match
                          Keeper_surface_call.strict_string_opt "query" args,
                          Keeper_surface_call.strict_int_opt "limit" args,
                          Keeper_surface_call.strict_string_opt "discord_after" args
                        with
                        | Error message, _, _
                        | _, Error message, _
                        | _, _, Error message ->
                          Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
                        | Ok query, Ok limit, Ok after_raw ->
                          let searching =
                            match query with
                            | Some value -> value <> ""
                            | None -> false
                          in
                          if searching && Option.is_some after_raw then
                            Keeper_surface_call.discord_tool_error
                              ~code:Tool_args.Validation_error
                              "discord_after cannot be combined with a member search query"
                          else
                            (match
                               Keeper_surface_call.discord_optional_snowflake
                                 ~field:"discord_after" after_raw
                             with
                             | Error message ->
                               Keeper_surface_call.discord_tool_error
                                 ~code:Tool_args.Validation_error message
                             | Ok after ->
                               let limit =
                                 match limit with
                                 | Some value -> value
                                 | None -> Keeper_surface_read.default_limit
                               in
                               if limit < 1 || limit > 1000 then
                                 Keeper_surface_call.discord_tool_error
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
                       (match Keeper_surface_call.strict_string_opt "user_id" args with
                        | Error message ->
                          Keeper_surface_call.discord_tool_error
                            ~code:Tool_args.Validation_error message
                        | Ok None | Ok (Some "") ->
                          Keeper_surface_call.discord_tool_error
                            ~code:Tool_args.Validation_error
                            "user_id is required for mode='member'"
                        | Ok (Some user_id) ->
                          (match Keeper_surface_call.discord_snowflake ~field:"user_id" user_id with
                           | Error message ->
                             Keeper_surface_call.discord_tool_error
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
                     | Local_lane | Message_file | Discord_channel | Messages | Slack_thread
                     | Slack_templates ->
                       Keeper_surface_call.discord_tool_error ~code:Tool_args.Internal_error
                         "invalid Discord read mode")))))
  | Ok _ ->
    Keeper_surface_call.discord_tool_error
      ~code:Tool_args.Validation_error
      (match mode with
       | Emojis -> "mode='emojis' requires surface='slack' or surface='discord'"
       | Messages -> "mode='messages' requires surface='slack' or surface='discord'"
       | Local_lane | Message_file | Discord_channel | Discord_members | Discord_member
       | Discord_roles | Discord_channels | Slack_thread | Slack_templates ->
         "Discord live read modes require surface='discord'")
;;

module For_testing = struct
  let discord_live_read_view ~mode data =
    match surface_read_mode_of_args (`Assoc [ "mode", `String mode ]) with
    | Error message -> Error message
    | Ok mode ->
      Result.map
        (fun () -> discord_catalog_view mode data)
        (discord_require_shape mode data)

  let discord_live_read_writers ~mode data =
    Result.map
      (fun mode -> discord_read_writers mode data)
      (surface_read_mode_of_args (`Assoc [ "mode", `String mode ]))
end
