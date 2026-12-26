type approval_context =
  { channel_id : string
  ; thread_ts : string option
  ; registration : string option
  }

type posted_approval =
  { ts : string
  ; tool_call_name : string
  }

let approval_settlement_label = function
  | Keeper_chat_events.Answered_approve -> "승인됨 · 실행 여부는 작업 결과에서 확인"
  | Keeper_chat_events.Answered_deny -> "거절됨"
  | Keeper_chat_events.Remembered_approve -> "이전 승인 적용 · 실행 여부는 작업 결과에서 확인"
  | Keeper_chat_events.Remembered_deny -> "이전 거절로 자동 거절됨"
  | Keeper_chat_events.Remembered_withheld -> "권한 재확인 중 실행 중단 · 이전 결정은 재사용 불가"
  | Keeper_chat_events.Stopped_after_approval (_, reason) ->
    (match reason with
     | Recheck_denied -> "승인 후 실행 중단 · 권한 또는 요청 조건 변경"
     | Recheck_timed_out -> "승인 후 실행 중단 · 확인 시간 초과"
     | Recheck_cancelled -> "승인 후 실행 중단 · 확인 취소"
     | Recheck_failed -> "승인 후 실행 중단 · 확인 실패")
  | Keeper_chat_events.Timed_out -> "시간 초과로 거절됨"
  | Keeper_chat_events.Displaced -> "대체되어 취소됨"
  | Keeper_chat_events.Cancelled -> "취소됨"
  | Keeper_chat_events.Failed -> "실패로 중단됨"

let approval_pending registry ~base_path ~keeper_name ~tool_call_id ~approval_id =
  Option.exists (fun base_path ->
    Keeper_tool_approval_registry.is_pending registry ~base_path ~keeper_name
      ~tool_call_id ~approval_id) base_path
;;

(* A prompt can arrive while the app is checking its credentials again.
   Wait only before preparing a new card. Never wait in an HTTP retry or
   redeliver a prompt when the result of posting it is unknown. *)
let approval_poster ~keeper_name ~clock ~token ~pending ~permitted =
  let authorize () =
    Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace:_ ->
      permitted () && pending ())
  in
  if not (pending ()) then None
  else
    match Slack_apps.await_verified_app ~keeper_name ~clock ~timeout_sec:None with
    | App_ready when authorize () -> Some authorize
    | App_ready | App_unavailable | Verification_timed_out -> None
;;

(* The gateway owns this FIFO beyond the turn's cancellation scope.
   A socket ACK and protected adapter cleanup only hand off the edit.
   No worker may claim, settle or re-register a prompt. *)
let enqueue_approval_update ~ingress ~keeper_name ~clock ~token ~opaque_id ~authorize ~edit =
  let lane = Connector_ingress_lane.Keeper_lane keeper_name in
  let event_id = Connector_ingress_lane.{ source = "slack_tool_approval"; opaque_id } in
  let permitted () =
    Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace:_ -> authorize ())
  in
  let deadline = Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec in
  Connector_ingress_lane.submit ingress ~lane ~event_id (fun () ->
    let timeout_sec = Some (deadline -. Eio.Time.now clock) in
    match Slack_apps.await_verified_app ~keeper_name ~clock ~timeout_sec with
    | App_ready when permitted () ->
      (match edit ~authorize:permitted with
       | Ok () -> ()
       | Error _ -> Log.Keeper.warn ~keeper_name "Slack approval card edit failed")
    | App_ready | App_unavailable ->
      Log.Keeper.warn ~keeper_name "Slack approval card edit no longer authorized"
    | Verification_timed_out ->
      Log.Keeper.warn ~keeper_name "Slack approval card edit timed out during verification")
;;
