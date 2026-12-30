open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals

let addon ~now (m : Model.t) (act : Slash.addon_action) =
  match act with
  | Slash.Addon_attach { manifest_path; run_id; binding_json = None } ->
      open_addon_attach_modal (`Path (manifest_path, run_id)) m
  | Slash.Addon_attach
      { manifest_path; run_id; binding_json = Some raw_binding } -> (
      match Yojson.Safe.from_string raw_binding with
      | `Assoc _ as binding ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("Add-on 연결 중: " ^ manifest_path)
                 ~en:("Attaching addon: " ^ manifest_path))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_lane_addon_attach
                      { manifest_path; expected_execution_revision = None; run_id; binding; submission_id = None };
                };
            ] )
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
      | `List _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:"binding 인자는 JSON 객체여야 합니다"
                 ~en:"binding argument must be a JSON object")
              m
          , [] )
      | exception Yojson.Json_error msg ->
          let clean = Chat_secrets.scrub_secrets_in_text msg in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:("binding JSON 오류: " ^ clean)
                 ~en:("binding JSON error: " ^ clean))
              m
          , [] ))
  | Slash.Addon_detach instance_id ->
      open_addon_detach_modal m ~instance_id
  | Slash.Addon_observe instance_id ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 관측 중: " ^ instance_id)
             ~en:("Observing addon: " ^ instance_id))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_lane_addon_observe { instance_id };
            };
        ] )
  | Slash.Addon_retain instance_id ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 리소스 인수 중: " ^ instance_id)
             ~en:("Retaining addon: " ^ instance_id))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_lane_addon_retain { instance_id };
            };
        ] )
  | Slash.Addon_act { instance_id; action_json = None } ->
      Nav_forms.open_inline_modal m
        (Nav.Addon_act_form
           { instance_id; expected_incarnation = instance_id })
  | Slash.Addon_act { instance_id; action_json = Some raw } -> (
      match Yojson.Safe.from_string raw with
      | `Assoc _ as action ->
          (match Update_submit_addons.submit_action ~instance_id ~expected_incarnation:instance_id action m with
           | Ok submitted -> submitted
           | Error detail -> Model.with_toast ~now ~level:Model.Toast_error (Say.literal detail) m, [])
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
      | `List _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:"action은 JSON 객체여야 합니다"
                 ~en:"action must be a JSON object")
              m
          , [] )
      | exception Yojson.Json_error msg ->
          let clean = Chat_secrets.scrub_secrets_in_text msg in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:("action JSON 오류: " ^ clean)
                 ~en:("action JSON error: " ^ clean))
              m
          , [] ))
  | Slash.Addon_evidence { instance_id; row_ids; keeper_name } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 증거 보존/전달 중: " ^ instance_id)
             ~en:("Submitting addon evidence: " ^ instance_id))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_lane_addon_evidence
                  {
                    instance_id;
                    row_ids;
                    keeper_name;
                    broadcast = false;
                    request_id = None;
                  };
            };
        ] )
  | Slash.Addon_decl_read source_path ->
      let source_path = String.trim source_path in
      let read_id, m = Model.next_modal_submission_id m in
      let runtime =
        { m.runtime with pending_addon_decl_path = Some (source_path, read_id) }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 선언 읽는 중: " ^ source_path)
             ~en:("Reading addon declaration: " ^ source_path))
          { m with runtime }
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_lane_addon_declaration { source_path; read_id };
            };
        ] )
  | Slash.Addon_decl_new file_name ->
      Nav_forms.open_inline_modal m
        (Nav.Addon_decl_form
           {
             file_name;
             mode = `Create;
             expected_source_revision = None;
           })
  | Slash.Addon_slice { run_id; lane_id } ->
      (* A lane is `<instance>/<lane>`; a word without the slash is an instance. *)
      let instance_id, lane_id =
        match lane_id with
        | Some word when not (String.contains word '/') -> (Some word, None)
        | Some _ | None -> (None, lane_id)
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"Add-on 슬라이스 조회 중…" ~en:"Fetching Add-on slice…")
          m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_lane_addon_slice { run_id; instance_id; lane_id };
            };
        ] )
  | Slash.Addon_asks { include_resolved } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"Add-on 질문 목록 조회 중…"
             ~en:"Fetching addon asks…")
          m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_lane_addon_asks { include_resolved };
            };
        ] )
  | Slash.Addon_ask_answer { declaration_id; ask_id; answers_json } -> (
      let decoded =
        match Yojson.Safe.from_string answers_json with
        | json -> Wire_approvals.decode_ask_answers json
        | exception Yojson.Json_error error -> Error error
      in
      match decoded with
      | Ok answers ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("Add-on 질문 응답 전송 중: " ^ ask_id)
                 ~en:("Submitting addon ask answer: " ^ ask_id))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_lane_addon_ask_answer
                      { declaration_id; ask_id; answers };
                };
            ] )
      | Error msg ->
          let clean = Chat_secrets.scrub_secrets_in_text msg in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:("answers JSON 오류: " ^ clean)
                 ~en:("answers JSON error: " ^ clean))
              m
          , [] ))
  | Slash.Addon_forget { instance_id; request_id } ->
      let keep (item : Runtime_state.pending_action) =
        not (String.equal instance_id item.worker && String.equal request_id item.request) in
      let pending = m.runtime.addon_pending_actions in
      if List.for_all keep pending then
        Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"추적 중인 요청을 찾지 못했습니다." ~en:"No such tracked request.") m, []
      else
        let addon_action_visit = match m.runtime.addon_action_visit with
          | Some (_, (Runtime_state.Report_checked_action { worker; request }
                    | Check_action { worker; request })) ->
              if String.equal worker instance_id && String.equal request request_id then None
              else m.runtime.addon_action_visit
          | Some (_, Repeat_action { previous; _ }) ->
              if keep previous then m.runtime.addon_action_visit else None
          | Some (_, Submit_action) | None -> m.runtime.addon_action_visit in
        let runtime = { m.runtime with addon_pending_actions = List.filter keep pending; addon_action_visit } in
        Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"추적을 종료했습니다. 기존 작업은 취소되지 않으며 다시 실행하면 중복될 수 있습니다."
             ~en:"Stopped tracking. The action was not cancelled. Repeating it may duplicate the effect.")
          { m with runtime }, []
  | Slash.Addon_status { instance_id; request_id } ->
      let submission_id, m = Model.next_modal_submission_id m in
      let check = Runtime_state.Check_action { worker = instance_id; request = request_id } in
      let m = { m with runtime = { m.runtime with addon_action_visit = Some (submission_id, check) } } in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:(Printf.sprintf "Add-on 액션 상태 조회 중: %s (%s)" instance_id request_id)
             ~en:(Printf.sprintf "Fetching addon action status: %s (%s)" instance_id request_id))
          m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_lane_addon_action_status { instance_id; request_id; submission_id };
            };
        ] )
  | Slash.Addon_operator { instance_id; args_json = None } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 운영자 스키마 조회 중: " ^ instance_id)
             ~en:("Describing addon operator control: " ^ instance_id))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_lane_addon_operator
                  {
                    instance_id;
                    expected_incarnation = instance_id;
                    mode = Wire_lane_addons.Operator_describe;
                  };
            };
        ] )
  | Slash.Addon_operator { instance_id; args_json = Some raw } -> (
      match Yojson.Safe.from_string raw with
      | `Assoc _ as args ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("Add-on 운영자 호출 중: " ^ instance_id)
                 ~en:("Invoking addon operator control: " ^ instance_id))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_lane_addon_operator
                      {
                        instance_id;
                        expected_incarnation = instance_id;
                        mode = Wire_lane_addons.Operator_invoke args;
                      };
                };
            ] )
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
      | `List _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:"operator 인자는 JSON 객체여야 합니다"
                 ~en:"operator arguments must be a JSON object")
              m
          , [] )
      | exception Yojson.Json_error msg ->
          let clean = Chat_secrets.scrub_secrets_in_text msg in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:("operator JSON 오류: " ^ clean)
                 ~en:("operator JSON error: " ^ clean))
              m
          , [] ))

