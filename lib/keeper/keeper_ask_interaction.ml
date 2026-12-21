type outcome =
  | Recorded
  | Already_answered
  | Withdrawn
  | Not_authorized
  | Not_this_message
  | Invalid_answer
  | Retry
  | Unconfirmed

let notice = function
  | Recorded -> "답을 저장했습니다."
  | Already_answered -> "이미 답한 질문입니다."
  | Withdrawn -> "Keeper가 질문을 거뒀습니다."
  | Not_authorized -> "이 질문에 답할 수 있는 계정이 아닙니다."
  | Not_this_message -> "이 메시지에 해당하는 질문을 찾을 수 없습니다."
  | Invalid_answer -> "답을 확인할 수 없습니다. 대시보드에서 선택해 주세요."
  | Retry -> "답을 기록하지 못했습니다. 잠시 후 다시 시도해 주세요."
  | Unconfirmed -> "답이 저장됐을 수 있습니다. 대시보드에서 확인해 주세요."
;;

let closed = function
  | Recorded | Already_answered | Withdrawn -> true
  | Not_authorized | Not_this_message | Invalid_answer | Retry | Unconfirmed -> false
;;

let operator ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Registered_operator_keeper -> true
  | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> false
;;

let outcome = function
  | Ok _ -> Recorded
  | Error (Keeper_ask_answer_wake.Keeper_intake_held _ | Keeper_queue_unavailable _) -> Retry
  | Error (Answer_refused reason) ->
    (match reason with
     | Already_answered _ -> Already_answered
     | Already_withdrawn _ -> Withdrawn
     | Ask_not_found _ -> Not_this_message
     | Rejected _ -> Invalid_answer
     | Store_failed _ | Admission_failed _ -> Retry
     | Answer_recorded_unconfirmed _ -> Unconfirmed)
;;

let choose ~matches selection (q : Keeper_ask.question) =
  let labels = List.map (fun (c : Keeper_ask.choice) -> c.label) q.choices in
  if not (matches ~multiple:(q.mode = Multi) ~labels) then None
  else
    let choice_ids =
      List.mapi (fun i (c : Keeper_ask.choice) ->
        if List.exists (fun (s : Connector_choice.selection) -> s.position = i + 1) selection
        then Some c.choice_id else None) q.choices
      |> List.filter_map Fun.id
    in
    Some (Keeper_ask.Chose { choice_ids })
;;

(* The provider only names a position. A stored, distinct message receipt
   prevents clicks on a different post by the same bot. Never echo a prior
   answer from the dashboard or copy a queue/store failure into chat. *)
let submit ~base_path ~keeper_name ~ask_id ~message_id ~responder ~now
    ~source ~same_conversation ~response =
  match Keeper_ask_store.rows_result ~base_path ~keeper_name with
  | Error _ -> Retry
  | Ok Missing_log -> Not_this_message
  | Ok (Stored_rows rows) ->
    (match List.assoc_opt ask_id rows with
     | None -> Not_this_message
     | Some (ask, resolution) ->
       let actor = source ask in
       if not (Connector_laws.may_answer actor) || not (operator ~keeper_name)
       then Not_authorized
       else
         match Keeper_ask_store.same_delivery ~base_path ~keeper_name ~ask_id ~message_id with
         | Error _ -> Retry
         | Ok delivered ->
           let same_message = delivered && same_conversation ask.Keeper_ask.continuation in
           let submission =
             match ask.questions with
             | [ q ] -> Option.map (fun answer -> q.question_id, answer) (response q)
             | [] | _ :: _ :: _ -> None
           in
           match Connector_laws.answer actor same_message (Option.is_some submission), submission with
           | WrongActor, _ -> Not_authorized
           | WrongMessage, _ -> Not_this_message
           | WrongSelection, _ | Record, None -> Invalid_answer
           | Record, Some answer ->
             (match resolution with
              | Answered_by _ -> Already_answered
              | Withdrawn_because _ -> Withdrawn
              | Open ->
                Keeper_ask_answer_wake.answer ~base_path ~keeper_name ~ask_id
                  ~submissions:[ answer ] ~responder ~now |> outcome))
;;

let slack ~base_path ~keeper_name ~app_team_id ~bot_user_id ~role ~now
    (press : Slack_ask_choice.press) =
  let team_id = Some press.team_id in
  let channel_id = press.channel_id in
  let thread_ts = press.thread_ts in
  let same_conversation = function
    | Keeper_continuation_channel.Slack route ->
      String.equal route.channel_id channel_id && route.thread_ts = thread_ts
      && (match route.direct_messages_team_id with
          | Some dm_team -> String.equal dm_team press.team_id
          | None -> route.team_id = team_id)
    | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Keeper _ | Gate _ | Unrouted _ -> false
  in
  let responder = Keeper_ask.{
    surface = Surface_ref.Slack { team_id; channel_id; thread_ts; channel_name = None };
    actor_id = Some press.user_id; display_name = None;
  } in
  if not (String.equal app_team_id press.team_id && bot_user_id = Some press.bot_user_id)
  then Not_this_message
  else if not (Connector_laws.may_answer (SlackActor role)) then Not_authorized
  else
    submit ~base_path ~keeper_name ~ask_id:press.ask_id ~message_id:press.message_ts ~responder ~now
      ~source:(fun _ -> Connector_laws.SlackActor role) ~same_conversation
      ~response:(choose ~matches:(Slack_ask_choice.matches press) press.selection)
;;
