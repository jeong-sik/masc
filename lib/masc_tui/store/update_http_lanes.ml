open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let addon_preview_matches_active (m : Model.t) manifest_path =
  m.runtime.addon_view = Catalog &&
  match Runtime_addons_store.selected_addon_catalog_entry m.runtime with
  | Some (Wire_lane_addon_packages.Catalog_package { manifest_path = cur; _ }) ->
      String.equal cur manifest_path
  | Some (Wire_lane_addon_packages.Catalog_issue _) | None -> false

let machine_screen ~now (reply : Wire_machine_stream.subscription * (Masc_tui_term.Png_decode.rgba_image, Msg.http_error) result) (m : Model.t) =
  match reply with
  | subscription, result ->
      let matches_view =
        match m.runtime.machine_view with
        | Some view ->
            Wire_machine_stream.equal_subscription subscription view.Runtime_state.subscription
        | None -> false
      in
      if not matches_view then
        match result with
        | Ok _ -> (m, [])
        | Error err ->
            Update_reply_failure.stale_err_reply ~now
              ~source:(Health.Source_runtime "machine_screen")
              ~ko:"머신 화면 조회" ~en:"Machine screen fetch" err m
      else
        match result with
        | Ok _ ->
            let runtime, read =
              Runtime_addons_store.apply_machine_screen ~subscription
                (Result.map_error Msg.http_error_detail result) m.runtime
            in
            let cmds =
              match read with
              | Some subscription ->
                  [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_machine_screen subscription } ]
              | None -> []
            in
            ({ m with runtime }, cmds)
        | Error (Msg.Workspace_mismatch _ as err) ->
            Update_incident.record_http_incident ~now
              ~source:(Health.Source_runtime "machine_screen")
              ~context:(Say.make ~ko:"머신 화면 조회" ~en:"Machine screen fetch")
              err m
        | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
            let runtime, read =
              Runtime_addons_store.apply_machine_screen ~subscription
                (Error (Msg.http_error_detail err)) m.runtime
            in
            let next, inc_cmds =
              Update_incident.record_http_incident ~now
                ~source:(Health.Source_runtime "machine_screen")
                ~context:(Say.make ~ko:"머신 화면 조회" ~en:"Machine screen fetch")
                err { m with runtime }
            in
            let read_cmds =
              match read with
              | Some subscription when Epoch.equal next.epoch m.epoch ->
                  [ Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_machine_screen subscription } ]
              | Some _ | None -> []
            in
            (next, inc_cmds @ read_cmds)

let connectors ~now
    (result : (Wire_connectors.connector_row list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok conns ->
      let runtime =
        Runtime_connectors_store.apply_connectors ~observed_at:now conns m.runtime
      in
      let next = { m with runtime } in
      let name_cmds =
        if
          Option.is_none (Model.active_inspector next)
          && Nav.equal_workspace next.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab next.runtime.active_tab
               Nav.Runtime_connectors
        then
          match Runtime_connectors_store.selected_connector next.runtime with
          | None -> []
          | Some c ->
              let scope = Wire_connectors.Channel_names in
              (match Runtime_connectors_store.connector_name_page ~connector_id:c.connector_id ~scope next.runtime with
              | Observed.Unreported ->
                  [ Cmd.Http_get
                      { epoch = next.epoch;
                        req = Cmd.Get_connector_names { connector = c.connector_id; scope } } ]
              | Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Failed _ -> [])
        else []
      in
      (next, name_cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with connectors = settle_failed_read x.connectors })))
        ~source:(Health.Source_runtime "connectors") ~ko:"커넥터 조회"
        ~en:"Connectors fetch" err m

let browser_lane ~now
    (result : (Wire_browser_lane.browser_lane_status, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok bl ->
      let runtime =
        Runtime_browser_store.apply_browser_lane ~observed_at:now bl m.runtime
      in
      ({ m with runtime }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with browser_lane = settle_failed_read x.browser_lane })))
        ~source:(Health.Source_runtime "browser") ~ko:"브라우저 레인 조회"
        ~en:"Browser lane fetch" err m

