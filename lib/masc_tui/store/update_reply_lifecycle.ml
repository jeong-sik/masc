open Masc_tui_core
open Masc_tui_protocol

let matches ~keeper ~modal_submission_id (modal : Model.inline_modal_state) =
  modal.submitting && Option.equal Int.equal modal_submission_id (Some modal.submission_id)
  && Nav.equal_inline_action_kind modal.kind (Nav.Keeper_lifecycle_form { keeper })

let close_matching_modal ~keeper ~modal_submission_id (m : Model.t) =
  if not (Option.exists (matches ~keeper ~modal_submission_id) m.inline_modal) then m
  else
    let nav =
      match m.nav.overlay with
      | Some (Nav.Inline_action _) ->
          {
            m.nav with
            overlay = m.nav.return_overlay;
            return_overlay = None;
          }
      | Some
          ( Nav.Palette
          | Nav.Account
          | Nav.Settings _
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Ask_answer
          | Nav.Help
          | Nav.System_gate _ )
      | None ->
          m.nav
    in
    { m with nav; inline_modal = None }

let fail_matching_modal ~keeper ~modal_submission_id ~detail (m : Model.t) =
  match m.inline_modal with
  | Some modal when matches ~keeper ~modal_submission_id modal ->
      { m with inline_modal = Some { modal with submitting = false; error = Some (detail ()) } }
  | Some _ | None -> m

let settle_resume ~keeper ~op ~req_seq (reply : Wire_keeper_lifecycle.keeper_lifecycle_reply) m =
  match op with
  | Wire_keeper_lifecycle.Keeper_resume { operator_operation_id }
    when reply.ok || reply.committed ->
      Resume_ops.clear_resume_op_id ~keeper ~operator_operation_id m
  | Wire_keeper_lifecycle.Keeper_boot
  | Wire_keeper_lifecycle.Keeper_shutdown
  | Wire_keeper_lifecycle.Keeper_wakeup
  | Wire_keeper_lifecycle.Keeper_pause
  | Wire_keeper_lifecycle.Keeper_reset
    when reply.ok ->
      Resume_ops.clear_resume_op_ids_for_keeper ~keeper ~before_seq:req_seq m
  | Wire_keeper_lifecycle.Keeper_resume _
  | Wire_keeper_lifecycle.Keeper_boot
  | Wire_keeper_lifecycle.Keeper_shutdown
  | Wire_keeper_lifecycle.Keeper_wakeup
  | Wire_keeper_lifecycle.Keeper_pause
  | Wire_keeper_lifecycle.Keeper_reset ->
      m

let committed_resume ~now ~keeper ~modal_submission_id ~pending_resume ~operator_operation_id
    (reply : Wire_keeper_lifecycle.keeper_lifecycle_reply) m =
  (* A newer successful lifecycle action retires the pinned resume.
     Its late 202 still settles the form that sent it, but only a
     currently pinned operation may start a new boot. *)
  let should_boot =
    Option.equal String.equal pending_resume (Some operator_operation_id)
  in
  let m_inc =
    match reply.error with
    | Some raw ->
        let detail = String.trim raw in
        if String.equal detail "" then m
        else
          Model.with_incident ~source:(Health.Source_keeper keeper)
            ~summary:
              (Say.make
                 ~ko:"Keeper 재개 부분 완료(202)"
                 ~en:"Keeper resume committed (202)")
            ~detail ~status:(if should_boot then Health.Retried else Health.Resolved) m
    | None -> m
  in
  if not should_boot then
    let next = close_matching_modal ~keeper ~modal_submission_id m_inc in
    (next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next)
  else
    let boot_req_seq, m_seq = Model.next_keeper_lifecycle_seq m_inc in
    let next =
      Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:
             (Printf.sprintf "%s 일시정지 해제 완료 — 부팅 진행 중..." keeper)
           ~en:(Printf.sprintf "%s resumed — booting online..." keeper))
        m_seq
    in
    ( next
    , Cmd.Http_post
        {
          epoch = next.epoch;
          req =
            Cmd.Post_keeper_lifecycle
              {
                keeper;
                op = Wire_keeper_lifecycle.Keeper_boot;
                expected_workspace = None;
                req_seq = boot_req_seq;
                modal_submission_id;
              };
        }
      :: View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next )

let success_toast ~keeper ~op (reply : Wire_keeper_lifecycle.keeper_lifecycle_reply) =
  match op with
  | Wire_keeper_lifecycle.Keeper_boot when reply.already_live ->
      ( Model.Toast_info
      , Say.make
          ~ko:
            (Printf.sprintf
               "%s은(는) 이미 온라인 상태입니다 (깨우기 전송됨)" keeper)
          ~en:
            (Printf.sprintf "%s is already online (wakeup sent)" keeper)
      )
  | Wire_keeper_lifecycle.Keeper_boot ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 온라인 부팅 완료" keeper)
          ~en:(Printf.sprintf "%s booted online" keeper) )
  | Wire_keeper_lifecycle.Keeper_shutdown when reply.already_absent ->
      ( Model.Toast_info
      , Say.make
          ~ko:(Printf.sprintf "%s은(는) 이미 오프라인 상태입니다" keeper)
          ~en:(Printf.sprintf "%s is already offline" keeper) )
  | Wire_keeper_lifecycle.Keeper_shutdown ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 중지(오프라인) 완료" keeper)
          ~en:(Printf.sprintf "%s shut down (offline)" keeper) )
  | Wire_keeper_lifecycle.Keeper_wakeup ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 깨우기 완료" keeper)
          ~en:(Printf.sprintf "%s woken up" keeper) )
  | Wire_keeper_lifecycle.Keeper_pause ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 일시정지 완료" keeper)
          ~en:(Printf.sprintf "%s paused" keeper) )
  | Wire_keeper_lifecycle.Keeper_resume _ ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 재개(온라인) 완료" keeper)
          ~en:(Printf.sprintf "%s resumed online" keeper) )
  | Wire_keeper_lifecycle.Keeper_reset ->
      ( Model.Toast_success
      , Say.make
          ~ko:(Printf.sprintf "%s 초기화(리셋) 완료" keeper)
          ~en:(Printf.sprintf "%s reset complete" keeper) )

