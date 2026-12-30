open Masc_tui_core
open Masc_tui_protocol

let visible (m : Model.t) =
  Nav.equal_workspace m.nav.workspace Nav.Runtime
  && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
  && Option.is_none (Model.active_inspector m)
  && Option.is_none m.runtime.machine_view
  && Rbac.is_allowed m.auth_session Rbac.Workspace_read

let selected_removal (rt : Runtime_state.t) =
  let reason ko en = Error (Say.make ~ko ~en) in
  let select () = reason "설치 목록에서 해제할 항목을 고르세요."
      "Select an installation or a manual run first." in
  match Runtime_addons_store.selected_addon_instance rt with
  | Some inst -> Ok (Nav.Detach_worker inst.instance_id, inst.title)
  | None when rt.addon_view <> Installations -> select ()
  | None ->
      (* A mismatched or restarting worker is not a disabled installation. *)
      match Runtime_addon_rows.selected rt with
      | Some (Installation (d, None))
        when not d.enabled && d.application_kind = Inactive && Option.is_none d.instance_id
             && Wire_common.is_lowercase_sha256_hex d.source_revision ->
          Ok (Nav.Remove_inactive { installation_id = d.id; source_path = d.source_path;
                                   source_revision = d.source_revision; desired_revision = d.desired_revision },
              d.title)
      | Some (Installation (d, _)) ->
          (match d.application_kind with
           | Cleaning -> reason "워커를 정리하고 있습니다. 정리가 끝나면 다시 시도하세요."
               "Wait for worker cleanup to finish before removing this installation."
           | Starting -> reason "워커가 시작 중입니다. 시작이 끝나면 다시 시도하세요."
               "Wait for the worker to finish starting."
           | Failed -> reason "설정 적용에 실패했습니다. 대시보드에서 오류와 등록 파일을 확인하세요."
               "Settings failed to apply. Review the error and declaration in the dashboard."
           | Applied | Inactive | Unknown ->
               reason "설정 파일과 실행 상태를 확인할 수 없습니다. [r]로 다시 읽으세요."
                 "Could not verify the file and worker state. Press [r] to reload.")
      | Some (Issue _) -> reason "설정 파일을 읽지 못했습니다. 대시보드에서 파일을 확인하세요."
          "Cannot read the declaration. Review the file in the dashboard."
      | Some (Worker _ | Record _) | None -> select ()

let shows_detail (m : Model.t) =
  match m.nav.overlay with
  | None -> true
  | Some overlay ->
      match selected_removal m.runtime with
      | Ok (target, title) ->
          Nav.equal_overlay overlay (Nav.Inline_action (Nav.Addon_detach_confirm {target; title}))
      | Error _ -> false

let requested ~force (m : Model.t) =
  let rt = m.runtime in
  if not (visible m && shows_detail m) || m.nav.filter_focused then []
  else match rt.addon_view with
  | History | Catalog | Browser -> []
  | Installations -> (
      match Runtime_addon_rows.target rt, rt.addon_detail with
      | None, _ -> []
      | Some target, Some (Impact (held, _)) when not force && Wire_addon_impact.equal_target held target -> []
      | Some target, (None | Some (Impact _ | Journal _)) -> [ Cmd.Get_addon_impact target ])
  | Logs _ ->
      if not (Rbac.is_allowed m.auth_session Rbac.Admin_only) then []
      else match Runtime_addon_rows.log_target rt, rt.addon_detail with
        | None, _ -> []
        | Some target, Some (Journal (held, _)) when not force && held = target -> []
        | Some target, (None | Some (Impact _ | Journal _)) -> [ Cmd.Get_addon_logs target ]

