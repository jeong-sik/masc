open Masc_tui_core
open Masc_tui_protocol

let active_attention_query (m : Model.t) =
  if
    Option.is_none m.nav.overlay
    && Option.is_none m.nav.inspector
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
  then m.work.filter_query
  else ""

let decision_actor session access =
  match Rbac.decide session access, session with
  | Rbac.Denied reason, _ -> Error reason
  | Rbac.Allowed, Rbac.Signed_in { principal; _ } -> Ok principal.id
  | Rbac.Allowed, (Rbac.Probing_health | Rbac.Probing_identity _ | Rbac.Signed_out _ | Rbac.Auth_unavailable _) ->
      Error Rbac.Probing_auth

let submit_ask_choice ~now (ask : Wire_approvals.ask_row) ~choice_1based (m : Model.t)
    =
  match
    decision_actor m.auth_session
      (Rbac.Keeper_answer { viewer_can_answer = ask.viewer_can_answer })
  with
  | Error reason ->
      Notice.denied ~now reason m
  | Ok expected_actor ->
  match ask.questions with
  | [] ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"선택 가능한 질문 항목이 없습니다" ~en:"Ask has no questions")
          m
      , [] )
  | q :: _ -> (
      match List.nth_opt q.choices (choice_1based - 1) with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:(Printf.sprintf "선택지 %d번이 없습니다" choice_1based)
                 ~en:(Printf.sprintf "Choice %d does not exist" choice_1based))
              m
          , [] )
      | Some choice ->
          (* Honest in-flight tracking: mark in-flight and advance triage cursor
             without optimistically deleting the item before server ack. *)
          let attn_id = Attention.ask_id ~keeper:ask.keeper ~ask_id:ask.ask_id in
          let attention =
            m.attention
            |> Attention.mark_in_flight ~id:attn_id
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_ask_answer
                    {
                      expected_actor;
                      expected_workspace = Model.expected_workspace_of m;
                      keeper = ask.keeper;
                      ask_id = ask.ask_id;
                      answers =
                        [ (q.question_id, Wire_approvals.Ask_chose [ choice.choice_id ]) ];
                    };
              }
          in
          let next =
            { m with attention }
            |> Model.with_toast ~now ~level:Model.Toast_info
                 (Say.make
                    ~ko:("질문 응답 전송: " ^ choice.label)
                    ~en:("Sent Ask choice: " ^ choice.label))
          in
          (next, [ cmd ]))

let skip_all_ask_questions ~now ~expected_actor (ask : Wire_approvals.ask_row) (m : Model.t) =
  match ask.questions with
  | [] -> (m, [])
  | questions ->
      let attn_id = Attention.ask_id ~keeper:ask.keeper ~ask_id:ask.ask_id in
      let answers =
        List.map
          (fun (q : Wire_approvals.ask_question) ->
            (q.question_id, Wire_approvals.Ask_skipped))
          questions
      in
      let attention =
        Attention.mark_in_flight ~id:attn_id m.attention
        |> Attention.advance_past_in_flight ~query:(active_attention_query m)
      in
      let cmd =
        Cmd.Http_post
          {
            epoch = m.epoch;
            req =
              Cmd.Post_ask_answer
                { expected_actor; expected_workspace = Model.expected_workspace_of m;
                  keeper = ask.keeper; ask_id = ask.ask_id; answers };
          }
      in
      let next =
        { m with attention }
        |> Model.with_toast ~now ~level:Model.Toast_info
             (Say.make
                ~ko:(Printf.sprintf "@%s 질문 건너뛰기 전송 (%d개 문항)"
                       ask.keeper (List.length answers))
                ~en:(Printf.sprintf "Skipping Ask for @%s (%d question(s))"
                       ask.keeper (List.length answers)))
      in
      (next, [ cmd ])

