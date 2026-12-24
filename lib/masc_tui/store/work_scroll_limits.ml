open Masc_tui_core
open Masc_tui_protocol

let work_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let zoomed = Model.is_zoomed_active m in
  match m.work.active_tab with
  | Nav.Work_pipeline -> (
      match Work_store.selected_goal m.work with
      | None -> 0
      | Some g ->
          let right_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.46 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              let goals_n = List.length (Work_store.filtered_goals m.work) in
              let top_h =
                min
                  (max 5 (br.h / 2))
                  (Masc_tui_ui.Layout.adaptive_list_height ~items:goals_n
                     ~overhead:4 ~min_h:5 ~max_h:10 ())
              in
              match
                Masc_tui_ui.Layout.split_v_bp bp br
                  [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let right_rect =
            if (zoomed || not (Pane_layout.work_pipeline_has_linked_card m))
               && not (Rect.is_empty right_rect) then
              let notices = Work_store.verification_notice_rows
                ~max_rows:(Int.min 3 (Int.max 1 (right_rect.h - 3))) m.work in
              { right_rect with y = right_rect.y + notices; h = right_rect.h - notices }
            else right_rect
          in
          let r_inner = Surface_frame.ui_card_inner right_rect in
          let content = Detail_text.ops_pad_content ~bp r_inner in
          if Rect.is_empty content then 0
          else
            let y = ref r_inner.y in
            let bottom = Rect.bottom r_inner in
            if r_inner.h >= 8 then
              y := !y + 2 + if r_inner.h >= 16 then 1 else 0
            else if !y < bottom then incr y;
            let action_h =
              if bottom - !y >= 4 then 2
              else if bottom - !y >= 2 then 1
              else 0
            in
            let body_bot = bottom - action_h in
            if !y < body_bot then begin
              let step_avail = body_bot - !y in
              let step_used =
                match g.phase with
                | Wire_goals.Paused _ | Wire_goals.Blocked _
                  when min 2 step_avail >= 2 ->
                    2
                | Wire_goals.Executing
                | Wire_goals.Verifying
                | Wire_goals.Awaiting_confirmation
                | Wire_goals.Paused _
                | Wire_goals.Blocked _
                | Wire_goals.Completed
                | Wire_goals.Dropped ->
                    1
              in
              y := !y + step_used + if step_avail >= 12 then 1 else 0
            end;
            let linked = Work_store.goal_linked_tasks ~goal_id:g.id m.work in
            if body_bot - !y >= 5
               && Option.is_some (Work_store.linked_task_completion m.work linked)
            then y := !y + 2;
            (match g.last_review_note with
            | Some note
              when !y < body_bot && not (String.equal (String.trim note) "") ->
                incr y
            | Some _ | None -> ());
            let all_tasks = Work_store.tasks m.work in
            let unlinked_n = Work_store.unlinked_task_count m.work in
            let unattrib_n =
              match Observed.to_option m.work.candle_ledger with
              | Some l -> l.diagnostics.unattributed_count
              | None -> 0
            in
            if
              (zoomed || not (Pane_layout.work_pipeline_has_linked_card m))
              && (unlinked_n > 0 || unattrib_n > 0)
              && !y < body_bot
            then incr y;
            let rem_h = max 0 (body_bot - !y) in
            let linked_ids =
              List.filter_map
                (fun (tk : Wire_tasks.task) ->
                  match tk.goal_link with
                  | Wire_tasks.Linked gid when String.equal gid g.id -> Some tk.id
                  | Wire_tasks.Linked _ | Wire_tasks.Unlinked -> None)
                all_tasks
            in
            let related_verifs =
              List.filter
                (fun (v : Wire_verification.verification_request) ->
                  List.exists (String.equal v.task_id) linked_ids)
                (Work_store.verifications_list m.work)
            in
            let rejected_verif =
              List.find_opt
                (fun (v : Wire_verification.verification_request) ->
                  match v.review_observation with
                  | Some obs -> (
                      match obs.state with
                      | Wire_verification.Review_rejected | Wire_verification.Review_failed ->
                          true
                      | Wire_verification.Review_unobserved
                      | Wire_verification.Review_running
                      | Wire_verification.Review_approved
                      | Wire_verification.Review_unavailable
                      | Wire_verification.Review_not_reviewed
                      | Wire_verification.Review_commit_failed
                      | Wire_verification.Review_execution_pending
                      | Wire_verification.Review_execution_repair_required
                      | Wire_verification.Review_cancelled
                      | Wire_verification.Review_superseded ->
                          false)
                  | None -> false)
                related_verifs
            in
            let diff_h =
              match rejected_verif with
              | Some _ when rem_h >= 10 -> min 6 (rem_h / 3)
              | Some _ | None -> 0
            in
            let ev_h =
              match rejected_verif, related_verifs with
              | None, _ :: _ when rem_h >= 9 -> min 4 (rem_h / 3)
              | _ -> 0
            in
            let md_avail = max 0 (rem_h - diff_h - ev_h) in
            let md_max =
              if md_avail >= 3 then begin
                incr y;
                let md_h = max 0 (md_avail - 1) in
                let md_src =
                  Printf.sprintf "**%s:** %s\n\n**%s:** %s"
                    (Say.resolve m.lang
                       (Say.make ~ko:"성공 조건" ~en:"Success Measure"))
                    (Chat_tool_output.rewrite_masc_links_for_markdown g.measure)
                    (Say.resolve m.lang
                       (Say.make ~ko:"측정 절차" ~en:"Procedure"))
                    (Chat_tool_output.rewrite_masc_links_for_markdown g.procedure)
                in
                y := !y + md_h;
                Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:md_h md_src
              end
              else if md_avail >= 1 then begin
                let md_src =
                  Chat_tool_output.rewrite_masc_links_for_markdown
                    (g.measure ^ " · " ^ g.procedure)
                in
                y := !y + md_avail;
                Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:md_avail
                  md_src
              end
              else 0
            in
            let diff_max =
              match rejected_verif with
              | Some rv when diff_h >= 2 && !y < body_bot ->
                  incr y;
                  let drect_h = max 0 (min (diff_h - 1) (body_bot - !y)) in
                  if drect_h <= 0 then 0
                  else
                    max 0 (Work_dive_content.rejection_diff_row_count ~lang:m.lang rv - drect_h)
              | Some _ | None -> 0
            in
            max md_max diff_max)
  | Nav.Work_inbox -> (
      match m.work.inbox_subview with
      | Work_store.Inbox_history -> 0
      | Work_store.Inbox_rules ->
          let _, sub_br = Work_store.inbox_subview_rects br in
          let right_rect =
            if zoomed then sub_br
            else if sub_br.w >= 96 then
              let ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:sub_br.w
                  ~base:0.56 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp sub_br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match
                Masc_tui_ui.Layout.split_v_bp bp sub_br
                  [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let r_inner = Surface_frame.ui_card_inner right_rect in
          if Rect.is_empty r_inner then 0
          else
            let rule_rows =
              if Option.is_some (Work_store.selected_gate_rule m.work) then 6
              else 0
            in
            let mode_rows =
              if Option.is_some (Work_store.hitl_status m.work) then 2 else 0
            in
            let ov_rows =
              if Option.is_some (Observed.to_option m.work.tool_approval_modes)
              then 1
              else 0
            in
            let total_rows = rule_rows + 1 + mode_rows + ov_rows in
            max 0 (total_rows - r_inner.h)
      | Work_store.Inbox_queue -> (
          match
            Attention.current_filtered_item ~query:m.work.filter_query m.attention
          with
      | None ->
          let audit_row_count =
            if m.work.recent_decisions_24h <> [] then
              List.length m.work.recent_decisions_24h
            else
              match Observed.to_option m.work.gate_snapshot with
              | Some gs -> List.length gs.recent_resolved
              | None -> 0
          in
          if Attention.is_empty m.attention && audit_row_count > 0 then
            let hero_h = if br.h >= 12 then 4 else 3 in
            let split_rect =
              Rect.make ~x:br.x ~y:(br.y + hero_h) ~w:br.w
                ~h:(max 0 (br.h - hero_h))
            in
            let left_rect =
              if split_rect.w >= 96 then
                let ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:split_rect.w
                    ~base:0.56 m
                in
                match
                  Masc_tui_ui.Layout.split_h_bp bp split_rect
                    [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ l; _ ] -> l
                | _ -> split_rect
              else
                match
                  Masc_tui_ui.Layout.split_v_bp bp split_rect
                    [ Masc_tui_ui.Layout.Ratio 0.55; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ t; _ ] -> t
                | _ -> split_rect
            in
            let a_inner = Surface_frame.ui_card_inner left_rect in
            let vis_rows = max 1 (a_inner.h - 2) in
            max 0 (audit_row_count - vis_rows)
          else 0
      | Some entry -> (
          let _, br = Work_store.inbox_subview_rects br in
          let _, br = Work_store.inbox_queue_rects br m.work in
          let right_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match
                Masc_tui_ui.Layout.split_v_bp bp br
                  [ Masc_tui_ui.Layout.Ratio 0.38; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let r_inner = Surface_frame.ui_card_inner right_rect in
          let pad_x = Masc_tui_ui.Layout.card_pad_x_for_width bp r_inner.w in
          let content_full = Masc_tui_ui.Card.pad_inner ~pad_x r_inner in
          if Rect.is_empty content_full then 0
          else
            let band_h =
              if r_inner.h >= 7 then 2 + if r_inner.h >= 12 then 1 else 0 else 0
            in
            let avail_h = max 0 (r_inner.h - band_h) in
            let w = content_full.w in
            match entry.payload with
            | Attention.Payload_tool_approval ta ->
                let rem = max 0 (avail_h - 1) in
                let q_h = if rem < 2 then 0 else min 4 (max 1 (rem - 4)) in
                let q_max =
                  if q_h >= 1 then
                    Detail_text.markdown_max_scroll ~theme ~width:w ~height:q_h
                      (Chat_tool_output.rewrite_masc_links_for_markdown
                         (Model.tool_approval_markdown ~lang:m.lang ta))
                  else 0
                in
                let after_q = max 0 (rem - q_h) in
                let jt_max =
                  if after_q > 2 then
                    let jt_h = max 0 (after_q - 2) in
                    let json =
                      Detail_text.parse_json_or_wrap_store ~key:"args" ta.args_preview
                    in
                    let lines =
                      Masc_tui_ui.Json_tree.flatten ~max_depth:3
                        ~redact_secrets:true json
                    in
                    if jt_h <= 0 then 0 else max 0 (List.length lines - jt_h)
                  else 0
                in
                max q_max jt_max
            | Attention.Payload_gate g ->
                let meta_rows =
                  if Option.is_some (Work_store.retry_meta_for_id ~id:g.id m.work)
                  then 1 else 0
                in
                let jt_h = max 0 (avail_h - 2 - meta_rows) in
                if jt_h <= 0 then 0
                else
                  let raw_in = Option.value g.input_preview ~default:"{}" in
                  let lines =
                    Masc_tui_ui.Json_tree.flatten ~max_depth:3
                      ~redact_secrets:true
                      (Detail_text.parse_json_or_wrap_store ~key:"input" raw_in)
                  in
                  max 0 (List.length lines - jt_h)
            | Attention.Payload_ask ask ->
                let ctx_md =
                  match ask.context with
                  | Some c when not (String.equal (String.trim c) "") ->
                      c ^ "\n\n"
                  | Some _ | None -> ""
                in
                let q_opt =
                  match ask.questions with q :: _ -> Some q | [] -> None
                in
                let prompt_md =
                  match q_opt with
                  | Some q ->
                      Printf.sprintf "%s**%s**\n\n%s" ctx_md q.header
                        (Chat_tool_output.rewrite_masc_links_for_markdown
                           q.prompt)
                  | None -> ctx_md
                in
                let after_meta = max 0 (avail_h - 1) in
                let keycap_h = if avail_h > 0 then 1 else 0 in
                let content_h = max 0 (after_meta - keycap_h) in
                let choices_h =
                  match q_opt with
                  | Some q ->
                      let desired = List.length q.choices + 2 in
                      min (max 3 (content_h / 2)) desired
                  | None -> 0
                in
                let md_h =
                  if content_h = 0 then 0
                  else min content_h (max 1 (content_h - choices_h))
                in
                Detail_text.markdown_max_scroll ~theme ~width:w ~height:md_h prompt_md
            | Attention.Payload_goal_confirmation g ->
                let md_h = max 0 (avail_h - 2) in
                if md_h <= 0 then 0
                else
                  Detail_text.markdown_max_scroll ~theme ~width:w ~height:md_h
                    (Chat_tool_output.rewrite_masc_links_for_markdown
                       (g.measure ^ "\n\n" ^ g.procedure)))))
  | Nav.Work_harness ->
      let _, right_rect =
        if zoomed then (Rect.empty, br)
        else
          let left_ratio =
            Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.48 m
          in
          Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
            ~left_ratio ~top_ratio:0.48 bp br
      in
      let content = Surface_frame.ui_card_inner right_rect |> Detail_text.ops_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let total =
          List.length (Work_detail_lines.harness_verdict_detail_lines ~width:content.w m)
        in
        max 0 (total - max 1 content.h)
  | Nav.Work_tasks -> (
      match Work_store.selected_task m.work with
      | None -> 0
      | Some tk -> (
          match tk.description with
          | None -> 0
          | Some desc ->
              let body_r =
                match
                  Masc_tui_ui.Layout.split_v br
                    [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; b ] -> b
                | _ -> br
              in
              let detail_rect =
                if zoomed then body_r
                else if body_r.w >= 96 then
                  let ratio =
                    Sidebar_layout.effective_split_ratio_for_width ~total_w:body_r.w
                      ~base:0.54 m
                  in
                  match
                    Masc_tui_ui.Layout.split_h_bp bp body_r
                      [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; r ] -> r
                  | _ -> Rect.empty
                else
                  match
                    Masc_tui_ui.Layout.split_v_bp bp body_r
                      [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; b ] -> b
                  | _ -> Rect.empty
              in
              let d_inner = Surface_frame.ui_card_inner detail_rect in
              let content = Detail_text.ops_pad_content ~bp d_inner in
              if Rect.is_empty content then 0
              else
                let band_rows =
                  if d_inner.h >= 7 then
                    2 + if d_inner.h >= 12 then 1 else 0
                  else 0
                in
                let status_extra =
                  match tk.status with
                  | Wire_tasks.AwaitingVerification _ | Wire_tasks.Done _ -> 1
                  | Wire_tasks.Todo
                  | Wire_tasks.Claimed _
                  | Wire_tasks.InProgress _
                  | Wire_tasks.Cancelled _ ->
                      0
                in
                let has_evidence_row =
                  List.exists
                    (fun (v : Wire_verification.verification_request) ->
                      String.equal v.task_id tk.id)
                    (Work_store.verifications_list m.work)
                  || Work_store.verification_read_notices m.work <> []
                in
                let meta_rows =
                  band_rows + 2 + status_extra
                  + if has_evidence_row then 1 else 0
                in
                let rem = max 0 (content.h - meta_rows) in
                let hairline = if rem >= 3 then 1 else 0 in
                let md_h = max 0 (rem - hairline) in
                if md_h <= 0 then 0
                else
                  let theme = Theme.of_preset m.theme_preset in
                  Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:md_h
                    (Chat_tool_output.rewrite_masc_links_for_markdown desc)))
  | Nav.Work_schedules -> (
      match Work_store.schedule_detail_row ~history:zoomed m.work with
      | None -> 0
      | Some row ->
          let detail_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio = Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.60 m in
              match Masc_tui_ui.Layout.split_h_bp bp br
                      [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ] with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match Masc_tui_ui.Layout.split_v_bp bp br
                      [ Masc_tui_ui.Layout.Ratio 0.58; Masc_tui_ui.Layout.Flex 1 ] with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let content = Detail_text.ops_pad_content ~bp (Surface_frame.ui_card_inner detail_rect) in
          if Rect.is_empty content then 0
          else
            let lines =
              Schedule_view_model.lines ~lang:m.lang ~tz_offset_sec:m.tz_offset_sec
                ~width:content.w ~show_history:zoomed row m.work
            in
            max 0 (List.length lines - content.h))
  | Nav.Work_candle_scorecard -> (
      match Observed.to_option m.work.candle_ledger with
      | None -> 0
      | Some ledger ->
          let kpi_h = if br.h >= 22 then 5 else 0 in
          let main_r =
            Rect.make ~x:br.x ~y:(br.y + kpi_h) ~w:br.w
              ~h:(max 0 (br.h - kpi_h))
          in
          let left_r =
            if main_r.w >= 96 then
              let ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:main_r.w
                  ~base:0.56 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp main_r
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ l; _ ] -> l
              | _ -> main_r
            else main_r
          in
          let ev_rect =
            match
              Masc_tui_ui.Layout.split_v_bp bp left_r
                [ Masc_tui_ui.Layout.Ratio 0.54; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> Rect.empty
          in
          let e_inner = Surface_frame.ui_card_inner ev_rect in
          let table_rows = max 1 (e_inner.h - 2) in
          max 0 (List.length ledger.recent_events - table_rows))

let task_dive_scroll_bounds (m : Model.t) (tk : Wire_tasks.task) : int * int =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let main_card_rect, _ =
    Detail_text.split_dive_with_json_store ~bp ~model:m ~show_raw_json:m.infra.show_raw_json br
  in
  let inner = Surface_frame.ui_card_inner main_card_rect in
  if Rect.is_empty inner then (0, 0)
  else
    let content = Detail_text.ops_pad_content ~bp inner in
    let y = ref inner.y in
    let bot = Rect.bottom inner in
    if inner.h >= 8 then begin
      let has_who =
        match tk.status with
        | Wire_tasks.Todo -> false
        | Wire_tasks.Claimed _
        | Wire_tasks.InProgress _
        | Wire_tasks.AwaitingVerification _
        | Wire_tasks.Done _
        | Wire_tasks.Cancelled _ ->
            true
      in
      let band_h = if has_who then 2 else 1 in
      y := !y + band_h + if inner.h >= 14 then 1 else 0
    end;
    let action_h = if bot - !y >= 6 then 1 else 0 in
    let body_bot = bot - action_h in
    (* stepper + assignee + started_at + goal_link = 4 rows *)
    y := min body_bot (!y + 4);
    let v_opt = Work_store.verification_for_task ~task:tk m.work in
    let rest_h = max 0 (body_bot - !y) in
    let empty_v_notice_h =
      match v_opt with
      | Some _ -> 0
      | None ->
          Work_store.verification_notice_rows ~max_rows:(Int.min 2 rest_h) m.work
    in
    let desc_h =
      if rest_h <= 0 then 0
      else
        match tk.description, v_opt with
        | Some _, Some _ -> min rest_h (max 1 (rest_h / 2))
        | Some _, None -> max 0 (rest_h - empty_v_notice_h)
        | None, _ -> 0
    in
    let md_max =
      match tk.description with
      | Some d when desc_h > 0 ->
          let hdr = if desc_h >= 3 then 1 else 0 in
          y := !y + hdr;
          let actual_h = max 0 (min (desc_h - hdr) (body_bot - !y)) in
          y := !y + actual_h;
          Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:actual_h
            (Chat_tool_output.rewrite_masc_links_for_markdown d)
      | Some _ | None -> 0
    in
    let verif_max =
      match v_opt with
      | Some v when !y < body_bot ->
          y := !y + Work_store.verification_notice_rows
            ~max_rows:(Int.min 2 (body_bot - !y - 1)) m.work;
          incr y;
          let vr =
            Rect.make ~x:content.x ~y:!y ~w:content.w ~h:(max 0 (body_bot - !y))
          in
          let chk_r, diff_r =
            match
              Masc_tui_ui.Layout.split_v ~gap:0 vr
                [
                  Masc_tui_ui.Layout.Ratio 0.45;
                  Masc_tui_ui.Layout.Flex 1;
                ]
            with
            | [ a; b ] -> (a, b)
            | _ -> (vr, Rect.empty)
          in
          let cm =
            if Rect.is_empty chk_r then 0
            else max 0 (Work_dive_content.evidence_checklist_row_count v - max 1 chk_r.h)
          in
          let dm =
            if Rect.is_empty diff_r then 0
            else max 0 (Work_dive_content.rejection_diff_row_count ~lang:m.lang v - diff_r.h)
          in
          max cm dm
      | Some _ | None -> 0
    in
    (md_max, verif_max)

let hidden_verif_toast_msg (m : Model.t) =
  let unavailable =
    Say.make ~ko:"검증 목록을 읽을 수 없습니다" ~en:"Verifications unavailable"
  in
  let no_rows = Work_store.filtered_verifications m.work = [] in
  match m.work.verification_failure, m.work.verifications with
  | Some _, _ | None, Observed.Failed _ -> unavailable
  | None, Observed.Loading _ ->
      Say.make ~ko:"검증 목록을 불러오는 중입니다" ~en:"Loading verifications"
  | None, Observed.Unreported ->
      Say.make ~ko:"아직 검증 목록을 읽지 않았습니다" ~en:"Verifications not yet observed"
  | None, Observed.Absent -> Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows"
  | None, (Observed.Value { data = { coverage; _ }; _ } as obs) ->
      let stale = Observed.is_stale obs in
      (match coverage.backlog_issue with
      | Some (Backlog_recovered _) ->
          Say.make ~ko:"복구한 검증 기록입니다 · 읽기 전용" ~en:"Recovered verification records · read-only"
      | Some (Backlog_unreadable _) -> unavailable
      | None ->
          if not no_rows then
            Say.make ~ko:"검증 목록을 보려면 창 높이를 늘려주세요"
              ~en:"Increase terminal height to view verifications"
          else if stale then
            Say.make ~ko:"마지막으로 읽은 검증 목록에 표시할 항목이 없습니다"
              ~en:"No rows in the last verification read"
          else if coverage.truncated
                  || Option.exists (fun count -> count > 0) coverage.awaiting_unresolved_total
                  || Option.exists (fun count -> count > 0) coverage.unreadable_total then
            Say.make ~ko:"검증 목록 일부를 확인하지 못했습니다" ~en:"Verification coverage is incomplete"
          else Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows")

let goal_dive_measure_max_scroll ~goal_id (m : Model.t) =
  match
    List.find_opt
      (fun (g : Wire_goals.goal) -> String.equal g.id goal_id)
      (Work_store.goals m.work)
  with
  | None -> 0
  | Some g ->
      let bp = Surface_frame.ui_bp m in
      let br = Surface_frame.ui_body_rect m in
      let theme = Theme.of_preset m.theme_preset in
      let main_card_rect, _ =
        Detail_text.split_dive_with_json_store ~bp ~model:m
          ~show_raw_json:m.infra.show_raw_json br
      in
      let inner = Surface_frame.ui_card_inner main_card_rect in
      if Rect.is_empty inner then 0
      else
        let y = ref inner.y in
        let bot = Rect.bottom inner in
        if inner.h >= 8 then begin
          let has_sub =
            match g.last_review_note with
            | Some n when not (String.equal (String.trim n) "") -> true
            | Some _ | None -> Option.is_some g.criterion_revision
          in
          let band_h = if has_sub then 2 else 1 in
          y := !y + band_h + if inner.h >= 14 then 1 else 0
        end;
        let content = Detail_text.ops_pad_content ~bp inner in
        let action_h = if bot - !y >= 6 then 1 else 0 in
        let body_bot = bot - action_h in
        if !y < body_bot then begin
          let step_h =
            match g.phase with
            | Wire_goals.Paused _ | Wire_goals.Blocked _
              when min 2 (body_bot - !y) >= 2 ->
                2
            | Wire_goals.Executing
            | Wire_goals.Verifying
            | Wire_goals.Awaiting_confirmation
            | Wire_goals.Paused _
            | Wire_goals.Blocked _
            | Wire_goals.Completed
            | Wire_goals.Dropped ->
                1
          in
          y := !y + step_h
        end;
        let rem_h = max 0 (body_bot - !y) in
        let md_h =
          if rem_h <= 0 then 0
          else
            min 7
              (min rem_h (if rem_h >= 2 then max 2 (rem_h / 3) else rem_h))
        in
        if md_h <= 0 || content.w <= 0 then 0
        else
          let md_src =
            Printf.sprintf "**%s:** %s\n\n**%s:** %s"
              (Say.resolve m.lang (Say.make ~ko:"성공 조건" ~en:"Measure"))
              (Chat_tool_output.rewrite_masc_links_for_markdown g.measure)
              (Say.resolve m.lang (Say.make ~ko:"측정 절차" ~en:"Procedure"))
              (Chat_tool_output.rewrite_masc_links_for_markdown g.procedure)
          in
          Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:md_h md_src

let scroll_goal_dive_measure ~delta ~goal_id (m : Model.t) =
  let max_scroll = goal_dive_measure_max_scroll ~goal_id m in
  let detail_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (m.work.detail_scroll_offset + delta)
  in
  { m with work = { m.work with detail_scroll_offset } }
