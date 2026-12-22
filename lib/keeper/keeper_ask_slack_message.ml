let choice_line (choice : Keeper_ask.choice) =
  match choice.description with
  | None -> "- " ^ choice.label
  | Some description -> Printf.sprintf "- %s — %s" choice.label description

let question_paragraphs (question : Keeper_ask.question) =
  let choices =
    match question.choices with
    | [] -> []
    | choices ->
        let lines = List.map choice_line choices in
        let lines =
          match question.mode with
          | Keeper_ask.Single -> lines
          | Keeper_ask.Multi -> lines @ [ "- (여러 개를 고를 수 있어요)" ]
        in
        [ String.concat "\n" lines ]
  in
  (Printf.sprintf "**%s**" question.header :: question.prompt :: choices)

let text (ask : Keeper_ask.ask) =
  ("질문이 있어요. 대시보드에서 답해 주세요." :: Option.to_list ask.context)
  @ List.concat_map question_paragraphs ask.questions
  |> String.concat "\n\n"

let interactive ~redaction (ask : Keeper_ask.ask) =
  match ask.questions with
  | [ q ] ->
    let labels = List.map (fun (c : Keeper_ask.choice) -> c.label) q.choices in
    let redact s = Keeper_secret_redaction.redact_text redaction s |> Observability_redact.redact_text in
    let body =
      (Option.to_list ask.context @ question_paragraphs q
       @ [ "글로 답하려면 대시보드를 열어 주세요." ])
      |> String.concat "\n\n" |> redact
    in
    if List.exists (fun s -> not (String.equal (redact s) s)) labels then None
    else
      Slack_ask_choice.blocks ~ask_id:ask.ask_id ~body ~labels ~multiple:(q.mode = Multi)
      |> Option.map (fun blocks -> body, blocks)
  | [] | _ :: _ :: _ -> None
;;

let post_args (ask : Keeper_ask.ask) =
  match ask.continuation with
  | Keeper_continuation_channel.Slack { channel_id; thread_ts; _ } ->
      let thread =
        match thread_ts with
        | None -> []
        | Some thread_ts -> [ ("thread_ts", `String thread_ts) ]
      in
      Some
        (`Assoc
          ([ ("surface", `String Keeper_surface_post.slack_label)
           ; ("channel_id", `String channel_id)
           ; ("content", `String (text ask))
           ]
          @ thread))
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ ->
      None

let outcome_json (execution : Keeper_tool_execution.t) =
  let outcome state fields = `Assoc (("state", `String state) :: fields) in
  let detail = [ ("detail", `String execution.raw_output) ] in
  match execution.disposition with
  | Tool_result.Completed () -> outcome "posted" []
  | Tool_result.Deferred () -> (
      match execution.deferred_kind with
      | Some (Keeper_tool_execution.External_effect_deferred { approval_id = Some approval_id }) ->
          outcome "waiting_for_approval" [ ("approval_id", `String approval_id) ]
      | Some
          ( Keeper_tool_execution.External_effect_deferred { approval_id = None }
          | Keeper_tool_execution.Generic_deferred
          | Keeper_tool_execution.Owned_job_result_wait _ )
      | None ->
          outcome "waiting_for_approval" detail)
  | Tool_result.Failed _ -> (
      match execution.failure_effect_disposition with
      | Tool_result.Proven_pre_effect -> outcome "not_posted" detail
      | Tool_result.Proven_post_effect -> outcome "posted" detail
      | Tool_result.Effect_outcome_unknown -> outcome "unconfirmed" detail)

let same_conversation ~app_team_id ~channel_id ~thread_ts = function
  | Keeper_continuation_channel.Slack route ->
    String.equal route.channel_id channel_id && route.thread_ts = thread_ts
    && (match route.direct_messages_team_id with
        | Some dm_team -> String.equal dm_team app_team_id
        | None -> route.team_id = Some app_team_id)
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Keeper _ | Gate _ | Unrouted _ -> false
;;