let submit_ask_modal ~now (m : Model.t) =
  let modal_access =
    Option.map
      (fun modal ->
        let access = Rbac_policy.route_access_of_ask_modal modal in
        (decision_actor m.auth_session access, modal))
      m.ask_modal
  in
  match modal_access with
  | None -> (m, [])
  | Some (Error reason, _) ->
      Notice.denied ~now reason m
  | Some (Ok expected_actor, modal) -> (
      match Ask_modal_draft.ask_live_status m modal with
      | Model.Ask_live_closed ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"현재 이 질문에 답할 수 없습니다. 질문 목록을 다시 확인하세요."
                 ~en:"This question is unavailable. Check the current list.")
              m
          , [] )
      | Model.Ask_live_in_flight ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"이미 응답 전송 중입니다"
                 ~en:"Ask response is already in flight")
              m
          , [] )
      | Model.Ask_live_open when modal.submitting -> (m, [])
      | Model.Ask_live_open -> (
          match Ask_modal_draft.ask_modal_build_answers m modal with
          | Error first_idx ->
              let jumped = Ask_modal_draft.ask_modal_select_question m first_idx modal in
              let total = List.length modal.ask.questions in
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:(Printf.sprintf "미응답 질문이 남아 있습니다 (Q %d/%d)"
                            (first_idx + 1) total)
                     ~en:(Printf.sprintf "Unanswered question remaining (Q %d/%d)"
                            (first_idx + 1) total))
                  { m with ask_modal = Some jumped }
              , [] )
          | Ok answers ->
              let attn_id = Attention.ask_id ~keeper:modal.ask.keeper ~ask_id:modal.ask.ask_id in
              let attention =
                match modal.lane_addon_declaration_id with
                | Some _ -> m.attention
                | None -> Attention.mark_in_flight ~id:attn_id m.attention
              in
              let cmd =
                match modal.lane_addon_declaration_id with
                | Some declaration_id ->
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_lane_addon_ask_answer
                            {
                              declaration_id;
                              ask_id = modal.ask.ask_id;
                              answers;
                            };
                      }
                | None ->
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_ask_answer
                            {
                              expected_actor;
                              expected_workspace = Model.expected_workspace_of m;
                              keeper = modal.ask.keeper;
                              ask_id = modal.ask.ask_id;
                              answers;
                            };
                      }
              in
              let submitting_modal =
                {
                  modal with
                  editing_free_text = false;
                  submitting = true;
                  error = None;
                }
              in
              let next =
                {
                  m with
                  ask_modal = Some submitting_modal;
                  attention;
                }
                |> Model.with_toast ~now ~level:Model.Toast_info
                     (Say.make
                        ~ko:(Printf.sprintf "@%s 질문 응답 전송 중 (%d개 문항)"
                               modal.ask.keeper (List.length answers))
                        ~en:(Printf.sprintf "Sending Ask answer to @%s (%d question(s))"
                               modal.ask.keeper (List.length answers)))
              in
              (next, [ cmd ])))

let fast_approve_top ~now (m : Model.t) =
  let entry, access = Rbac_policy.fast_approval_target m in
  match decision_actor m.auth_session access with
  | Error reason ->
      Notice.denied ~now reason m
  | Ok expected_actor ->
  match entry with
  | None -> (m, [])
  | Some entry -> (
      match entry.payload with
      | Attention.Payload_tool_approval ta ->
          let attention =
            Attention.mark_in_flight ~id:entry.id m.attention
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_tool_approval
                    {
                      expected_actor;
                      keeper = ta.keeper;
                      tool_call_id = ta.tool_call_id;
                      approval_id = ta.approval_id;
                      decision = Wire_approvals.Tool_approve;
                      expected_workspace = Model.expected_workspace_of m;
                    };
              }
          in
          ({ m with attention }, [ cmd ])
      | Attention.Payload_gate { decision_route = None; _ } -> (m, [])
      | Attention.Payload_gate { id; decision_route = Some via; _ } ->
          let attention =
            Attention.mark_in_flight ~id:entry.id m.attention
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let req = Cmd.Post_gate_resolution { id; via; approved = true; reason = None } in
          ({ m with attention }, [ Cmd.Http_post { epoch = m.epoch; req } ])
      | Attention.Payload_ask ask ->
          (* NEVER blindly submit choice #1 on Y / Alt+Y — open the dedicated
             Ask Answer Modal while preserving any composer draft. *)
          Nav_forms.open_ask_modal m ask
      | Attention.Payload_goal_confirmation g ->
          (* The strip shows no proof, so it only leads to the Goal. The dialog
             there reads the proof and confirms the one it shows. *)
          let next, cmds = Nav_jump.jump_to_goal ~zoomed:true m g.id in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"목표 상세에서 검증 증명을 확인한 뒤 완료 확정하세요"
                 ~en:"Review verified proof in Goal Detail before confirming completion")
              next
          , cmds ))