let browser_tabs ~now ~client_id ~generation
    (result : (Wire_browser_lane.browser_tabs_response, Msg.http_error) result) (m : Model.t) =
  let pending = Runtime_state.String_map.find_opt client_id m.runtime.pending_tab_reads in
  let selected =
    match Runtime_browser_store.selected_browser_client m.runtime with
    | Some cl -> String.equal cl.client_id client_id
    | None -> false
  in
  if not (selected && Option.exists (Int.equal generation) pending) then
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "browser_tabs")
          ~ko:"브라우저 탭 목록 조회" ~en:"Browser tabs fetch" err m
  else
    match result with
    | Ok resp ->
        let runtime =
          Runtime_browser_store.apply_browser_tabs ~observed_at:now ~client_id resp m.runtime
        in
        { m with runtime }, []
    | Error err ->
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        Update_reply_failure.err_reply ~now
          ~fail:
            (on_runtime
               (Runtime_browser_store.mark_browser_tabs_failed ~at:now ~client_id
                  ~reason:(Msg.http_error_detail err) ~retryable))
          ~source:(Health.Source_runtime "browser_tabs")
          ~ko:"브라우저 탭 목록 조회" ~en:"Browser tabs fetch" err m

let addon_history ~now result (m : Model.t) =
  if Runtime_state.without_logs m.runtime.addon_view <> History || not (Addon_inspector_reads.visible m) then
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "addon_history")
          ~ko:"Add-on 지난 실행 조회" ~en:"Add-on history" err m
  else
    match result with
    | Ok snap ->
        { m with runtime = Runtime_addons_store.apply_history ~observed_at:now snap m.runtime }, []
    | Error err ->
        Update_reply_failure.read_err_reply ~now ~source:(Health.Source_runtime "addon_history")
          ~ko:"Add-on 지난 실행 조회" ~en:"Add-on history"
          ~fail:(fun { settle_failed_read } (model : Model.t) ->
            { model with runtime = { model.runtime with
              addon_history = settle_failed_read model.runtime.addon_history } }) err m

let addon_detail_current (m : Model.t) started_at slot =
  Addon_inspector_reads.visible m
  && match slot with
     | Observed.Loading read | Observed.Value { reading = Observed.Reading read; _ } ->
         Clock.Mono.compare started_at read.since_ns >= 0
     | Observed.Absent | Observed.Unreported | Observed.Failed _
     | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ } -> false

let addon_impact ~now ~target ~started_at result (m : Model.t) =
  match m.runtime.addon_detail with
  | Some (Impact (held, slot))
    when m.runtime.addon_view = Installations && addon_detail_current m started_at slot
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

let addon_logs ~now ~target ~started_at result (m : Model.t) =
  match m.runtime.addon_detail with
  | Some (Journal (held, slot))
    when Rbac.is_allowed m.auth_session Rbac.Admin_only && addon_detail_current m started_at slot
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

let lane_addons ~now
    (result : (Wire_lane_addons.lane_addons_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      let runtime = Runtime_addons_store.apply_lane_addons ~observed_at:now snap m.runtime in
      let reads =
        if not (Rbac.is_allowed m.auth_session Rbac.Workspace_write) then []
        else List.filter_map (fun (item : Runtime_state.pending_action) ->
          match item.progress with
          | Awaiting_receipt _ | Uncertain_result -> None
          | Acknowledged when not (Runtime_addons_store.live_action_worker snap item) -> None
          | Acknowledged ->
              Some (Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_action_status
                { instance_id = item.worker; request_id = item.request; submission_id = Runtime_state.action_refresh_id } }))
          runtime.addon_pending_actions in
      { m with runtime }, reads
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              lane_addons =
                Update_reply_failure.settle_failed ~now ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.lane_addons;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with lane_addons = settle_failed_read x.lane_addons })))
            ~source:(Health.Source_runtime "lane_addons")
            ~ko:"Add-on Lane 조회" ~en:"Lane Add-ons fetch" err m)

