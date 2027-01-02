open Masc_tui_core
open Masc_tui_protocol

let runtime_trace_matches_active (m : Model.t) keeper =
  match Model.active_inspector m with
  | None
    when (not (Model.is_personal_keepers_mode m))
         && Nav.equal_workspace m.nav.workspace Nav.Keepers
         && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace -> (
      match Model.selected_keeper_name m with
      | Some k ->
          let ks = Keeper_context_store.get_keeper ~keeper:k m.keeper_context in
          Keeper_context_store.equal_trace_section ks.trace_section
            Keeper_context_store.Trace_runtime
          && String.equal k keeper
      | None -> false)
  | Some _ | None -> false

let sandbox_read_can_retain = function
  | Msg.Http_error { status = (401 | 403); _ } | Msg.Workspace_mismatch _ ->
      false
  | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ -> true

let finish_fleet_sandboxes infra (m : Model.t) =
  let next = { m with infra } in
  next, View_fetches.sandbox_detail_fetch next

let on_infra f (m : Model.t) = { m with infra = f m.infra }

(* A probe in progress supersedes both an earlier absence and a read
   failure. Keep measured values visible with their stale marker. *)
let pending_observation = function
  | Observed.Value _ as value -> Observed.settle Observed.answer_not_ready value
  | Observed.Unreported | Observed.Loading _ | Observed.Absent | Observed.Failed _ ->
      Observed.unreported

let sandbox_probe ~now result (m : Model.t) =
  let open Wire_sandbox_probe in
  let notify = Model.with_toast ~now ~level:Model.Toast_info in
  let fleet message =
    (* The completion event can precede the POST reply. Reconcile once
       now and keep the ordinary dataset subscription for later results. *)
    let next = notify message { m with infra = Infra_store.invalidate_sandbox_list m.infra } in
    next, Rbac_policy.filter_cmds next.auth_session
      [ Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_sandboxes } ]
  in
  match result with
  | Ok (Keeper_observed { keeper; measured_at }) ->
      let infra = Infra_store.invalidate_keeper_sandbox ~keeper ~measured_at m.infra in
      let label = Text_util.sanitize_single_line keeper in
      let next =
        notify (Say.make ~ko:(label ^ " 샌드박스 관측 기록됨")
                  ~en:("Sandbox observation recorded for " ^ label)) { m with infra }
      in
      next, View_fetches.sandbox_detail_fetch ~keeper next
  | Ok Fleet_started ->
      fleet (Say.make ~ko:"전체 샌드박스 측정 시작" ~en:"Started measuring all sandboxes")
  | Ok Fleet_in_progress ->
      fleet (Say.make ~ko:"전체 샌드박스 측정 진행 중" ~en:"Sandbox inventory already in progress")
  | Error err ->
      let next, cmds = Update_incident.record_http_incident ~now
        ~source:(Health.Source_sandbox "probe")
        ~context:(Say.make ~ko:"샌드박스 측정" ~en:"Sandbox measurement") err m
      in
      match err with
      | Msg.Workspace_mismatch _ -> next, cmds
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          let level, message = match Msg.write_outcome err with
            | Msg.Write_unknown ->
                Model.Toast_warning, Say.make ~ko:"샌드박스 측정 결과를 확인하지 못했습니다."
                  ~en:"Sandbox measurement unconfirmed"
            | Msg.Write_refused -> Model.Toast_error, Msg.http_error_summary err
          in
          Model.with_toast ~now ~level message next, cmds

let sandboxes ~now
    (result : (Wire_infra.sandboxes_fleet_read, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok Wire_infra.Sandboxes_fleet_pending ->
      let sandboxes = pending_observation m.infra.sandboxes in
      { m with infra = { m.infra with sandboxes } }, []
  | Ok (Wire_infra.Sandboxes_fleet_unavailable { message }) ->
      Update_reply_failure.rejected_read ~now ~source:(Health.Source_sandbox "fleet")
        ~summary:(Say.make ~ko:"샌드박스 목록 조회 실패" ~en:"Sandbox inventory unavailable")
        ~retryable:true
        ~fail:(fun failure ->
          on_infra (fun (x : Infra_store.t) ->
            { x with sandboxes = Observed.settle (Observed.answer_failed failure) x.sandboxes }))
        message m
  | Ok (Wire_infra.Sandboxes_fleet_ready sb) ->
      finish_fleet_sandboxes (Infra_store.apply_sandboxes ~observed_at:now sb m.infra) m
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          finish_fleet_sandboxes (Infra_store.apply_missing_sandbox_route ~fleet:m.fleet m.infra) m
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_infra (fun (x : Infra_store.t) ->
                   let x =
                     if sandbox_read_can_retain err then x else Infra_store.discard_sandbox_inventory x
                   in
                   { x with sandboxes = settle_failed_read x.sandboxes })))
            ~source:(Health.Source_sandbox "fleet") ~ko:"샌드박스 조회"
            ~en:"Sandboxes fetch" err m)

