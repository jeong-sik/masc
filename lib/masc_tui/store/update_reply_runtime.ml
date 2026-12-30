open Masc_tui_core
open Masc_tui_protocol

type form =
  | Preset of int option
  | Declaration
  | Browser of (Wire_browser_lane.browser_operation * int option)

(* Keep the mapping exhaustive in one place. *)
let matches form kind =
  match form, kind with
  | Preset _, Nav.Preset_create_form
  | Declaration, Nav.Addon_decl_form _ -> true
  | Browser (request, _), Nav.Browser_interact_form modal ->
      (match request with
       | Command -> false
       | Interaction { client_id; tab_id; expected_url; _ } ->
           String.equal client_id modal.client_id && Int.equal tab_id modal.tab_id
           && Option.equal String.equal expected_url modal.expected_url)
  | (Preset _ | Declaration | Browser _),
    ( Nav.Btw_query | Nav.Addon_decl_form _ | Nav.Addon_act_form _ | Nav.Browser_interact_form _
      | Nav.Gate_reject _ | Nav.Verification_reject _ | Nav.Harness_overrule _
      | Nav.Task_cancel _ | Nav.Goal_drop _ | Nav.Goal_measure_form _
      | Nav.Schedule_form | Nav.Connector_form
      | Nav.Repo_add_form | Nav.Board_new_post | Nav.Board_goal_proposal
      | Nav.Goal_confirm _ | Nav.Memory_act_form | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _ | Nav.Ma_provider_verify_form _
      | Nav.Keeper_group_create_form
      | Nav.Ma_keeper_create_form | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _ | Nav.Board_comment _ | Nav.Board_author_form _
      | Nav.Github_token_form _
      | Nav.Code_finder_form | Nav.Skill_create_form | Nav.Preset_create_form
      | Nav.Skill_edit_form _ | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Tool_execute_form _ | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _ | Nav.Keeper_operator_note_form _
      | Nav.Discord_reply_form _ | Nav.Code_search_form | Nav.Task_create_form
      | Nav.Task_transition_form _ | Nav.Task_link_goal _ | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _ | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _ | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _ | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ) -> false

let awaiting form (modal : Model.inline_modal_state) =
  matches form modal.kind &&
  match form with
  | Preset (Some id) | Browser (_, Some id) ->
      modal.submitting && Int.equal id modal.submission_id
  | Preset None | Browser (_, None) -> false
  | Declaration -> true

let close form (m : Model.t) =
  if Option.exists (awaiting form) m.inline_modal
  then { m with nav = { m.nav with overlay = None }; inline_modal = None }
  else m

let form_error form detail (m : Model.t) =
  match m.inline_modal with
  | Some modal when awaiting form modal ->
      { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
  | Some _ | None -> m

let fail ~now ~source ~context form err m =
  let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source ~context err (form_error form detail m)
  in
  Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds

let preset ~now ~submission_id ~label result (m : Model.t) =
  let form = Preset submission_id in
  let source = Health.Source_client_http in
  let refresh (m : Model.t) =
    let runtime =
      { m.runtime with
        presets_listing = Observed.invalidate m.runtime.presets_listing;
        preset_detail = Observed.absent }
    in
    { m with runtime }, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_presets } ]
  in
  match result with
  | Error err ->
      (match Msg.write_outcome err with
       | Msg.Write_refused -> fail ~now ~source ~context:label form err m
       | Msg.Write_unknown ->
           let next, cmds = Update_incident.record_http_incident ~now ~source ~context:label err m in
           let next, reads = refresh next in
           let notice =
             Say.make ~ko:"프리셋 변경 결과 미확인 · 다시 보내기 전에 목록을 확인하세요"
               ~en:"Preset change unconfirmed. Check the list before submitting again."
           in
           ( form_error form (Say.resolve next.lang notice) next
             |> Model.with_toast ~now ~level:Model.Toast_warning notice
           , cmds @ reads ))
  | Ok () ->
      let next, reads = refresh m in
      ( close form next |> Model.with_toast ~now ~level:Model.Toast_success label
      , reads )

