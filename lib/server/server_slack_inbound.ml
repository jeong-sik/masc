module State = Channel_gate_slack_state
module Gw = Slack_gateway_state

(* ---------------------------------------------------------------- *)
(* Inbound delivery                                                 *)
(* ---------------------------------------------------------------- *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; reaction_target : Server_slack_turn_reactions.target option
  ; operation_id : string
  }

let effective_team_id ~(app : Server_slack_gateway_app.gateway_app) ~event_team_id ~gateway_team_id =
  match event_team_id with
  | Some _ as id -> id
  | None ->
    (match gateway_team_id with
     | Some _ as id -> id
     | None -> if String.equal (String.trim app.Server_slack_gateway_app.team_id) "" then None else Some app.Server_slack_gateway_app.team_id)

let viewing_context_metadata = function
  | None -> []
  | Some formatted ->
    [ "slack.viewing_context", formatted
    ; "viewing_context", formatted
    ]

let has_viewable_context entities =
  List.exists
    (function
      | Gw.Channel_context _ | Gw.Message_context _ -> true
      | Gw.Other_context _ -> false)
    entities

let suggested_prompts_for_keeper ~keeper_name ~context_entities
    ~current_task_id ~board_interests =
  let first =
    match current_task_id with
    | Some task_id when not (String.equal (String.trim task_id) "") ->
      { Slack_chat_stream.title = "진행 중인 작업 확인"
      ; message =
          Printf.sprintf "%s, 현재 진행 중인 작업(%s) 상태를 요약해줘."
            keeper_name task_id
      }
    | Some _ | None ->
      { Slack_chat_stream.title = "현재 상태 요약"
      ; message =
          Printf.sprintf "%s, 지금 진행 중인 작업과 최근 맥락을 요약해줘."
            keeper_name
      }
  in
  let context_prompt =
    if has_viewable_context context_entities then
      [ { Slack_chat_stream.title = "보고 있는 채널 요약"
        ; message = "지금 보고 있는 채널의 최근 대화를 핵심만 요약해줘."
        }
      ]
    else []
  in
  let interest_prompts =
    board_interests
    |> List.filter_map (fun raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None
      else
        Some
          { Slack_chat_stream.title = Printf.sprintf "%s 현황" trimmed
          ; message =
              Printf.sprintf "%s, %s 관련 최신 현황과 확인할 점을 정리해줘."
                keeper_name trimmed
          })
  in
  let defaults =
    [ { Slack_chat_stream.title = "오늘 우선순위 정리"
      ; message =
          Printf.sprintf "%s, 오늘 우선 처리할 항목을 정리해줘." keeper_name
      }
    ; { Slack_chat_stream.title = "새 작업 요청하기"
      ; message =
          Printf.sprintf "%s, 새 작업을 맡기고 싶어. 어떤 정보가 필요해?"
            keeper_name
      }
    ]
  in
  let rec take n acc = function
    | [] -> List.rev acc
    | _ when n <= 0 -> List.rev acc
    | x :: rest -> take (n - 1) (x :: acc) rest
  in
  let title = Printf.sprintf "%s에게 무엇을 물어볼까요?" keeper_name in
  let prompts =
    take Slack_chat_stream.max_suggested_prompts []
      ((first :: context_prompt) @ interest_prompts @ defaults)
  in
  (title, prompts)

