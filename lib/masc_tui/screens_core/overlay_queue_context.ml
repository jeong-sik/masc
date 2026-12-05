open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- Overlay 4: Ctrl+T Keeper Queue, Context & Schedules Drawer ---------- *)

(* ---------- Ctrl+T Context tab ---------- *)

(* The gauge reads the roster's context projection: a measured fill, the
   server's estimate (flagged so the title can say so), or no fill. The hint
   carries the measured tokens and window, or the server's reason when there
   is no measured fill. *)
let context_gauge_reading (k : Wire_fleet.keeper_summary) =
  match k.context with
  | Observed.Value { data; observed_at = _; freshness = _; reading = _ } ->
      let used, estimated =
        match Fleet_store.context_display data with
        | Fleet_store.Context_fill { ratio; estimated } ->
            (Observed.map (fun _ -> ratio *. 100.0) k.context, estimated)
        | Fleet_store.Context_tokens_only _ | Fleet_store.Context_unavailable _
          ->
            (Observed.absent, false)
      in
      let hint =
        match data with
        | Wire_fleet.Context_measured { tokens; window; absolute_turn; _ } -> (
            let tok =
              Format_val.format_value Format_val.Count (Float.of_int tokens)
            in
            let turn =
              match absolute_turn with
              | Some n -> Printf.sprintf " · #%d" n
              | None -> ""
            in
            match window with
            | Some w ->
                Say.literal
                  (Printf.sprintf "%s / %s tok%s" tok
                     (Format_val.format_value Format_val.Count (Float.of_int w))
                     turn)
            | None ->
                Say.make
                  ~ko:(Printf.sprintf "%s tok · 창 크기 미보고%s" tok turn)
                  ~en:(Printf.sprintf "%s tok · window unreported%s" tok turn))
        | Wire_fleet.Context_not_measured { reason; _ } ->
            Fleet_store.context_unavailable_label reason
      in
      (used, Some hint, estimated)
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      (* No answer: the gauge's slot carries the roster slot's state, and
         [bind] never calls the function. *)
      (Observed.bind k.context (fun _ -> Observed.absent), None, false)

(* One sample per turn record, oldest first. A turn the server would not
   count as a measured request stays blank instead of reading as zero. *)
let context_history_samples (fills : float option list) =
  Array.of_list
    (List.map
       (function
         | Some r when r > 0.0 -> Chart.Series.Value (r *. 100.0)
         | Some _ -> Chart.Series.Zero
         | None -> Chart.Series.Absent)
       fills)

let context_pct r = Printf.sprintf "%.0f%%" (r *. 100.0)