let declaration ~now ~submission_id ~file_name
    (result : (Wire_lane_addons.addon_declaration_receipt, Msg.http_error) result)
    (m : Model.t) =
  let current =
    match m.inline_modal with
    | Some modal ->
        modal.submitting && Int.equal modal.submission_id submission_id
        && matches Declaration modal.kind
    | None -> false
  in
  let source = Health.Source_runtime "addons" in
  let context =
    Say.make ~ko:("Add-on 선언 저장: " ^ file_name)
      ~en:("Save addon declaration: " ^ file_name)
  in
  let refresh = [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] in
  let invalidate () =
    { m.runtime with
      lane_addons = Observed.invalidate m.runtime.lane_addons;
      addon_declaration_doc = Observed.invalidate m.runtime.addon_declaration_doc }
  in
  (* A receipt can arrive after the editor closes or another draft opens.
     Name the earlier submission without giving it ownership of that draft. *)
  let attributed notice =
    if current then notice
    else Say.concat ~sep:" · " [ Say.make ~ko:"이전 제출" ~en:"Earlier submission"; notice ]
  in
  let warn m notice =
    let m =
      if current then form_error Declaration (Say.resolve m.Model.lang notice) m
      else m
    in
    Model.with_toast ~now ~level:Model.Toast_warning
      (attributed (Say.concat ~sep:" · " [ context; notice ])) m
  in
  let unconfirmed err =
    let next, cmds =
      Update_incident.record_http_incident ~now ~source ~context err
        { m with runtime = invalidate () }
    in
    let notice =
      Say.make ~ko:"저장 결과를 확인하지 못했습니다. 다시 보내기 전에 파일을 확인하세요."
        ~en:"Save unconfirmed. Check the current file before submitting again."
    in
    (warn next notice, cmds @ refresh)
  in
  match result with
  | Error ((Msg.Transport _ | Msg.Decode_error _) as err) -> unconfirmed err
  | Error (Msg.Http_error { status; _ } as err) when status >= 500 || status = 408 ->
      unconfirmed err
  | Error ((Msg.Http_error _ | Msg.Workspace_mismatch _) as err) ->
      if current then fail ~now ~source ~context Declaration err m
      else Update_incident.record_http_incident ~now ~source ~context err m
  | Ok Wire_lane_addons.Declaration_withheld ->
      let notice =
        Say.make
          ~ko:"서버가 문서를 공개하지 않아 저장 내용을 확인할 수 없습니다. 파일과 소유자를 확인하세요."
          ~en:"Document withheld. Check the current file and its owner before submitting again."
      in
      (warn { m with runtime = invalidate () } notice, refresh)
  | Ok (Wire_lane_addons.Declaration_published { state; document; durability; owner_recheck_required }) ->
      let runtime = invalidate () in
      let runtime =
        if not current || owner_recheck_required || Option.is_some runtime.pending_addon_decl_path then runtime
        else Runtime_addons_store.apply_addon_declaration_doc ~observed_at:now
               ~source_path:document.source_path document runtime
      in
      let ko, en =
        match state with
        | Declaration_created -> "선언 생성", "Declaration created"
        | Declaration_saved -> "선언 수정", "Declaration saved"
        | Declaration_unchanged -> "선언 변경 없음", "Declaration unchanged"
      in
      let notice = Say.make ~ko:(ko ^ " · " ^ file_name) ~en:(en ^ " · " ^ file_name) in
      let notices =
        if owner_recheck_required then
          [ notice; Say.make ~ko:"현재 파일과 소유자를 다시 확인하세요"
                        ~en:"Check the current file and its owner" ]
        else [ notice ]
      in
      let level, notices =
        match durability with
        | Wire_lane_addons.Declaration_durable ->
            (if owner_recheck_required then Model.Toast_warning
             else if current then Model.Toast_success else Model.Toast_info), notices
        | Wire_lane_addons.Declaration_unconfirmed detail ->
            let detail = Chat_secrets.scrub_secrets_in_text detail in
            (Model.Toast_warning,
             notices @ [ Say.make ~ko:("디스크 기록 미확인 · " ^ detail)
                           ~en:("Disk durability unconfirmed · " ^ detail) ])
      in
      let pending = Say.make ~ko:"적용 대기 중" ~en:"Reconciliation pending" in
      let toast = Say.concat ~sep:" · " (notices @ [ pending ]) in
      let next = { m with runtime } in
      let next = if current then close Declaration next else next in
      (Model.with_toast ~now ~level (attributed toast) next, refresh)