let read_keeper_prompt_hints ~base_dir ~keeper_name =
  let hints_of_meta (meta : Keeper_meta_contract.keeper_meta) =
    ( Option.map Keeper_id.Task_id.to_string meta.current_task_id
    , meta.board_interests )
  in
  match Keeper_registry.get ~base_path:base_dir keeper_name with
  | Some entry -> hints_of_meta entry.meta
  | None ->
    let path =
      Filename.concat
        (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
        (Keeper_runtime_root_entry.keeper_basename ~keeper_name
           Keeper_runtime_root_entry.Metadata)
    in
    (match
       Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_dir path
     with
     | Ok (Some meta) -> hints_of_meta meta
     | Ok None | Error _ -> (None, []))

let schedule_suggested_prompts ~(app : Server_slack_gateway_app.gateway_app) ~authorize ?set_suggested_prompts ~ingress ~clock
    ~base_dir ~channel_id ~keeper_name ~context_entities () =
  let token = app.Server_slack_gateway_app.bot_token in
  let send =
    match set_suggested_prompts with
    | Some fn -> fn
    | None ->
      fun ~token ~channel_id ~title ~prompts ->
        Slack_chat_stream.set_suggested_prompts ~authorize ~clock
          ~wait:Slack_chat_stream.Return_at_once ~token ~channel_id ?title
          ~prompts ()
  in
  let lane = Connector_ingress_lane.Keeper_lane keeper_name in
  let event_id =
    Connector_ingress_lane.
      { source = "slack_suggested_prompts"
      ; opaque_id = Printf.sprintf "%s:%s" keeper_name channel_id
      }
  in
  let work () =
    let current_task_id, board_interests =
      read_keeper_prompt_hints ~base_dir ~keeper_name
    in
    let title, prompts =
      suggested_prompts_for_keeper ~keeper_name ~context_entities
        ~current_task_id ~board_interests
    in
    match send ~token ~channel_id ~title:(Some title) ~prompts with
    | Ok () -> ()
    | Error error ->
      Log.Server.debug
        "Slack setSuggestedPrompts best-effort failed keeper=%s channel=%s: %s"
        keeper_name channel_id
        (Format.asprintf "%a" Slack_chat_stream.pp_error error)
  in
  (match Connector_ingress_lane.submit ingress ~lane ~event_id work with
   | Ok () -> ()
   | Error error ->
     Log.Server.debug
       "Slack setSuggestedPrompts handoff skipped keeper=%s channel=%s: %s"
       keeper_name channel_id
       (Connector_ingress_lane.submit_error_to_string error))

(* The original observation is authoritative even after a crash between
   recording it and dispatching the operation. Slack may omit or add files
   on the second envelope. Never borrow an ID from that envelope for a
   legacy observation, or carry a private URL across the queue. *)
let slack_file_refs (original : Keeper_external_attention.item) =
  let module Ids = Set.Make (String) in
  List.fold_left
    (fun (seen, refs) (file : Keeper_external_attention.attachment) ->
       match file.file_id with
       | Some file_id when String.trim file_id <> "" && not (Ids.mem file_id seen) ->
         ( Ids.add file_id seen
         , Keeper_chat_operation_payload.Slack_file
             { file_id; name = file.name; mimetype = file.media_type; size = file.bytes; url = None }
           :: refs )
       | None | Some _ -> seen, refs)
    (Ids.empty, []) (Option.value ~default:[] original.attachments)
  |> snd
  |> List.rev

let record_inbound ~(app : Server_slack_gateway_app.gateway_app) ~writer ~registration ~context_cache ~clock
    ~base_dir ~team_id ~event_team_id ~channel_id
    ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts ~mentions_bot
    ~is_app_mention ~conversation ~context_entities =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let effective_context_entities =
    if writer = Server_slack_keeper_queue_entry.Guest_message then []
    else match context_entities, is_app_mention, conversation with
    | _ :: _, _, _ -> context_entities
    | [], false, Some (Gw.Direct_message | Gw.App_home_messages) ->
      Slack_context_cache.lookup ?registration context_cache ~keeper_name ~team_id:sender_team_id ~user_id
    | [], true, _
    | ( []
      , false
      , ( None
        | Some
            ( Gw.Public_channel
            | Gw.Private_channel
            | Gw.Group_direct_message ) ) ) ->
      []
  in
  let viewing_context =
    match effective_context_entities with
    | [] -> None
    | entities ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name in
      String.concat ", " (List.map Gw.format_app_context_entity entities)
      |> Keeper_secret_redaction.redact_text redaction
      |> Option.some
  in
  let admission =
    Server_slack_original_messages.admission_metadata ~app { Server_slack_original_messages.conversation; registration; is_app_mention; sender_team_id; viewing_context }
  in
  let urgency =
    match mentions_bot || is_app_mention, conversation with
    | true, _ -> Keeper_external_attention.Mention
    | false, Some (Gw.Direct_message | Gw.App_home_messages) -> Keeper_external_attention.Direct_message
    | false, (None | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)) ->
      Keeper_external_attention.Ambient
  in
  let channel_name =
    match writer with
    | Server_slack_keeper_queue_entry.Owner_message -> Server_slack_original_messages.resolve_channel_name ~clock ~base_dir ~app ~channel_id
    | Server_slack_keeper_queue_entry.Guest_message -> None
  in
  Server_slack_original_messages.record_external_attention ~admission ~base_dir ~keeper_name ~team_id ~channel_id
    ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~authored_text ~text:written_text ~files
    ~mentions_bot:(mentions_bot || is_app_mention) ~route:"triggered" ~urgency