let keeper_sandbox ~now
    ~(keeper : string)
    (result : (Wire_infra.keeper_sandbox_read, Msg.http_error) result)
    (m : Model.t) =
  let read = Infra_store.keeper_sandbox_read_for ~keeper m.infra in
  let set ?(retain_detail = false) observation =
    on_infra (Infra_store.set_keeper_sandbox ~keeper ~retain_detail observation)
  in
  let pending () =
    set ~retain_detail:true (pending_observation read.observation) m, []
  in
  let missing () = set Observed.absent m, [] in
  let failed err =
    Update_reply_failure.read_err_reply ~now
      ~fail:(fun { settle_failed_read } ->
        set ~retain_detail:(sandbox_read_can_retain err)
          (settle_failed_read Observed.unreported))
      ~source:(Health.Source_sandbox keeper) ~ko:"Keeper 샌드박스 조회"
      ~en:"Keeper sandbox fetch" err m
  in
  let rejected ~retryable message =
    Update_reply_failure.rejected_read ~now ~source:(Health.Source_sandbox keeper)
      ~summary:(Say.make ~ko:"Keeper 샌드박스 조회 실패" ~en:"Keeper sandbox unavailable")
      ~retryable
      ~fail:(fun failure ->
        set ~retain_detail:retryable
          (Observed.settle (Observed.answer_failed failure) Observed.unreported))
      message m
  in
  let settled, cmds =
    match result with
    | Ok (Wire_infra.Keeper_sandbox_found { keeper = owner; _ }
        | Wire_infra.Keeper_sandbox_pending { keeper = owner; _ }
        | Wire_infra.Keeper_sandbox_not_found { keeper = owner; _ }
        | Wire_infra.Keeper_sandbox_invalid_name { keeper = owner; _ })
      when not (String.equal owner keeper) ->
        failed (Msg.Decode_error "sandbox telemetry belongs to another Keeper")
    | Ok (Wire_infra.Keeper_sandbox_found ks) ->
        set (Observed.settle (Observed.answer ~observed_at:now ks) read.observation) m, []
    | Ok (Wire_infra.Keeper_sandbox_pending _) -> pending ()
    | Ok (Wire_infra.Keeper_sandbox_not_found _) -> missing ()
    | Ok (Wire_infra.Keeper_sandbox_invalid_name { message; _ }) ->
        rejected ~retryable:false message
    | Ok (Wire_infra.Keeper_sandbox_unavailable { message }) ->
        rejected ~retryable:true message
    | Error err -> failed err
  in
  let followup =
    if View_fetches.sandbox_selection_changed ~before:m settled then
      View_fetches.sandbox_detail_fetch settled
    else if Infra_store.sandbox_read_changed read && Epoch.equal m.epoch settled.epoch then
      View_fetches.sandbox_detail_fetch ~keeper settled
    else []
  in
  (settled, cmds @ followup)

let repositories ~now
    (result : (Wire_infra.repository_list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok repos ->
      let infra =
        Infra_store.apply_repositories ~observed_at:now repos m.infra
      in
      let next = { m with infra } in
      let extra_cmds =
        if
          Nav.equal_workspace next.nav.workspace Nav.Infra
          && Nav.equal_infra_tab next.infra.active_tab Nav.Infra_repos_changes
        then View_fetches.fetches_for_current_view next
        else []
      in
      (next, extra_cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               { x with repositories = settle_failed_read x.repositories })))
        ~source:Health.Source_client_http ~ko:"저장소 목록 조회"
        ~en:"Repositories fetch" err m

let repository_detail ~now
    ~(repo_id : string)
    (result : (Wire_infra.repository_observation, Msg.http_error) result)
    (m : Model.t) =
  let result =
    match result with
    | Ok obs when not (String.equal obs.repo_id repo_id) ->
        Error (Msg.Decode_error "Git observation belongs to another repository")
    | Ok _ | Error _ -> result
  in
  match result with
  | Ok obs ->
      ( {
          m with
          infra =
            Infra_store.apply_repository_detail ~repo_id ~observed_at:now obs
              m.infra;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (Infra_store.fail_repository_detail ~repo_id (settle_failed_read))))
        ~source:Health.Source_client_http ~ko:"저장소 Git 상태 조회"
        ~en:"Repository git status fetch" err m