let rejected ~now ~keeper ~op ~modal_submission_id (reply : Wire_keeper_lifecycle.keeper_lifecycle_reply) m =
  let reason =
    Option.value reply.error ~default:"request rejected by server"
  in
  let context =
    match op with
    | Wire_keeper_lifecycle.Keeper_boot ->
        Say.make ~ko:"Keeper 부팅 실패" ~en:"Keeper boot failed"
    | Wire_keeper_lifecycle.Keeper_shutdown ->
        Say.make ~ko:"Keeper 중지 실패" ~en:"Keeper shutdown failed"
    | Wire_keeper_lifecycle.Keeper_wakeup ->
        Say.make ~ko:"Keeper 깨우기 실패" ~en:"Keeper wake failed"
    | Wire_keeper_lifecycle.Keeper_pause ->
        Say.make ~ko:"Keeper 일시정지 실패" ~en:"Keeper pause failed"
    | Wire_keeper_lifecycle.Keeper_resume _ ->
        Say.make ~ko:"Keeper 재개 실패" ~en:"Keeper resume failed"
    | Wire_keeper_lifecycle.Keeper_reset ->
        Say.make ~ko:"Keeper 초기화 실패" ~en:"Keeper reset failed"
  in
  let next =
    m
    |> Model.with_incident ~source:(Health.Source_keeper keeper)
         ~summary:context ~detail:reason ~status:Health.Resolved
    |> fail_matching_modal ~keeper ~modal_submission_id ~detail:(fun () -> reason)
    |> Model.with_toast ~now ~level:Model.Toast_error
         (Say.make
            ~ko:(Printf.sprintf "%s (%s): %s" context.ko keeper reason)
            ~en:(Printf.sprintf "%s (%s): %s" context.en keeper reason))
  in
  (next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next)

let failed ~now ~keeper ~op ~modal_submission_id err m =
  let context =
    match op with
    | Wire_keeper_lifecycle.Keeper_boot ->
        Say.make ~ko:"Keeper 부팅" ~en:"Keeper boot"
    | Wire_keeper_lifecycle.Keeper_shutdown ->
        Say.make ~ko:"Keeper 중지" ~en:"Keeper shutdown"
    | Wire_keeper_lifecycle.Keeper_wakeup ->
        Say.make ~ko:"Keeper 깨우기" ~en:"Keeper wake"
    | Wire_keeper_lifecycle.Keeper_pause ->
        Say.make ~ko:"Keeper 일시정지" ~en:"Keeper pause"
    | Wire_keeper_lifecycle.Keeper_resume _ ->
        Say.make ~ko:"Keeper 재개" ~en:"Keeper resume"
    | Wire_keeper_lifecycle.Keeper_reset ->
        Say.make ~ko:"Keeper 초기화" ~en:"Keeper reset"
  in
  let m_modal =
    fail_matching_modal ~keeper ~modal_submission_id ~detail:(fun () -> Msg.http_error_detail err) m
  in
  let next, inc_cmds =
    Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper) ~context
      err m_modal
  in
  match err with
  | Msg.Workspace_mismatch _ -> (next, inc_cmds)
  | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
      let summary = Msg.http_error_summary err in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Say.make
             ~ko:(Printf.sprintf "%s 실패 (%s): %s" context.ko keeper summary.ko)
             ~en:(Printf.sprintf "%s failed (%s): %s" context.en keeper summary.en))
          next
      , inc_cmds
        @ View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next )

let apply ~now ~keeper ~op ~req_seq ~modal_submission_id result (m : Model.t) =
  match result with
  | Error err -> failed ~now ~keeper ~op ~modal_submission_id err m
  | Ok reply ->
      let pending_resume = Resume_ops.resume_op_id_for ~keeper m in
      let m = settle_resume ~keeper ~op ~req_seq reply m in
      let partial_resume =
        match op with
        | Wire_keeper_lifecycle.Keeper_resume { operator_operation_id } when reply.committed && not reply.ok ->
            Some operator_operation_id
        | Wire_keeper_lifecycle.Keeper_resume _ | Wire_keeper_lifecycle.Keeper_boot | Wire_keeper_lifecycle.Keeper_shutdown
        | Wire_keeper_lifecycle.Keeper_wakeup | Wire_keeper_lifecycle.Keeper_pause | Wire_keeper_lifecycle.Keeper_reset -> None
      in
      match partial_resume with
      | Some operator_operation_id ->
          committed_resume ~now ~keeper ~modal_submission_id ~pending_resume ~operator_operation_id reply m
      | None when reply.ok ->
          let level, toast = success_toast ~keeper ~op reply in
          let next =
            m |> close_matching_modal ~keeper ~modal_submission_id
              |> Model.with_toast ~now ~level toast
          in
          next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next
      | None -> rejected ~now ~keeper ~op ~modal_submission_id reply m