let lane_addon_asks ~now
    (result : (Wire_lane_addons.lane_addon_ask_row list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok _ when not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) -> m, []
  | Ok asks ->
      let runtime = Runtime_addons_store.apply_lane_addon_asks ~observed_at:now asks m.runtime in
      (* The executor can join identical reads. A notice received while the
         first request was out still needs a read after that reply. *)
      let reads =
        if Observed.is_stale runtime.lane_addon_asks then
          [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } }]
        else []
      in
      { m with runtime }, reads
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              lane_addon_asks =
                Update_reply_failure.settle_failed ~now ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.lane_addon_asks;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     lane_addon_asks = settle_failed_read x.lane_addon_asks;
                   })))
            ~source:(Health.Source_runtime "lane_addon_asks")
            ~ko:"Add-on 질문 목록 조회" ~en:"Lane Add-on asks fetch" err m)

(* The answer is recorded: its question closes, and what is still open is read
   again. *)
let after_lane_addon_ask_answer ~declaration_id ~ask_id (m : Model.t) =
  let same_question installation question =
    String.equal installation declaration_id && String.equal question ask_id
  in
  let nav, ask_modal, show_grade =
    match m.ask_modal with
    | Some modal when Option.fold ~none:false
        ~some:(fun id -> same_question id modal.ask.ask_id) modal.lane_addon_declaration_id ->
        (match m.nav.overlay with
         | Some Nav.Ask_answer ->
             { m.nav with overlay = None }, None, modal.opens_study && modal.submitting
         | Some (Nav.Palette | Nav.Account | Nav.Settings _ | Nav.Incidents
             | Nav.Queue_context _ | Nav.Inline_action _ | Nav.Help | Nav.System_gate _)
         | None -> m.nav, None, false)
    | Some _ | None -> m.nav, m.ask_modal, false
  in
  let next, refresh = Study_window.recorded ~declaration_id ~ask_id { m with nav; ask_modal } in
  let next, reads =
    (* A worker can restart during submission. Resolve the recorded pair
       before reading a grade, even if the Keeper was not notified. *)
    if show_grade then Study_window.show (Wire_study.Resolve { declaration_id; ask_id }) next
    else next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
  in
  next, refresh :: reads

let lane_addon_ask_answer ~now ~declaration_id ~ask_id
    (result : (Wire_lane_addons.untold_keeper option, Msg.http_error) result) (m : Model.t) =
  (* A toast is one short line. The incident beside it holds the whole reason. *)
  let warn said m =
    Model.with_toast ~now ~level:Model.Toast_warning
      (Say.concat ~sep:" · "
         [ said; Say.make ~ko:"까닭은 이력에" ~en:"see Incidents for why" ])
      m
  in
  match result with
  | Ok None
    ->
      let next, reads = after_lane_addon_ask_answer ~declaration_id ~ask_id m in
      ( Model.with_toast ~now ~level:Model.Toast_success
          (Say.make ~ko:"Add-on 질문 응답이 기록되었습니다"
             ~en:"Lane addon ask answered")
          next
      , reads )
  | Ok (Some { Wire_lane_addons.keeper_name; detail })
    ->
      let next, reads = after_lane_addon_ask_answer ~declaration_id ~ask_id m in
      ( next
        |> Model.with_incident ~source:(Health.Source_keeper keeper_name)
             ~summary:
               (Say.make ~ko:"Add-on 질문 응답을 Keeper 에게 전하지 못함"
                  ~en:"Lane Add-on ask answer did not reach the Keeper")
             ~detail ~status:Health.Resolved
        |> warn
             (Say.make
                ~ko:(Printf.sprintf "응답 기록함, @%s 에게는 못 전함" keeper_name)
                ~en:(Printf.sprintf "Answer recorded, not told to @%s" keeper_name))
      , reads )
  | Error (Msg.Decode_error _ as err)
    ->
      (* Only a 2xx answer is decoded ({!Msg.write_outcome}): the server has
         recorded this one, and would refuse a second. *)
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "lane_addon_asks")
          ~context:(Say.make ~ko:"Add-on 질문 응답" ~en:"Lane Add-on ask answer")
          err m
      in
      let next, reads = after_lane_addon_ask_answer ~declaration_id ~ask_id next in
      ( warn (Say.make ~ko:"응답 기록함, 서버의 답은 읽지 못함" ~en:"Answer recorded, reply not read") next
      , cmds @ reads )
  | Error ((Msg.Workspace_mismatch _ | Msg.Transport _ | Msg.Http_error _) as err)
    ->
      let ask_modal, verify =
        match (err, m.ask_modal) with
        | Msg.Workspace_mismatch _, _ -> None, false
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal )
          when String.equal modal.ask.ask_id ask_id
            && Option.equal String.equal modal.lane_addon_declaration_id (Some declaration_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }, modal.submitting && Msg.write_outcome err = Msg.Write_unknown
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), (Some _ | None)
          ->
            m.ask_modal, false
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "lane_addon_asks")
          ~context:(Say.make ~ko:"Add-on 질문 응답" ~en:"Lane Add-on ask answer")
          err { m with ask_modal }
      in
      let next, reads = if verify then Study_window.check_record next else next, [] in
      let level, message =
        match Study_window.recovery next with
        | Checking -> Model.Toast_info, Say.make ~ko:"답안이 저장됐는지 확인 중입니다."
                                           ~en:"Checking whether your answer was recorded."
        | Unavailable | Check_record -> Model.Toast_error, Msg.http_error_summary err
      in
      Model.with_toast ~now ~level message next, cmds @ reads

