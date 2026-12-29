open Keeper_meta_contract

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
  Keeper_surface_call.discord_tool_error ~code message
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

type discord_read = {
  channel_id : Discord_rest_client.snowflake;
  authorize : token:string -> Discord_rest_client.authorization;
}

let discord_read ~base_path ~(meta : keeper_meta) ~continuation_channel ~requested =
  let open Result.Syntax in
  (* Only an omitted channel needs the list of possible defaults. A
     server-wide binding by itself says nothing about a channel that is
     assigned to another Keeper. Resolve the actual recipient in both cases. *)
  let* channel_id =
    match requested with
    | Some id -> Ok id
    | None -> discord_bound_channel_of ~meta None
  in
  let* id = Keeper_surface_call.discord_snowflake ~field:"channel_id" channel_id
    |> Result.map_error (fun detail -> Invalid_channel_request detail) in
  let continuation_channel = Option.map normalize_discord_continuation_channel continuation_channel in
  let current = discord_recipient ~base_path ~keeper_name:meta.name ~continuation_channel ~channel_id in
  let* () =
    current () |> Result.map_error (function
      | Discord_rest_client.Withdrawn ->
        Invalid_channel_request (Printf.sprintf
          "No current assignment to this Keeper was found for Discord channel %s. A channel or thread parent assignment takes precedence over a server assignment. For a thread, the gateway may not know its parent yet."
          channel_id)
      | Unverifiable -> Binding_lookup_failed "The Discord channel assignment could not be verified")
  in
  let authorize ~token () =
    let* () = current () in
    Discord_rest_client.permission (Channel_gate_discord_state.current_installation ~base_path ~token)
  in
  Ok { channel_id = id; authorize }
;;

let checked_discord_read target ~token call =
  let open Result.Syntax in
  let authorize = target.authorize ~token in
  let* response = Discord_rest_client.if_authorized ~authorize call in
  Discord_rest_client.if_authorized ~authorize (fun () -> Ok response)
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
