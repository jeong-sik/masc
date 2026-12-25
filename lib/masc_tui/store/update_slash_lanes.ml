open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_reads
open Update_action_modals

let addon ~now (m : Model.t) (act : Slash.addon_action) =
  match act with
  | Slash.Addon_attach { manifest_path; run_id; binding_json = None } ->
      open_addon_attach_modal ~manifest_path ~run_id m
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
                      { manifest_path; run_id; binding; from_modal = false };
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
      Nav_forms.open_inline_modal m
        (Nav.Addon_detach_confirm { instance_id; title = instance_id })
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
          let runtime, request_id =
            Runtime_addons_store.next_addon_request_id m.runtime
          in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("Add-on 액션 실행 중: " ^ instance_id)
                 ~en:("Running addon action: " ^ instance_id))
              { m with runtime }
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_lane_addon_act
                      {
                        instance_id;
                        expected_incarnation = instance_id;
                        request_id;
                        action;
                      };
                };
            ] )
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
      let runtime =
        { m.runtime with pending_addon_decl_path = Some source_path }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Add-on 선언 읽는 중: " ^ source_path)
             ~en:("Reading addon declaration: " ^ source_path))
          { m with runtime }
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_lane_addon_declaration { source_path };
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
  | Slash.Addon_status { instance_id; request_id } ->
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
                Cmd.Get_lane_addon_action_status { instance_id; request_id };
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

let browser ~now (m : Model.t) (act : Slash.browser_action) =
  let resolve_client_and_tab ~client_opt ~tab_opt =
    let cid =
      match client_opt with
      | Some c -> Some c
      | None ->
          Option.map
            (fun (cl : Wire_browser_lane.browser_client_row) -> cl.client_id)
            (Runtime_browser_store.selected_browser_client m.runtime)
    in
    let tid, url_opt =
      match tab_opt with
      | Some t ->
          let found_url =
            match cid with
            | None -> None
            | Some c -> (
                match
                  Observed.to_option
                    (Runtime_browser_store.browser_tabs_for ~client_id:c m.runtime)
                with
                | Some resp -> (
                    match
                      List.find_opt
                        (fun (tb : Wire_browser_lane.browser_tab_row) ->
                          Int.equal tb.id t)
                        resp.tabs
                    with
                    | Some tb -> Some tb.url
                    | None -> None)
                | None -> None)
          in
          (Some t, found_url)
      | None -> (
          match Runtime_browser_store.selected_browser_tab m.runtime with
          | Some tb -> (Some tb.id, Some tb.url)
          | None -> (None, None))
    in
    (cid, tid, url_opt)
  in
  match act with
  | Slash.Browser_scene { client_id; tab_id; view } -> (
      match resolve_client_and_tab ~client_opt:client_id ~tab_opt:tab_id with
      | Some cid, Some tid, _ ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:(Printf.sprintf "브라우저 장면 조회 중 (#%d)…" tid)
                 ~en:(Printf.sprintf "Fetching browser scene (#%d)…" tid))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_browser_scene
                      { client_id = cid; tab_id = tid; view };
                };
            ] )
      | _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"브라우저 클라이언트와 탭을 먼저 선택하세요 (런타임 > Add-on · 브라우저)"
                 ~en:"Select a browser client and tab first (Runtime > Add-ons & Browser)")
              m
          , [] ))
  | Slash.Browser_screenshot { client_id; tab_id } -> (
      match resolve_client_and_tab ~client_opt:client_id ~tab_opt:tab_id with
      | Some cid, Some tid, _ ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:(Printf.sprintf "브라우저 스크린샷 캡처 중 (#%d)…" tid)
                 ~en:(Printf.sprintf "Capturing browser screenshot (#%d)…" tid))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_browser_screenshot
                      { client_id = cid; tab_id = tid };
                };
            ] )
      | _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"브라우저 클라이언트와 탭을 먼저 선택하세요"
                 ~en:"Select a browser client and tab first")
              m
          , [] ))
  | Slash.Browser_interact { client_id; tab_id; action = None; _ } -> (
      match resolve_client_and_tab ~client_opt:client_id ~tab_opt:tab_id with
      | Some cid, Some tid, expected_url ->
          Nav_forms.open_inline_modal m
            (Nav.Browser_interact_form
               { client_id = cid; tab_id = tid; expected_url })
      | _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"브라우저 클라이언트와 탭을 먼저 선택하세요"
                 ~en:"Select a browser client and tab first")
              m
          , [] ))
  | Slash.Browser_interact
      { client_id; tab_id; action = Some action; selector; text } -> (
      match resolve_client_and_tab ~client_opt:client_id ~tab_opt:tab_id with
      | Some cid, Some tid, expected_url ->
          let y =
            if String.equal action "scroll" then
              Option.bind selector int_of_string_opt
            else None
          in
          let sel =
            if String.equal action "scroll" then None else selector
          in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:(Printf.sprintf "브라우저 인터랙션 실행 중 (%s · #%d)…" action tid)
                 ~en:(Printf.sprintf "Running browser interact (%s · #%d)…" action tid))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_browser_interact
                      {
                        client_id = cid;
                        tab_id = tid;
                        expected_url;
                        action;
                        selector = sel;
                        text;
                        x = None;
                        y;
                      };
                };
            ] )
      | _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"브라우저 클라이언트와 탭을 먼저 선택하세요"
                 ~en:"Select a browser client and tab first")
              m
          , [] ))
  | Slash.Browser_command raw -> (
      match Yojson.Safe.from_string raw with
      | `Assoc _ as arguments ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"브라우저 명령 전송 중…" ~en:"Sending browser command…")
              m
          , [
              Cmd.Http_post
                { epoch = m.epoch; req = Cmd.Post_browser_command { arguments } };
            ] )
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