let repository_activity ~now
    ~(repo_id : string)
    (result : (Wire_infra.repository_activity, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok activity ->
      ( {
          m with
          infra =
            Infra_store.apply_repo_activity ~repo_id ~observed_at:now activity
              m.infra;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (Infra_store.fail_repo_activity ~repo_id (settle_failed_read))))
        ~source:Health.Source_client_http ~ko:"파일 변경 조회"
        ~en:"File changes fetch" err m

let system_logs ~now ~level
    (result : (Wire_infra.system_log_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok entries ->
      let apply =
        match level with
        | None -> Infra_store.apply_log_snapshot
        | Some level -> Infra_store.apply_level_logs ~level
      in
      ({ m with infra = apply entries m.infra }, [])
  | Error err ->
      Update_reply_failure.err_reply ~now
        (* The log list has no observation state; the incident carries the failure. *)
        ~fail:Fun.id
        ~source:Health.Source_client_http ~ko:"시스템 로그 조회"
        ~en:"System logs fetch" err m

let activity_events ~now
    (result : (Wire_infra.activity_event_item list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok items ->
      ( {
          m with
          infra = Infra_store.apply_activity_events_backfill items m.infra;
        }
      , [] )
  | Error err ->
      Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
        ~ko:"활동 이벤트 백필 조회" ~en:"Activity events backfill" err m

let keeper_runtime_trace ~now
    ~(keeper : string)
    (result : (Wire_infra.runtime_trace_snapshot, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok snap ->
      if not (runtime_trace_matches_active m keeper) then (m, [])
      else
        ( {
            m with
            infra =
              Infra_store.apply_runtime_trace ~observed_at:now ~keeper snap
                m.infra;
          }
        , [] )
  | Error err -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"런타임 트레이스 조회" ~en:"Runtime trace fetch" err m
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (runtime_trace_matches_active m keeper) then (m, [])
          else
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_infra (fun (x : Infra_store.t) ->
                     let held =
                       match Observed.to_option x.runtime_trace with
                       | Some (ck, _) when not (String.equal ck keeper) ->
                           Observed.unreported
                       | Some _ | None -> x.runtime_trace
                     in
                     {
                       x with
                       runtime_trace = settle_failed_read held;
                       runtime_trace_keeper = Some keeper;
                     })))
              ~source:Health.Source_client_http ~ko:"런타임 트레이스 조회"
              ~en:"Runtime trace fetch" err m)

let workspace_children ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(dir : string)
    (result : (Wire_infra.workspace_tree_node list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok nodes ->
      let infra =
        Infra_store.apply_workspace_children ~scope ~dir nodes m.infra
      in
      ({ m with infra }, [])
  | Error err ->
      Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
        ~ko:"작업 공간 트리 조회" ~en:"Workspace tree fetch" err m

let workspace_files ~now
    ~(scope : Wire_infra.workspace_scope)
    (result : (Wire_infra.workspace_files_catalog, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok catalog ->
      ( {
          m with
          infra =
            Infra_store.apply_workspace_files ~observed_at:now ~scope catalog
              m.infra;
        }
      , [] )
  | Error err ->
      if not (Wire_infra.equal_workspace_scope scope m.infra.code.scope) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"작업 공간 파일 목록 조회" ~en:"Workspace files fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     {
                       x.code with
                       files_catalog = settle_failed_read x.code.files_catalog;
                     };
                 })))
          ~source:Health.Source_client_http ~ko:"작업 공간 파일 목록 조회"
          ~en:"Workspace files fetch" err m

let workspace_search ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(query : string)
    ~(generation : int)
    (result : (Wire_infra.workspace_search_result, Msg.http_error) result)
    (m : Model.t) =
  let is_current =
    Infra_store.workspace_search_is_current ~scope ~query ~generation m.infra
  in
  (* An answer to another query is no answer to this one, and no other reply
     will come for it. *)
  let result =
    match result with
    | Ok res when not (String.equal res.query query) ->
        Error (Msg.Decode_error "workspace search query mismatch")
    | Ok _ | Error _ -> result
  in
  match result with
  | Ok res ->
      if not is_current then (m, [])
      else
        let infra =
          Infra_store.apply_workspace_search ~observed_at:now ~scope res m.infra
        in
        let focus_results =
          Option.is_none (Model.active_inspector m)
          && Nav.equal_workspace m.nav.workspace Nav.Infra
          && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
          && Wire_infra.equal_workspace_scope scope m.infra.code.scope
        in
        let nav =
          if focus_results then { m.nav with pane_index = 1 } else m.nav
        in
        ({ m with infra; nav }, [])
  | Error err ->
      if not is_current then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"코드 검색" ~en:"Code search" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     {
                       x.code with
                       active_search_query = None;
                       search_result = settle_failed_read x.code.search_result;
                     };
                 })))
          ~source:Health.Source_client_http ~ko:"코드 검색" ~en:"Code search" err m