(* The mark a message gets when its Keeper's queue takes it, as on Discord:
   the turn posts the answer when it runs, so the queue receipt is not text.
   The turn's later states replace it (Server_slack_turn_reactions). *)
let receipt_reaction = Server_slack_turn_reactions.reaction Server_slack_turn_reactions.Received

(* The receipt runs on the ingress lane, so the Owner may claim the turn
   before 👀 lands, and the turn's own projection then finds no 👀 to take
   off (Server_slack_turn_reactions). The Owner answers this read in the
   order it claims: a read after the claim sees the turn started, and a
   read before it means the turn's projection comes after 👀 landed. *)
let take_back_receipt_if_started ~authorize ~clock ~token ~name ~base_dir accepted =
  let { channel_id; message_ts; keeper_name; operation_id; _ } = accepted in
  let started =
    match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Error detail -> Error detail
    | Ok id ->
      Keeper_owner_registry.batch_operations ~base_path:base_dir ~keeper_name id
      |> Result.map_error Keeper_owner_registry.command_error_to_string
      |> Result.map (fun batch ->
        List.exists
          (fun ((operation : Keeper_chat_operation.t), mark) ->
             Keeper_chat_operation.Operation_id.equal operation.operation_id id
             &&
             match mark with
             | Server_slack_turn_reactions.Received -> false
             | Server_slack_turn_reactions.(Working | Answered | Failed | Stopped) -> true)
          (Server_slack_turn_reactions.marks_of_batch batch))
  in
  let taken_back =
    match started with
    | Error detail -> Error detail
    | Ok false -> Ok ()
    | Ok true ->
      Slack_rest_client.remove_reaction ~authorize ~clock ~token ~channel_id ~timestamp:message_ts ~name ()
      |> Result.map (fun (_ : Slack_rest_client.removal_outcome) -> ())
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match taken_back with
  | Ok () -> ()
  | Error detail ->
    Slack_observability.record_inbound_dispatch Slack_observability.Receipt_reaction_error;
    Log.Server.warn
      "slack receipt reaction not taken back (channel=%s message=%s keeper=%s operation=%s): %s"
      channel_id message_ts keeper_name operation_id detail

(* Runs only after [operation_receipt] answered [Durable_accepted], so the
   operation is in the Keeper's queue. A refused reaction is logged and
   counted as a failed receipt. *)
let mark_receipt ~(app : Server_slack_gateway_app.gateway_app) ~clock ~base_dir accepted =
  let { channel_id; message_ts; keeper_name; operation_id; _ } = accepted in
  let token = app.Server_slack_gateway_app.bot_token in
  let authorize () =
    match accepted.reaction_target with
    | None -> false
    | Some target -> Slack_sender_access.authorize_reply ~keeper:keeper_name ~token target.route ()
  in
  let marked =
    match receipt_reaction with
    | Error detail -> Error detail
    | Ok name ->
      Slack_rest_client.add_reaction ~authorize ~clock ~token ~channel_id ~timestamp:message_ts
        ~name ()
      |> Result.map (fun outcome -> token, name, outcome)
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match marked with
  | Ok (token, name, (Slack_rest_client.Reaction_added | Slack_rest_client.Reaction_already_present)) ->
    Slack_observability.record_inbound_dispatch Slack_observability.Receipt_reacted;
    take_back_receipt_if_started ~authorize ~clock ~token ~name ~base_dir accepted
  | Error detail ->
    Slack_observability.record_inbound_dispatch
      Slack_observability.Receipt_reaction_error;
    Log.Server.warn
      "slack receipt reaction failed (channel=%s message=%s keeper=%s operation=%s): %s"
      channel_id message_ts keeper_name operation_id detail

let record_event ~app ~writer ~registration ~context_cache ~clock
    ~base_dir ~team_id (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts; user_id; user_name; text; figures; ts; mentions_bot
      ; bot_id; files; conversation; team_id = event_team_id; parent_user_id = _
      ; mentioned_user_ids = _; context_entities; sender_team_id } -> (
    (* Files posted with no message arrive with [text] empty; the files are
       then the whole message. Both lanes compose the same body. *)
    let authored_text = text in
    let written_text = Keeper_chat_slack.with_figures ~figures authored_text in
    let text = Gw.text_with_files ~text:written_text ~files in
    match bot_id with
    | Some _ ->
      (* Bot/app author — skip to avoid connector loops (a bot replying to a
         bot, including itself under the [All] policy). The loop guard lives
         here, where the outbound side is known, not in the pure FSM. *)
      Slack_observability.record_gateway_event ~route:Slack_observability.Control
        Slack_observability.Ignored;
      None
    | None ->
      Slack_observability.record_gateway_event
        ~route:Slack_observability.Triggered Slack_observability.Message_create;
      Some
        (record_inbound ~app ~writer ~registration ~context_cache ~clock
           ~base_dir ~team_id ~event_team_id ~channel_id
           ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts
           ~mentions_bot ~is_app_mention:false ~conversation ~context_entities))
  | Gw.App_mention { bot_id = Some _; _ } ->
    (* The same loop guard: an app's answer may mention whoever asked, so two
       apps could otherwise go on answering each other. *)
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None
  | Gw.App_mention
      { channel_id; thread_ts; user_id; user_name; text; figures; ts; bot_id = None; files; team_id = event_team_id
      ; sender_team_id } ->
    let authored_text = text in
    let written_text = Keeper_chat_slack.with_figures ~figures authored_text in
    let text = Gw.text_with_files ~text:written_text ~files in
    Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
      Slack_observability.App_mention;
    Some
      (record_inbound ~app ~writer ~registration ~context_cache ~clock
         ~base_dir ~team_id ~event_team_id ~channel_id
         ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts
         ~mentions_bot:true
         ~is_app_mention:true
         ~conversation:None ~context_entities:[])
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ ->
    (* [submit_event] handles these directly: a reaction by [submit_reaction],
       and none of the others starts a turn. *)
    None
  | Gw.Ignored_event _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None

let operation_receipt ~keeper_name ~operation_id
    (outcome : (Channel_gate.outbound_message, Channel_gate.gate_error) result) =
  match outcome with
  | Error error ->
    (match error with
     | Channel_gate.Validation Gate_protocol.Empty_content ->
       Ok (Gw.Intentionally_ignored Gw.Empty_message)
     | Channel_gate.Validation (Gate_protocol.Content_too_long _) ->
       Ok (Gw.Intentionally_ignored Gw.Oversized_message)
     | Channel_gate.Validation (Gate_protocol.Empty_keeper_name
         | Gate_protocol.Empty_channel_user_id | Gate_protocol.Empty_idempotency_key)
     | Channel_gate.Keeper_error _ | Channel_gate.Dispatch_unavailable | Channel_gate.Internal _ ->
       Server_slack_gateway_app.ingress_refusal (Channel_gate.gate_error_to_string error))
  | Ok { message_request = None; _ } ->
    Server_slack_gateway_app.ingress_refusal "connector dispatch returned no durable operation receipt"
  | Ok { message_request = Some request; _ } ->
    if not (String.equal request.request_id operation_id
      && String.equal request.destination_type "keeper"
      && String.equal request.destination_id keeper_name
      && String.equal request.channel State.channel) then
      Server_slack_gateway_app.ingress_refusal "connector operation receipt does not identify its original event and Keeper"
    else
      match request.status with
      | Gate_protocol.Accepted | Gate_protocol.Queued | Gate_protocol.Running
      | Gate_protocol.Done | Gate_protocol.Failed | Gate_protocol.Cancelled -> Ok Gw.Durable_accepted
      | Gate_protocol.Acceptance_uncertain | Gate_protocol.Lost ->
        Server_slack_gateway_app.ingress_refusal "connector operation acceptance is unconfirmed"