let render_queue_context_drawer grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~active_tab =
  let w = Int.min (Int.max 0 (rect.w - 2)) (Int.max 76 (rect.w * 3 / 4)) in
  let h = Int.min (Int.max 0 (rect.h - 2)) 24 in
  let modal_r = Rect.centered ~outer:rect ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let keeper = Render_util.target_keeper_of_model model in
    let display_keeper = Render_util.display_target_keeper_of_model model in
    let title =
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "Ctrl+T · @%s 대기열 · 컨텍스트 · 일정" display_keeper)
           ~en:(Printf.sprintf "Ctrl+T · @%s Queue, Context & Schedules" display_keeper))
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey =
            Some
              (Say.resolve lang
                 (match active_tab with
                  | Nav.Drawer_queue
                    when Option.is_some (Update_nav.queue_run_next_target model)
                    ->
                      Say.make
                        ~ko:"[n] 지금 실행 · [↑↓] 스크롤 · [ / ]·Tab 탭 · [Esc] 닫기"
                        ~en:"[n] Run next · [↑↓] Scroll · [ / ]·Tab Tabs · [Esc] Close"
                  | Nav.Drawer_queue | Nav.Drawer_context | Nav.Drawer_schedules ->
                      Say.make ~ko:"[↑↓] 스크롤 · [ / ]·Tab 탭 · [Esc] 닫기"
                        ~en:"[↑↓] Scroll · [ / ]·Tab Tabs · [Esc] Close"));
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 56 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let pri_st = Typography.primary ~bg theme in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let crit_st =
        Typography.status ~bg ~bold:true theme Theme.Status_critical
      in
      (* Calm v2.5 Sub-tabs — Left_rail + Bold underlined text_bright, ZERO cobalt block *)
      let tab_r = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
      let tx = ref (inner.x + pad_x) in
      List.iter
        (fun t ->
          let lbl =
            match t with
            | Nav.Drawer_queue ->
                Say.resolve lang
                  (Say.make ~ko:"작업 · 큐" ~en:"Work & Queue")
            | Nav.Drawer_context ->
                Say.resolve lang
                  (Say.make ~ko:"컨텍스트 · 캐시" ~en:"Context Window & Cache")
            | Nav.Drawer_schedules ->
                Say.resolve lang
                  (Say.make ~ko:"일정 (Schedules)" ~en:"Schedules")
          in
          let is_act = Nav.equal_queue_context_tab t active_tab in
          if is_act then begin
            let a0 =
              Cell_grid.put_text ~clip:tab_r grid ~x:!tx ~y:inner.y ~style:acc_st
                (Glyph.to_utf8 Glyph.Left_rail ^ " ")
            in
            tx := !tx + a0;
            let a1 =
              Cell_grid.put_text ~clip:tab_r grid ~x:!tx ~y:inner.y
                ~style:(Typography.anchor ~bg ~underline:true theme)
                lbl
            in
            tx := !tx + a1 + 3
          end
          else begin
            let adv =
              Cell_grid.put_text ~clip:tab_r grid ~x:!tx ~y:inner.y
                ~style:struct_st lbl
            in
            tx := !tx + adv + 3
          end)
        Nav.all_queue_context_tabs;
      if inner.h >= 2 then
        Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
      let body_r =
        Card.pad_inner ~pad_x
          (Rect.make ~x:inner.x ~y:(inner.y + 2) ~w:inner.w
             ~h:(Int.max 0 (inner.h - 2)))
      in
      if not (Rect.is_empty body_r) then
        match active_tab with
        | Nav.Drawer_queue ->
            let rows_acc = ref [] in
            let push_runs runs = rows_acc := runs :: !rows_acc in
            let push style txt = push_runs [ style, txt ] in
            let overview = Chat_transcript.keeper_work_overview ~model ~keeper in
            if overview <> [] then begin
              push (Typography.anchor ~bg theme)
                (Say.resolve lang (Say.make ~ko:"Keeper 작업" ~en:"Keeper work"));
              List.iter
                (function
                  | Chat_transcript.Work_status status ->
                      push_runs (Composer.activity_runs ~theme ~bg ~lang
                        ~animate:(not (Chat_transcript.reduce_motion model)) status)
                  | Chat_transcript.Work_detail line -> push pri_st (Say.resolve lang line))
                overview;
              push pri_st ""
            end;
            let attn_count = Attention.count model.attention in
            if attn_count > 0 then begin
              push (Typography.anchor ~bg theme)
                (Say.resolve lang
                   (Say.make
                      ~ko:(Printf.sprintf "대기 중인 승인·확인 (%d건)" attn_count)
                      ~en:(Printf.sprintf "Pending Attention / Approvals (%d)"
                             attn_count)));
              List.iter
                (fun (entry : Attention.entry) ->
                  let kind_tag =
                    match entry.kind with
                    | Health.Held_tool_approval _ -> "[TOOL]"
                    | Health.Pending_ask _ -> "[ASK]"
                    | Health.Goal_confirmation _ -> "[GOAL]"
                  in
                  let in_flight =
                    Attention.is_in_flight ~id:entry.id model.attention
                  in
                  let keeper_s =
                    match entry.keeper with
                    | Some k -> " @" ^ k
                    | None -> ""
                  in
                  let status_s =
                    if in_flight then
                      Say.resolve lang (Say.make ~ko:" (전송 중)" ~en:" (in flight)")
                    else ""
                  in
                  let summary_one =
                    String.map (function '\n' | '\r' -> ' ' | c -> c)
                      (String.trim entry.summary)
                  in
                  let detail =
                    if String.equal summary_one "" then ""
                    else " · " ^ summary_one
                  in
                  let style = if in_flight then whisper_st else attn_st in
                  push style
                    (Printf.sprintf "  %s%s %s%s%s" kind_tag keeper_s entry.title
                       status_s detail))
                model.attention.items;
              push whisper_st
                (Say.resolve lang
                   (if Model.equal_breakpoint model.breakpoint Model.Micro then
                      Say.make
                        ~ko:"  [Esc] 닫기 · 승인·처리는 터미널을 80x24 이상으로 넓혀 진행하세요"
                        ~en:"  [Esc] close · enlarge terminal >= 80x24 to approve or resolve"
                    else
                      Say.make
                        ~ko:"  [Esc] 닫기 · 상단 바 [Y]/[N] 또는 [2 Work > Inbox]에서 처리"
                        ~en:"  [Esc] close · resolve via [Y]/[N] strip or [2 Work > Inbox]"));
              push pri_st ""
            end;
            let show_batch = Option.iter (fun id ->
                let execution = Keeper_chat_operation.Operation_id.to_string id in
                push struct_st (Say.resolve lang
                  (Say.make ~ko:("    묶음 실행 · " ^ execution)
                     ~en:("    Batch execution · " ^ execution)))) in
            let queue, txs = Model.drawer_queue ~keeper model in
            let draft = Drafts.draft_for ~keeper model.drafts in
            let one_line = String.map (function '\n' | '\r' -> ' ' | c -> c) in
            Option.iter
              (fun (batch : Wire_fleet.running_chat_batch) ->
                let label =
                  match queue.read with
                  | Observed.Value { freshness = Observed.Fresh; _ } ->
                      Say.make ~ko:"실행 중인 묶음" ~en:"Running batch"
                  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Failed _
                  | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
                      Say.make ~ko:"마지막 확인 묶음" ~en:"Last observed batch"
                in
                let size =
                  Say.make ~ko:(Printf.sprintf "요청 %d개" batch.member_count)
                    ~en:(Printf.sprintf "%d requests" batch.member_count)
                in
                let id = Keeper_chat_operation.Operation_id.to_string batch.execution_id in
                push pri_st (Say.resolve lang
                  (Say.concat ~sep:Typography.sep_dot [ label; size; Say.literal id ])))
              queue.running_batch;
            (match queue.read with
             | Observed.Value _ as obs ->
                 let label =
                   if Observed.is_stale obs then Say.make ~ko:"서버 대기열 · 마지막 조회" ~en:"Server queue · last read"
                   else Say.make ~ko:"서버 대기열" ~en:"Server queue"
                 in
                 push (Typography.anchor ~bg theme)
                   (Printf.sprintf "%s (%d)" (Say.resolve lang label) (List.length queue.operations))
             | Observed.Failed { reason; _ } ->
                 let label =
                   match queue.operations with
                   | [] -> Say.make ~ko:"서버 대기열 조회 실패" ~en:"Server queue read failed"
                   | _ :: _ -> Say.make ~ko:"서버 대기열 조회 실패 · 마지막 관측" ~en:"Server queue read failed · last observed rows"
                 in
                 push crit_st (Say.resolve lang label ^ " · " ^ reason)
             | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
                 let label = if Option.is_none (Model.target_keeper model) then
                     Say.make ~ko:"키퍼를 선택하세요" ~en:"Select a Keeper"
                   else Say.make ~ko:"서버 대기열 조회 중…" ~en:"Reading server queue…" in
                 push whisper_st (Say.resolve lang label));
            let run_next = Update_nav.queue_run_next_target model in
            List.iteri (fun index (op : Wire_fleet.chat_operation) ->
               let body = Option.value op.message ~default:"" |> one_line in
               let request_id = Keeper_chat_operation.Operation_id.to_string op.id in
               (match run_next with
                | Some (target : Update_nav.queue_run_next)
                  when String.equal request_id target.request_id ->
                    let action = Say.resolve lang
                        (match target.interrupt_token with
                         | Some _ -> Say.make ~ko:"[n] 지금 실행 (현재 턴 중단)"
                                       ~en:"[n] Run now (interrupt turn)"
                         | None -> Say.make ~ko:"[n] 다음에 실행"
                                     ~en:"[n] Run next") in
                    push acc_st (Printf.sprintf "  › %s · %s" action (String.trim body))
                | Some _ | None ->
                    push pri_st (Printf.sprintf "  %d. %s  %s" (index + 1) body request_id));
               show_batch op.batch_execution_id)
              queue.operations;
            if txs <> [] then begin
              push (Typography.anchor ~bg theme)
                (Say.resolve lang (Say.make ~ko:"이 세션의 전송" ~en:"Session transmissions"));
              List.iter
                (fun (tx : Drafts.pending_message) ->
                  let mode_s =
                    match tx.mode with
                    | Drafts.Mode_direct -> "[Direct]"
                    | Drafts.Mode_steer -> "[Steer]"
                    | Drafts.Mode_follow_up -> "[FollowUp]"
                  in
                  let st_s, st_style =
                    match tx.state with
                    | Drafts.Delivered ->
                        ( Say.resolve lang
                            (Say.make ~ko:"전송 완료" ~en:"Delivered"),
                          ok_st )
                    | Drafts.No_operation_record ->
                        (Say.resolve lang (Drafts.absence_notice tx), attn_st)
                    | Drafts.Failed_retryable { reason } ->
                        ( Say.resolve lang
                            (Say.make ~ko:("전송 실패: " ^ reason)
                               ~en:("Send failed: " ^ reason)),
                          crit_st )
                    | Drafts.Queued
                    | Drafts.Sending
                    | Drafts.Pending_processing
                    | Drafts.Confirming_delivery
                    | Drafts.Interrupting ->
                        let lbl =
                          match Drafts.tx_state_label tx.state with
                          | Some s -> Say.resolve lang s
                          | None -> "Active"
                        in
                        (lbl, attn_st)
                  in
                  let body_one =
                    String.map (function '\n' | '\r' -> ' ' | c -> c) tx.body
                  in
                  push st_style
                    (Printf.sprintf "  %s %s (%s) · %s" mode_s st_s tx.request_id
                       body_one);
                  show_batch tx.batch_execution_id)
                txs
            end;
            push pri_st "";
            push (Typography.anchor ~bg theme)
              (Say.resolve lang
                 (Say.make ~ko:"보존 초안 (Carry)" ~en:"Preserved Draft (Carry)"));
            let draft_empty = String.equal (String.trim draft.text) "" in
            if draft_empty then
              push whisper_st
                (Say.resolve lang (Say.make ~ko:"  비어 있음" ~en:"  Empty"))
            else
              push pri_st
                ("  "
                 ^ String.map (function '\n' | '\r' -> ' ' | c -> c) draft.text);
            let others = Drafts.other_keepers_draft_count model.drafts in
            if others > 0 then
              push whisper_st
                (Say.resolve lang
                   (Say.make
                      ~ko:(Printf.sprintf "  다른 키퍼 초안 %d건 보존 중" others)
                      ~en:(Printf.sprintf "  %d other keeper draft(s) preserved"
                             others)));
            let rows = List.rev !rows_acc in
            let max_skip = Int.max 0 (List.length rows - Int.max 1 body_r.h) in
            let skip =
              Int.min max_skip (Int.max 0 model.nav.queue_scroll_offset)
            in
            let y = ref body_r.y in
            let bottom = Rect.bottom body_r in
            List.iter
              (fun runs ->
                if !y < bottom then begin
                  let rect = Rect.make ~x:body_r.x ~y:!y ~w:body_r.w ~h:1 in
                  Composer.draw_activity_runs grid ~rect runs;
                  incr y
                end)
              (Store_scroll.drop skip rows)
        | Nav.Drawer_context ->
            let keeper_opt = Fleet_store.find_keeper ~name:keeper model.fleet in
            let ctx_st =
              Keeper_context_store.get_keeper ~keeper model.keeper_context
            in
            let eff_row =
              match Observed.to_option model.runtime.efficiency with
              | None -> None
              | Some eff ->
                  List.find_opt
                    (fun (r : Wire_runtime.keeper_efficiency_row) ->
                      String.equal r.keeper keeper)
                    eff.keepers
            in
            let skip = Int.max 0 model.nav.queue_scroll_offset in
            let vy = ref 0 in
            let bottom = Rect.bottom body_r in
            let screen_y_for v = body_r.y + (v - skip) in
            let put_body_line ~style txt =
              let sy = screen_y_for !vy in
              if !vy >= skip && sy < bottom then
                ignore
                  (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x ~y:sy ~style
                     (Grapheme.truncate_to_width ~max_width:body_r.w txt));
              incr vy
            in
            let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
            let turn_entry = Keeper_context_store.selected_turn_entry ctx_st in
            (match (Observed.to_option ctx_st.turn_records, turn_entry) with
             | Some page, Some e ->
                 let sy = screen_y_for !vy in
                 if !vy >= skip && sy < bottom then begin
                   let r = e.record in
                   let step_s =
                     Printf.sprintf "Turn #%d (%d/%d) · %s · %s"
                       r.absolute_turn (ctx_st.selected_turn_idx + 1)
                       (List.length page.entries)
                       (Ids.Turn_ref.to_string r.turn_ref) r.runtime_profile
                   in
                   let hint_s =
                     Say.resolve lang
                       (Say.make ~ko:"< / > 턴 · [Enter] 상세"
                          ~en:"< / > Turn · [Enter] Dive")
                   in
                   let hw = Grapheme.display_width hint_s in
                   let lw = Int.max 8 (body_r.w - hw - 2) in
                   let row_r = Rect.make ~x:body_r.x ~y:sy ~w:body_r.w ~h:1 in
                   ignore
                     (Cell_grid.put_text ~clip:row_r grid ~x:body_r.x ~y:sy
                        ~style:(Typography.anchor ~bg theme)
                        (Grapheme.truncate_to_width ~max_width:lw step_s));
                   if body_r.w > hw + 10 then
                     ignore
                       (Cell_grid.put_text ~clip:row_r grid
                          ~x:(Rect.right row_r - hw) ~y:sy ~style:acc_st hint_s)
                 end;
                 incr vy
             | _ -> ());
            let ctx_used, ctx_hint, ctx_estimated =
              match keeper_opt with
              | Some k -> context_gauge_reading k
              | None -> (Observed.unreported, None, false)
            in
            let used_obs, lim_obs, unit_kind =
              match turn_entry with
              | Some e ->
                  let r = e.record in
                  let denom =
                    match r.provider_context_window with
                    | Some w when w > 0 -> Some w
                    | Some _ | None -> r.context_window
                  in
                  ( (match r.usage.input_tokens with
                     | Some n ->
                         Observed.known ~observed_at:Clock.Mono.zero
                           (float_of_int n)
                     | None -> Observed.unreported),
                    (match denom with
                     | Some n ->
                         Observed.known ~observed_at:Clock.Mono.zero
                           (float_of_int n)
                     | None -> Observed.unreported),
                    Format_val.Tokens )
              | None ->
                  ( ctx_used,
                    Observed.known ~observed_at:Clock.Mono.zero 100.0,
                    Format_val.Percent )
            in
            (let sy = screen_y_for !vy in
             if !vy >= skip && sy + 2 <= bottom then begin
               let gauge_r = Rect.make ~x:body_r.x ~y:sy ~w:body_r.w ~h:2 in
               let spec : Chart.Spec.t =
                 {
                   title =
                     (if ctx_estimated && Option.is_none turn_entry then
                        Say.make ~ko:"컨텍스트 윈도우 점유율 (추정)"
                          ~en:"Context Window Fill (estimate)"
                      else
                        Say.make ~ko:"컨텍스트 윈도우 점유율"
                          ~en:"Context Window Fill");
                   kind =
                     Chart.Spec.Ratio_gauge
                       {
                         used = used_obs;
                         limit = lim_obs;
                         unit = unit_kind;
                         gradient = Chart.Gradient.Thermal;
                         reset_hint = ctx_hint;
                       };
                   hotkey_hint = None;
                 }
               in
               ignore (Chart.draw grid ~rect:gauge_r ~theme ~caps ~lang spec)
             end;
             vy := !vy + 3);
            let draw_turn_composition () =
              match turn_entry with
              | Some e ->
                  let r = e.record in
                  let prompt_b, tools_b, msgs_b =
                    match r.input_components with
                    | Some comps ->
                        List.fold_left
                          (fun (pb, tb, mb) (c : Turn_record.input_component) ->
                            match c.component with
                            | Turn_record.Prompt_block _ -> (pb + c.bytes, tb, mb)
                            | Turn_record.Tool_schemas -> (pb, tb + c.bytes, mb)
                            | Turn_record.Message_user
                            | Turn_record.Message_system
                            | Turn_record.Message_assistant_text
                            | Turn_record.Message_thinking
                            | Turn_record.Message_redacted_thinking
                            | Turn_record.Message_tool_use
                            | Turn_record.Message_tool_result
                            | Turn_record.Message_image
                            | Turn_record.Message_document
                            | Turn_record.Message_audio ->
                                (pb, tb, mb + c.bytes))
                          (0, 0, 0) comps
                    | None ->
                        ( List.fold_left
                            (fun acc (b : Turn_record.prompt_block) ->
                              acc + b.bytes)
                            0 r.blocks,
                          0,
                          0 )
                  in
                  if prompt_b + tools_b + msgs_b > 0 then begin
                    let sy = screen_y_for !vy in
                    if !vy >= skip && sy + 3 <= bottom then begin
                      let bar_r = Rect.make ~x:body_r.x ~y:sy ~w:body_r.w ~h:3 in
                      let spec : Chart.Spec.t =
                        {
                          title =
                            Say.make ~ko:"턴 입력 구성 (바이트)"
                              ~en:"Turn Input Composition";
                          kind =
                            Chart.Spec.Stacked_bar
                              {
                                segments =
                                  [
                                    ( Say.make ~ko:"프롬프트" ~en:"Prompt",
                                      float_of_int prompt_b,
                                      Theme.Status_active );
                                    ( Say.make ~ko:"도구 스키마" ~en:"Tools",
                                      float_of_int tools_b,
                                      Theme.Status_ai );
                                    ( Say.make ~ko:"메시지" ~en:"Messages",
                                      float_of_int msgs_b,
                                      Theme.Status_ok );
                                  ];
                                total_label =
                                  Say.literal
                                    (Format_val.format_value Format_val.Bytes
                                       (float_of_int
                                          (prompt_b + tools_b + msgs_b)));
                                unit = Format_val.Bytes;
                              };
                          hotkey_hint = None;
                        }
                      in
                      ignore (Chart.draw grid ~rect:bar_r ~theme ~caps ~lang spec)
                    end;
                    vy := !vy + 3
                  end
              | None -> ()
            in
            (match eff_row with
             | Some r ->
                 let sy = screen_y_for !vy in
                 if !vy >= skip && sy + 3 <= bottom then begin
                   let cache_r =
                     match Observed.to_option r.cache_read_tokens with
                     | Some v -> float_of_int v
                     | None -> 0.0
                   in
                   let cache_w =
                     match Observed.to_option r.cache_creation_tokens with
                     | Some v -> float_of_int v
                     | None -> 0.0
                   in
                   let uncached =
                     Float.max 0.0
                       (float_of_int r.input_tokens -. cache_r -. cache_w)
                   in
                   let out_tok = float_of_int r.output_tokens in
                   let bar_r = Rect.make ~x:body_r.x ~y:sy ~w:body_r.w ~h:3 in
                   let spec : Chart.Spec.t =
                     {
                       title =
                         Say.make ~ko:"프롬프트 캐시 구성"
                           ~en:"Prompt Cache Breakdown";
                       kind =
                         Chart.Spec.Stacked_bar
                           {
                             segments =
                               [
                                 ( Say.make ~ko:"캐시 읽기" ~en:"Cache Read",
                                   cache_r,
                                   Theme.Status_ok );
                                 ( Say.make ~ko:"캐시 쓰기" ~en:"Cache Write",
                                   cache_w,
                                   Theme.Status_active );
                                 ( Say.make ~ko:"비캐시 입력" ~en:"Uncached",
                                   uncached,
                                   Theme.Status_attention );
                                 ( Say.make ~ko:"출력" ~en:"Output",
                                   out_tok,
                                   Theme.Status_historical );
                               ];
                             total_label =
                               Say.make
                                 ~ko:(Printf.sprintf "적중률 %s"
                                        (Format_val.format_observed
                                           Format_val.Percent r.cache_hit_pct ~lang))
                                 ~en:(Printf.sprintf "Hit %s"
                                        (Format_val.format_observed
                                           Format_val.Percent r.cache_hit_pct ~lang));
                             unit = Format_val.Tokens;
                           };
                       hotkey_hint = None;
                     }
                   in
                   ignore (Chart.draw grid ~rect:bar_r ~theme ~caps ~lang spec)
                 end;
                 vy := !vy + 4
             | None ->
                 if Option.is_some turn_entry then draw_turn_composition ()
                 else
                   put_body_line ~style:whisper_st
                     (say ~ko:"토큰·캐시 효율 스냅샷 대기 중"
                        ~en:"Awaiting token & cache breakdown snapshot"));
            (let ckpt_s =
                match Observed.to_option ctx_st.checkpoints with
                | Some inv ->
                    Printf.sprintf "ckpt:%s(%d hist)" inv.current_status
                      (List.length inv.history)
                | None -> ""
              in
              let note_s =
                match Observed.to_option ctx_st.operator_note with
                | Some n when n.pending -> "note:PENDING"
                | Some _ -> "note:consumed"
                | None -> ""
              in
              let mos_s =
                match Observed.to_option ctx_st.turn_records with
                | Some { memory_os = Some mo; _ } ->
                    Printf.sprintf "mem_os:r%d(%df)" mo.revision
                      mo.facts_current
                | Some { memory_os = None; _ } | None -> ""
              in
              let parts =
                List.filter
                  (fun s -> not (String.equal s ""))
                  [ ckpt_s; note_s; mos_s ]
              in
              if parts <> [] then
                put_body_line ~style:whisper_st (String.concat " · " parts));
            (match keeper_opt with
             | Some k ->
                 (* Cost comes from keeper-costs over its trailing window. *)
                 let cost_label =
                   match Runtime_store.keeper_costs_window_label model.runtime with
                   | Some w -> "Cost " ^ w
                   | None -> "Cost"
                 in
                 let cost = Runtime_store.keeper_cost_usd ~keeper model.runtime in
                 put_body_line ~style:struct_st
                   (Printf.sprintf "Runtime: %s · Turns: %s · %s: %s"
                      k.runtime_id
                      (Format_val.format_observed Format_val.Count
                         (Observed.map float_of_int k.total_turns)
                         ~lang)
                      cost_label
                      (Format_val.format_observed Format_val.Usd cost ~lang))
             | None -> ());
            if Option.is_some eff_row && Option.is_some turn_entry then
              draw_turn_composition ();
            (match Keeper_context_store.cache_outcome_for_selected_turn ctx_st with
             | Some reading ->
                 let diag =
                   match reading.outcome with
                   | Keeper_cache_outcome_reading.Turn_not_in_ledger ->
                       "Cache: turn not in ledger"
                   | Keeper_cache_outcome_reading.Ledger_row_unreadable e ->
                       "Cache: ledger err " ^ e
                   | Keeper_cache_outcome_reading.Not_per_request req ->
                       Printf.sprintf "Cache: session-scoped (%s)" req.runtime_id
                   | Keeper_cache_outcome_reading.First_request { earlier; _ } -> (
                       match earlier with
                       | Keeper_cache_outcome_reading.No_earlier_request
                           { horizon_s } ->
                           Printf.sprintf "Cache: cold (no prev in %.0fs)"
                             horizon_s
                       | Keeper_cache_outcome_reading.Earlier
                           { idle; prefix; _ } ->
                           let ttl_s =
                             match idle with
                             | Keeper_cache_outcome_reading.Idle
                                 {
                                   lifetime =
                                     Keeper_cache_outcome_reading.Lifetime_declared
                                       { check; _ };
                                   _;
                                 } -> (
                                 match check with
                                 | Keeper_cache_outcome_reading.Within ->
                                     "TTL Within"
                                 | Keeper_cache_outcome_reading.Outlived ->
                                     "TTL Outlived"
                                 | Keeper_cache_outcome_reading.Undecided ->
                                     "TTL Undecided")
                             | Keeper_cache_outcome_reading.Idle
                                 {
                                   lifetime =
                                     ( Keeper_cache_outcome_reading.Lifetime_unrecorded
                                     | Keeper_cache_outcome_reading.Provider_default_unknown _ );
                                   _;
                                 }
                             | Keeper_cache_outcome_reading.Start_unrecorded ->
                                 "TTL ?"
                           in
                           let pref_s =
                             match prefix with
                             | Keeper_cache_outcome_reading.Compared
                                 { system_changed; tools_changed; messages } ->
                                 let m_s =
                                   match messages with
                                   | Message_list_change.Appended { kept; added }
                                     ->
                                       Printf.sprintf "Appended(%d,+%d)" kept
                                         added
                                   | Message_list_change.Tail_removed _ ->
                                       "Tail_removed"
                                   | Message_list_change.Block_dropped _ ->
                                       "Block_dropped"
                                   | Message_list_change.Rewritten_in_place _ ->
                                       "Rewritten"
                                   | Message_list_change.Diverged_at { index; _ }
                                     ->
                                       Printf.sprintf "Diverged@%d" index
                                 in
                                 Printf.sprintf "sys=%s tools=%s %s"
                                   (if system_changed then "CHG" else "ok")
                                   (if tools_changed then "CHG" else "ok")
                                   m_s
                             | Keeper_cache_outcome_reading.Not_compared _ ->
                                 "uncompared"
                           in
                           Printf.sprintf "Cache: %s · %s" ttl_s pref_s)
                 in
                 put_body_line ~style:acc_st diag
             | None -> ());
            (match Observed.to_option ctx_st.next_request with
             | Some fc ->
                 let next_s =
                   match (fc.walk, fc.candidates) with
                   | Wire_keeper_context.Walk_order { lane_id; _ }, c :: _ ->
                       let carry =
                         match c.carried with
                         | Some cr ->
                             Printf.sprintf "carry %d/%d (%s)" cr.kept_atoms
                               c.history_atoms
                               (Format_val.format_value Format_val.Bytes
                                  (float_of_int cr.transmitted_bytes))
                         | None -> Printf.sprintf "%d atoms" c.history_atoms
                       in
                       Printf.sprintf "Next: %s -> %s · %s" lane_id c.runtime_id
                         carry
                   | Wire_keeper_context.Walk_order { lane_id; _ }, [] ->
                       Printf.sprintf "Next: %s (no candidates)" lane_id
                   | Wire_keeper_context.Walk_refused reason, _ ->
                       "Next refused: " ^ reason
                 in
                 put_body_line ~style:struct_st next_s
             | None -> ());
            incr vy;
            (* Per-turn fill from the keeper's recent turn records. *)
            (match Fleet_store.turn_records_for ~keeper model.fleet with
             | Observed.Value { data; _ } -> (
                 let fills =
                   List.map Wire_fleet.turn_record_context_fill data.rows
                 in
                 let measured = List.filter_map Fun.id fills in
                 put_body_line ~style:pri_st
                   (say
                      ~ko:
                        (Printf.sprintf "턴별 컨텍스트 · 최근 %d턴 중 측정 %d턴"
                           (List.length fills) (List.length measured))
                      ~en:
                        (Printf.sprintf
                           "Context per turn · %d of the last %d turns measured"
                           (List.length measured) (List.length fills)));
                 (match measured with
                  | [] ->
                      put_body_line ~style:whisper_st
                        (say ~ko:"측정된 턴이 없습니다"
                           ~en:"No measured turn in this window")
                  | first :: _ ->
                      let samples = context_history_samples fills in
                      let sy = screen_y_for !vy in
                      if !vy >= skip && sy < bottom then
                        ignore
                          (Chart.draw_sparkline_run ~clip:body_r grid
                             ~x:body_r.x ~y:sy
                             ~width:(Int.min body_r.w (Array.length samples))
                             ~theme ~bg ~unicode:true
                             ~gradient:Chart.Gradient.Thermal samples);
                      incr vy;
                      let latest = List.fold_left (fun _ r -> r) first measured in
                      let low = List.fold_left Float.min first measured in
                      let high = List.fold_left Float.max first measured in
                      put_body_line ~style:struct_st
                        (say
                           ~ko:
                             (Printf.sprintf "최근 %s · 최저 %s · 최고 %s"
                                (context_pct latest) (context_pct low)
                                (context_pct high))
                           ~en:
                             (Printf.sprintf "Latest %s · Low %s · High %s"
                                (context_pct latest) (context_pct low)
                                (context_pct high))));
                 if data.skipped_rows > 0 then
                   put_body_line ~style:attn_st
                     (say
                        ~ko:
                          (Printf.sprintf "읽지 못한 턴 기록 %d행"
                             data.skipped_rows)
                        ~en:
                          (Printf.sprintf "%d unreadable turn record rows"
                             data.skipped_rows)))
             | Observed.Loading _ ->
                 put_body_line ~style:whisper_st
                   (say ~ko:"턴 기록 불러오는 중…" ~en:"Loading turn records…")
             | Observed.Failed { reason; _ } ->
                 put_body_line ~style:crit_st
                   (say ~ko:("턴 기록 조회 실패: " ^ reason)
                      ~en:("Turn records fetch failed: " ^ reason))
             | Observed.Absent | Observed.Unreported ->
                 put_body_line ~style:whisper_st
                   (say ~ko:"턴 기록 대기 중" ~en:"Awaiting turn records"));
            incr vy;
            (* Latest compaction and history reset facts. *)
            (match
               Knowledge_store.memory_os_internals_for ~keeper model.knowledge
             with
             | Observed.Value { data; _ } ->
                 let compaction =
                   if data.compaction.present then
                     let covers =
                       match data.compaction.covers_through_turn with
                       | Some turn -> " → " ^ turn
                       | None -> ""
                     in
                     say
                       ~ko:
                         (Printf.sprintf "압축 %d회%s"
                            data.compaction.epoch_count covers)
                       ~en:
                         (Printf.sprintf "Compacted %d times%s"
                            data.compaction.epoch_count covers)
                   else say ~ko:"압축 없음" ~en:"Never compacted"
                 in
                 let reset_age =
                   match
                     Option.bind data.canonical_turns.latest_reset_at_unix
                       (fun at_unix ->
                         Render_util.format_relative_age
                           ~now_unix:model.freshness.last_wall_unix ~at_unix)
                   with
                   | Some age -> say ~ko:(" · 최근 " ^ age ^ " 전") ~en:(" · last " ^ age ^ " ago")
                   | None -> ""
                 in
                 put_body_line ~style:struct_st
                   (Printf.sprintf "%s%s%s" compaction Typography.sep_dot
                      (say
                         ~ko:
                           (Printf.sprintf "기록 리셋 %d회%s"
                              data.canonical_turns.history_resets_count reset_age)
                         ~en:
                           (Printf.sprintf "History resets %d%s"
                              data.canonical_turns.history_resets_count reset_age)))
             | Observed.Failed { reason; _ } ->
                 put_body_line ~style:crit_st
                   (say ~ko:("압축 기록 조회 실패: " ^ reason)
                      ~en:("Compaction facts fetch failed: " ^ reason))
             | Observed.Loading _ ->
                 put_body_line ~style:whisper_st
                   (say ~ko:"압축 기록 불러오는 중…" ~en:"Loading compaction facts…")
             | Observed.Absent | Observed.Unreported ->
                 put_body_line ~style:whisper_st
                   (say ~ko:"압축 기록 미보고" ~en:"Compaction facts unreported"))
        | Nav.Drawer_schedules ->
            let pad_right_width ~width s =
              let fitted = Grapheme.truncate_to_width ~max_width:width s in
              let dw = Grapheme.display_width fitted in
              if dw >= width then fitted
              else fitted ^ String.make (width - dw) ' '
            in
            let scheds = Work_store.schedules_list model.work in
            let sorted =
              List.sort
                (fun (a : Wire_work.schedule_row) (b : Wire_work.schedule_row) ->
                  let ma =
                    Option.equal String.equal a.payload_keeper_name (Some keeper)
                  in
                  let mb =
                    Option.equal String.equal b.payload_keeper_name (Some keeper)
                  in
                  if ma && not mb then -1
                  else if mb && not ma then 1
                  else Float.compare a.due_at_unix b.due_at_unix)
                scheds
            in
            if sorted = [] then
              let empty_st, empty_msg =
                match model.work.schedules with
                | Observed.Loading _ ->
                    ( whisper_st
                    , Say.resolve lang
                        (Say.make ~ko:"예약 일정 불러오는 중…"
                           ~en:"Loading schedules…") )
                | Observed.Failed { reason; _ } ->
                    ( crit_st
                    , Say.resolve lang
                        (Say.make
                           ~ko:("예약 일정 조회 실패: " ^ reason)
                           ~en:("Schedules fetch failed: " ^ reason)) )
                | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                    ( whisper_st
                    , Say.resolve lang
                        (Say.make ~ko:"등록된 예약 일정이 없습니다."
                           ~en:"No schedules registered.") )
              in
              ignore
                (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x ~y:body_r.y
                   ~style:empty_st
                   (Grapheme.truncate_to_width ~max_width:body_r.w empty_msg))
            else
              let arr = Array.of_list sorted in
              let total = Array.length arr in
              let max_skip = Int.max 0 (total - Int.max 1 body_r.h) in
              let skip =
                Int.min max_skip (Int.max 0 model.nav.queue_scroll_offset)
              in
              let max_show = Int.min body_r.h (Int.max 0 (total - skip)) in
              for i = 0 to max_show - 1 do
                let s = arr.(skip + i) in
                let py = body_r.y + i in
                let row_r = Rect.make ~x:body_r.x ~y:py ~w:body_r.w ~h:1 in
                let g, st_style =
                  match s.status with
                  | Wire_work.Sched_running -> (Glyph.Live_working, acc_st)
                  | Wire_work.Sched_due -> (Glyph.Action_required, attn_st)
                  | Wire_work.Sched_scheduled -> (Glyph.Live_healthy, ok_st)
                  | Wire_work.Sched_succeeded -> (Glyph.Check_mark, ok_st)
                  | Wire_work.Sched_failed -> (Glyph.Live_failing, crit_st)
                  | Wire_work.Sched_cancelled | Wire_work.Sched_expired ->
                      (Glyph.Live_idle, whisper_st)
                in
                let disp =
                  match s.last_disposition with
                  | Wire_work.Wake_succeeded ->
                      Glyph.to_utf8 Glyph.Check_mark ^ " ok"
                  | Wire_work.Wake_failed (Some r) ->
                      Glyph.to_utf8 Glyph.Live_failing ^ " fail: " ^ r
                  | Wire_work.Wake_failed None ->
                      Glyph.to_utf8 Glyph.Live_failing ^ " fail"
                  | Wire_work.Wake_running ->
                      Glyph.to_utf8 Glyph.Live_working ^ " running"
                  | Wire_work.Wake_never -> Glyph.to_utf8 Glyph.Missing_absent
                in
                let target =
                  match s.payload_keeper_name with
                  | Some kn -> "@" ^ kn
                  | None -> (
                      match s.payload_target with Some t -> t | None -> s.source)
                in
                let line =
                  Printf.sprintf "%s %s %s %s · %s"
                    (Glyph.to_utf8 g)
                    (pad_right_width ~width:14 target)
                    (pad_right_width ~width:12 s.recurrence_summary)
                    disp
                    (match s.payload_summary with
                     | Some ps -> ps
                     | None -> s.schedule_id)
                in
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:body_r.x ~y:py
                     ~style:st_style
                     (Grapheme.truncate_to_width ~max_width:body_r.w line))
              done
    end