let addon_package_catalog ~now
    (result : (Wire_lane_addon_packages.addon_package_catalog, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok cat ->
      let runtime =
        Runtime_addons_store.apply_addon_package_catalog ~observed_at:now cat m.runtime
      in
      let next = { m with runtime } in
      let preview_cmds =
        if runtime.addon_view <> Catalog then []
        else match Runtime_addons_store.selected_addon_catalog_entry next.runtime with
        | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; _ }) ->
            [
              Cmd.Http_get
                {
                  epoch = next.epoch;
                  req = Cmd.Get_addon_package_preview { manifest_path };
                };
            ]
        | Some (Wire_lane_addon_packages.Catalog_issue _)
        | None ->
            []
      in
      (next, preview_cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               {
                 x with
                 addon_package_catalog =
                   settle_failed_read x.addon_package_catalog;
               })))
        ~source:Health.Source_client_http ~ko:"Add-on 패키지 카탈로그 조회"
        ~en:"Add-on package catalog fetch" err m

let addon_package_preview ~now ~manifest_path
    (result : (Wire_lane_addon_packages.addon_package_preview, Msg.http_error) result) (m : Model.t) =
  let result =
    match result with
    | Ok prev when not (String.equal manifest_path prev.manifest_path) ->
        Error (Msg.Decode_error "Preview returned a different manifest path")
    | Ok _ | Error _ -> result
  in
  match result with
  | Ok prev ->
      if not (addon_preview_matches_active m manifest_path) then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_addons_store.apply_addon_package_preview ~observed_at:now
                ~manifest_path prev m.runtime;
          }
        , [] )
  | Error err -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"Add-on 패키지 미리보기 조회" ~en:"Add-on package preview fetch"
            err m
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (addon_preview_matches_active m manifest_path) then (m, [])
          else
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_state.t) ->
                     {
                       x with
                       addon_package_preview =
                         settle_failed_read x.addon_package_preview;
                     })))
              ~source:Health.Source_client_http ~ko:"Add-on 패키지 미리보기 조회"
              ~en:"Add-on package preview fetch" err m)

