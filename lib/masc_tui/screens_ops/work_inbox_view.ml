open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Inbox (Rapid-Fire Triage + Clean Empty 24h Audit & Policy) --- *)

let decision_kind_label = function
  | Work_store.Decision_ask_answered ->
      (Glyph.Check_mark, Theme.Status_ok, Say.make ~ko:"질문 응답" ~en:"Ask Answered")
  | Work_store.Decision_tool_approved ->
      (Glyph.Check_mark, Theme.Status_ok, Say.make ~ko:"도구 승인" ~en:"Tool Approved")
  | Work_store.Decision_tool_denied ->
      (Glyph.Live_failing, Theme.Status_critical, Say.make ~ko:"도구 거절" ~en:"Tool Denied")
  | Work_store.Decision_gate_approved ->
      (Glyph.Check_mark, Theme.Status_ok, Say.make ~ko:"게이트 승인" ~en:"Gate Approved")
  | Work_store.Decision_gate_rejected ->
      (Glyph.Live_failing, Theme.Status_critical, Say.make ~ko:"게이트 거절" ~en:"Gate Rejected")
  | Work_store.Decision_goal_confirmed ->
      (Glyph.Check_mark, Theme.Status_ok, Say.make ~ko:"목표 확정" ~en:"Goal Confirmed")
  | Work_store.Decision_verification_approved ->
      (Glyph.Check_mark, Theme.Status_ok, Say.make ~ko:"검증 승인" ~en:"Verify Approved")
  | Work_store.Decision_verification_rejected ->
      (Glyph.Live_failing, Theme.Status_critical, Say.make ~ko:"검증 반려" ~en:"Verify Rejected")

let parse_json_or_wrap ~key raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then `Assoc [ (key, `String "(empty)") ]
  else
    match Yojson.Safe.from_string trimmed with
    | json -> Ops_common.scrub_json_secrets json
    | exception Yojson.Json_error _ ->
        `Assoc [ (key, `String (Ops_common.scrub_secrets_in_text raw)) ]

let inbox_queue_status (model : Model.t) =
  let say = Ops_common.say model in
  let label = function
    | Work_store.Inbox_approvals -> say ~ko:"도구 승인" ~en:"Tool Approvals"
    | Work_store.Inbox_asks -> say ~ko:"Keeper 질문" ~en:"Keeper Asks"
    | Work_store.Inbox_gate -> "Channel Gate"
    | Work_store.Inbox_goals -> say ~ko:"Goal 확인" ~en:"Goal Confirm"
  in
  let status = function
    | Observed.Failed _ ->
        Some (0, Theme.Status_critical, Glyph.Live_failing, say ~ko:"조회 불가" ~en:"unavailable")
    | Observed.Value { freshness = Observed.Stale; _ } ->
        Some (1, Theme.Status_attention, Glyph.Transport_stale, say ~ko:"마지막 조회" ~en:"last read")
    | Observed.Loading _ ->
        Some (2, Theme.Status_active, Glyph.Live_working, say ~ko:"불러오는 중" ~en:"loading")
    | Observed.Unreported ->
        Some (3, Theme.Status_historical, Glyph.Missing_unreported, say ~ko:"미관측" ~en:"unobserved")
    | Observed.Value { freshness = Observed.Fresh; _ } | Observed.Absent -> None
  in
  let notices =
    Work_store.inbox_queue_reads model.work
    |> List.filter_map (fun (source, observed) ->
           Option.map
             (fun (priority, tone, glyph, state) ->
               priority, tone, glyph, label source ^ " " ^ state)
             (status observed))
    |> List.stable_sort (fun (left, _, _, _) (right, _, _, _) -> Int.compare left right)
  in
  match notices with
  | [] -> None
  | (_, tone, glyph, _) :: _ ->
      let text = notices |> List.map (fun (_, _, _, text) -> text) |> String.concat " · " in
      Some (tone, glyph, text)

let draw_inbox_queue_status ~(model : Model.t) ~banner_rect
    ~(theme : Theme.t) ~show_verifications grid (banner_tone, banner_glyph, banner_txt) =
  let bg = Color.of_rgb theme.surface_2 in
  let banner_st = Typography.status ~bg ~bold:true theme banner_tone in
  Cell_grid.fill_rect ~clip:banner_rect grid ~rect:banner_rect ~style:banner_st ();
  Card.draw_left_rail ~bg ~tone:banner_tone grid ~x:banner_rect.x
    ~y:banner_rect.y ~h:1 ~theme;
  let verification_counts = Work_store.verification_pass_summary model.work in
  let {
    Work_store.passed = vp;
    rejected = vr;
    pending = _;
    without_verdict = v_stopped;
    superseded = _;
  } =
    verification_counts
  in
  (* Narrower than this, the banner keeps its whole width for the left text. *)
  let summary_min_banner_w = 72 in
  let verify_summary =
    if show_verifications && Option.is_none (Work_views.verification_notice model)
       && banner_rect.w >= summary_min_banner_w then
      let two =
        Printf.sprintf "%s %d  ·  %s %d"
          (Ops_common.say model ~ko:"검증 통과" ~en:"Verify pass") vp
          (Ops_common.say model ~ko:"반려" ~en:"rej") vr
      in
      let two_w = Grapheme.display_width two in
      let three =
        Printf.sprintf "%s  ·  %s %d" two
          (Ops_common.say model ~ko:"심사 중단" ~en:"review stopped") v_stopped
      in
      let three_w = Grapheme.display_width three in
      (* The left text names the queues that could not be read. The third
         count is drawn only in a banner wider than the minimum by the
         count's own width, so that text keeps at least the room it has in a
         banner of the minimum width. *)
      let fitting = function
        | Work_store.Decided_counts -> Some (two, two_w)
        | Work_store.Decided_and_stopped_counts ->
            if banner_rect.w >= summary_min_banner_w + (three_w - two_w) then
              Some (three, three_w)
            else None
      in
      List.find_map fitting
        (Work_store.verification_summary_forms verification_counts)
    else None
  in
  let left_max_w =
    match verify_summary with
    | Some (_, sw) -> Int.max 0 (banner_rect.w - sw - 6)
    | None -> Int.max 0 (banner_rect.w - 3)
  in
  ignore
    (Ops_common.put_line ~clip:banner_rect grid ~x:(banner_rect.x + 2)
       ~y:banner_rect.y
       ~max_w:left_max_w
       ~style:banner_st
       (Glyph.to_utf8 banner_glyph ^ " " ^ banner_txt));
  (match verify_summary with
   | Some (vs, sw) ->
       ignore
         (Ops_common.put_line ~clip:banner_rect grid
            ~x:(Rect.right banner_rect - sw - 2)
            ~y:banner_rect.y ~max_w:sw
            ~style:(Typography.whisper ~bg theme)
            vs)
   | None -> ())