let fast_deny_top ~now (m : Model.t) =
  let entry, access = Rbac_policy.fast_approval_target m in
  match decision_actor m.auth_session access with
  | Error reason ->
      Notice.denied ~now reason m
  | Ok expected_actor ->
  match entry with
  | None -> (m, [])
  | Some entry -> (
      match entry.payload with
      | Attention.Payload_tool_approval ta ->
          let attention =
            Attention.mark_in_flight ~id:entry.id m.attention
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_tool_approval
                    {
                      expected_actor;
                      keeper = ta.keeper;
                      tool_call_id = ta.tool_call_id;
                      approval_id = ta.approval_id;
                      decision = Wire_approvals.Tool_deny;
                      expected_workspace = Model.expected_workspace_of m;
                    };
              }
          in
          ({ m with attention }, [ cmd ])
      | Attention.Payload_gate g -> Nav_forms.open_inline_modal m (Nav.Gate_reject g.id)
      | Attention.Payload_ask ask -> skip_all_ask_questions ~now ~expected_actor ask m
      | Attention.Payload_goal_confirmation g ->
          let next, cmds = Nav_jump.jump_to_goal ~zoomed:true m g.id in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"목표 상세에서 보류·중단·거절을 진행하세요"
                 ~en:"Open Goal Detail to pause, block, or reject completion")
              next
          , cmds ))

let question_of_window (modal : Model.ask_modal) =
  Answer_guard.Question
    { ask_id = modal.ask.ask_id; owner = Ask_modal_draft.owner modal }

let request_of_entry (entry : Attention.entry) =
  match entry.payload with
  | Attention.Payload_tool_approval approval ->
      Answer_guard.Tool_approval
        { keeper = approval.keeper; tool_call_id = approval.tool_call_id;
          approval_id = approval.approval_id }
  | Attention.Payload_gate gate -> Answer_guard.Gate gate.id
  | Attention.Payload_ask ask ->
      Answer_guard.Question { ask_id = ask.ask_id; owner = Answer_guard.Keeper ask.keeper }
  | Attention.Payload_goal_confirmation goal -> Answer_guard.Goal goal.id

let verification_in_front (m : Model.t) =
  match Model.active_inspector m with
  | Some (Nav.Verification_inspector id) -> Some (Answer_guard.Verification id)
  | Some
      ( Nav.Tool_inspector _
      | Nav.Skill_inspector _
      | Nav.Exact_run_inspector _
      | Nav.File_inspector _ ) ->
      None
  | None ->
      if
        Nav.equal_workspace m.nav.workspace Nav.Work
        && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
        && Pane_layout.work_pipeline_verifs_visible m
      then
        Option.map
          (fun (v : Wire_verification.verification_request) ->
            Answer_guard.Verification v.request_id)
          (Work_store.selected_verification m.work)
      else None

let in_front (m : Model.t) : Answer_guard.in_front =
  match m.nav.overlay with
  | Some (Nav.System_gate _) -> { fast = Strip None; verification = None }
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help )
  | None ->
      let m = { m with nav = { m.nav with overlay = None } } in
      let target =
        Option.map request_of_entry (fst (Rbac_policy.fast_approval_target m))
      in
      let fast : Answer_guard.fast_target =
        if Rbac_policy.fast_approval_is_a_selected_row m then Row target
        else Strip target
      in
      { fast; verification = verification_in_front m }

let is_open (m : Model.t) request =
  match m.nav.overlay with
  | Some (Nav.Ask_answer | Nav.Inline_action _) -> true
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Help
      | Nav.System_gate _ )
  | None -> (
      match Model.active_inspector m with
      | Some (Nav.Verification_inspector id) ->
          Answer_guard.equal_request request (Answer_guard.Verification id)
      | Some
          ( Nav.Tool_inspector _
          | Nav.Skill_inspector _
          | Nav.Exact_run_inspector _
          | Nav.File_inspector _ )
      | None ->
          false)

(* A choice taken in a question window is an answer before it is sent. Text that
   is being typed is not. *)
let chosen_in_window ~(before : Model.t) ~(after : Model.t) =
  match before.ask_modal, after.ask_modal with
  | Some was, Some is
    when (not was.editing_free_text)
         && Answer_guard.equal_request (question_of_window was)
              (question_of_window is) -> (
      match Ask_modal_draft.ask_modal_current_question was with
      | Some question
        when Ask_modal_draft.ask_question_response before was question
             <> Ask_modal_draft.ask_question_response after is question ->
          Some (question_of_window was, was.question_idx)
      | Some _ | None -> None)
  | Some _, (Some _ | None) | None, (Some _ | None) -> None