let workspace_file ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(path : string)
    (result : (Wire_infra.workspace_file_content, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok content ->
      let infra =
        if Option.equal String.equal (Some path) m.infra.code.active_file_path then
          Infra_store.apply_workspace_file ~observed_at:now ~scope ~path content
            m.infra
        else m.infra
      in
      (* The File inspector reads Keeper workspaces only; the slot drops a
         reply for any file other than the one it holds. *)
      let infra =
        match scope with
        | Wire_infra.Ws_keeper keeper ->
            Infra_store.apply_file_peek ~observed_at:now ~keeper ~path content infra
        | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> infra
      in
      ({ m with infra }, [])
  | Error err ->
      let matches_peek =
        match scope, m.infra.file_peek with
        | Wire_infra.Ws_keeper keeper, Some (r : Infra_store.file_peek_read) ->
            String.equal r.peek_keeper keeper && String.equal r.peek_path path
        | (Wire_infra.Ws_keeper _ | Wire_infra.Ws_project | Wire_infra.Ws_repo _),
          (Some _ | None) ->
            false
      in
      let matches_code =
        Wire_infra.equal_workspace_scope scope m.infra.code.scope
        && Option.equal String.equal (Some path) m.infra.code.active_file_path
      in
      if not (matches_peek || matches_code) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"파일 내용 조회" ~en:"File read" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 let x =
                   match scope with
                   | Wire_infra.Ws_keeper keeper ->
                       Infra_store.fail_file_peek ~keeper ~path ~failure:(settle_failed_read) x
                   | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> x
                 in
                 if Wire_infra.equal_workspace_scope scope x.code.scope
                    && Option.equal String.equal (Some path) x.code.active_file_path
                 then
                   { x with
                     code =
                       { x.code with open_file = settle_failed_read x.code.open_file }
                   }
                 else x)))
          ~source:Health.Source_client_http ~ko:"파일 내용 조회" ~en:"File read"
          err m

let git_branches ~now
    ~(scope : Wire_infra.workspace_scope)
    (result : (Wire_infra.git_branch_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok branches ->
      ( {
          m with
          infra =
            Infra_store.apply_git_branches ~observed_at:now ~scope branches
              m.infra;
        }
      , [] )
  | Error err ->
      if not (Wire_infra.equal_workspace_scope scope m.infra.code.scope) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git 브랜치 조회" ~en:"Git branches fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     {
                       x.code with
                       git_branches = settle_failed_read x.code.git_branches;
                     };
                 })))
          ~source:Health.Source_client_http ~ko:"Git 브랜치 조회"
          ~en:"Git branches fetch" err m

let git_worktrees ~now
    ~(scope : Wire_infra.workspace_scope)
    (result : (Wire_infra.git_worktree_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok wts ->
      ( {
          m with
          infra =
            Infra_store.apply_git_worktrees ~observed_at:now ~scope wts m.infra;
        }
      , [] )
  | Error err ->
      if not (Wire_infra.equal_workspace_scope scope m.infra.code.scope) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git 워크트리 조회" ~en:"Git worktrees fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     {
                       x.code with
                       git_worktrees = settle_failed_read x.code.git_worktrees;
                     };
                 })))
          ~source:Health.Source_client_http ~ko:"Git 워크트리 조회"
          ~en:"Git worktrees fetch" err m