(* The selected installation can change through a cursor move, a filter, or
   the inventory's own reply. They all pass here before the command leaves. *)
let follow ~now (m : Model.t) cmds =
  if not (visible m) then
    let rt = m.runtime in
    if Option.is_none rt.addon_detail && Runtime_state.without_logs rt.addon_view <> History then m, cmds
    else { m with runtime = { rt with addon_detail = None; addon_history = Observed.unreported } }, cmds
  else
    let queued req =
      List.exists
        (fun command ->
          (match command with
          | Cmd.Http_get { epoch; req = current } -> Epoch.equal epoch m.epoch && req = current
          | _ -> false) [@warning "-4"])
        cmds
    in
    let reads = requested ~force:false m in
    let cmds = List.fold_left (fun acc req ->
        if queued req then acc else Cmd.Http_get { epoch = m.epoch; req } :: acc) cmds reads in
    let reserve (rt : Runtime_state.t) command =
      (match command with
      | Cmd.Http_get { epoch; req } when Epoch.equal epoch m.epoch ->
          let start slot = Observed.supersede (Cmd.read_of_get ~epoch ~now req) slot in
          (match req with
          | Cmd.Get_addon_history ->
              { rt with addon_history = Observed.reserve (Cmd.read_of_get ~epoch ~now req) rt.addon_history }
          | Cmd.Get_addon_impact target ->
              let hold = match rt.addon_detail with
                | Some (Impact (held, slot)) when Wire_addon_impact.equal_target held target -> slot
                | Some (Impact _ | Journal _) | None -> Observed.unreported
              in
              { rt with addon_detail = Some (Impact (target, start hold)) }
          | Cmd.Get_addon_logs target when Rbac.is_allowed m.auth_session Rbac.Admin_only ->
              let hold = match rt.addon_detail with
                | Some (Journal (held, slot)) when held = target -> slot
                | Some (Impact _ | Journal _) | None -> Observed.unreported
              in
              { rt with addon_detail = Some (Journal (target, start hold)) }
          | _ -> rt)
      | _ -> rt)
      [@warning "-4"]
    in
    let runtime =
      match m.runtime.addon_detail with
      | Some (Journal (held, _))
        when not (Rbac.is_allowed m.auth_session Rbac.Admin_only)
             || Runtime_addon_rows.log_target m.runtime <> Some held ->
          { m.runtime with addon_detail = None }
      | Some (Impact (held, _))
        when not (Option.exists (Wire_addon_impact.equal_target held) (Runtime_addon_rows.target m.runtime)) ->
          { m.runtime with addon_detail = None }
      | Some (Impact _ | Journal _) | None -> m.runtime
    in
    let runtime = List.fold_left reserve runtime cmds in
    (if runtime == m.runtime then m else { m with runtime }), cmds

let current (m : Model.t) started_at slot =
  visible m
  && match slot with
     | Observed.Loading read | Observed.Value { reading = Observed.Reading read; _ } ->
         Clock.Mono.compare started_at read.since_ns >= 0
     | Observed.Absent | Observed.Unreported | Observed.Failed _
     | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ } -> false

let impact ~now ~target ~started_at result (m : Model.t) =
  match m.runtime.addon_detail with
  | Some (Impact (held, slot))
    when m.runtime.addon_view = Installations && current m started_at slot
         && Wire_addon_impact.equal_target held target
         && Option.exists (Wire_addon_impact.equal_target target) (Runtime_addon_rows.target m.runtime) -> (
      match result with
      | Ok data ->
          let addon_detail =
            if Observed.noticed slot then None
            else Some (Runtime_state.Impact (target, Observed.settle (Observed.answer ~observed_at:now data) slot))
          in
          ({ m with runtime = { m.runtime with addon_detail } }, [])
      | Error err ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } (model : Model.t) ->
              let addon_detail =
                if Observed.noticed slot then None
                else Some (Runtime_state.Impact (target, settle_failed_read slot))
              in
              { model with runtime = { model.runtime with addon_detail } })
            ~source:(Health.Source_runtime "addon_impact")
            ~ko:"설치 영향 조회" ~en:"Add-on impact" err m)
  | Some (Impact _ | Journal _) | None -> (
      match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now
            ~source:(Health.Source_runtime "addon_impact")
            ~ko:"설치 영향 조회" ~en:"Add-on impact" err m)

let logs ~now ~target ~started_at result (m : Model.t) =
  match m.runtime.addon_detail with
  | Some (Journal (held, slot))
    when Rbac.is_allowed m.auth_session Rbac.Admin_only && current m started_at slot
         && target = held && Runtime_addon_rows.log_target m.runtime = Some target -> (
      match result with
      | Ok data ->
          let addon_detail =
            Some (Runtime_state.Journal (target, Observed.settle (Observed.answer ~observed_at:now data) slot))
          in
          ({ m with runtime = { m.runtime with addon_detail } }, [])
      | Error err ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } (model : Model.t) ->
              let addon_detail =
                Some (Runtime_state.Journal (target, settle_failed_read slot))
              in
              { model with runtime = { model.runtime with addon_detail } })
            ~source:(Health.Source_runtime "addon_logs")
            ~ko:"설치별 로그 조회" ~en:"Installation logs" err m)
  | Some (Impact _ | Journal _) | None -> (
      match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now
            ~source:(Health.Source_runtime "addon_logs")
            ~ko:"설치별 로그 조회" ~en:"Installation logs" err m)