let addon_action ~now ~instance_id ~request_id ~submission_id ~operation
    (result : (Wire_lane_addons.addon_action_receipt, Msg.http_error) result) (m : Model.t) =
  let address worker request =
    String.equal worker instance_id && String.equal request request_id in
  let matches (item : Runtime_state.pending_action) = address item.worker item.request in
  let incident err model =
    Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "addons")
      ~context:(Say.make ~ko:"Add-on 작업 확인" ~en:"Add-on action receipt") err model in
  let background = Int.equal submission_id Runtime_state.action_refresh_id in
  let ignore_read () =
    (* A superseded foreground read can still report a failure in history
       without replacing the receipt. Background reads only need to act on
       changes to the session or workspace in the current epoch. *)
    match result with
    | Error err when not background -> incident err m
    | Error ((Msg.Http_error { status = (401 | 403); _ } | Msg.Workspace_mismatch _) as err) ->
        incident err m
    | Error (Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) | Ok _ -> m, [] in
  let repeat = match m.runtime.addon_action_visit with
    | Some (visit, Runtime_state.Repeat_action { previous; _ }) when matches previous -> Some visit
    | Some (_, (Submit_action | Check_action _ | Report_checked_action _ | Repeat_action _)) | None -> None in
  (* A foreground submission needs its own read to decide whether to post. *)
  if background && Option.is_some repeat then ignore_read () else
  let pending = List.find_opt matches m.runtime.addon_pending_actions in
  let result = Result.bind result (fun receipt ->
    match pending with
    | Some item when not (Agent_core_sha256.equal item.input receipt.action_digest) ->
        Error (Msg.Decode_error "The Add-on receipt identifies different input")
    | None | Some _ -> Ok receipt) in
  (* A refusal of a retry cannot settle the original attempt. Keep the
     strongest known state even if the first POST reply arrived late. *)
  let status = match result with
    | Error (Msg.Http_error { status; _ }) -> Some status
    | Error (Msg.Decode_error _ | Msg.Transport _ | Msg.Workspace_mismatch _) | Ok _ -> None in
  let refused = match pending with
    | Some { progress = Awaiting_receipt (Some first); _ } ->
        operation = `Post && Int.equal first submission_id &&
        Option.exists (fun code -> List.mem code [400;401;403;404;409;422]) status
    | Some { progress = (Awaiting_receipt None | Acknowledged | Uncertain_result); _ } | None -> false in
  (* The original POST and a repeat lookup can finish in either order.
     Only a final answer can end a lookup still in flight. After a failed
     lookup the old POST can correct the notice on its own unchanged draft. *)
  let definitive, in_progress = match result with
    | Ok { state = (Confirmed | Failed_before_effect); _ } -> true, false
    | Ok { state = (Queued | Running); _ } -> false, true
    | Ok { state = Outcome_unknown; _ } -> false, false
    | Error _ -> refused, false in
  let owner =
    if operation = `Post && definitive && Option.is_some pending
    then Option.value ~default:submission_id repeat else submission_id in
  let intent = match m.runtime.addon_action_visit with
    | Some (_, (Runtime_state.Report_checked_action { worker; request } as notice)) ->
        if Option.is_some pending && (refused || Result.is_ok result)
           && (operation = `Post || not in_progress) && address worker request
        then Some notice else None
    | Some (number, (Check_action { worker; request } as check)) ->
        (* A final answer from a refresh can settle a read-only status
           request. An older error or progress response cannot do so. *)
        if address worker request &&
           ((operation = `Lookup && Int.equal number submission_id)
            || (Option.is_some pending && definitive))
        then Some check else None
    | Some (number, ((Submit_action | Repeat_action _) as intent)) ->
        if Int.equal number owner then Some intent else None
    | None -> None in
  (* Editing or closing a draft releases the form, but the operator still
     needs to know that another submission would start a new action. *)
  let reporting = match intent with
    | Some (Report_checked_action _) -> true
    | Some (Submit_action | Check_action _ | Repeat_action _) | None -> false in
  let own_form = match m.inline_modal with
    | Some { addon_check_failed_for = Some (worker, id); submitting = false; error = Some _; _ }
      when reporting -> address worker id
    | Some modal -> not reporting && modal.submitting && Int.equal modal.submission_id owner
    | None -> false in
  let current = Option.is_some intent in
  (* A late acknowledgement still leaves the final result to a future
     refresh. Progress and read errors must not consume that notification. *)
  let runtime = if not current || (reporting && in_progress) then m.runtime else
    let addon_action_visit = match operation, result, pending with
      | `Lookup, Error _, Some item ->
          Some (submission_id, Runtime_state.Report_checked_action
            { worker = item.worker; request = item.request })
      | (`Lookup | `Post), (Ok _ | Error _), (Some _ | None) -> None in
    { m.runtime with addon_action_visit } in
  if operation = `Lookup && not current && not own_form && Option.is_none pending then ignore_read () else
  let settle (item : Runtime_state.pending_action) =
    if not (matches item) then Some item else
    match result with
    | Ok { state = (Confirmed | Failed_before_effect); _ } -> None
    | Ok { state = Outcome_unknown; _ } -> Some { item with progress = Uncertain_result }
    | Ok { state = (Queued | Running); _ } ->
        (match item.progress with
         | Awaiting_receipt _ -> Some { item with progress = Acknowledged }
         | Acknowledged | Uncertain_result -> Some item)
    | Error _ -> if refused then None else Some item in
  let runtime = { runtime with addon_pending_actions = List.filter_map settle runtime.addon_pending_actions } in
  (* A plain status lookup has no continuation. The transient input belongs
     only to the explicit repeat and is discarded when the visit ends. *)
  let follow = match intent, operation, pending with
    | Some (Runtime_state.Repeat_action { previous; expected_incarnation; action; from_form }), `Lookup, Some item
      when matches previous && (not from_form || own_form) && String.equal instance_id expected_incarnation ->
        let post request =
          let modal = if from_form then m.inline_modal else None in
          Some (Update_submit_addons.post_action ?modal ~instance_id ~expected_incarnation ~request action { m with runtime }) in
        (match previous.progress with
         | Acknowledged when item.progress = Acknowledged ->
             (match result with
              | Ok { state = (Confirmed | Failed_before_effect); _ } -> post `New
              | Ok { state = (Queued | Running | Outcome_unknown); _ } | Error _ -> None)
         | Awaiting_receipt _ when item.progress = previous.progress && status = Some 400 ->
             (* A 400 does not prove absence. Let admission check the same ID. *)
             post (`Recover item)
         | Acknowledged | Awaiting_receipt _ | Uncertain_result -> None)
    | (Some (Repeat_action _ | Submit_action | Check_action _ | Report_checked_action _) | None), _, _ -> None in
  let finish m error =
    if not own_form then m else
    match error, m.Model.inline_modal with
    | _, Some modal when reporting && operation = `Lookup ->
        (* Only the old notice belongs to this read, never the draft. *)
        { m with inline_modal = Some { modal with error; addon_check_failed_for = None } }
    | Some detail, Some modal ->
        let addon_check_failed_for = match operation, result, pending with
          | `Lookup, Error _, Some item -> Some (item.worker, item.request)
          | (`Lookup | `Post), (Ok _ | Error _), (Some _ | None) ->
              if reporting && in_progress then modal.addon_check_failed_for else None in
        { m with inline_modal = Some { modal with submitting = false; addon_check_failed_for; error = Some detail } }
    | None, Some _ ->
        { m with nav = { m.nav with overlay = m.nav.return_overlay; return_overlay = None }; inline_modal = None }
    | _, None -> m
  in
  match follow, result with
  | Some submitted, _ -> submitted
  | None, Error _ when background -> ignore_read ()
  | None, Error err ->
      let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
      let message =
        if refused && (Option.is_some repeat || reporting) then
          Say.resolve m.lang (Say.make
            ~ko:("첫 요청이 거절됐습니다. 다시 보내면 새 요청으로 접수합니다. " ^ request_id ^ " · " ^ detail)
            ~en:("The first request was refused. Resubmitting starts a new request. " ^ request_id ^ " · " ^ detail))
        else if refused || Option.is_none pending then detail
        else Say.resolve m.lang (Say.make
            ~ko:(Printf.sprintf "결과 미확인 · %s · 같은 입력은 기존 요청을 먼저 조회합니다. %s" request_id detail)
            ~en:(Printf.sprintf "Result unverified · %s · Repeating the input checks this request first. %s" request_id detail)) in
      let next = finish { m with runtime } (Some message) in
      let next, cmds = incident err next in
      if not current then next, cmds else
        Model.with_toast ~now ~level:Model.Toast_error (Say.make ~ko:message ~en:message) next, cmds
  | None, Ok receipt ->
      let refresh_last = background && Option.is_some pending &&
        Option.exists (fun (last : Wire_lane_addons.addon_action_receipt) ->
          String.equal last.instance_id instance_id && String.equal last.request_id request_id)
          (Observed.to_option runtime.addon_last_action_receipt) in
      let runtime = if current || refresh_last
        then Runtime_addons_store.apply_addon_action_receipt ~observed_at:now receipt runtime else runtime in
      let state = Wire_lane_addons.action_state_name receipt.state in
      let label = Printf.sprintf "%s · %s" request_id state in
      let level, issue = match receipt.state with
        | Confirmed -> Model.Toast_success, None
        | Queued | Running ->
            (match intent with
             | Some (Runtime_state.Repeat_action _ | Report_checked_action _) -> Model.Toast_info, Some label
             | Some (Submit_action | Check_action _) | None -> Model.Toast_info, None)
        | Failed_before_effect -> Model.Toast_error, Some label
        | Outcome_unknown -> Model.Toast_warning, Some label in
      let message = match intent with
        | Some (Runtime_state.Report_checked_action _) when receipt.state = Confirmed ->
            Say.make
              ~ko:("첫 요청이 완료됐습니다. 다시 보내면 새 작업이 실행됩니다. " ^ request_id)
              ~en:("The first action completed. Submitting again starts a new action. " ^ request_id)
        | Some (Report_checked_action _) ->
            Say.make ~ko:("첫 요청 결과 · " ^ label) ~en:("First action result · " ^ label)
        | Some (Runtime_state.Repeat_action _) ->
            Say.make ~ko:("이전 요청 조회 · " ^ label) ~en:("Checked previous request · " ^ label)
        | Some (Submit_action | Check_action _) | None -> Say.literal label in
      let next = finish { m with runtime } issue in
      let next = if current then Model.with_toast ~now ~level message next else next in
      let cmds = match operation with
        | `Post -> [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
        | `Lookup -> [] in
      next, cmds

let browser ~now ~modal_submission_id ~(request : Wire_browser_lane.browser_operation) result (m : Model.t) =
  let form = Browser (request, modal_submission_id) in
  let context =
    match request with
    | Command -> Say.make ~ko:"브라우저 명령" ~en:"Browser command"
    | Interaction { action; tab_id; _ } ->
        Say.make ~ko:(Printf.sprintf "브라우저 조작 (%s · #%d)" action tab_id)
          ~en:(Printf.sprintf "Browser interaction (%s · #%d)" action tab_id)
  in
  let result =
    match result with
    | Ok (Wire_browser_lane.Interaction_completed page)
      when not (Runtime_browser_store.target_is_current page m.runtime) ->
        Error (Msg.Decode_error "The browser connection changed. Check the action outcome before retrying.")
    | Ok (Command_completed | Interaction_completed _ | Operation_deferred | Operation_failed _)
    | Error _ -> result
  in
  match result with
  | Error err ->
      let runtime = { m.runtime with browser_last_receipt = Observed.unreported } in
      fail ~now ~source:(Health.Source_runtime "browser") ~context form err { m with runtime }
  | Ok (receipt : Wire_browser_lane.browser_op_receipt) ->
      let receipt = match receipt with
        | Operation_failed reason -> Wire_browser_lane.Operation_failed
            (Chat_secrets.scrub_secrets_in_text reason)
        | Command_completed | Interaction_completed _ | Operation_deferred -> receipt
      in
      let runtime = Runtime_browser_store.apply_browser_op_receipt ~observed_at:now receipt m.runtime in
      let next, level, toast =
        match receipt with
        | Command_completed | Interaction_completed _ ->
            let label = Say.concat ~sep:" " [context; Say.make ~ko:"완료" ~en:"completed"] in
            close form m, Model.Toast_success, label
        | Operation_deferred ->
            let label = Say.make ~ko:"브라우저 조작 보류 · 재시도 전에 결과를 확인하세요"
                ~en:"Browser operation deferred · check the result before retrying" in
            form_error form (Say.resolve m.lang label) m, Model.Toast_info, label
        | Operation_failed reason ->
            ( form_error form reason m
            , Model.Toast_warning
            , Say.make ~ko:("브라우저 오류: " ^ reason) ~en:("Browser error: " ^ reason) )
      in
      Model.with_toast ~now ~level toast { next with runtime }, []