let git_status ~now
    ~(scope : Wire_infra.workspace_scope)
    (result : (Wire_infra.git_status_snapshot, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok snap ->
      let infra = Infra_store.apply_git_status ~observed_at:now ~scope snap m.infra in
      let next = { m with infra } in
      (* The first status in Review picks a change; its diff is the next read. *)
      if
        Option.equal String.equal m.infra.code.active_file_path
          infra.code.active_file_path
      then (next, [])
      else (next, View_fetches.fetches_for_current_view next)
  | Error err ->
      if not (Wire_infra.equal_workspace_scope scope m.infra.code.scope) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git 상태 조회" ~en:"Git status fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     {
                       x.code with
                       git_status = settle_failed_read x.code.git_status;
                     };
                 })))
          ~source:Health.Source_client_http ~ko:"Git 상태 조회"
          ~en:"Git status fetch" err m

let git_blame ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(path : string)
    (result : (Wire_infra.git_blame_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok entries ->
      ( {
          m with
          infra =
            Infra_store.apply_git_blame ~observed_at:now ~scope ~path entries
              m.infra;
        }
      , [] )
  | Error err ->
      if not (Infra_store.git_diff_target_matches ~scope ~path m.infra) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git blame 조회" ~en:"Git blame fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     { x.code with git_blame = settle_failed_read x.code.git_blame };
                 })))
          ~source:Health.Source_client_http ~ko:"Git blame 조회"
          ~en:"Git blame fetch" err m

let is_sandbox_not_running = function
  | Msg.Http_error { status = 503; api_error = Some err; _ } ->
      Wire_common.equal_api_error_code err.Wire_common.code
        Wire_common.Workspace_sandbox_not_running
  | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
  | Msg.Decode_error _ ->
      false

let lsp_question ~now
    ~(attempt : Wire_infra.lsp_attempt)
    (result : (Wire_infra.lsp_answer, Msg.http_error) result)
    (m : Model.t) =
  let ko, en =
    match attempt.request with
    | Wire_infra.Lsp_symbol_lookup _ -> ("심볼 조회", "Symbol lookup")
    | Wire_infra.Lsp_at _ | Wire_infra.Lsp_outline _ ->
        ("언어 서버 질문", "Language server question")
  in
  match result with
  | Ok answer ->
      ( {
          m with
          infra =
            Infra_store.apply_lsp_answer ~observed_at:now ~attempt answer m.infra;
        }
      , [] )
  | Error err
    when not (Infra_store.lsp_attempt_is_current attempt m.infra) ->
      Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
        ~ko ~en err m
  | Error err when is_sandbox_not_running err ->
      let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
      let failure =
        Observed.refused ~request:(Say.make ~ko ~en)
          Observed.Sandbox_not_running ~detail ~retryable:false ~at:now
      in
      let m =
        on_infra
          (fun (x : Infra_store.t) ->
            {
              x with
              code =
                {
                  x.code with
                  lsp_answer =
                    Observed.settle (Observed.answer_failed failure)
                      x.code.lsp_answer;
                };
            })
          m
      in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:Health.Source_client_http
          ~summary:(Observed.refusal_reason Observed.Sandbox_not_running)
          ~detail ~status:Health.Resolved m.incidents
      in
      ({ m with incidents }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code = { x.code with lsp_answer = settle_failed_read x.code.lsp_answer };
               })))
        ~source:Health.Source_client_http ~ko ~en err m

let git_log ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(path : string)
    (result : (Wire_infra.git_log_commit list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok commits ->
      ( {
          m with
          infra =
            Infra_store.apply_git_log ~observed_at:now ~scope ~path commits
              m.infra;
        }
      , [] )
  | Error err ->
      if not (Infra_store.git_diff_target_matches ~scope ~path m.infra) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git 로그 조회" ~en:"Git log fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code = { x.code with git_log = settle_failed_read x.code.git_log };
                 })))
          ~source:Health.Source_client_http ~ko:"Git 로그 조회"
          ~en:"Git log fetch" err m

let git_diff ~now
    ~(scope : Wire_infra.workspace_scope)
    ~(path : string)
    (result : (Wire_infra.git_diff_snapshot, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok diff ->
      ( {
          m with
          infra =
            Infra_store.apply_git_diff ~observed_at:now ~scope ~path diff m.infra;
        }
      , [] )
  | Error err ->
      if not (Infra_store.git_diff_target_matches ~scope ~path m.infra) then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Git diff 조회" ~en:"Git diff fetch" err m
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_infra (fun (x : Infra_store.t) ->
                 {
                   x with
                   code =
                     { x.code with git_diff = settle_failed_read x.code.git_diff };
                 })))
          ~source:Health.Source_client_http ~ko:"Git diff 조회"
          ~en:"Git diff fetch" err m