let render_inbox_empty ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~queue_status grid =
  let bp = Ops_common.layout_bp model in
  let banner_rect, split_rect =
    match Layout.split_v_bp bp rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ t; b ] -> (t, b)
    | _ -> Rect.split_v rect ~top_h:1
  in
  let status =
    Option.value queue_status
      ~default:
        ( Theme.Status_ok
        , Glyph.Live_healthy
        , Ops_common.say model ~ko:"수신함 모두 처리됨 · 대기 중인 승인/질문 0건"
            ~en:"Inbox Clear — 0 items awaiting operator decision" )
  in
  draw_inbox_queue_status ~model ~banner_rect ~theme ~show_verifications:true
    grid status;
  if Rect.is_empty split_rect then ()
  else
    let left_rect, right_rect =
      if split_rect.w >= 96 then
        let ratio =
          Model.effective_split_ratio_for_width ~total_w:split_rect.w
            ~base:0.56 model
        in
        match
          Layout.split_h_bp bp split_rect [ Layout.Ratio ratio; Layout.Flex 1 ]
        with
        | [ l; r ] -> (l, r)
        | _ -> (split_rect, Rect.empty)
      else
        match
          Layout.split_v_bp bp split_rect [ Layout.Ratio 0.55; Layout.Flex 1 ]
        with
        | [ t; b ] -> (t, b)
        | _ -> (split_rect, Rect.empty)
    in
    (* Left/Top: Session Decisions + Server Gate Resolved Audit (honest provenance) *)
    let server_resolved, server_resolved_err, gate_loading, history_partial =
      match model.work.gate_snapshot with
      | Observed.Value { data = gs; _ } ->
          (gs.recent_resolved, gs.recent_resolved_error, false, gs.recent_resolved_partial)
      | Observed.Failed { reason; _ } -> ([], Some reason, false, false)
      | Observed.Loading _ -> ([], None, true, false)
      | Observed.Absent | Observed.Unreported -> ([], None, false, false)
    in
    let session_n = List.length model.work.recent_decisions_24h in
    let server_n = List.length server_resolved in
    let audit_title =
      if session_n > 0 then
        Printf.sprintf "%s (%d)"
          (Ops_common.say model ~ko:"이번 세션 결정 기록"
             ~en:"Session Decisions")
          session_n
      else if server_n > 0 then
        Printf.sprintf "%s (%d)"
          (Ops_common.say model ~ko:"서버 게이트 결정 이력"
             ~en:"Server Gate Decisions")
          server_n
      else
        Ops_common.say model ~ko:"이번 세션 결정 기록 (0)"
          ~en:"Session Decisions (0)"
    in
    let audit_subtitle =
      if server_n > 0
         && (Option.is_some server_resolved_err || Observed.is_stale model.work.gate_snapshot)
      then
        Some (Ops_common.say model ~ko:"서버 이력 · 마지막 조회" ~en:"Server history · last read")
      else if history_partial then
        Some (Ops_common.say model ~ko:"서버 이력 일부" ~en:"Partial server history")
      else if session_n > 0 then
        match server_resolved_err with
        | Some _ ->
            Some (Ops_common.say model ~ko:"서버 게이트 오류" ~en:"gate err")
        | None ->
            if server_n > 0 then
              Some
                (Ops_common.say model
                   ~ko:(Printf.sprintf "서버 %d건" server_n)
                   ~en:(Printf.sprintf "+%d server" server_n))
            else None
      else None
    in
    let audit_spec : Card.spec =
      {
        (Card.default_spec ~title:audit_title) with
        subtitle = audit_subtitle;
        focused = Model.body_has_focus model;
      }
    in
    let a_inner = Card.draw ~cache grid ~rect:left_rect ~theme audit_spec in
    if not (Rect.is_empty a_inner) then begin
      if session_n = 0 && server_n = 0 then begin
        let card_bg = Color.of_rgb theme.surface_1 in
        let pad_x = Ops_common.pad_x_for ~model a_inner in
        let content = Card.pad_inner ~pad_x ~pad_y:1 a_inner in
        (match server_resolved_err with
         | Some err ->
             let err = Ops_common.scrub_secrets_in_text err in
             ignore
               (Ops_common.put_line ~clip:content grid ~x:content.x ~y:content.y
                  ~max_w:content.w
                  ~style:(Typography.status ~bg:card_bg theme Theme.Status_critical)
                  (Glyph.to_utf8 Glyph.Live_failing ^ " "
                   ^ Ops_common.say model
                       ~ko:("서버 게이트 이력 조회 실패: " ^ err)
                       ~en:("Server gate history read failed: " ^ err)))
         | None ->
             if gate_loading then
               ignore
                 (Ops_common.put_line ~clip:content grid ~x:content.x ~y:content.y
                    ~max_w:content.w
                    ~style:(Typography.status ~bg:card_bg theme Theme.Status_active)
                    (Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
                     ^ Ops_common.say model
                         ~ko:"서버 게이트 이력 불러오는 중..."
                         ~en:"Loading server gate decision history..."))
             else
               ignore
                 (Ops_common.put_line ~clip:content grid ~x:content.x ~y:content.y
                    ~max_w:content.w
                    ~style:(Typography.primary ~bg:card_bg theme)
                    (Glyph.to_utf8 Glyph.Live_idle ^ " "
                     ^ Ops_common.say model
                       ~ko:"이번 TUI 세션에서 기록된 운영자 결정이 없습니다."
                       ~en:"No operator decisions recorded in this TUI session.")));
        if content.h >= 2 then
          ignore
            (Ops_common.put_line ~clip:content grid ~x:content.x
               ~y:(content.y + 1) ~max_w:content.w
               ~style:(Typography.whisper ~bg:card_bg theme)
               (Ops_common.say model
                  ~ko:"도구 승인·질문 응답·목표 확정·검증 판정 시 여기에 세션 기록이 남습니다."
                  ~en:"Session tool approvals, Ask answers, Goal confirmations & verdicts appear here."))
      end
      else
        let cols : Table.column list =
          [
            {
              id = "time";
              header = Say.make ~ko:"시각" ~en:"Time";
              priority = 1;
              min_width = 6;
              max_width = Some 8;
              weight = 1;
              align = Table.Right;
            };
            {
              id = "kind";
              header = Say.make ~ko:"결정" ~en:"Decision";
              priority = 0;
              min_width = 12;
              max_width = Some 17;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "keeper";
              header = Say.make ~ko:"키퍼" ~en:"Keeper";
              priority = 2;
              min_width = 10;
              max_width = Some 18;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "summary";
              header = Say.make ~ko:"요약" ~en:"Summary";
              priority = 0;
              min_width = 14;
              max_width = None;
              weight = 4;
              align = Table.Left;
            };
          ]
        in
        let rows =
          if session_n > 0 then
            List.map
              (fun (d : Work_store.decision_audit_entry) ->
                let g, tok, lbl = decision_kind_label d.kind in
                {
                  Table.id = d.target_id;
                  cells =
                    [
                      ( "time"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          ~attrs:Attr.italic
                          (Ops_common.format_hhmm ~tz_offset_sec:model.tz_offset_sec
                             d.at_unix) );
                      ( "kind"
                      , Table.Badge
                          {
                            glyph = Some g;
                            text = Say.resolve model.lang lbl;
                            tone = tok;
                          } );
                      ( "keeper"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          (match d.keeper with
                          | Some k -> k
                          | None -> Glyph.to_utf8 Glyph.Missing_absent) );
                      ("summary", Table.text_cell d.summary);
                    ];
                })
              model.work.recent_decisions_24h
          else
            List.map
              (fun (r : Wire_work.gate_resolved_row) ->
                let kind_raw = Option.value r.decision_kind ~default:r.decision in
                let g, tok =
                  match Wire_work.classify_gate_decision r with
                  | Wire_work.Gate_approved -> (Glyph.Check_mark, Theme.Status_ok)
                  | Wire_work.Gate_rejected_or_other _ ->
                      (Glyph.Live_failing, Theme.Status_critical)
                in
                let summary =
                  match r.decision_reason with
                  | Some reason when not (String.equal (String.trim reason) "") ->
                      r.tool ^ " · " ^ reason
                  | Some _ | None -> r.tool
                in
                {
                  Table.id = r.id;
                  cells =
                    [
                      ( "time"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          ~attrs:Attr.italic
                          (Ops_common.format_hhmm ~tz_offset_sec:model.tz_offset_sec
                             r.ts) );
                      ( "kind"
                      , Table.Badge { glyph = Some g; text = kind_raw; tone = tok } );
                      ( "keeper"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          r.keeper );
                      ("summary", Table.text_cell summary);
                    ];
                })
              server_resolved
        in
        ignore
          (Table.draw grid ~rect:a_inner ~theme ~caps:Ops_common.default_caps
             ~lang:model.lang ~focused:(Model.body_has_focus model)
             ~scroll:model.work.detail_scroll_offset
             ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
    end;
    (* Right/Bottom: Active Approval & Sandbox Policy Summary *)
    if not (Rect.is_empty right_rect) then begin
      let pol_spec : Card.spec =
        {
          (Card.default_spec
             ~title:
               (Ops_common.say model ~ko:"승인 · 샌드박스 정책 요약"
                  ~en:"Active Approval & Sandbox Policy"))
          with
          hotkey =
            if Rbac.can_admin model.auth_session then Some "[Ctrl+,] Settings"
            else None;
        }
      in
      let p_inner = Card.draw ~cache grid ~rect:right_rect ~theme pol_spec in
      if not (Rect.is_empty p_inner) then begin
        let p_bg = Color.of_rgb theme.surface_1 in
        let pad_x = Ops_common.pad_x_for ~model p_inner in
        let content = Card.pad_inner ~pad_x ~pad_y:1 p_inner in
        let y = ref content.y in
        let bot = Rect.bottom content in
        let sb_summary, net_summary =
          match Observed.to_option model.infra.sandboxes with
          | Some sb ->
              let net_none =
                List.fold_left
                  (fun acc (g : Wire_infra.microvm_guest) ->
                    match g.network_mode with
                    | Wire_infra.Net_none -> acc + 1
                    | Wire_infra.Net_inherit | Wire_infra.Net_policy -> acc)
                  0 sb.microvm_guests
              in
              ( Printf.sprintf "%d/%d microVM · %d SSH pools (%d keepers)"
                  sb.microvm_running sb.microvm_declared sb.ssh_pools_count
                  sb.ssh_keepers_count
              , Printf.sprintf "%d isolated (net=none) · %d shim mismatch"
                  net_none sb.microvm_shim_mismatch )
          | None ->
              let vm_n, ssh_n, dkr_n = Fleet_store.fleet_infra_counts model.fleet in
              if vm_n + ssh_n + dkr_n > 0 then
                ( Printf.sprintf "%dvm · %dssh · %ddkr" vm_n ssh_n dkr_n
                , Ops_common.say model ~ko:"상세 프로브 대기 중" ~en:"Detailed probe pending" )
              else
                ( Ops_common.say model ~ko:"샌드박스 스냅샷 대기 중"
                    ~en:"Sandbox snapshot pending"
                , Glyph.to_utf8 Glyph.Missing_absent )
        in
        Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg:p_bg
          ~label_w:14
          ~key:(Ops_common.say model ~ko:"샌드박스 플릿" ~en:"Sandbox Fleet")
          ~value:sb_summary ~val_fg:theme.status_ok ();
        incr y;
        Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg:p_bg
          ~label_w:14
          ~key:(Ops_common.say model ~ko:"네트워크 격리" ~en:"Net Isolation")
          ~value:net_summary ();
        incr y;
        let unfiltered_fleet = { model.fleet with filter_query = "" } in
        let auto_n, demand_n, manual_n =
          List.fold_left
            (fun (a, d, m) (k : Wire_fleet.keeper_summary) ->
              match k.activation_mode with
              | Wire_fleet.Activation_autonomous -> (a + 1, d, m)
              | Wire_fleet.Activation_on_demand -> (a, d + 1, m)
              | Wire_fleet.Activation_manual -> (a, d, m + 1))
            (0, 0, 0)
            (Fleet_store.filtered_keepers unfiltered_fleet)
        in
        Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg:p_bg
          ~label_w:14
          ~key:(Ops_common.say model ~ko:"활성화 정책" ~en:"Activation")
          ~value:
            (Printf.sprintf "AUTO %d  ·  ON-DEMAND %d  ·  MANUAL %d" auto_n
               demand_n manual_n)
          ();
        incr y;
        if !y + 1 < bot then begin
          Card.draw_hairline ~pad_x:0 ~bg:p_bg
            ~label:(Ops_common.say model ~ko:"빠른 트리아지 단축키" ~en:"Fast-Path Keys")
            grid ~rect:content ~y:!y ~theme;
          incr y;
          ignore
            (Ops_common.draw_keycap_bar grid
               ~rect:(Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
               ~theme ~bg:p_bg
               [
                 ("Y", Ops_common.say model ~ko:"승인" ~en:"Approve");
                 ("N", Ops_common.say model ~ko:"거절" ~en:"Deny");
                 ("a..d", Ops_common.say model ~ko:"질문 선택" ~en:"Ask Choice");
               ])
        end
      end
    end

let attention_tag = function
  | Health.Held_tool_approval _ -> ("TOOL", Theme.Status_critical)
  | Health.Pending_ask _ -> ("ASK", Theme.Status_attention)
  | Health.Goal_confirmation _ -> ("GOAL", Theme.Status_active)

let render_inbox_gate_bar ~(model : Model.t) ~(rect : Rect.t) ~(theme : Theme.t)
    ~queue_current grid =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_0 in
    let rules_n = List.length (Work_store.gate_rules_list model.work) in
    let hist_n = List.length (Work_store.gate_resolved_list model.work) in
    let late_n = List.length (Work_store.late_approval_attempts_list model.work) in
    let queue_n = List.length model.attention.items in
    let pills =
      [
        ( Printf.sprintf "%s (%s)"
            (Ops_common.say model ~ko:"대기열" ~en:"Queue")
            (if queue_current then Int.to_string queue_n else "—")
        , Work_store.equal_inbox_subview model.work.inbox_subview
            Work_store.Inbox_queue
        , Some Theme.Status_attention );
        ( Printf.sprintf "%s (%d)"
            (Ops_common.say model ~ko:"Always-Approve 규칙" ~en:"Always Rules")
            rules_n
        , Work_store.equal_inbox_subview model.work.inbox_subview
            Work_store.Inbox_rules
        , Some Theme.Status_ok );
        ( Printf.sprintf "%s (%d%s)"
            (Ops_common.say model ~ko:"결정 이력" ~en:"History")
            hist_n
            (if late_n > 0 then Printf.sprintf " · !%d" late_n else "")
        , Work_store.equal_inbox_subview model.work.inbox_subview
            Work_store.Inbox_history
        , if late_n > 0 then Some Theme.Status_critical else Some Theme.Status_active );
      ]
    in
    let used = Ops_common.draw_pills grid ~rect ~theme ~bg pills in
    let status_txt =
      let mode_part =
        match Work_store.hitl_status model.work with
        | None -> ""
        | Some h ->
            let jl =
              match h.judge_lane with
              | Wire_work.Judge_lane_available { lane_id; _ } -> lane_id
              | Wire_work.Judge_lane_unavailable { reason; _ } ->
                  "off:" ^ Ops_common.scrub_secrets_in_text reason
            in
            Printf.sprintf "WS:%s · Ext:%s · Judge:%s"
              (Wire_work.gate_mode_to_string h.gate_mode.mode)
              (Wire_work.gate_mode_to_string h.external_gate_mode.mode)
              jl
      in
      let yolo_part =
        match Observed.to_option model.work.tool_approval_modes with
        | Some m when m.overrides <> [] ->
            let yolos =
              List.filter_map
                (fun (k, md) ->
                  match md with
                  | Wire_work.Approval_yolo -> Some k
                  | Wire_work.Approval_auto -> None)
                m.overrides
            in
            if yolos = [] then ""
            else Printf.sprintf " · YOLO(%d)" (List.length yolos)
        | Some _ | None -> ""
      in
      let hint =
        Ops_common.say model ~ko:"[v] 전환 · /gate" ~en:"[v] View · /gate"
      in
      if String.equal mode_part "" then hint ^ yolo_part
      else mode_part ^ yolo_part ^ " · " ^ hint
    in
    let avail = rect.w - used - 2 in
    if avail >= 8 then
      ignore
        (Ops_common.put_line ~clip:rect grid ~x:(rect.x + used + 2) ~y:rect.y
           ~max_w:avail ~style:(Typography.whisper ~bg theme) status_txt)

let render_inbox_rules ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) grid =
  let bp = Ops_common.layout_bp model in
  let rules = Work_store.filtered_gate_rules model.work in
  let rules_err =
    match Observed.to_option model.work.gate_snapshot with
    | Some s -> s.rules_error
    | None -> None
  in
  let left_rect, right_rect =
    if Model.is_zoomed_active model then
      (Rect.empty, rect)
    else if rect.w >= 96 then
      let ratio =
        Model.effective_split_ratio_for_width ~total_w:rect.w ~base:0.56 model
      in
      match Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ] with
      | [ l; r ] -> (l, r)
      | _ -> (rect, Rect.empty)
    else
      match Layout.split_v_bp bp rect [ Layout.Ratio 0.52; Layout.Flex 1 ] with
      | [ t; b ] -> (t, b)
      | _ -> (rect, Rect.empty)
  in
  let l_spec : Card.spec =
    {
      (Card.default_spec
         ~title:
           (Printf.sprintf "%s (%d)"
              (Ops_common.say model ~ko:"Always-Approve 규칙"
                 ~en:"Always-Approve Rules")
              (List.length rules)))
      with
      hotkey =
        Some
          (Ops_common.say model
             ~ko:"[x] 삭제 · /gate del-rule <id> · /gate mode <m>"
             ~en:"[x] Delete · /gate del-rule <id> · /gate mode <m>");
      focused = Model.pane_focused model 0;
    }
  in
  let l_inner = Card.draw ~cache grid ~rect:left_rect ~theme l_spec in
  if not (Rect.is_empty l_inner) then begin
    match rules_err with
    | Some raw_err ->
        let err = Ops_common.scrub_secrets_in_text raw_err in
        Ops_common.draw_observed_empty grid ~rect:l_inner ~theme ~lang:model.lang
          (Observed.failed ~reason:err ~retryable:true ~at:Clock.Mono.zero)
          ~empty_msg:(Say.make ~ko:err ~en:err)
    | None when rules = [] ->
        Ops_common.draw_observed_empty grid ~rect:l_inner ~theme ~lang:model.lang
          model.work.gate_snapshot
          ~empty_msg:
            (Say.make
               ~ko:"저장된 Always-Approve 규칙이 없습니다 (/gate approve-always <id>)"
               ~en:"No Always-Approve rules saved (/gate approve-always <id>)")
    | None ->
        let cols : Table.column list =
          [
            {
              id = "keeper";
              header = Say.make ~ko:"키퍼" ~en:"Keeper";
              priority = 0;
              min_width = 10;
              max_width = Some 18;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "tool";
              header = Say.make ~ko:"도구" ~en:"Tool";
              priority = 0;
              min_width = 14;
              max_width = None;
              weight = 4;
              align = Table.Left;
            };
            {
              id = "exp";
              header = Say.make ~ko:"만료" ~en:"Expires";
              priority = 1;
              min_width = 8;
              max_width = Some 14;
              weight = 1;
              align = Table.Right;
            };
            {
              id = "id";
              header = Say.make ~ko:"ID" ~en:"ID";
              priority = 2;
              min_width = 8;
              max_width = Some 14;
              weight = 2;
              align = Table.Left;
            };
          ]
        in
        let rows =
          List.map
            (fun (r : Wire_work.gate_rule) ->
              let exp_s =
                match r.expires_at with
                | None -> Ops_common.say model ~ko:"영구" ~en:"never"
                | Some ts ->
                    if ts <= model.freshness.last_wall_unix then
                      Ops_common.say model ~ko:"만료됨" ~en:"expired"
                    else
                      let rem =
                        Float.max 0.0 (ts -. model.freshness.last_wall_unix)
                      in
                      let dur = Format_val.format_duration_s rem in
                      Ops_common.say model ~ko:(dur ^ " 후") ~en:("in " ^ dur)
              in
              {
                Table.id = r.id;
                cells =
                  [
                    ("keeper", Table.text_cell ("@" ^ r.keeper_name));
                    ("tool", Table.text_cell r.tool_name);
                    ("exp", Table.text_cell exp_s);
                    ( "id"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_muted) r.id );
                  ];
              })
            rules
        in
        let sel =
          Int.max 0
            (Int.min (List.length rules - 1) model.work.rule_selected_index)
        in
        ignore
          (Table.draw grid ~rect:l_inner ~theme ~caps:Ops_common.default_caps
             ~lang:model.lang ~scroll:model.work.rule_scroll_offset ~selected:sel
             ~focused:(Model.pane_focused model 0)
             ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
  end;
  if not (Rect.is_empty right_rect) then begin
    let r_spec : Card.spec =
      {
        (Card.default_spec
           ~title:
             (Ops_common.say model ~ko:"규칙 상세 · Gate 정책"
                ~en:"Rule Detail · Gate Policy"))
        with
        focused = Model.detail_pane_focused ~detail_index:1 model;
      }
    in
    let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme r_spec in
    if not (Rect.is_empty r_inner) then begin
      let card_bg = Color.of_rgb theme.surface_1 in
      let pad_x = Ops_common.pad_x_for ~model r_inner in
      let content = Card.pad_inner ~pad_x r_inner in
      let rows_to_draw = ref [] in
      let push_row row = rows_to_draw := row :: !rows_to_draw in
      (match Work_store.selected_gate_rule model.work with
       | None -> ()
       | Some r ->
           push_row (`Kv ("Rule ID", r.id));
           push_row (`Kv ("Keeper", "@" ^ r.keeper_name));
           push_row (`Kv ("Tool", r.tool_name));
           push_row (`Kv ("Fingerprint", r.request_fingerprint));
           push_row (`Kv ("Created By", Option.value r.created_by ~default:"—"));
           push_row `Blank);
      push_row
        (`Rule
           (Ops_common.say model ~ko:"Gate 모드 & 키퍼 오버라이드"
              ~en:"Gate Modes & Keeper Overrides"));
      (match Work_store.hitl_status model.work with
       | Some h ->
           push_row
             (`Kv
                ( "Workspace"
                , Printf.sprintf "%s (%s)"
                    (Wire_work.gate_mode_to_string h.gate_mode.mode)
                    h.gate_mode.state ));
           push_row
             (`Kv
                ( "External"
                , Printf.sprintf "%s (%s)"
                    (Wire_work.gate_mode_to_string h.external_gate_mode.mode)
                    h.external_gate_mode.state ))
       | None -> ());
      (match Observed.to_option model.work.tool_approval_modes with
       | Some tm ->
           let ov_s =
             if tm.overrides = [] then
               Ops_common.say model ~ko:"없음 (전체 auto)" ~en:"none (all auto)"
             else
               tm.overrides
               |> List.map (fun (k, md) ->
                      Printf.sprintf "%s=%s" k
                        (Wire_work.keeper_tool_approval_mode_to_string md))
               |> String.concat ", "
           in
           push_row (`Kv ("Overrides", ov_s))
       | None -> ());
      let ordered = List.rev !rows_to_draw in
      let skip =
        Int.max 0
          (Int.min
             (Int.max 0 (List.length ordered - content.h))
             model.work.detail_scroll_offset)
      in
      let bot = Rect.bottom content in
      List.iteri
        (fun idx row ->
          if idx >= skip && content.y + idx - skip < bot then
            let y = content.y + idx - skip in
            match row with
            | `Blank -> ()
            | `Rule title ->
                Ops_common.draw_hrule grid ~rect:content ~y ~theme ~bg:card_bg
                  ~title ()
            | `Kv (key, value) ->
                Ops_common.draw_kv_row grid ~rect:content ~y ~theme ~bg:card_bg
                  ~label_w:12 ~key ~value ())
        ordered
    end
  end

let render_inbox_history ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) grid =
  let bp = Ops_common.layout_bp model in
  let rows_data = Work_store.filtered_gate_resolved model.work in
  let late_rows = Work_store.late_approval_attempts_list model.work in
  let hist_err, history_partial =
    match Observed.to_option model.work.gate_snapshot with
    | Some s -> s.recent_resolved_error, s.recent_resolved_partial
    | None -> None, false
  in
  let history_is_last_read =
    Observed.is_stale model.work.gate_snapshot
    || (Option.is_some hist_err && Work_store.gate_resolved_list model.work <> [])
  in
  let history_status =
    match history_is_last_read, history_partial with
    | true, true ->
        Some (Ops_common.say model ~ko:"마지막 조회 · 일부 범위" ~en:"Last read · partial range")
    | true, false -> Some (Ops_common.say model ~ko:"마지막 조회" ~en:"Last read")
    | false, true ->
        Some (Ops_common.say model ~ko:"서버 이력 일부" ~en:"Partial server history")
    | false, false -> None
  in
  let top_rect, bot_rect =
    if late_rows <> [] || Observed.is_failed model.work.late_approval_attempts
    then
      match Layout.split_v_bp bp rect [ Layout.Ratio 0.65; Layout.Flex 1 ] with
      | [ t; b ] -> (t, b)
      | _ -> (rect, Rect.empty)
    else (rect, Rect.empty)
  in
  let t_spec : Card.spec =
    {
      (Card.default_spec
         ~title:
           (Printf.sprintf "%s (%d)"
              (Ops_common.say model ~ko:"최근 Gate 결정 이력"
                 ~en:"Recent Gate Decisions")
              (List.length rows_data)))
      with
      focused = Model.pane_focused model 0;
      subtitle = history_status;
    }
  in
  let t_inner = Card.draw ~cache grid ~rect:top_rect ~theme t_spec in
  if not (Rect.is_empty t_inner) then begin
    match hist_err with
    | Some raw_err when rows_data = [] ->
        let err = Ops_common.scrub_secrets_in_text raw_err in
        Ops_common.draw_observed_empty grid ~rect:t_inner ~theme ~lang:model.lang
          (Observed.failed ~reason:err ~retryable:true ~at:Clock.Mono.zero)
          ~empty_msg:(Say.make ~ko:err ~en:err)
    | None when rows_data = [] ->
        Ops_common.draw_observed_empty grid ~rect:t_inner ~theme ~lang:model.lang
          model.work.gate_snapshot
          ~empty_msg:
            (if history_partial then
               Say.make ~ko:"확인된 범위에 Gate 결정이 없습니다"
                 ~en:"No Gate decisions in the observed range"
             else
               Say.make ~ko:"최근 처리된 Gate 결정이 없습니다"
                 ~en:"No recent resolved Gate decisions")
    | Some _ | None ->
        let cols : Table.column list =
          [
            {
              id = "dec";
              header = Say.make ~ko:"결정" ~en:"Decision";
              priority = 0;
              min_width = 8;
              max_width = Some 12;
              weight = 1;
              align = Table.Left;
            };
            {
              id = "keeper";
              header = Say.make ~ko:"키퍼" ~en:"Keeper";
              priority = 0;
              min_width = 10;
              max_width = Some 16;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "tool";
              header = Say.make ~ko:"도구" ~en:"Tool";
              priority = 0;
              min_width = 14;
              max_width = None;
              weight = 4;
              align = Table.Left;
            };
            {
              id = "src";
              header = Say.make ~ko:"출처" ~en:"Source";
              priority = 1;
              min_width = 10;
              max_width = Some 18;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "age";
              header = Say.make ~ko:"시각" ~en:"Age";
              priority = 2;
              min_width = 6;
              max_width = Some 10;
              weight = 1;
              align = Table.Right;
            };
          ]
        in
        let tbl_rows =
          List.map
            (fun (r : Wire_work.gate_resolved_row) ->
              let kind_s =
                Option.value r.decision_kind ~default:r.decision
              in
              let tone =
                match Wire_work.classify_gate_decision r with
                | Wire_work.Gate_approved -> Theme.Status_ok
                | Wire_work.Gate_rejected_or_other _ -> Theme.Status_critical
              in
              let src_s =
                match (r.decision_source, r.actor) with
                | Some s, Some a -> Printf.sprintf "%s (%s)" s a
                | Some s, None -> s
                | None, Some a -> a
                | None, None -> "—"
              in
              {
                Table.id = r.id;
                cells =
                  [
                    ( "dec"
                    , Table.Badge { glyph = None; text = kind_s; tone } );
                    ("keeper", Table.text_cell ("@" ^ r.keeper));
                    ("tool", Table.text_cell r.tool);
                    ( "src"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                        src_s );
                    ( "age"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                        (Ops_common.format_age
                           ~now_unix:model.freshness.last_wall_unix r.ts
                           ~lang:model.lang) );
                  ];
              })
            rows_data
        in
        let sel =
          Int.max 0
            (Int.min (List.length rows_data - 1) model.work.history_selected_index)
        in
        ignore
          (Table.draw grid ~rect:t_inner ~theme ~caps:Ops_common.default_caps
             ~lang:model.lang ~scroll:model.work.history_scroll_offset
             ~selected:sel ~focused:(Model.pane_focused model 0)
             ~col_gap:(Layout.table_col_gap bp) ~columns:cols tbl_rows)
  end;
  if not (Rect.is_empty bot_rect) then begin
    let b_spec : Card.spec =
      {
        (Card.default_spec
           ~title:
             (Printf.sprintf "%s (%d)"
                (Ops_common.say model ~ko:"불확실 늦은 승인 시도 (HITL Recovery)"
                   ~en:"Uncertain Late-Approval Attempts (HITL Recovery)")
                (List.length late_rows)))
        with
        hotkey =
          if Rbac.can_admin model.auth_session then
            Some "/gate ack-uncertain · /gate restore-late"
          else None;
      }
    in
    let b_inner = Card.draw ~cache grid ~rect:bot_rect ~theme b_spec in
    if not (Rect.is_empty b_inner) then begin
      match model.work.late_approval_attempts with
      | Observed.Failed _ as failure ->
          Ops_common.draw_observed_empty grid ~rect:b_inner ~theme
            ~lang:model.lang failure ~empty_msg:Say.Common.no_data
      | Observed.Value _ | Observed.Loading _ | Observed.Absent
      | Observed.Unreported ->
          let card_bg = Color.of_rgb theme.surface_1 in
          let content = Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model b_inner) b_inner in
          List.iteri
            (fun i (a : Wire_work.late_approval_attempt) ->
              if content.y + i < Rect.bottom content then
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x
                     ~y:(content.y + i) ~max_w:content.w
                     ~style:(Typography.primary ~bg:card_bg theme)
                     (Printf.sprintf "@%s · %s · consume=%s · %s" a.keeper_name
                        a.tool_name a.consume_id a.outcome)))
            late_rows
    end
  end

let render_inbox ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let bar_rect, body_rect = Work_store.inbox_subview_rects rect in
    let queue_status = inbox_queue_status model in
    let queue_current = Option.is_none queue_status in
    render_inbox_gate_bar ~model ~rect:bar_rect ~theme ~queue_current grid;
    match model.work.inbox_subview with
    | Work_store.Inbox_rules ->
        render_inbox_rules ~model ~cache ~rect:body_rect ~theme grid
    | Work_store.Inbox_history ->
        render_inbox_history ~model ~cache ~rect:body_rect ~theme grid
    | Work_store.Inbox_queue ->
    if Attention.is_empty model.attention then
      render_inbox_empty ~model ~cache ~rect:body_rect ~theme ~queue_status grid
    else
      let banner_rect, rect = Work_store.inbox_queue_rects body_rect model.work in
      if not (Rect.is_empty banner_rect) then
        Option.iter (draw_inbox_queue_status ~model ~banner_rect ~theme
                       ~show_verifications:false grid) queue_status;
      let filtered_attn =
        Attention.filtered_items ~query:model.work.filter_query model.attention
      in
      let sel_attn =
        Attention.selected_index_in_filtered ~query:model.work.filter_query
          model.attention
      in
      let selected_attn = Option.bind sel_attn (List.nth_opt filtered_attn) in
      let left_rect, right_rect =
        if Option.is_none selected_attn then (rect, Rect.empty)
        else if Model.is_zoomed_active model then
          (Rect.empty, rect)
        else if rect.w >= 96 then
          let ratio =
            Model.effective_split_ratio_for_width ~total_w:rect.w ~base:0.42
              model
          in
          match
            Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ]
          with
          | [ l; r ] -> (l, r)
          | _ -> (rect, Rect.empty)
        else
          match
            Layout.split_v_bp bp rect [ Layout.Ratio 0.38; Layout.Flex 1 ]
          with
          | [ t; b ] -> (t, b)
          | _ -> (rect, Rect.empty)
      in
      let q_spec : Card.spec =
        {
          (Card.default_spec
             ~title:
               (Ops_common.say model ~ko:"긴급도순 대기열" ~en:"Urgency Queue"))
          with
          badge =
            (if queue_current then
               Some
                 {
                   Card.glyph = Some Glyph.Action_required;
                   text = Int.to_string (List.length filtered_attn);
                   tone = Some Theme.Status_attention;
                 }
             else None);
          focused = Model.pane_focused model 0;
        }
      in
      let l_inner = Card.draw ~cache grid ~rect:left_rect ~theme q_spec in
      if not (Rect.is_empty l_inner) then begin
        if filtered_attn = [] then
          Ops_common.draw_observed_empty grid ~rect:l_inner ~theme
            ~lang:model.lang (Observed.known ~observed_at:Clock.Mono.zero ())
            ~empty_msg:
              (Say.make ~ko:"필터와 일치하는 수신함 항목이 없습니다"
                 ~en:"No inbox items match the filter")
        else
          let cols : Table.column list =
            [
              {
                id = "kind";
                header = Say.make ~ko:"유형" ~en:"Type";
                priority = 0;
                min_width = 7;
                max_width = Some 8;
                weight = 1;
                align = Table.Left;
              };
              {
                id = "title";
                header = Say.make ~ko:"내용" ~en:"Item";
                priority = 0;
                min_width = 14;
                max_width = None;
                weight = 4;
                align = Table.Left;
              };
              {
                id = "keeper";
                header = Say.make ~ko:"키퍼" ~en:"Keeper";
                priority = 1;
                min_width = 10;
                max_width = Some 16;
                weight = 2;
                align = Table.Left;
              };
              {
                id = "age";
                header = Say.make ~ko:"경과" ~en:"Age";
                priority = 2;
                min_width = 5;
                max_width = Some 8;
                weight = 1;
                align = Table.Right;
              };
            ]
          in
          let rows =
            List.map
              (fun (e : Attention.entry) ->
                let tag, tok = attention_tag e.kind in
                let inflight =
                  if Attention.is_in_flight ~id:e.id model.attention then " …"
                  else ""
                in
                let age_s =
                  match e.created_at_unix with
                  | Some ts ->
                      Ops_common.format_age
                        ~now_unix:model.freshness.last_wall_unix ts
                        ~lang:model.lang
                  | None -> Glyph.to_utf8 Glyph.Missing_absent
                in
                {
                  Table.id = e.id;
                  cells =
                    [
                      ( "kind"
                      , Table.Badge
                          {
                            glyph = Some Glyph.Action_required;
                            text = tag;
                            tone = tok;
                          } );
                      ("title", Table.text_cell (e.title ^ inflight));
                      ( "keeper"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          (match e.keeper with Some k -> k | None -> "-") );
                      ( "age"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          ~attrs:Attr.italic age_s );
                    ];
                })
              filtered_attn
          in
          ignore
            (Table.draw grid ~rect:l_inner ~theme ~caps:Ops_common.default_caps
               ~lang:model.lang ~scroll:model.attention.triage_scroll_offset
               ?selected:sel_attn ~focused:(Model.pane_focused model 0)
               ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
      end;
      if not (Rect.is_empty right_rect) then
        match selected_attn with
        | None ->
            let p_spec : Card.spec =
              {
                (Card.default_spec
                   ~title:
                     (Ops_common.say model ~ko:"승인 · 응답 인스펙터"
                        ~en:"Triage Inspector"))
                with
                focused = Model.pane_focused model 1;
              }
            in
            let p_inner = Card.draw ~cache grid ~rect:right_rect ~theme p_spec in
            if not (Rect.is_empty p_inner) then
              if not (String.equal (String.trim model.work.filter_query) "") then
                Ops_common.draw_observed_empty grid ~rect:p_inner ~theme
                  ~lang:model.lang
                  (Observed.known ~observed_at:Clock.Mono.zero ())
                  ~empty_msg:
                    (Say.make ~ko:"필터 결과 없음 — [Esc]로 필터 초기화"
                       ~en:"No matching items — press [Esc] to clear filter")
              else
                Ops_common.draw_observed_empty grid ~rect:p_inner ~theme
                  ~lang:model.lang model.work.asks
                  ~empty_msg:
                    (Say.make ~ko:"선택된 항목이 없습니다"
                       ~en:"No item selected")
        | Some entry ->
            let tag, tok = attention_tag entry.kind in
            let p_spec : Card.spec =
              {
                (Card.default_spec
                   ~title:
                     (Ops_common.say model ~ko:"승인 · 응답 인스펙터"
                        ~en:"Triage Inspector"))
                with
                subtitle = entry.keeper;
                badge =
                  Some
                    {
                      Card.glyph = Some Glyph.Action_required;
                      text = tag;
                      tone = Some tok;
                    };
                hotkey =
                  Some
                    (match entry.payload with
                    | Attention.Payload_ask ask ->
                        let instant_single =
                          match ask.questions with
                          | [ q ] -> (
                              match q.mode with
                              | Wire_work.Ask_single -> true
                              | Wire_work.Ask_multi -> false)
                          | [] | _ :: _ :: _ -> false
                        in
                        if instant_single then
                          if Model.detail_pane_focused ~detail_index:1 model then
                            Ops_common.say model
                              ~ko:"[a..d] 선택 · [Enter/Y] 모달 · [N] 건너뛰기 · [^B] 메뉴"
                              ~en:"[a..d] Choose · [Enter/Y] Modal · [N] Skip · [^B] Menu"
                          else
                            Ops_common.say model
                              ~ko:"[Enter/Y] 답변 · [Tab] 선택지[a..d] · [N] 건너뛰기"
                              ~en:"[Enter/Y] Answer · [Tab] Choices[a..d] · [N] Skip"
                        else
                          Ops_common.say model
                            ~ko:"[Enter/Y] 답변 모달 · [N] 건너뛰기"
                            ~en:"[Enter/Y] Answer Modal · [N] Skip"
                    | Attention.Payload_tool_approval _ ->
                        Ops_common.say model
                          ~ko:"[Y] 승인 · [N] 거절"
                          ~en:"[Y] Approve · [N] Deny"
                    | Attention.Payload_gate _ ->
                        Ops_common.say model
                          ~ko:"[Y] 승인 · [N] 거절 (사유)"
                          ~en:"[Y] Approve · [N] Reject"
                    | Attention.Payload_goal_confirmation _ ->
                        Ops_common.say model
                          ~ko:"[Enter/Y] 목표 상세"
                          ~en:"[Enter/Y] Goal Detail");
                focused = Model.detail_pane_focused ~detail_index:1 model;
              }
            in
            let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme p_spec in
            if not (Rect.is_empty r_inner) then begin
              let card_bg = Color.of_rgb theme.surface_1 in
              let pad_x = Ops_common.pad_x_for ~model r_inner in
              let content = Card.pad_inner ~pad_x r_inner in
              let y = ref r_inner.y in
              let bot = Rect.bottom r_inner in
              if r_inner.h >= 7 then begin
                let age_meta =
                  match entry.created_at_unix with
                  | Some ts ->
                      Ops_common.format_age
                        ~now_unix:model.freshness.last_wall_unix ts
                        ~lang:model.lang
                  | None -> tag
                in
                let sub =
                  match entry.keeper with
                  | Some k -> Some (Printf.sprintf "@%s · %s" k entry.summary)
                  | None -> Some entry.summary
                in
                Card.draw_section_band ~pad_x grid
                  ~rect:(Rect.make ~x:r_inner.x ~y:!y ~w:r_inner.w ~h:2)
                  ~theme ~left_title:entry.title ~right_meta:age_meta
                  ?subtitle:sub ();
                y := !y + 2 + (if r_inner.h >= 12 then 1 else 0)
              end;
              match entry.payload with
              | Attention.Payload_tool_approval ta ->
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"도구" ~en:"Tool")
                    ~value:(Printf.sprintf "%s (@%s)" ta.tool ta.keeper)
                    ~val_fg:theme.status_critical ~val_attrs:Attr.bold ();
                  incr y;
                  let remaining = bot - !y in
                  let q_h =
                    if remaining < 2 then 0
                    else Int.min 4 (Int.max 1 (remaining - 4))
                  in
                  if q_h >= 1 then begin
                    let q_rect =
                      Rect.make ~x:content.x ~y:!y ~w:content.w ~h:q_h
                    in
                    ignore
                      (Markdown.draw grid ~rect:q_rect ~theme ~osc8:true
                         ~scroll:model.work.detail_scroll_offset
                         (Ops_common.rewrite_masc_links_for_markdown
                            (Model.tool_approval_markdown ~lang:model.lang ta)));
                    y := !y + q_h
                  end;
                  if !y < bot - 2 then begin
                    Card.draw_hairline ~pad_x:0 ~bg:card_bg
                      ~label:
                        (Ops_common.say model ~ko:"도구 인자 (Json_tree)"
                           ~en:"Tool Arguments (Json_tree)")
                      grid ~rect:content ~y:!y ~theme;
                    incr y;
                    let jt_rect =
                      Rect.make ~x:content.x ~y:!y ~w:content.w
                        ~h:(Int.max 0 (bot - !y - 1))
                    in
                    let json = parse_json_or_wrap ~key:"args" ta.args_preview in
                    let lines =
                      Json_tree.flatten ~max_depth:3 ~redact_secrets:true json
                    in
                    ignore
                      (Json_tree.draw grid ~rect:jt_rect ~theme
                         ~scroll:model.work.detail_scroll_offset lines)
                  end;
                  if bot > r_inner.y then
                    ignore
                      (Ops_common.draw_keycap_bar grid
                         ~rect:
                           (Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w
                              ~h:1)
                         ~theme ~bg:card_bg
                         [
                           ("Y", Ops_common.say model ~ko:"승인" ~en:"Approve");
                           ("N", Ops_common.say model ~ko:"거절" ~en:"Deny");
                         ])
              | Attention.Payload_gate g ->
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"게이트" ~en:"Gate")
                    ~value:(Printf.sprintf "@%s · %s (%s)" g.keeper g.tool_name g.phase)
                    ~val_fg:theme.status_attention ~val_attrs:Attr.bold ();
                  incr y;
                  (match Work_store.retry_meta_for_id ~id:g.id model.work with
                   | Some rm when !y < bot ->
                       let jdg =
                         Option.value rm.summary_judgment ~default:"pending"
                       in
                       let txt =
                         Option.value rm.summary_text ~default:""
                         |> Ops_common.scrub_secrets_in_text
                       in
                       Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                         ~bg:card_bg ~label_w:12
                         ~key:(Ops_common.say model ~ko:"자동판정" ~en:"AutoJudge")
                         ~value:
                           (if String.equal txt "" then jdg
                            else Printf.sprintf "[%s] %s" jdg txt)
                         ();
                       incr y
                   | Some _ | None -> ());
                  let raw_in =
                    match g.input_preview with Some s -> s | None -> "{}"
                  in
                  let jt_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w
                      ~h:(Int.max 0 (bot - !y - 1))
                  in
                  let lines =
                    Json_tree.flatten ~max_depth:3 ~redact_secrets:true
                      (parse_json_or_wrap ~key:"input" raw_in)
                  in
                  ignore
                    (Json_tree.draw grid ~rect:jt_rect ~theme
                       ~scroll:model.work.detail_scroll_offset lines);
                  if bot > r_inner.y then
                    ignore
                      (Ops_common.draw_keycap_bar grid
                         ~rect:
                           (Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w
                              ~h:1)
                         ~theme ~bg:card_bg
                         [
                           ("Y", Ops_common.say model ~ko:"승인" ~en:"Approve");
                           ("N", Ops_common.say model ~ko:"거절" ~en:"Reject");
                           ( "/gate"
                           , Ops_common.say model
                               ~ko:"approve-always / retry"
                               ~en:"approve-always / retry" );
                         ])
              | Attention.Payload_ask ask ->
                  let q_total = List.length ask.questions in
                  let ctx_md =
                    match ask.context with
                    | Some c when not (String.equal (String.trim c) "") ->
                        c ^ "\n\n"
                    | Some _ | None -> ""
                  in
                  let q_opt =
                    match ask.questions with q :: _ -> Some q | [] -> None
                  in
                  if !y < bot then begin
                    let badges =
                      match q_opt with
                      | None -> []
                      | Some q ->
                          let mode_b =
                            match q.mode with
                            | Wire_work.Ask_multi ->
                                [ Ops_common.say model ~ko:"[다중 선택]" ~en:"[Multi-select]" ]
                            | Wire_work.Ask_single -> []
                          in
                          let free_b =
                            if q.allow_free_text then
                              [ Ops_common.say model ~ko:"[직접 입력 가능]" ~en:"[Free-text]" ]
                            else []
                          in
                          mode_b @ free_b
                    in
                    let meta_line =
                      let base_q =
                        Ops_common.say model
                          ~ko:(Printf.sprintf "질문 1/%d · @%s" (Int.max 1 q_total) ask.keeper)
                          ~en:(Printf.sprintf "Question 1/%d · @%s" (Int.max 1 q_total) ask.keeper)
                      in
                      if badges = [] then base_q
                      else base_q ^ "  " ^ String.concat " " badges
                    in
                    ignore
                      (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                         ~max_w:content.w
                         ~style:(Typography.accent ~bg:card_bg ~bold:true theme)
                         meta_line);
                    incr y
                  end;
                  let prompt_md =
                    match q_opt with
                    | Some q ->
                        Printf.sprintf "%s**%s**\n\n%s" ctx_md q.header
                          (Ops_common.rewrite_masc_links_for_markdown q.prompt)
                    | None -> ctx_md
                  in
                  let keycap_h = if bot > r_inner.y then 1 else 0 in
                  let content_bot = Int.max !y (bot - keycap_h) in
                  let choices_h =
                    match q_opt with
                    | Some q ->
                        let desired = List.length q.choices + 2 in
                        Int.min (Int.max 3 ((content_bot - !y) / 2)) desired
                    | None -> 0
                  in
                  let avail_h = Int.max 0 (content_bot - !y) in
                  let md_h =
                    if avail_h = 0 then 0
                    else Int.min avail_h (Int.max 1 (avail_h - choices_h))
                  in
                  if md_h > 0 then begin
                    let md_rect =
                      Rect.make ~x:content.x ~y:!y ~w:content.w ~h:md_h
                    in
                    ignore
                      (Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                         ~scroll:model.work.detail_scroll_offset prompt_md);
                    y := !y + md_h
                  end;
                  (match q_opt with
                  | None -> ()
                  | Some q ->
                      let instant_single =
                        Int.equal q_total 1
                        &&
                        match q.mode with
                        | Wire_work.Ask_single -> true
                        | Wire_work.Ask_multi -> false
                      in
                      if !y < content_bot then begin
                        let lbl =
                          if instant_single then
                            Ops_common.say model
                              ~ko:"선택지 (a..d 즉시 응답 · Enter/Y 모달)"
                              ~en:"Choices (a..d instant · Enter/Y modal)"
                          else
                            Ops_common.say model
                              ~ko:"선택지 (Enter/Y 질문 답변 모달에서 응답)"
                              ~en:"Choices (press Enter/Y to answer in modal)"
                        in
                        Card.draw_hairline ~pad_x:0 ~bg:card_bg ~label:lbl
                          grid ~rect:content ~y:!y ~theme;
                        incr y
                      end;
                      let total_choices = List.length q.choices in
                      let rows_left = Int.max 0 (content_bot - !y) in
                      let multi_q_h =
                        if q_total > 1 && rows_left >= 2 then 1 else 0
                      in
                      let choice_rows_budget =
                        Int.max 0 (rows_left - multi_q_h)
                      in
                      let max_show, more_count =
                        if total_choices <= choice_rows_budget then
                          (total_choices, 0)
                        else if choice_rows_budget >= 2 then
                          ( choice_rows_budget - 1
                          , total_choices - (choice_rows_budget - 1) )
                        else
                          ( choice_rows_budget
                          , total_choices - choice_rows_budget )
                      in
                      List.iteri
                        (fun idx (ch : Wire_work.ask_choice) ->
                          if idx < max_show && !y < content_bot then begin
                            let marker =
                              match q.mode with
                              | Wire_work.Ask_single -> "○"
                              | Wire_work.Ask_multi -> "[ ]"
                            in
                            let key_prefix =
                              if instant_single && idx < 4 then
                                Printf.sprintf "%s [%c] " marker
                                  (Char.chr (Char.code 'a' + idx))
                              else Printf.sprintf "%s " marker
                            in
                            let main_txt = key_prefix ^ ch.label in
                            let start_x = content.x + 1 in
                            let max_w = Int.max 0 (content.w - 1) in
                            let adv =
                              Ops_common.put_line ~clip:content grid ~x:start_x
                                ~y:!y ~max_w
                                ~style:(Typography.primary ~bg:card_bg theme)
                                main_txt
                            in
                            (match ch.description with
                            | Some d when max_w - adv >= 6 ->
                                ignore
                                  (Ops_common.put_line ~clip:content grid
                                     ~x:(start_x + adv) ~y:!y
                                     ~max_w:(max_w - adv)
                                     ~style:(Typography.whisper ~bg:card_bg theme)
                                     (" — " ^ d))
                            | Some _ | None -> ());
                            incr y
                          end)
                        q.choices;
                      if more_count > 0 && !y < content_bot then begin
                        ignore
                          (Ops_common.put_line ~clip:content grid
                             ~x:(content.x + 1) ~y:!y
                             ~max_w:(Int.max 0 (content.w - 1))
                             ~style:(Typography.whisper ~bg:card_bg theme)
                             (Ops_common.say model
                                ~ko:(Printf.sprintf "+%d개 선택지 더 있음 (Enter/Y 모달에서 전체 보기)" more_count)
                                ~en:(Printf.sprintf "+%d more choice(s) (open Enter/Y modal to view all)" more_count)));
                        incr y
                      end;
                      if q_total > 1 && !y < content_bot then begin
                        ignore
                          (Ops_common.put_line ~clip:content grid
                             ~x:(content.x + 1) ~y:!y
                             ~max_w:(Int.max 0 (content.w - 1))
                             ~style:(Typography.status ~bg:card_bg theme Theme.Status_attention)
                             (Ops_common.say model
                                ~ko:(Printf.sprintf "총 %d개 질문 — Enter/Y 모달에서 순서대로 답변하세요" q_total)
                                ~en:(Printf.sprintf "%d questions total — open Enter/Y modal to answer all" q_total)));
                        incr y
                      end);
                  if keycap_h = 1 then
                    ignore
                      (Ops_common.draw_keycap_bar grid
                         ~rect:
                           (Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w
                              ~h:1)
                         ~theme ~bg:card_bg
                         [
                           ( "Enter/Y"
                           , Ops_common.say model ~ko:"질문 답변 열기"
                               ~en:"Open Ask Modal" );
                           ("N", Ops_common.say model ~ko:"건너뛰기" ~en:"Skip");
                           ( "C"
                           , Ops_common.say model ~ko:"키퍼 채팅"
                               ~en:"Keeper Chat" );
                         ])
              | Attention.Payload_goal_confirmation g ->
                  let step_h =
                    Work_views.draw_goal_pipeline_stepper grid
                      ~rect:
                        (Rect.make ~x:content.x ~y:!y ~w:content.w
                           ~h:(Int.min 2 (Int.max 0 (bot - !y))))
                      ~theme ~model g.phase
                  in
                  y := !y + step_h;
                  let md_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w
                      ~h:(Int.max 0 (bot - !y - 1))
                  in
                  ignore
                    (Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                       ~scroll:model.work.detail_scroll_offset
                       (Ops_common.rewrite_masc_links_for_markdown
                          (g.measure ^ "\n\n" ^ g.procedure)));
                  if bot > r_inner.y then
                    ignore
                      (Ops_common.draw_keycap_bar grid
                         ~rect:
                           (Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w
                              ~h:1)
                         ~theme ~bg:card_bg
                         [
                           ( "Enter"
                           , Ops_common.say model
                               ~ko:"목표 상세에서 증명 확인 후 완료 확정"
                               ~en:"Review proof in Goal Detail to confirm" );
                         ])
            end
