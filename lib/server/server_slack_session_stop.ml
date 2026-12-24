let ( let* ) = Result.bind

type outcome =
  { interrupted : bool
  ; cancelled : int
  }

(* A source that does not decode is not a Slack turn this thread started: the
   Slack gateway writes every source it submits through the same codec. A
   Slack source without its message's ts cannot be placed before the press,
   so it is not stopped. *)
let answers_session ~registration ~team_id ~sender_team_id ~user_id ~channel_id ~thread_ts ~pressed_at source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> false
  | Ok { Keeper_chat_operation_payload.continuation_channel; external_message_id; _ } ->
    match continuation_channel with
    | Keeper_continuation_channel.Slack
        { channel_id = channel; thread_ts = Some thread; user_id = actor; sender_team_id = original_team
        ; direct_messages_team_id; team_id = envelope; registration = original } ->
      let same_actor =
        String.equal actor user_id
        && Slack_sender_access.same_registration original (Some registration)
        && Option.equal String.equal original_team (Some sender_team_id)
        && Slack_sender_access.route_matches ~workspace:team_id
             ~direct_messages_team_id ~team_id:envelope
      in
      let same_thread = String.equal channel_id channel && String.equal thread_ts thread in
      let not_later =
        match Option.bind external_message_id (fun id -> Result.to_option (Slack_ts.of_string id)) with
        | Some posted_at -> Slack_ts.compare posted_at pressed_at <= 0
        | None -> false
      in
      Connector_laws.stop_target same_actor same_thread not_later
    | Keeper_continuation_channel.Slack { thread_ts = None; _ }
    | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
      false
;;

let stop ~base_path ~keeper_name ~registration ~team_id ~sender_team_id ~user_id ~authorize ~channel_id ~thread_ts ~pressed_at =
  let* pressed_at =
    match Slack_ts.of_string pressed_at with
    | Ok pressed_at -> Ok pressed_at
    | Error _ -> Error (Printf.sprintf "stop event_ts %S is not a Slack timestamp" pressed_at)
  in
  let matches = answers_session ~registration ~team_id ~sender_team_id ~user_id ~channel_id ~thread_ts ~pressed_at in
  let* result =
    Keeper_owner_registry.stop_matching_operations ~base_path ~keeper_name ~matches ~authorize
    |> Result.map_error Keeper_owner_registry.command_error_to_string
  in
  match result with
  | Keeper_owner.Stopped_operations { interrupted; cancelled } -> Ok { interrupted; cancelled }
  | Keeper_owner.Stop_unconfirmed detail -> Error detail
;;
