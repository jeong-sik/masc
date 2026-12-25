open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Tab 3: Work & Candle (ZERO Nested Boxes — uses v_hairline / hairline!) --- *)

let network_mode_text ~lang = function
  | Wire_infra.Net_inherit -> Say.resolve lang (Say.make ~ko:"상속 (inherit)" ~en:"inherit")
  | Wire_infra.Net_none -> Say.resolve lang (Say.make ~ko:"차단 (none)" ~en:"none (isolated)")
  | Wire_infra.Net_policy -> Say.resolve lang (Say.make ~ko:"정책 (policy)" ~en:"policy")

let render_sandbox_summary grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let y = ref rect.y and bot = Rect.bottom rect in
    Card.draw_hairline ~pad_x:0 ~bg
      ~label:
        (Ops_common.say model
           ~ko:"샌드박스 · [e] 설정 · [p] 프로브 · [o] Infra"
           ~en:"Sandbox · [e] Settings · [p] Probe · [o] Infra")
      grid ~rect ~y:!y ~theme;
    incr y;
    let draw_metrics metrics =
      if !y < bot then
        let summary, tone = Sandbox_inspection.summary ~lang:model.lang metrics in
        ignore
          (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y ~max_w:rect.w
             ~style:(Typography.status ~bg theme tone) summary)
    in
    let resolved = Infra_store.resolve_sandbox model.infra ~keeper:name in
    let module U = Masc_tui_screens_core.Render_util in
    let fallback = Option.bind resolved snd in
    if !y < bot then
      y :=
        !y
        + U.draw_sandbox_detail_notice grid
            ~rect:(Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:(bot - !y))
            ~theme ~lang:model.lang ~keeper:name ~infra:model.infra ~fallback;
    if !y < bot then
      match resolved with
      | None -> (
          match Fleet_roster.sandbox_profile_of ~keeper:name model.fleet with
          | Some _ ->
              let lbl, tone = Ops_common.keeper_sandbox_label ~model name in
              Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
                ~key:(Ops_common.say model ~ko:"목록 프로필" ~en:"Roster profile")
                ~value:lbl ~val_fg:(Theme.status_color theme tone)
                ~val_attrs:Attr.bold ()
          | None -> ())
      | Some (Wire_infra.Sandbox_microvm g, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:(Printf.sprintf "%s · %s (%s)" g.backend g.guest_name
                     (U.guest_presence_label ~lang:model.lang g.presence))
            ~val_fg:theme.accent ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then begin
            let glyph, tone, state = U.sandbox_socket ~lang:model.lang g.agent_socket in
            let detail =
              match g.agent_socket with
              | Wire_infra.Socket_present { path_basename }
              | Wire_infra.Socket_absent { path_basename } -> path_basename
              | Wire_infra.Socket_non_socket { file_kind } -> file_kind
              | Wire_infra.Socket_unreadable { detail } -> detail
            in
            let sock_str =
              Glyph.to_utf8 glyph ^ " " ^ state
              ^ Option.fold ~none:"" ~some:(fun s -> " (" ^ s ^ ")") detail
            in
            let sock_fg = Theme.status_color theme tone in
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"소켓" ~en:"Socket")
              ~value:
                (sock_str ^ " · " ^ network_mode_text ~lang:model.lang g.network_mode)
              ~val_fg:sock_fg ();
            incr y
          end;
          draw_metrics g.metrics_24h
      | Some (Wire_infra.Sandbox_ssh_keeper { session = sess; pool = p }, _) ->
          let pool_desc, reach_str, reach_fg =
            let r_s, r_fg =
              match p.reachability with
              | Wire_infra.Ssh_reachable { rtt_ms; _ }
                when Sandbox_inspection.retained ~keeper:name model.infra ->
                  (Printf.sprintf "%s %.1fms"
                     (Ops_common.say model ~ko:"이전 관측" ~en:"previous") rtt_ms,
                   theme.text_muted)
              | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                  ( Printf.sprintf "%s %.1fms"
                      (Glyph.to_utf8 Glyph.Live_healthy)
                      rtt_ms
                  , theme.status_ok )
              | Wire_infra.Ssh_probe_pending ->
                  ( Glyph.to_utf8 Glyph.Transport_reconnecting ^ " probing…"
                  , theme.status_active )
              | Wire_infra.Ssh_unreachable { detail; _ } ->
                  ( Glyph.to_utf8 Glyph.Live_failing ^ " " ^ detail
                  , theme.status_critical )
            in
            ( Printf.sprintf "%s (%s@%s:%d)" p.pool_name p.unix_user p.host
                p.port
            , r_s
            , r_fg )
          in
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"SSH 풀" ~en:"SSH Pool")
            ~value:pool_desc ~val_fg:theme.accent ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then begin
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"연결" ~en:"Liveness")
              ~value:reach_str ~val_fg:reach_fg ();
            incr y
          end;
          draw_metrics sess.metrics_24h
      | Some (Wire_infra.Sandbox_ssh_unbound u, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:
              (Printf.sprintf "%s · %s" u.backend
                 (U.ssh_binding_label ~lang:model.lang u.binding_state))
            ~val_fg:theme.status_attention ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"엔드포인트" ~en:"Endpoint")
              ~value:
                (Option.value
                   ~default:(Glyph.to_utf8 Glyph.Missing_absent)
                   u.remote_endpoint)
              ();
          incr y;
          draw_metrics u.metrics_24h
      | Some (Wire_infra.Sandbox_docker d, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:
              (d.backend ^ " · " ^ network_mode_text ~lang:model.lang d.network_mode)
            ~val_fg:theme.status_active ~val_attrs:Attr.bold ();
          incr y;
          draw_metrics d.metrics_24h

let render_work_sandbox_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let is_hsplit = rect.w >= 76 in
    let left_rect, right_rect =
      if is_hsplit then
        match Layout.split_h ~gap:3 rect [ Layout.Ratio 0.54; Layout.Flex 1 ] with
        | [ l; r ] -> (l, r)
        | _ -> (rect, Rect.empty)
      else
        match Layout.split_v ~gap:1 rect [ Layout.Ratio 0.56; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (rect, Rect.empty)
    in
    if is_hsplit && not (Rect.is_empty right_rect) && right_rect.x >= 2 then
      Card.draw_v_hairline ~bg grid ~x:(right_rect.x - 2) ~y:rect.y ~h:rect.h
        ~theme;
    (* Left/Top: Assigned Tasks + Schedules + Board posts *)
    let l_content = Card.pad_inner ~pad_x left_rect in
    let keeper_tasks =
      List.filter
        (fun (tk : Wire_tasks.task) ->
          match Wire_tasks.assignee tk.status with
          | Some a -> String.equal a name
          | None -> false)
        (Work_store.tasks model.work)
    in
    let keeper_scheds =
      Keeper_cadence.keeper_schedules ~name (Work_store.schedules_list model.work)
    in
    let keeper_posts =
      List.filter
        (fun (p : Wire_board.board_post) -> String.equal p.author name)
        (Knowledge_board_store.filtered_posts model.knowledge)
    in
    let rows_acc = ref [] in
    let push_hairline label = rows_acc := `Hairline label :: !rows_acc in
    let push_line ~fg ~attrs line =
      rows_acc := `Line (fg, attrs, line) :: !rows_acc
    in
    let now_unix = model.freshness.last_wall_unix in
    let say = Ops_common.say model in
    (* RFC board-attention-failure-reaches-the-keeper D6: the three ways as
       counts, read only. The section always shows, so a read that failed
       or has not come back is a line here, never an empty screen. Each Keeper
       keeps its own slot, so another Keeper's value or failure never appears
       here. *)
    push_hairline (say ~ko:"Board 판단" ~en:"Board judging");
    (match
       Runtime_tools_store.keeper_board_attention_status_for ~keeper:name
         model.runtime
     with
     | Observed.Value { data = status; _ } ->
         let attention = Theme.status_color theme Theme.Status_attention in
         let age at = Ops_common.format_age ~now_unix at ~lang:model.lang in
         List.iter
           (fun (keeper : Wire_board_attention.board_attention_keeper) ->
             (match keeper.waiting, keeper.failed, keeper.held, status.errors with
              | None, None, [], [] ->
                  push_line ~fg:theme.text_muted ~attrs:Attr.italic
                    (say ~ko:"기다림·판단 실패·기록 고장 없음"
                       ~en:"Nothing waiting, failed or held")
              | (Some _ | None), (Some _ | None), ([] | _ :: _), ([] | _ :: _) -> ());
             Option.iter
               (fun (waiting : Wire_board_attention.board_attention_waiting) ->
                 push_line ~fg:theme.text_primary ~attrs:Attr.none
                   (Printf.sprintf "%s %d · %s %s"
                      (say ~ko:"lane 기다림" ~en:"Waiting for the lane")
                      waiting.count
                      (say ~ko:"가장 오래된 것" ~en:"oldest")
                      (age waiting.oldest_created_at)))
               keeper.waiting;
             Option.iter
               (fun (failed : Wire_board_attention.board_attention_failed) ->
                 push_line ~fg:attention ~attrs:Attr.none
                   (Printf.sprintf "%s %d · %s %s"
                      (say ~ko:"판단 실패" ~en:"Judgment failed")
                      failed.count
                      (say ~ko:"최근" ~en:"latest")
                      (age failed.latest_failed_at)))
               keeper.failed;
             List.iter
               (fun (held : Wire_board_attention.board_attention_held) ->
                 push_line ~fg:attention ~attrs:Attr.none
                   (Printf.sprintf "%s %d · %s · %s %s"
                      (say ~ko:"기록 고장" ~en:"Held on a record failure")
                      held.count
                      (Wire_board_attention.board_attention_held_reason_to_string
                         held.reason)
                      (say ~ko:"최근" ~en:"latest")
                      (age held.latest_blocked_at)))
               keeper.held)
           status.keepers;
         List.iter
           (fun (error : Wire_board_attention.board_attention_read_error) ->
             let ledger =
               match error.ledger with
               | Wire_board_attention.Board_attention_candidate_ledger ->
                   say ~ko:"후보 원장" ~en:"candidate ledger"
               | Wire_board_attention.Board_attention_partition_ledger ->
                   say ~ko:"파티션 원장" ~en:"partition ledger"
             in
             let problem =
               match error.problem with
               | Wire_board_attention.Board_attention_ledger_unavailable ->
                   say ~ko:"읽지 못함" ~en:"unreadable"
               | Wire_board_attention.Board_attention_rows_unreadable rows ->
                   Printf.sprintf "%s %d" (say ~ko:"풀지 못한 줄" ~en:"rows not decoded") rows
             in
             push_line
               ~fg:(Theme.status_color theme Theme.Status_critical)
               ~attrs:Attr.none
               (ledger ^ " · " ^ problem))
           status.errors
     | Observed.Failed failure ->
         let tone, label =
           match Observed.refusal_notice failure with
           | Some notice -> Theme.Status_attention, Say.resolve model.lang notice
           | None ->
               ( Theme.Status_critical,
                 say ~ko:("Board 판단 조회 실패: " ^ failure.reason)
                   ~en:("Board judging read failed: " ^ failure.reason) )
         in
         push_line ~fg:(Theme.status_color theme tone) ~attrs:Attr.none label
     | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
         push_line ~fg:theme.text_muted ~attrs:Attr.italic
           (say ~ko:"읽는 중" ~en:"Reading"));
    push_hairline (say ~ko:"주기" ~en:"Cadence");
    (match Fleet_turns.turn_pulse model.fleet name with
     | None ->
         push_line ~fg:theme.text_muted ~attrs:Attr.italic
           (say ~ko:"서버가 보낸 턴 기록이 없습니다" ~en:"The server sent no turn pulse")
     | Some pulse ->
         List.iter
           (fun hours ->
             let w = Keeper_cadence.window ~now_unix ~hours pulse in
             let rate =
               match w.known_from with
               | None ->
                   Printf.sprintf " · %s %.1f" (say ~ko:"시간당" ~en:"per hour")
                     (Float.of_int w.turns /. Float.of_int hours)
               | Some since ->
                   Printf.sprintf " · %s %s"
                     (say ~ko:"기록 시작" ~en:"counted since")
                     (Ops_common.format_age ~now_unix since ~lang:model.lang)
             in
             let outcome_suffix =
               if w.failed > 0 || w.rested > 0 then
                 Printf.sprintf " (%s %d · %s %d · %s %d)"
                   (say ~ko:"성공" ~en:"ok") w.ok
                   (say ~ko:"휴식" ~en:"rested") w.rested
                   (say ~ko:"실패" ~en:"failed") w.failed
               else ""
             in
             let header_fg =
               if w.failed > 0 then Theme.status_color theme Theme.Status_critical
               else if w.rested > 0 && w.ok = 0 then
                 Theme.status_color theme Theme.Status_attention
               else theme.text_primary
             in
             push_line ~fg:header_fg ~attrs:Attr.none
               (Printf.sprintf "%s · %d%s%s%s"
                  (say
                     ~ko:(Printf.sprintf "최근 %d시간" hours)
                     ~en:(Printf.sprintf "Last %dh" hours))
                  w.turns (say ~ko:"턴" ~en:" turns") outcome_suffix rate))
           Keeper_cadence.window_hours);
    let next_due_text =
      match Observed.to_option model.work.schedules with
      | None -> say ~ko:"예약 목록을 아직 못 읽음" ~en:"schedules not read yet"
      | Some (_rows, next_cursor) -> (
          match
            Keeper_cadence.next_due ~now_unix
              ~more_pages:(Option.is_some next_cursor) keeper_scheds
          with
          | Keeper_cadence.No_schedule -> say ~ko:"없음" ~en:"none"
          | Keeper_cadence.Past_page_read ->
              say ~ko:"읽은 쪽에 없음" ~en:"not on the page read"
          | Keeper_cadence.Due_unknown -> say ~ko:"시각 모름" ~en:"time unknown"
          | Keeper_cadence.Due_in sec ->
              say ~ko:(Format_val.format_duration_s sec ^ " 뒤")
                ~en:("in " ^ Format_val.format_duration_s sec)
          | Keeper_cadence.Late_by sec ->
              say ~ko:(Format_val.format_duration_s sec ^ " 늦음")
                ~en:(Format_val.format_duration_s sec ^ " late"))
    in
    push_line ~fg:theme.text_primary ~attrs:Attr.none
      (Printf.sprintf "%s · %s" (say ~ko:"다음 예약" ~en:"Next due") next_due_text);
    let push_blank () = rows_acc := `Blank :: !rows_acc in
    (* The one line under a heading without rows. Only a list that was read
       can be called empty. *)
    let push_no_rows ~what ~none = function
      | Observed.Value _ -> push_line ~fg:theme.text_muted ~attrs:Attr.italic none
      | Observed.Loading _ ->
          push_line ~fg:theme.text_muted ~attrs:Attr.italic (say ~ko:"읽는 중" ~en:"Reading")
      | Observed.Absent | Observed.Unreported ->
          push_line ~fg:theme.text_muted ~attrs:Attr.italic
            (say ~ko:"아직 불러오지 않았습니다" ~en:"Not read yet")
      | Observed.Failed failure ->
          let tone, label =
            match Observed.refusal_notice failure with
            | Some notice -> Theme.Status_attention, Say.resolve model.lang notice
            | None ->
                let reason = Ops_common.scrub_secrets_in_text failure.reason in
                ( Theme.Status_critical,
                  say ~ko:(what ^ " 조회 실패: " ^ reason)
                    ~en:(what ^ " read failed: " ^ reason) )
          in
          push_line ~fg:(Theme.status_color theme tone) ~attrs:Attr.none label
    in
    push_blank ();
    push_hairline
      (Format_val.title_with_count
         (Ops_common.say model ~ko:"할당 작업" ~en:"Assigned Tasks")
         (Observed.map (fun _ -> List.length keeper_tasks) model.work.planning));
    if keeper_tasks = [] then
      push_no_rows
        ~what:(say ~ko:"작업" ~en:"Tasks")
        ~none:(say ~ko:"할당된 작업이 없습니다" ~en:"No assigned tasks")
        model.work.planning
    else
      List.iter
        (fun (tk : Wire_tasks.task) ->
          let g, tok, _ = Ops_common.task_badge tk in
          let gl =
            match tk.goal_link with
            | Wire_tasks.Linked gid -> "[" ^ gid ^ "]"
            | Wire_tasks.Unlinked ->
                Glyph.to_utf8 Glyph.Warning_triangle ^ " "
                ^ Ops_common.say model ~ko:"미연결" ~en:"unlinked"
          in
          push_line ~fg:(Theme.status_color theme tok) ~attrs:Attr.none
            (Printf.sprintf "%s %s %s %s" (Glyph.to_utf8 g) tk.id tk.title gl))
        keeper_tasks;
    let total_scheds = List.length keeper_scheds in
    (* With a page left unread, the count, the empty line and the time order
       speak for the pages read only; an earlier schedule may be on the
       next page. *)
    let schedules_read =
      match Observed.to_option model.work.schedules with
      | None -> `Not_read
      | Some ((_ : Wire_schedules.schedule_row list), None) -> `Every_page
      | Some ((_ : Wire_schedules.schedule_row list), Some (_ : string)) -> `Pages_left
    in
    push_blank ();
    push_hairline
      (let heading = Ops_common.say model ~ko:"예약" ~en:"Schedules" in
       match schedules_read with
       | `Not_read -> heading
       | `Every_page -> Printf.sprintf "%s (%d)" heading total_scheds
       | `Pages_left -> Printf.sprintf "%s (%d+)" heading total_scheds);
    if keeper_scheds = [] then
      push_line ~fg:theme.text_muted ~attrs:Attr.italic
        (match schedules_read with
         | `Not_read -> say ~ko:"예약 목록을 아직 불러오지 않았습니다" ~en:"Schedules not read yet"
         | `Every_page -> say ~ko:"등록된 예약이 없습니다" ~en:"No scheduled jobs"
         | `Pages_left -> say ~ko:"불러온 페이지에 예약이 없습니다" ~en:"None on the pages read")
    else (
      (* Today's times read as HH:MM, other days carry their date, as the
         memory timeline writes them. *)
      let instant at =
        Memory_lineage.format_instant ~tz_offset_sec:model.tz_offset_sec
          ~now:now_unix at
      in
      List.iter
        (fun (sc : Wire_schedules.schedule_row) ->
          let wake_txt, wake_tok =
            Ops_common.wake_disposition_text ~lang:model.lang
              sc.last_disposition
          in
          let summary =
            match sc.payload_summary with Some s -> " · " ^ s | None -> ""
          in
          let next =
            match sc.next_due_at_unix with
            | Some at when at >= now_unix ->
                let left = Format_val.format_duration_s (at -. now_unix) in
                Printf.sprintf "%s (%s)" (instant at)
                  (say ~ko:(left ^ " 뒤") ~en:("in " ^ left))
            | Some at ->
                let late = Format_val.format_duration_s (now_unix -. at) in
                Printf.sprintf "%s (%s)" (instant at)
                  (say ~ko:(late ^ " 늦음") ~en:(late ^ " late"))
            | None -> (
                (* The server names no next wake while a wake is being
                   dispatched, recurring schedules included. *)
                match sc.status with
                | Wire_schedules.Sched_running -> say ~ko:"실행 중" ~en:"running now"
                | Wire_schedules.Sched_scheduled | Wire_schedules.Sched_due
                | Wire_schedules.Sched_succeeded | Wire_schedules.Sched_failed
                | Wire_schedules.Sched_cancelled | Wire_schedules.Sched_expired ->
                    say ~ko:"다음 시각 없음" ~en:"no next time")
          in
          let last =
            match sc.last_wake_unix with
            | Some at ->
                Printf.sprintf "%s %s %s" (say ~ko:"마지막" ~en:"last")
                  (instant at) wake_txt
            | None -> wake_txt
          in
          push_line ~fg:(Theme.status_color theme wake_tok) ~attrs:Attr.none
            (Printf.sprintf "%s · %s · %s%s" next sc.recurrence_summary last
               summary))
        (Keeper_cadence.by_next_due keeper_scheds);
      match schedules_read with
      | `Pages_left ->
          push_line ~fg:theme.text_muted ~attrs:Attr.italic
            (say ~ko:"다음 페이지는 불러오지 않음 · 더 이른 예약이 있을 수 있습니다"
               ~en:"More pages not read · an earlier schedule may be there")
      | `Not_read | `Every_page -> ());
    push_blank ();
    push_hairline
      (Format_val.title_with_count
         (Ops_common.say model ~ko:"최근 Board 글" ~en:"Recent Board Posts")
         (Observed.map (fun _ -> List.length keeper_posts) model.knowledge.board));
    if keeper_posts = [] then
      push_no_rows
        ~what:(say ~ko:"Board 글" ~en:"Board posts")
        ~none:(say ~ko:"최근 Board 작성 글 없음" ~en:"No recent Board posts")
        model.knowledge.board
    else
      List.iter
        (fun (p : Wire_board.board_post) ->
          let hearth =
            match p.hearth with Some h -> "#" ^ h | None -> "#all"
          in
          push_line ~fg:theme.text_primary ~attrs:Attr.none
            (Printf.sprintf "%s %s (%s+%d · %dc)" hearth p.title
               (Glyph.to_utf8 Glyph.Delta_up)
               p.score p.comment_count))
        keeper_posts;
    let rows = List.rev !rows_acc in
    let vis_h = Int.max 1 l_content.h in
    let max_skip = Int.max 0 (List.length rows - vis_h) in
    let skip = Int.min max_skip (Int.max 0 model.nav.keeper_detail_scroll_offset) in
    let y = ref l_content.y in
    let bottom = Rect.bottom l_content in
    let body_x = if l_content.w >= 28 then l_content.x + 2 else l_content.x in
    let body_w = Int.max 0 (Rect.right l_content - body_x) in
    List.iter
      (function
        | `Blank ->
            if !y < bottom then incr y
        | `Hairline label ->
            if !y < bottom then begin
              Card.draw_hairline ~pad_x:0 ~bg ~label grid ~rect:l_content ~y:!y
                ~theme;
              incr y
            end
        | `Line (fg, attrs, line) ->
            if !y < bottom then begin
              let st = Style.make ~fg:(Color.of_rgb fg) ~bg ~attrs () in
              ignore
                (Ops_common.put_line ~clip:l_content grid ~x:body_x ~y:!y
                   ~max_w:body_w ~style:st line);
              incr y
            end)
      (List.drop skip rows);
    if not (Rect.is_empty right_rect) then begin
      let panel = Card.pad_inner ~pad_x right_rect in
      let target_opt = Model.wardrobe_target ~keeper:name model in
      let receipt_open =
        match target_opt with
        | Some target -> Option.is_some (Work_store.receipt_book_for target model.work)
        | None -> false
      in
      let wardrobe_open =
        receipt_open
        || Option.is_some model.work.preview_item
        || Option.is_some model.work.wardrobe_scene
        || Option.is_some model.work.portrait_style
      in
      if not wardrobe_open then begin
        let sandbox_h = Int.max 0 (panel.h - (if panel.h >= 3 then 1 else 0)) in
        if sandbox_h >= 2 then
          render_sandbox_summary grid ~theme ~model ~name
            ~rect:{ panel with h = sandbox_h };
        if panel.h >= 3 then begin
          let bal_str =
            Ops_common.keeper_candle_milli ~model name
            |> Option.fold
                 ~none:(Glyph.to_utf8 Glyph.Missing_absent)
                 ~some:Ops_common.format_milli_candles
          in
          let warn_suffix =
            match target_opt with
            | Some _ when not (Rbac.is_allowed model.auth_session Rbac.Workspace_read) ->
                Some (say ~ko:" · 옷장 권한 필요" ~en:" · Wardrobe access required")
            | Some target -> (
                match Work_store.wardrobe_for target model.work with
                | Observed.Failed _ ->
                    Some (say ~ko:" · 옷장 조회 실패" ~en:" · Wardrobe load failed")
                | Observed.Value _ | Observed.Loading _ | Observed.Absent
                | Observed.Unreported ->
                    None)
            | None -> None
          in
          let base_summary =
            say
              ~ko:(Printf.sprintf "%s Candle %s · [S] 옷장 · [%%] 영수증"
                     (Glyph.to_utf8 Glyph.Ai_spark) bal_str)
              ~en:(Printf.sprintf "%s Candle %s · [S] Wardrobe · [%%] Receipts"
                     (Glyph.to_utf8 Glyph.Ai_spark) bal_str)
          in
          let summary, summary_st =
            match warn_suffix with
            | Some w ->
                (base_summary ^ w, Typography.status ~bg theme Theme.Status_attention)
            | None -> (base_summary, Typography.whisper ~bg theme)
          in
          let bar_y = Rect.bottom panel - 1 in
          ignore
            (Ops_common.put_line ~clip:panel grid ~x:panel.x ~y:bar_y
               ~max_w:panel.w ~style:summary_st summary)
        end
      end
      else begin
        let reserve = if panel.h >= 12 then 5 else if panel.h >= 8 then 4 else min 3 (panel.h / 2) in
        let rect = { panel with h = panel.h - reserve } in
        let read = match target_opt with
          | None -> Error (say ~ko:"작업 공간 확인 중" ~en:"Waiting for workspace identity")
          | Some target when Rbac.is_allowed model.auth_session Rbac.Workspace_read ->
              let request_available =
                Rbac_policy.can_chat_with_keeper model.auth_session = Rbac.Allowed
                && Option.is_some (Work_store.wardrobe_request target model.work) in
              (match Work_store.receipt_book_for target model.work with
               | Some book -> Ok (`Book book)
               | None -> Ok (`Wardrobe (Work_store.wardrobe_for target model.work, request_available)))
          | Some _ ->
              let balance = Ops_common.keeper_candle_milli ~model name
                |> Option.fold ~none:"" ~some:(fun amount -> Ops_common.format_milli_candles amount ^ " · ") in
              Error (balance ^ say ~ko:"옷장 조회 권한 필요" ~en:"Wardrobe read access required")
        in
        let wardrobe_h = match read with
          | Ok (`Book book) ->
              Keeper_shop_receipt.draw grid ~rect ~theme ~lang:model.lang book
          | Ok (`Wardrobe (Observed.Value { data; freshness; _ }, request_available)) ->
              Keeper_wardrobe.draw ~time:(if Chat_live_phase.reduce_motion model then None
                  else Some model.freshness.last_wall_unix) ~name ~theme ~lang:model.lang ~preview:model.work.preview_item
                ~portrait_style:model.work.portrait_style ~scene:model.work.wardrobe_scene
                ~memory_scene:(Option.bind model.work.memory_scene (fun (request, state) ->
                  if String.equal request.target.keeper name
                     && Model.wardrobe_target ~keeper:name model = Some request.target
                     && model.work.wardrobe_scene = Some request.scene
                  then Some state else None)) ~freshness ~request_available grid ~rect data
          | Ok (`Wardrobe (((Observed.Loading _ | Observed.Absent | Observed.Unreported
                | Observed.Failed _) as obs), _)) ->
              let h = min 2 rect.h in
              Ops_common.draw_observed_empty grid ~rect:{ rect with h } ~theme ~lang:model.lang obs
                ~empty_msg:(Say.make ~ko:"옷장 정보 없음" ~en:"Wardrobe unavailable");
              h
          | Error caption ->
              ignore (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:rect.y ~max_w:rect.w
                ~style:(Typography.whisper ~bg theme) caption);
              min 1 rect.h
        in
        let sandbox_h = panel.h - wardrobe_h in
        if sandbox_h >= 2 then
          render_sandbox_summary grid ~theme ~model ~name
            ~rect:{ panel with y = panel.y + wardrobe_h; h = sandbox_h }
      end
    end
