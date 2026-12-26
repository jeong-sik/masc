open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let addon_preview_matches_active (m : Model.t) manifest_path =
  m.runtime.addon_view = Catalog &&
  match Runtime_addons_store.selected_addon_catalog_entry m.runtime with
  | Some (Wire_lane_addon_packages.Catalog_package { manifest_path = cur; _ }) ->
      String.equal cur manifest_path
  | Some (Wire_lane_addon_packages.Catalog_issue _) | None -> false

let machine_screen (reply : Wire_machine_stream.subscription * (Masc_tui_term.Png_decode.rgba_image, Msg.http_error) result) (m : Model.t) =
  match reply with
  | subscription, result ->
      let runtime, read =
        Runtime_addons_store.apply_machine_screen ~subscription
          (Result.map_error Msg.http_error_detail result) m.runtime
      in
      if runtime == m.runtime then (m, [])
      else
        ( { m with runtime },
          match read with
          | Some subscription ->
              [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_machine_screen subscription } ]
          | None -> [] )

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

let browser_tabs ~now ~client_id
    (result : (Wire_browser_lane.browser_tabs_response, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok resp ->
      (* Guard against stale tab responses after the operator selected another client. *)
      let matches_selected =
        match Runtime_browser_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> false
      in
      if not matches_selected then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_browser_store.apply_browser_tabs ~observed_at:now ~client_id resp
                m.runtime;
          }
        , [] )
  | Error err ->
      let matches_selected =
        match Runtime_browser_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> false
      in
      if not matches_selected then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        let runtime =
          Runtime_browser_store.mark_browser_tabs_failed ~at:now ~client_id
            ~reason:(Msg.http_error_detail err) ~retryable m.runtime
        in
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "browser_tabs")
          ~context:(Say.make ~ko:"브라우저 탭 목록 조회" ~en:"Browser tabs fetch")
          err { m with runtime }

let addon_history ~now result (m : Model.t) =
  if Runtime_state.without_logs m.runtime.addon_view <> History || not (Addon_inspector_reads.visible m) then m, []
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

