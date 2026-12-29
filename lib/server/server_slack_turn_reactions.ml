type mark =
  | Received
  | Working
  | Answered
  | Failed
  | Stopped

module Op = Keeper_chat_operation

let mark_of_state : Op.state -> mark = function
  | Op.Queued -> Received
  | Op.Running _ -> Working
  | Op.Succeeded _ -> Answered
  | Op.Cancelled _ -> Stopped
  | Op.Failed { failure = { kind = Op.Turn_cancelled; _ }; _ } -> Stopped
  | Op.Failed
      { failure =
          { kind =
              ( Interrupted_by_restart | Turn_exception | Store_unavailable
              | No_queued_operation | Invalid_input | Turn_invariant | Delivery_failed )
          ; _
          }
      ; _
      } -> Failed
;;

(* Slack's own names for the five emoji (RFC §3.2). *)
let emoji_name = function
  | Received -> "eyes"
  | Working -> "hourglass_flowing_sand"
  | Answered -> "white_check_mark"
  | Failed -> "x"
  | Stopped -> "black_square_for_stop"
;;

let reaction mark = Slack_rest_client.reaction_name_of_string (emoji_name mark)

(* A claim moves only the batch's head to Running; the members stay Queued
   until the head settles and the store copies its end onto them. *)
let marks_of_batch operations =
  let running =
    List.exists
      (fun (operation : Op.t) ->
         match operation.state with
         | Op.Running _ -> true
         | Op.Queued | Op.Succeeded _ | Op.Failed _ | Op.Cancelled _ -> false)
      operations
  in
  List.map
    (fun (operation : Op.t) ->
       ( operation
       , match operation.state with
         | Op.Queued -> if running then Working else Received
         | (Op.Running _ | Op.Succeeded _ | Op.Failed _ | Op.Cancelled _) as state ->
           mark_of_state state ))
    operations
;;

let superseded = function
  | Received -> [ Working ]
  | Working -> [ Received ]
  | Answered | Failed | Stopped -> [ Received; Working ]
;;

type target =
  { channel_id : string
  ; message_ts : string
  ; route : Keeper_continuation_channel.t
  }

let target ~message_ts (route : Keeper_continuation_channel.t) =
  match route with
  | Slack { channel_id; _ } -> Some { channel_id; message_ts; route }
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    None
;;

let target_of_source source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> None
  | Ok { Keeper_chat_operation_payload.continuation_channel; external_message_id; _ } ->
    Option.bind external_message_id (fun message_ts -> target ~message_ts continuation_channel)
;;

let record_failure ~keeper_name ~target ~mark detail =
  Slack_observability.record_inbound_dispatch Slack_observability.Turn_state_reaction_error;
  Log.Server.warn
    "slack turn state reaction failed (keeper=%s channel=%s ts=%s mark=%s): %s"
    keeper_name target.channel_id target.message_ts (emoji_name mark) detail
;;

type change =
  | Put_on
  | Take_off

type react =
  token:string -> authorize:(unit -> bool) -> target -> change ->
  Slack_rest_client.reaction_name -> (unit, Slack_rest_client.add_reaction_error) result

let react_on_slack ~clock ~token ~authorize { channel_id; message_ts = timestamp; _ } change name =
  match change with
  | Put_on ->
    Slack_rest_client.add_reaction ~authorize ~clock ~token ~channel_id ~timestamp ~name ()
    |> Result.map (fun (_ : Slack_rest_client.reaction_outcome) -> ())
  | Take_off ->
    Slack_rest_client.remove_reaction ~authorize ~clock ~token ~channel_id ~timestamp ~name ()
    |> Result.map (fun (_ : Slack_rest_client.removal_outcome) -> ())
;;

(* The new mark goes on before the old ones come off, so the message is
   never bare between them. When the new mark is refused the old ones stay:
   the message keeps its last shown state, and the next projection tries
   again. *)
let replace ~(react : react) ~token ~authorize ~keeper_name target mark =
  let call change mark =
    match reaction mark with
    | Error detail -> Error detail
    | Ok name ->
      react ~token ~authorize target change name
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match call Put_on mark with
  | Error detail -> record_failure ~keeper_name ~target ~mark detail
  | Ok () ->
    let failures =
      List.filter_map
        (fun old ->
           match call Take_off old with
           | Ok () -> None
           | Error detail -> Some (old, detail))
        (superseded mark)
    in
    (match failures with
     | [] -> Slack_observability.record_inbound_dispatch Slack_observability.Turn_state_reacted
     | _ :: _ ->
       List.iter (fun (old, detail) -> record_failure ~keeper_name ~target ~mark:old detail) failures)
;;

type audience = Direct_message | Ephemeral of string

type conversation =
  { channel_id : string
  ; audience : audience
  ; route : Keeper_continuation_channel.t
  ; thread_ts : string option
  }

let conversation_of_source source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> None
  | Ok { Keeper_chat_operation_payload.continuation_channel; external_message_id; _ } ->
    (match continuation_channel with
     | Keeper_continuation_channel.Slack
         { channel_id; thread_ts; direct_messages_team_id; user_id; _ } ->
       (* A root is its own reply destination. Slack only displays threaded
          ephemeral notices in an existing thread. Keep the original route
          for authorization and use the writer's actual surface for the notice. *)
       let audience, thread_ts =
         match direct_messages_team_id with
         | Some _ -> Direct_message, thread_ts
         | None ->
           let parent = match thread_ts, external_message_id with
             | Some root, Some ts when String.equal root ts -> None
             | _ -> thread_ts
           in
           Ephemeral user_id, parent
       in
       Some { channel_id; thread_ts; audience; route = continuation_channel }
     | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
     | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
     | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
     | Keeper_continuation_channel.Unrouted _ -> None)
;;

type post =
  keeper_name:string -> token:string -> authorize:(unit -> bool) ->
  conversation -> text:string -> (unit, Slack_rest_client.error) result

let post_to_slack ~clock ~keeper_name:_ ~token ~authorize
    { channel_id; thread_ts; audience; _ } ~text =
  match audience with
  | Direct_message ->
    Slack_rest_client.send_message ~authorize ~clock ~token ~channel_id ~text ?thread_ts ()
    |> Result.map (fun (_ : string) -> ())
  | Ephemeral user_id ->
    Slack_rest_client.post_ephemeral ~authorize ~clock ~token ~channel_id ~user_id ~text ?thread_ts ()
;;

type notice_outcome = Posted | Withheld | Post_failed

(* A notice can wait behind reactions or another installation's verification.
   Neither a new link nor a new invitation inherits an earlier notice. *)
let post_notice ~clock ~(post : post) ~keeper_name ~permit (conversation : conversation) ~text =
  match Slack_apps.await_delivery_token ~clock ~keeper_name with
  | Error _ -> Post_failed
  | Ok token ->
    let authorize () =
      Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace ->
        permit
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~app_workspace:(Some app_workspace) conversation.route)
    in
    if not (authorize ()) then Withheld
    else
      match post ~keeper_name ~token ~authorize conversation ~text with
      | Ok () -> Posted
      | Error Slack_rest_client.Delivery_withdrawn -> Withheld
      | Error (Network _ | Http_status _ | Slack_api _ | Other _) -> Post_failed
;;

type work =
  | Show of target * mark * conversation option
  | Tell of conversation * string

type job =
  { keeper_name : string
  ; work : work
  }

type t = { jobs : job Eio.Stream.t }

let apply ~clock ~(post : post) ~react { keeper_name; work } =
  let notify permit conversation text =
    (* Count the final outcome once, including a withdrawal during a
       rate-limit wait. Slack's response and the route stay private. *)
    let outcome =
      try post_notice ~clock ~post ~keeper_name ~permit conversation ~text with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | _ -> Post_failed
    in
    (match outcome with
     | Posted -> ()
     | Withheld -> Slack_observability.record_inbound_dispatch Gate_error
     | Post_failed ->
       Slack_observability.record_inbound_dispatch Reply_send_error;
       Log.Server.warn "slack host notice delivery failed")
  in
  match work with
  | Show (target, mark, unmarked) ->
    (match Slack_apps.await_delivery_token ~clock ~keeper_name with
     | Error error ->
       record_failure ~keeper_name ~target ~mark (Slack_app.token_error_to_string error)
     | Ok token ->
       (* Slack may refuse the mark, and a guest cannot see the turn anywhere
          else, so a guest is told in words too, before the mark as in
          [tell]. A missing owner authorization alone grants no right to
          post. Verify the exact invitation on every attempt. *)
       if not (Slack_sender_access.authorize_reply ~keeper:keeper_name ~token target.route ()) then
         Option.iter
           (fun conversation ->
              notify Slack_sender_access.may_post_guest_reply conversation
                Keeper_chat_run_signal.answer_not_sent_notice)
           unmarked;
       (* The owner and an invited guest see where their own message stands.
          The transport repeats this check when adding the mark and retiring
          prior marks. *)
       let authorize = Slack_sender_access.authorize_mark ~keeper:keeper_name ~token target.route in
       if authorize () then replace ~react ~token ~authorize ~keeper_name target mark)
  | Tell (conversation, text) ->
    notify Slack_sender_access.may_post_notice conversation text
;;

(* Unbounded on purpose: [project] and [tell] run inside a Keeper's Owner,
   which must not wait on Slack. The queue drains at Slack's answer speed,
   and each message adds at most three reactions, takes off two (RFC §3.2)
   and gets one text. *)
let start_with ~post ~react ~sw ~clock =
  let jobs = Eio.Stream.create max_int in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      let job = Eio.Stream.take jobs in
      (try apply ~clock ~post ~react job with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Server.warn "slack turn state reactions for keeper=%s raised: %s" job.keeper_name
           (Printexc.to_string exn));
      loop ()
    in
    loop ());
  { jobs }
;;

let start ~sw ~clock =
  start_with ~post:(post_to_slack ~clock) ~react:(react_on_slack ~clock) ~sw ~clock
;;

let queue_mark t ~keeper_name target mark unmarked =
  Eio.Stream.add t.jobs { keeper_name; work = Show (target, mark, unmarked) }
;;

let show t ~keeper_name target mark = queue_mark t ~keeper_name target mark None
;;

let tell t ~keeper_name (operation : Op.t) text =
  match conversation_of_source operation.source with
  | None -> ()
  | Some conversation ->
    Eio.Stream.add t.jobs { keeper_name; work = Tell (conversation, text) }
;;

(* The accepted row includes the Owner's final decision on effects.
   Only the operation claimed by the Owner can speak for the batch.
   A failed send or projection is not proof that no answer was sent. *)
let unmarked_failure = function
  | Op.Failed { failure = { kind = Op.Turn_exception; issue; _ }; _ } ->
    Connector_laws.may_report_unanswered issue
  | Op.Failed { failure =
      { kind = (Interrupted_by_restart | Turn_cancelled | Store_unavailable | No_queued_operation
               | Invalid_input | Turn_invariant | Delivery_failed); _ }; _ }
  | Op.Queued | Op.Running _ | Op.Succeeded _ | Op.Cancelled _ -> false
;;

let project ?settled t ~keeper_name operations =
  let enqueue claimed ((operation : Op.t), mark) =
    match target_of_source operation.source with
    | None -> ()
    | Some target ->
      let unmarked =
        if Option.exists (Op.Operation_id.equal operation.operation_id) claimed
           && unmarked_failure operation.state
        then conversation_of_source operation.source
        else None
      in
      queue_mark t ~keeper_name target mark unmarked
  in
  (* The store returns the claimed head followed by the operations that
     share its outcome. Those members can receive marks but no extra text. *)
  match marks_of_batch operations with
  | [] -> ()
  | head :: members ->
    enqueue settled head;
    List.iter (enqueue None) members
;;
