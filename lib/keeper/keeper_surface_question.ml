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
         Ok (text, Keeper_surface_slack_post.slack_text_blocks ~mention_user_ids:[] text))
  | Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Error "the Slack question no longer matches the app's workspace or conversation"

(* Recheck the coordinates, open question and exact approved controls after a
   wait. Use the token from the same app snapshot as the workspace check.
   Blocks without controls only draw the approved text, and a long text may be
   drawn in another way than when its approval was asked for. *)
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
       let has_controls blocks = Option.is_some (Slack_ask_choice.first_action_id (`List blocks)) in
       let same_controls =
         List.equal Yojson.Safe.equal expected_blocks blocks
         || not (has_controls expected_blocks || has_controls blocks)
       in
       if String.equal expected_text content && same_controls
       then Ok (Some (token, ask.continuation))
       else Error "the approved Slack question no longer matches its text or controls")