let lane_addons ~now
    (result : (Wire_lane_addons.lane_addons_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      ( {
          m with
          runtime =
            Runtime_addons_store.apply_lane_addons ~observed_at:now snap m.runtime;
        }
      , [] )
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
  | Ok _ when not (Rbac.can_admin m.auth_session) -> m, []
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
      let nav, ask_modal, study_target =
        match m.ask_modal with
        | Some modal when String.equal modal.ask.ask_id ask_id
            && Option.equal String.equal modal.lane_addon_declaration_id (Some declaration_id) ->
            let study_target =
              (* A worker can restart while the operator writes. The answer
                 belongs to the installation, not the worker in that draft. *)
              if modal.opens_study && modal.submitting
                 && Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Ask_answer)
              then Some (Wire_study.Resolve { declaration_id; ask_id })
              else None
            in
            let nav =
              match m.nav.overlay with
              | Some Nav.Ask_answer -> { m.nav with overlay = None }
              | Some
                  ( Nav.Palette
                  | Nav.Account
                  | Nav.Settings _
                  | Nav.Incidents
                  | Nav.Queue_context _
                  | Nav.Inline_action _
                  | Nav.Help
                  | Nav.System_gate _ )
              | None ->
                  m.nav
            in
            (nav, None, study_target)
        | Some _ | None -> (m.nav, m.ask_modal, None)
      in
      let answered (row : Wire_lane_addons.lane_addon_ask_row) =
        String.equal row.declaration_id declaration_id && String.equal row.ask_id ask_id
      in
      let runtime =
        { m.runtime with lane_addon_asks =
            m.runtime.lane_addon_asks
            |> Observed.map (List.filter (fun row -> not (answered row)))
            |> Observed.invalidate }
      in
      let next =
        { m with nav; ask_modal; runtime }
      in
      let next, reads =
        match study_target with
        | Some query -> Study_window.show query next
        | None -> next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
      in
      ( next
      , Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } }
        :: reads )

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
      let ask_modal =
        match (err, m.ask_modal) with
        | Msg.Workspace_mismatch _, _ -> None
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal )
          when String.equal modal.ask.ask_id ask_id
            && Option.equal String.equal modal.lane_addon_declaration_id (Some declaration_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), (Some _ | None)
          ->
            m.ask_modal
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "lane_addon_asks")
          ~context:(Say.make ~ko:"Add-on 질문 응답" ~en:"Lane Add-on ask answer")
          err { m with ask_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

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

let lane_addon_declaration ~now ~source_path
    (result : (Wire_lane_addons.addon_declaration_document, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok doc ->
      let matches_pending =
        match m.runtime.pending_addon_decl_path with
        | Some p -> String.equal p source_path
        | None -> false
      in
      if not matches_pending then (m, [])
      else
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
              inline_modal = Some { base_modal with fields };
            }
          , [] )
  | Error err ->
      let runtime =
        match m.runtime.pending_addon_decl_path with
        | Some p when String.equal p source_path ->
            { m.runtime with pending_addon_decl_path = None }
        | Some _ | None -> m.runtime
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:
            (Say.make ~ko:("Add-on 선언 읽기: " ^ source_path)
               ~en:("Read addon declaration: " ^ source_path))
          err { m with runtime }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let lane_addon_action_status ~now
    (result : (Wire_lane_addons.addon_action_receipt, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok recp ->
      let runtime =
        Runtime_addons_store.apply_addon_action_receipt ~observed_at:now recp m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "Add-on 액션 상태: %s [%s]" recp.request_id recp.state)
          ~en:
            (Printf.sprintf "Add-on action status: %s [%s]" recp.request_id
               recp.state)
      in
      ( { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_info toast
      , [] )
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:"Add-on 액션 상태 조회" ~en:"Add-on action status")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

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

let lane_addon_mutation ~now ~(label : Say.t) ~refresh_addons
    (result : (unit, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok () ->
      let runtime, cmds =
        if refresh_addons then
          ( { m.runtime with lane_addons = Observed.invalidate m.runtime.lane_addons },
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
        else (m.runtime, [])
      in
      (Model.with_toast ~now ~level:Model.Toast_success label { m with runtime }, cmds)
  | Error err ->
      Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:(Health.Source_runtime "addons")
        ~ko:(Say.resolve Say.Lang_ko label) ~en:(Say.resolve Say.Lang_en label) err m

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
      let receipt : Wire_lane_addons.addon_action_receipt =
        {
          instance_id;
          request_id = "operator:" ^ mode_label;
          state = "ok";
          detail = Some preview;
          result_json = Some json;
        }
      in
      let runtime =
        Runtime_addons_store.apply_addon_action_receipt ~observed_at:now receipt
          m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "Add-on 운영자 %s (%s): %s" mode_label instance_id
               preview)
          ~en:
            (Printf.sprintf "Add-on operator %s (%s): %s" mode_label instance_id
               preview)
      in
      ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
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

let browser_scene ~now ~client_id ~tab_id
    (result : (Wire_browser_lane.browser_scene_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok sc ->
      let matches_selection =
        match
          ( Runtime_browser_store.selected_browser_client m.runtime
          , Runtime_browser_store.selected_browser_tab m.runtime )
        with
        | Some cl, Some tb ->
            String.equal cl.client_id client_id && Int.equal tb.id tab_id
        | Some cl, None -> String.equal cl.client_id client_id
        | None, _ -> true
      in
      if not matches_selection then (m, [])
      else
        let runtime =
          Runtime_browser_store.apply_browser_scene ~observed_at:now ~tab_id sc
            m.runtime
        in
        let toast =
          Say.make
            ~ko:
              (Printf.sprintf "브라우저 장면 로드 (#%d · 노드 %d개)" tab_id
                 (List.length sc.nodes))
            ~en:
              (Printf.sprintf "Browser scene loaded (#%d · %d nodes)" tab_id
                 (List.length sc.nodes))
        in
        ({ m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast, [])
  | Error err ->
      let matches_selection =
        match Runtime_browser_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> true
      in
      if not matches_selection then (m, [])
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_runtime (fun (x : Runtime_state.t) ->
                 { x with browser_scene = settle_failed_read x.browser_scene })))
          ~source:(Health.Source_runtime "browser")
          ~ko:(Printf.sprintf "브라우저 장면 조회 (#%d)" tab_id)
          ~en:(Printf.sprintf "Browser scene fetch (#%d)" tab_id) err m

let browser_screenshot ~now ~client_id ~tab_id
    (result : (Wire_browser_lane.browser_screenshot_meta, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok shot ->
      let matches_selection =
        match
          ( Runtime_browser_store.selected_browser_client m.runtime
          , Runtime_browser_store.selected_browser_tab m.runtime )
        with
        | Some cl, Some tb ->
            String.equal cl.client_id client_id && Int.equal tb.id tab_id
        | Some cl, None -> String.equal cl.client_id client_id
        | None, _ -> true
      in
      if not matches_selection then (m, [])
      else
        let runtime =
          Runtime_browser_store.apply_browser_screenshot ~observed_at:now ~tab_id shot
            m.runtime
        in
        let toast =
          Say.make
            ~ko:
              (Printf.sprintf "스크린샷 캡처 완료 (#%d · %s · %dB)" tab_id
                 shot.mime_type shot.base64_bytes)
            ~en:
              (Printf.sprintf "Screenshot captured (#%d · %s · %dB)" tab_id
                 shot.mime_type shot.base64_bytes)
        in
        ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
        , [] )
  | Error err ->
      let matches_selection =
        match Runtime_browser_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> true
      in
      if not matches_selection then (m, [])
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_runtime (fun (x : Runtime_state.t) ->
                 {
                   x with
                   browser_screenshot = settle_failed_read x.browser_screenshot;
                 })))
          ~source:(Health.Source_runtime "browser")
          ~ko:(Printf.sprintf "브라우저 스크린샷 (#%d)" tab_id)
          ~en:(Printf.sprintf "Browser screenshot (#%d)" tab_id) err m