let connector_names ~now ~connector ~(scope : Wire_connectors.connector_name_scope)
    (result : (Wire_connectors.connector_names_page, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok page ->
      let runtime =
        Runtime_connectors_store.update_connector_name_page ~connector_id:connector ~scope
          (Observed.settle (Observed.answer ~observed_at:now page)) m.runtime
      in
      ({ m with runtime }, [])
  | Error err ->
      let context = Say.make ~ko:"커넥터 이름 목록 조회" ~en:"Connector names fetch" in
      let failure = Msg.read_failure ~request:context ~at:now err in
      let runtime =
        Runtime_connectors_store.update_connector_name_page ~connector_id:connector ~scope
          (Observed.settle (Observed.answer_failed failure)) m.runtime
      in
      (match err with
      | Msg.Http_error { status = 401 | 403 | 404 | 400; _ } -> ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
          Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err
            { m with runtime })

let lane_addon_declaration ~now ~read_id ~source_path
    (result : (Wire_lane_addons.addon_declaration_document, Msg.http_error) result) (m : Model.t) =
  let current =
    match m.runtime.pending_addon_decl_path with
    | Some (path, id) -> String.equal path source_path && Int.equal id read_id
    | None -> false
  in
  let result =
    match result with
    | Ok doc when not (String.equal doc.source_path source_path) ->
        Error (Msg.Decode_error "Received a different declaration path")
    | Ok _ | Error _ -> result
  in
  match result with
  | Ok _ when not current -> (m, [])
  | Ok doc ->
      let runtime =
        Runtime_addons_store.apply_addon_declaration_doc ~observed_at:now ~source_path
          doc m.runtime
      in
      (* A reply does not take the keyboard from an open overlay or from
         what is being typed. *)
      if
        Option.is_some m.nav.overlay
        || Pane_focus.personal_memory_confirming m
        || Pane_focus.models_types_text m
      then ({ m with runtime }, [])
      else
        let modal_kind =
          Nav.Addon_decl_form
            {
              file_name = doc.file_name;
              mode = `Save;
              expected_source_revision = Some doc.source_revision;
            }
        in
        let base_modal = Modal_form.inline_modal_for modal_kind in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "source_text" then
                { f with value = doc.source_text }
              else f)
            base_modal.fields
        in
        let nav =
          {
            m.nav with
            overlay = Some (Nav.Inline_action modal_kind);
            filter_focused = false;
          }
        in
        let drafts = Drafts.set_focus false m.drafts in
        ( {
            m with
            nav;
            drafts;
            runtime;
            inline_modal =
              Some { base_modal with fields;
                     error =
                       (if doc.valid then None
                        else Some (Chat_secrets.scrub_secrets_in_text
                                     (String.concat " · " doc.messages))) };
          }
        , [] )
  | Error err ->
      if not current then
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "addons")
          ~ko:("Add-on 선언 읽기: " ^ source_path)
          ~en:("Read addon declaration: " ^ source_path)
          err m
      else
        let next, cmds =
          Update_reply_failure.err_reply ~now
            ~fail:(on_runtime (fun rt -> { rt with pending_addon_decl_path = None }))
            ~source:(Health.Source_runtime "addons")
            ~ko:("Add-on 선언 읽기: " ^ source_path)
            ~en:("Read addon declaration: " ^ source_path)
            err m
        in
        (match err with
        | Msg.Workspace_mismatch _ -> (next, cmds)
        | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
            ( Model.with_toast ~now ~level:Model.Toast_error
                (Msg.http_error_summary err) next
            , cmds ))

let lane_addon_slice ~now
    (result : (Wire_lane_addons.addon_slice_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok sl ->
      let runtime = Runtime_addons_store.apply_addon_slice ~observed_at:now sl m.runtime in
      let toast =
        Say.make
          ~ko:(Printf.sprintf "Add-on 슬라이스 로드 (%d행)" sl.row_count)
          ~en:(Printf.sprintf "Add-on slice loaded (%d rows)" sl.row_count)
      in
      ({ m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with addon_slice = settle_failed_read x.addon_slice })))
        ~source:(Health.Source_runtime "addons") ~ko:"Add-on 슬라이스 조회"
        ~en:"Add-on slice fetch" err m

let evidence_notice count delivery =
  let open Wire_addon_mutation in
  let saved =
    Say.make ~ko:(Printf.sprintf "증거 %d행 보존" count)
      ~en:(Printf.sprintf "%d evidence rows preserved" count)
  in
  let note level ko en = level, Say.concat ~sep:" · " [ saved; Say.make ~ko ~en ] in
  match delivery with
  | Preserve_only -> Model.Toast_success, saved
  | Keeper_accepted keeper ->
      note Model.Toast_info ("Keeper 접수: " ^ keeper) ("Accepted by Keeper: " ^ keeper)
  | Keeper_deferred keeper ->
      note Model.Toast_info ("Keeper 처리 대기: " ^ keeper) ("Deferred by Keeper: " ^ keeper)
  | Broadcast_committed ->
      note Model.Toast_info "방송 전달 대기열에 등록" "Broadcast admitted for delivery"
  | Delivery_failed ->
      note Model.Toast_warning "전달 실패" "Delivery failed"
  | Delivery_pending_commit ->
      note Model.Toast_warning "방송 기록 확정 대기" "Broadcast commit pending"
  | Delivery_outcome_unknown | Delivery_unconfirmed ->
      note Model.Toast_warning "전달 결과 미확인 · 재전송 전 확인" "Delivery unconfirmed. Check before retrying."

let addon_notice (receipt : Wire_addon_mutation.receipt) =
  let with_id level id ko en = level, Say.make ~ko:(ko ^ " · " ^ id) ~en:(en ^ " · " ^ id) in
  match receipt with
  | Attached id -> with_id Model.Toast_success id "Add-on 연결됨" "Add-on attached"
  | Observation_requested id ->
      with_id Model.Toast_info id "관측 요청 접수" "Observation requested"
  | Resources_retained id ->
      with_id Model.Toast_success id "리소스 인수 완료" "Resources retained"
  | Already_released id ->
      with_id Model.Toast_info id "이미 해제된 리소스" "Resources already released"
  | Evidence_stored { count; delivery } -> evidence_notice count delivery

let lane_addon_mutation ~now ~submission_id result (m : Model.t) =
  let refresh (m : Model.t) cmds =
    let runtime = { m.runtime with lane_addons = Observed.invalidate m.runtime.lane_addons } in
    { m with runtime }, cmds @ [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
  in
  let current (m : Model.t) =
    match m.inline_modal, submission_id with
    | Some modal, Some id when modal.kind = Nav.Addon_attach_form
      && modal.submitting && Int.equal modal.submission_id id -> Some modal
    | _ -> None
  in
  match result with
  | Ok receipt ->
      let level, notice = addon_notice receipt in
      (match receipt with
       | Wire_addon_mutation.Attached _ when Option.is_some (current m) ->
           Update_action_ack.apply ~now ~label:notice ~ack_scope:Msg.Ack_close_modal_and_refresh
             ~for_modal:(Some Nav.Addon_attach_form) (Ok ()) m
       | Evidence_stored _ -> Model.with_toast ~now ~level notice m, []
       | Attached _ | Observation_requested _ | Resources_retained _ | Already_released _ ->
           refresh (Model.with_toast ~now ~level notice m) [])
  | Error err ->
      let context = Say.make ~ko:"Add-on 요청 확인" ~en:"Check Add-on request" in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context err m
      in
      (* A runtime error can follow resource retention or file publication.
         Read current state once. Never resubmit the write during recovery. *)
      let level, notice, next, cmds =
        match err with
        | Msg.Workspace_mismatch _ | Msg.Http_error { status = 401 | 403; _ } ->
            Model.Toast_error, Msg.http_error_summary err, next, cmds
        | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ ->
            let next, cmds = refresh next cmds in
            let notice = Say.make
                ~ko:"Add-on 결과 미확인 · 다시 보내기 전에 현재 상태를 확인하세요"
                ~en:"Add-on result unconfirmed. Check current state before retrying."
            in
            Model.Toast_warning, notice, next, cmds
      in
      let next =
        match current next with
        | None -> next
        | Some modal ->
            let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
            let error = Some (Say.resolve next.lang notice ^ " · " ^ detail) in
            { next with inline_modal = Some { modal with submitting = false; error } }
      in
      Model.with_toast ~now ~level notice next, cmds

let lane_addon_operator ~now ~instance_id ~mode_label
    (result : (Yojson.Safe.t, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok json ->
      let raw_s =
        Chat_secrets.scrub_secrets_in_text (Yojson.Safe.to_string json)
      in
      let preview =
        Masc_tui_term.Grapheme.truncate_to_width ~max_width:120 raw_s
      in
      let runtime = { m.runtime with addon_operator_preview = Some (instance_id, mode_label, preview) } in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "Add-on 운영자 %s (%s): %s" mode_label instance_id
               preview)
          ~en:
            (Printf.sprintf "Add-on operator %s (%s): %s" mode_label instance_id
               preview)
      in
      (* An operator may return arbitrary JSON, including a refusal. A preview
         conveys the response without interpreting it as an applied change. *)
      ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:
            (Say.make
               ~ko:(Printf.sprintf "Add-on 운영자 %s: %s" mode_label instance_id)
               ~en:(Printf.sprintf "Add-on operator %s: %s" mode_label instance_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let browser_view ~now ~client_id ~tab_id ~ko ~en ~target ~publish ~clear ~fail
    (result : ('a Wire_browser_lane.browser_view, Msg.http_error) result) (m : Model.t) =
  let current =
    match Runtime_browser_store.selected_browser_client m.runtime with
    | Some client when String.equal client.client_id client_id ->
        (match Runtime_browser_store.selected_browser_tab m.runtime with
         | None -> true
         | Some tab -> Int.equal tab.id tab_id)
    | None | Some _ -> false
  in
  if not current then
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "browser") ~ko ~en err m
  else
    match result with
    | Error err ->
        Update_reply_failure.read_err_reply ~now ~fail ~source:(Health.Source_runtime "browser")
          ~ko ~en err m
    | Ok (View_read view) ->
        let page : Wire_browser_lane.browser_target = target view in
        if String.equal page.target_client client_id && Int.equal page.target_tab tab_id
           && Runtime_browser_store.target_is_current page m.runtime
        then publish view
        else m, []
    | Ok View_deferred ->
        let toast = Say.make ~ko:(ko ^ " 보류") ~en:(en ^ " deferred") in
        Model.with_toast ~now ~level:Model.Toast_info toast (on_runtime clear m), []
    | Ok (View_refused reason) ->
        let detail = match reason with
          | None -> ""
          | Some text -> " · " ^ Chat_secrets.scrub_secrets_in_text text
        in
        let toast = Say.make ~ko:(ko ^ " 거절" ^ detail) ~en:(en ^ " refused" ^ detail) in
        Model.with_toast ~now ~level:Model.Toast_warning toast (on_runtime clear m), []

let browser_scene ~now ~client_id ~tab_id result (m : Model.t) =
  let publish (sc : Wire_browser_lane.browser_scene_snapshot) =
    let runtime = Runtime_browser_store.apply_browser_scene ~observed_at:now sc m.runtime in
    let count = List.length sc.nodes in
    let toast =
      Say.make
        ~ko:(Printf.sprintf "브라우저 장면 (#%d · 노드 %d개%s)" tab_id count
               (if sc.truncated then " · 일부" else ""))
        ~en:(Printf.sprintf "Browser scene (#%d · %d nodes%s)" tab_id count
               (if sc.truncated then " · partial" else ""))
    in
    Model.with_toast ~now ~level:Model.Toast_info toast { m with runtime }, []
  in
  browser_view ~now ~client_id ~tab_id
    ~ko:(Printf.sprintf "브라우저 장면 조회 (#%d)" tab_id)
    ~en:(Printf.sprintf "Browser scene fetch (#%d)" tab_id)
    ~target:(fun (sc : Wire_browser_lane.browser_scene_snapshot) -> sc.target)
    ~publish
    ~clear:(fun rt -> { rt with browser_scene = Observed.unreported })
    ~fail:(fun { settle_failed_read } ->
      on_runtime (fun rt ->
        { rt with browser_scene = settle_failed_read (Observed.without_value rt.browser_scene) }))
    result m

let browser_screenshot ~now ~client_id ~tab_id result (m : Model.t) =
  let publish (shot : Wire_browser_lane.browser_screenshot_meta) =
    let runtime = Runtime_browser_store.apply_browser_screenshot ~observed_at:now shot m.runtime in
    let toast =
      Say.make
        ~ko:(Printf.sprintf "스크린샷 캡처 완료 (#%d · %s · %dB)" tab_id
               shot.mime_type shot.image_bytes)
        ~en:(Printf.sprintf "Screenshot captured (#%d · %s · %dB)" tab_id
               shot.mime_type shot.image_bytes)
    in
    Model.with_toast ~now ~level:Model.Toast_success toast { m with runtime }, []
  in
  browser_view ~now ~client_id ~tab_id
    ~ko:(Printf.sprintf "브라우저 스크린샷 (#%d)" tab_id)
    ~en:(Printf.sprintf "Browser screenshot (#%d)" tab_id)
    ~target:(fun (shot : Wire_browser_lane.browser_screenshot_meta) -> shot.target)
    ~publish
    ~clear:(fun rt -> { rt with browser_screenshot = Observed.unreported })
    ~fail:(fun { settle_failed_read } ->
      on_runtime (fun rt ->
        { rt with browser_screenshot = settle_failed_read (Observed.without_value rt.browser_screenshot) }))
    result m