(* The client chosen on screen, the tab, and the address the tab showed when it
   was last read. *)
let browser_tab (m : Model.t) tab_id =
  match (Runtime_browser_store.selected_browser_client m.runtime, tab_id) with
  | None, _ -> None
  | Some { client_id; _ }, Some tab_id ->
      let url_in (listed : Wire_browser_lane.browser_tabs_response) =
        match listed with
        | Tabs_deferred | Tabs_refused _ -> None
        | Tabs_read { tabs; _ } ->
            List.find_opt
              (fun (tab : Wire_browser_lane.browser_tab_row) -> Int.equal tab.id tab_id)
              tabs
            |> Option.map (fun (tab : Wire_browser_lane.browser_tab_row) -> tab.url)
      in
      let listed = Runtime_browser_store.browser_tabs_for ~client_id m.runtime in
      Some (client_id, tab_id, Option.bind (Observed.to_option listed) url_in)
  | Some { client_id; _ }, None ->
      Runtime_browser_store.selected_browser_tab m.runtime
      |> Option.map (fun (tab : Wire_browser_lane.browser_tab_row) ->
             (client_id, tab.id, Some tab.url))

let browser ~now (m : Model.t) (act : Slash.browser_action) =
  let on_tab tab_id run =
    match browser_tab m tab_id with
    | Some tab -> run tab
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make
               ~ko:"브라우저 클라이언트와 탭을 먼저 선택하세요 (런타임 > Add-on > [t])"
               ~en:"Select a browser client and tab first (Runtime > Add-ons > [t])")
            m
        , [] )
  in
  let post ~ko ~en req =
    ( Model.with_toast ~now ~level:Model.Toast_info (Say.make ~ko ~en) m
    , [ Cmd.Http_post { epoch = m.epoch; req } ] )
  in
  match act with
  | Browser_scene { tab_id; view } ->
      on_tab tab_id (fun (client_id, tab_id, _) ->
          post
            ~ko:(Printf.sprintf "브라우저 장면 조회 중 (#%d)…" tab_id)
            ~en:(Printf.sprintf "Fetching browser scene (#%d)…" tab_id)
            (Post_browser_scene { client_id; tab_id; view }))
  | Browser_screenshot { tab_id } ->
      on_tab tab_id (fun (client_id, tab_id, _) ->
          post
            ~ko:(Printf.sprintf "브라우저 스크린샷 캡처 중 (#%d)…" tab_id)
            ~en:(Printf.sprintf "Capturing browser screenshot (#%d)…" tab_id)
            (Post_browser_screenshot { client_id; tab_id }))
  | Browser_interact { tab_id; action = None; _ } ->
      on_tab tab_id (fun (client_id, tab_id, expected_url) ->
          Nav_forms.open_inline_modal m
            (Nav.Browser_interact_form { client_id; tab_id; expected_url }))
  | Browser_interact { tab_id; action = Some action; selector; text } ->
      on_tab tab_id (fun (client_id, tab_id, expected_url) ->
          (* What follows [scroll] is a distance, not a selector. *)
          let selector, y =
            if String.equal action "scroll" then (None, Option.bind selector int_of_string_opt)
            else (selector, None)
          in
          post
            ~ko:(Printf.sprintf "브라우저 인터랙션 실행 중 (%s · #%d)…" action tab_id)
            ~en:(Printf.sprintf "Running browser interact (%s · #%d)…" action tab_id)
            (Post_browser_interact
               { client_id; tab_id; expected_url; action; selector; text; x = None; y;
                 modal_submission_id = None }))
  | Browser_command raw -> (
      match Yojson.Safe.from_string raw with
      | `Assoc _ as arguments ->
          post ~ko:"브라우저 명령 전송 중…" ~en:"Sending browser command…"
            (Post_browser_command { arguments })
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
      | `List _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:"/browser command 인자는 JSON 객체여야 합니다"
                 ~en:"/browser command argument must be a JSON object")
              m
          , [] )
      | exception Yojson.Json_error msg ->
          let clean = Chat_secrets.scrub_secrets_in_text msg in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:("/browser command JSON 오류: " ^ clean)
                 ~en:("/browser command JSON error: " ^ clean))
              m
          , [] ))