let answers ~(before : Model.t) ~(after : Model.t) cmds =
  let answer question request : Answer_guard.answer =
    { request; question; opened = is_open before request }
  in
  let sent = List.map (answer None) (Cmd.answered_requests cmds) in
  match chosen_in_window ~before ~after with
  | Some (request, question) -> answer (Some question) request :: sent
  | None -> sent

let focus_attention_entry_in_inbox (m : Model.t) (entry : Attention.entry) =
  let work0 =
    m.work |> Work_store.set_tab Nav.Work_inbox
    |> Work_store.set_inbox_subview Work_store.Inbox_queue
  in
  let visible_under_filter =
    List.exists
      (fun (e : Attention.entry) -> String.equal e.id entry.id)
      (Attention.filtered_items ~query:work0.filter_query m.attention)
  in
  let work1 =
    if visible_under_filter then work0 else Work_store.set_filter "" work0
  in
  let filtered = Attention.filtered_items ~query:work1.filter_query m.attention in
  let rec find_idx i = function
    | [] -> None
    | (e : Attention.entry) :: rest ->
        if String.equal e.id entry.id then Some i else find_idx (i + 1) rest
  in
  let attention =
    match find_idx 0 filtered with
    | Some idx ->
        Attention.select_triage_index ~query:work1.filter_query idx m.attention
    | None -> m.attention
  in
  let work =
    match entry.payload with
    | Attention.Payload_ask ask ->
        let asks = Work_store.open_asks work1 in
        let rec find_ask i = function
          | [] -> None
          | (a : Wire_approvals.ask_row) :: rest ->
              if String.equal a.ask_id ask.ask_id && String.equal a.keeper ask.keeper then Some i
              else find_ask (i + 1) rest
        in
        (match find_ask 0 asks with
        | Some idx -> { work1 with selected_index = idx }
        | None -> work1)
    | Attention.Payload_tool_approval _
    | Attention.Payload_gate _
    | Attention.Payload_goal_confirmation _ ->
        work1
  in
  { m with work; attention }

let teleport_blocked ~now (m : Model.t) =
  let in_micro = Model.equal_breakpoint m.breakpoint Model.Micro in
  let target_opt =
    if
      (not in_micro)
      && Option.is_none m.nav.overlay
      && Option.is_none m.nav.inspector
      && Nav.equal_workspace m.nav.workspace Nav.Pulse
      && Model.equal_pulse_pane (Model.active_pulse_pane m)
           Model.Pulse_attention
    then Attention.current_filtered_item ~query:"" m.attention
    else
      match Fast_approval_strip.fast_approval_strip_item m with
      | Some _ as shown -> shown
      | None -> Attention.top_fast_path m.attention
  in
  match target_opt with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"즉시 조치가 필요한 항목이 없습니다"
             ~en:"No items currently awaiting operator action")
          m
      , [] )
  | Some entry ->
      if in_micro then
        match entry.payload with
        | Attention.Payload_ask ask -> Nav_forms.open_ask_modal m ask
        | Attention.Payload_tool_approval _
        | Attention.Payload_gate _
        | Attention.Payload_goal_confirmation _ ->
            Nav_open.open_overlay m (Nav.Queue_context Nav.Drawer_queue)
      else (
        match entry.payload with
        | Attention.Payload_ask ask ->
            let m0 = focus_attention_entry_in_inbox m entry in
            let m1, cmds1 = Nav_jump.switch_workspace m0 Nav.Work in
            let m2, cmds2 = Nav_forms.open_ask_modal m1 ask in
            (m2, cmds1 @ cmds2)
        | Attention.Payload_tool_approval _ | Attention.Payload_gate _ ->
            let m0 = focus_attention_entry_in_inbox m entry in
            Nav_jump.switch_workspace m0 Nav.Work
        | Attention.Payload_goal_confirmation g ->
            Nav_jump.jump_to_goal ~zoomed:true m g.id)

let dive_attention_entry (m : Model.t) (entry : Attention.entry) =
  match entry.payload with
  | Attention.Payload_goal_confirmation g ->
      Nav_jump.jump_to_goal ~zoomed:true m g.id
  | Attention.Payload_ask ask -> Nav_forms.open_ask_modal m ask
  | Attention.Payload_tool_approval ta ->
      Nav_jump.jump_to_keeper ~tab:Nav.Keeper_chat m ta.keeper
  | Attention.Payload_gate g ->
      Nav_jump.jump_to_keeper ~tab:Nav.Keeper_chat m g.keeper
