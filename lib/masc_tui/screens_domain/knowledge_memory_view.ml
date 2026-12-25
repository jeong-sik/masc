open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* --- 3. Memory (World MVCC Conflicts with Violet/Amber Rails + Stacked_bar Heat) --- *)

let writer_state_display ~lang = function
  | Wire_world_memory.Writer_open ->
      (Glyph.Live_working, Theme.Status_active, Say.make ~ko:"열림" ~en:"Open")
  | Wire_world_memory.Writer_idle ->
      (Glyph.Live_healthy, Theme.Status_ok, Say.make ~ko:"대기 중" ~en:"Idle")
  | Wire_world_memory.Writer_asking ->
      ( Glyph.Action_required
      , Theme.Status_attention
      , Say.make ~ko:"질문 대기" ~en:"Asking" )
  | Wire_world_memory.Writer_resting ->
      ( Glyph.Live_paused
      , Theme.Status_attention
      , Say.make ~ko:"휴식 중" ~en:"Resting" )
  | Wire_world_memory.Writer_refused_at_bottom ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.make ~ko:"하단 거절" ~en:"Refused at bottom" )
  | Wire_world_memory.Writer_booting ->
      ( Glyph.Transport_reconnecting
      , Theme.Status_active
      , Say.make ~ko:"기동 중" ~en:"Booting" )
  | Wire_world_memory.Writer_retired ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.make ~ko:"은퇴" ~en:"Retired" )
  | Wire_world_memory.Writer_stopped reason ->
      ( Glyph.Live_paused
      , Theme.Status_critical
      , Say.make ~ko:("중지: " ^ reason) ~en:("Stopped: " ^ reason) )
  | Wire_world_memory.Writer_no_writer ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.make ~ko:"라이터 없음" ~en:"No writer" )

let briefing_status_display ~lang = function
  | Wire_world_memory.Briefing_current ->
      ( Glyph.Live_healthy
      , Theme.Status_ok
      , Say.resolve lang (Say.make ~ko:"최신" ~en:"Current") )
  | Wire_world_memory.Briefing_missing ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.resolve lang (Say.make ~ko:"미생성" ~en:"Missing") )

let draw_world_and_librarian ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~lang ~(auth_session : Rbac.auth_session) ~(k : Knowledge_state.t)
    ~focused =
  let wm_opt = Observed.to_option k.world_memory in
  let conflicts_n = match wm_opt with Some w -> w.conflicts_count | None -> 0 in
  let badge =
    if conflicts_n > 0 then
      Some
        (H.make_badge ~glyph:Glyph.Action_required ~tone:Theme.Status_attention
           (Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%d 실시간 충돌" conflicts_n)
                 ~en:(Printf.sprintf "%d LIVE CONFLICTS" conflicts_n))))
    else
      Some
        (H.make_badge ~glyph:Glyph.Live_healthy ~tone:Theme.Status_ok
           (Say.resolve lang (Say.make ~ko:"충돌 0" ~en:"0 conflicts")))
  in
  let wm_hotkey =
    if Rbac.is_allowed auth_session Rbac.Admin_only then
      Some
        (Say.resolve lang
           (Say.make ~ko:"[a] 사서 복구 · [A] 상세 · [D] rev고정"
              ~en:"[a] Recover · [A] Act · [D] Pin rev"))
    else None
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused ?hotkey:wm_hotkey
         (Say.resolve lang
            (Say.make ~ko:"공유 기억과 범위" ~en:"Shared memories and scope")))
  in
  let content = H.pad_content ~bp inner in
  if Rect.is_empty content then ()
  else
    let y = ref content.y in
    let bottom = Rect.bottom content in
    match k.world_memory with
    | Observed.Value { data = wm; _ } ->
        let shared =
          if Option.is_some k.world_chart || Option.is_some k.memory_diff_keeper then None
          else List.fold_left (fun best (c : Wire_world_memory.world_claim) ->
            match best with
            | Some (row : Wire_world_memory.world_claim) when row.support_count >= c.support_count -> best
            | Some _ | None -> Some c) None wm.claims in
        (match shared with
         | Some claim when !y < bottom ->
             ignore (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y ~max_w:content.w
               ~style:(H.anchor_style ~theme ()) (H.sanitize_single_line claim.claim));
             incr y;
             if !y < bottom && claim.supporting_keepers <> [] then begin
               ignore (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y ~max_w:content.w
                 ~style:(H.secondary_style ~theme ())
                 (String.concat " · " claim.supporting_keepers));
               incr y
             end
         | Some _ | None -> ());
        if Option.is_none shared && !y < bottom then begin
          let cx = ref content.x in
          let right_e = Rect.right content in
          let put_seg style txt =
            let adv =
              H.put_clipped ~grid ~clip:content ~x:!cx ~y:!y
                ~max_w:(Int.max 0 (right_e - !cx)) ~style txt
            in
            cx := !cx + adv
          in
          let dot_s = H.whisper_style ~theme ~italic:false () in
          put_seg (H.anchor_style ~theme ()) (string_of_int wm.claims_count);
          put_seg (H.secondary_style ~theme ())
            (" " ^ Say.resolve lang (Say.make ~ko:"주장" ~en:"claims"));
          put_seg dot_s Typography.sep_dot;
          put_seg (H.anchor_style ~theme ()) (string_of_int wm.facts_count);
          put_seg (H.secondary_style ~theme ())
            (" " ^ Say.resolve lang (Say.make ~ko:"사실" ~en:"facts"));
          put_seg dot_s Typography.sep_dot;
          let conf_tone =
            if wm.conflicts_count > 0 then Theme.Status_attention
            else Theme.Status_ok
          in
          put_seg
            (H.status_style ~theme ~attrs:Attr.bold conf_tone)
            (Printf.sprintf "%s %d %s"
               (Glyph.to_utf8
                  (if wm.conflicts_count > 0 then Glyph.Action_required
                   else Glyph.Live_healthy))
               wm.conflicts_count
               (Say.resolve lang (Say.make ~ko:"충돌" ~en:"conflicts")));
          incr y
        end;
        (* Row 2: Briefing freshness *)
        if !y < bottom then begin
          let bg_g, bt, bl = briefing_status_display ~lang wm.briefing.status in
          let text_s =
            match wm.briefing.text with
            | Some t -> Typography.sep_dot ^ H.sanitize_single_line t
            | None -> ""
          in
          let prefix =
            Printf.sprintf "%s %s: %s (%d src)" (Glyph.to_utf8 bg_g)
              (Say.resolve lang (Say.make ~ko:"브리핑" ~en:"Briefing"))
              bl wm.briefing.source_ids_count
          in
          let pw =
            H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
              ~max_w:content.w ~style:(H.status_style ~theme bt) prefix
          in
          if content.w - pw > 4 && not (String.equal text_s "") then
            ignore
              (H.put_clipped ~grid ~clip:content ~x:(content.x + pw) ~y:!y
                 ~max_w:(content.w - pw) ~style:(H.whisper_style ~theme ())
                 text_s);
          incr y
        end;
        (* MVCC Conflict A/B Comparison using Violet & Amber Left Rails (ZERO nested boxes!) *)
        let writer_reserve = if bottom - !y >= 6 then 4 else 2 in
        let conflicts = Knowledge_memory_store.filtered_memory_conflicts k in
        if conflicts <> [] && !y + writer_reserve < bottom then begin
          H.draw_divider ~grid ~rect:content ~y:!y ~theme
            ~label:
              (Printf.sprintf "%s %s (%d)"
                 (Glyph.to_utf8 Glyph.Action_required)
                 (Say.resolve lang
                    (Say.make ~ko:"경합 주장 비교" ~en:"Competing Claims"))
                 (List.length conflicts))
            ();
          incr y;
          let conflict_budget = Int.max 0 (bottom - !y - writer_reserve) in
          let two_line_claims = conflict_budget >= 5 in
          let max_conflicts = if conflict_budget >= 11 then 2 else 1 in
          let total_c = List.length conflicts in
          let sel_c_opt =
            if k.selected_index >= 0 && k.selected_index < total_c then
              Some k.selected_index
            else None
          in
          let start_c, _ =
            Table.compute_viewport ~total_rows:total_c
              ~viewport_rows:max_conflicts ~scroll:k.scroll_offset
              ~selected:sel_c_opt
          in
          List.iteri
            (fun local_i (c : Wire_world_memory.memory_conflict) ->
              let idx = start_c + local_i in
              if !y + writer_reserve < bottom then begin
                let is_sel = Option.equal Int.equal sel_c_opt (Some idx) in
                let row_bg =
                  if is_sel then H.selected_row_bg ~theme ~focused
                  else theme.surface_1
                in
                if is_sel then begin
                  let r_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1
                  in
                  H.paint_selected_row_bg ~grid ~clip:content ~row_rect:r_rect
                    ~theme ~focused ~tone:Theme.Status_attention ()
                end;
                let prefix =
                  if is_sel && focused then Glyph.to_utf8 Glyph.Focus_caret ^ " "
                  else ""
                in
                let hdr =
                  Printf.sprintf "%s%s #%s (%d) %s" prefix
                    (Glyph.to_utf8 Glyph.Action_required)
                    (H.short_hash ~len:8 c.conflict_id)
                    c.member_count c.description
                in
                let hdr_style =
                  if is_sel then
                    H.row_text_style ~theme ~selected:true ~focused ~bg:row_bg
                  else
                    H.status_style ~theme ~bg:row_bg ~attrs:Attr.bold
                      Theme.Status_attention
                in
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:(content.x + 2) ~y:!y
                     ~max_w:(Int.max 0 (content.w - 2))
                     ~style:hdr_style hdr);
                incr y;
                let draw_claim_rail ~tag ~tone
                    (cl : Wire_world_memory.competing_claim) =
                  if !y + writer_reserve < bottom then begin
                    let rows_used =
                      if two_line_claims && !y + 1 + writer_reserve < bottom
                      then 2
                      else 1
                    in
                    Card.draw_left_rail ~tone grid ~x:content.x ~y:!y
                      ~h:rows_used ~theme;
                    let orig = cl.origin in
                    let txt = H.sanitize_single_line cl.claim in
                    let tx = content.x + 2 in
                    let tw = Int.max 0 (content.w - 2) in
                    if rows_used >= 2 then begin
                      let head_left =
                        Printf.sprintf "%s · @%s" tag cl.keeper_id
                      in
                      let head_meta =
                        Printf.sprintf "%s · %s" orig
                          (H.short_hash ~len:6 cl.claim_sha256)
                      in
                      let adv =
                        H.put_clipped ~grid ~clip:content ~x:tx ~y:!y ~max_w:tw
                          ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                          head_left
                      in
                      if tw - adv > 6 then
                        ignore
                          (H.put_right ~grid ~clip:content
                             ~right_x:(Rect.right content) ~y:!y
                             ~max_w:(tw - adv - 2)
                             ~style:(H.whisper_style ~theme ()) head_meta);
                      incr y;
                      if !y < bottom then begin
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:tx ~y:!y
                             ~max_w:tw ~style:(H.text_style ~theme ()) txt);
                        incr y
                      end
                    end
                    else begin
                      let prefix =
                        Printf.sprintf "%s · @%s: " tag cl.keeper_id
                      in
                      let adv =
                        H.put_clipped ~grid ~clip:content ~x:tx ~y:!y ~max_w:tw
                          ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                          prefix
                      in
                      if tw - adv > 2 then
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:(tx + adv) ~y:!y
                             ~max_w:(tw - adv) ~style:(H.text_style ~theme ())
                             txt);
                      incr y
                    end
                  end
                in
                match c.competing_claims with
                | a :: b :: _ ->
                    draw_claim_rail ~tag:"A" ~tone:Theme.Status_ai a;
                    draw_claim_rail ~tag:"B" ~tone:Theme.Status_attention b
                | [ a ] -> draw_claim_rail ~tag:"A" ~tone:Theme.Status_ai a
                | [] -> ()
              end)
            (List.drop start_c conflicts |> List.take max_conflicts)
        end
        else if
          wm.active_conflicts <> []
          && not (String.equal (String.trim k.filter_query) "")
          && !y + writer_reserve < bottom
        then begin
          ignore
            (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
               ~max_w:content.w ~style:(H.whisper_style ~theme ())
               (Say.resolve lang
                  (Say.make ~ko:"필터에 일치하는 경합 충돌 없음"
                     ~en:"No competing conflicts match filter")));
          incr y
        end;
        (* Librarian Writer Health & Real Server /memory/act Recovery Acts *)
        if !y < bottom then begin
          H.draw_divider ~grid ~rect:content ~y:!y ~theme
            ~label:
              (Say.resolve lang
                 (Say.make ~ko:"사서 기록기 · 기억 복구"
                    ~en:"Librarian Writers & Recovery"))
            ();
          incr y
        end;
        let available_tokens =
          match wm.librarian_writers with
          | Wire_world_memory.Writers_none_in_process ->
              if !y < bottom then begin
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(H.whisper_style ~theme ())
                     (Say.resolve lang
                        (Say.make ~ko:"○ 프로세스 내 활성 사서 기록기 없음"
                           ~en:"○ No in-process Librarian writers")));
                incr y
              end;
              []
          | Wire_world_memory.Writers_running { error_count; warn_count; keepers } ->
              if !y < bottom then begin
                let tone =
                  if error_count > 0 then Theme.Status_critical
                  else if warn_count > 0 then Theme.Status_attention
                  else Theme.Status_ok
                in
                let hdr =
                  Printf.sprintf "%s %s: %d · err %d · warn %d"
                    (Glyph.to_utf8 Glyph.Live_healthy)
                    (Say.resolve lang (Say.make ~ko:"기록기" ~en:"Writers"))
                    (List.length keepers) error_count warn_count
                in
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                     hdr);
                incr y
              end;
              let visible_writers = Knowledge_memory_store.filtered_librarian_writers k in
              let n_conflicts = List.length conflicts in
              let scope_entries =
                if visible_writers = [] then []
                else
                  `World
                  :: List.map (fun w -> `Writer w) visible_writers
              in
              let total_s = List.length scope_entries in
              let reserve_acts = 2 in
              let max_w = Int.max 0 (bottom - !y - reserve_acts) in
              let sel_s_idx =
                if total_s > 0 && k.selected_index >= n_conflicts then
                  Some (Text_util.clamp_index total_s (k.selected_index - n_conflicts))
                else None
              in
              let start_s, _ =
                Table.compute_viewport ~total_rows:total_s
                  ~viewport_rows:(Int.max 1 max_w)
                  ~scroll:(Int.max 0 (k.scroll_offset - n_conflicts))
                  ~selected:sel_s_idx
              in
              List.iteri
                (fun local_i entry ->
                  let abs_s = start_s + local_i in
                  if !y < bottom - reserve_acts then begin
                    let is_sel =
                      Option.equal Int.equal sel_s_idx (Some abs_s)
                    in
                    let row_bg =
                      if is_sel then H.selected_row_bg ~theme ~focused
                      else theme.surface_1
                    in
                    if is_sel then
                      H.paint_selected_row_bg ~grid ~clip:content
                        ~row_rect:
                          (Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
                        ~theme ~focused ();
                    (match entry with
                    | `World ->
                        let is_active = Option.is_none k.memory_diff_keeper in
                        let mark =
                          if is_active then Glyph.to_utf8 Glyph.Live_healthy
                          else Glyph.to_utf8 Glyph.Live_idle
                        in
                        let left_s =
                          Printf.sprintf "%s %s" mark
                            (Say.resolve lang
                               (Say.make ~ko:"월드 메모리 (전체)"
                                  ~en:"World Memory (Global)"))
                        in
                        let tone =
                          if is_active then Theme.Status_active
                          else Theme.Status_historical
                        in
                        let st =
                          if is_sel then
                            H.row_text_style ~theme ~selected:true ~focused
                              ~bg:row_bg
                          else
                            H.status_style ~theme ~bg:row_bg
                              ~attrs:(if is_active then Attr.bold else Attr.none)
                              tone
                        in
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:(content.x + 2)
                             ~y:!y
                             ~max_w:(Int.max 0 (content.w - 2))
                             ~style:st left_s)
                    | `Writer (w : Wire_world_memory.librarian_writer_row) ->
                        let is_active =
                          Option.equal String.equal k.memory_diff_keeper
                            (Some w.keeper)
                        in
                        let g, tone, lbl = writer_state_display ~lang w.state in
                        let snap_s =
                          match w.snapshot_file with
                          | Some (Wire_world_memory.Snapshot_file_present { sha; _ })
                            ->
                              let short =
                                if String.length sha > 8 then String.sub sha 0 8
                                else sha
                              in
                              " · snap:" ^ short
                          | Some (Wire_world_memory.Snapshot_file_fault f) ->
                              " · snap:" ^ f
                          | None -> ""
                        in
                        let acts_s =
                          match w.available_act_tokens with
                          | [] -> ""
                          | xs -> String.concat ", " xs
                        in
                        let scope_mark = if is_active then "▸ " else "" in
                        let left_s =
                          Printf.sprintf "%s%s %s · %s%s" scope_mark
                            (Glyph.to_utf8 g) w.keeper (Say.resolve lang lbl)
                            snap_s
                        in
                        let tx = content.x + 2 in
                        let st =
                          if is_sel then
                            H.row_text_style ~theme ~selected:true ~focused
                              ~bg:row_bg
                          else
                            H.status_style ~theme ~bg:row_bg
                              ~attrs:(if is_active then Attr.bold else Attr.none)
                              tone
                        in
                        H.put_left_right ~grid ~clip:content ~x:tx
                          ~right_x:(Rect.right content) ~y:!y ~min_left:10
                          ~left_style:st
                          ~right_style:(H.whisper_style ~theme ~bg:row_bg ())
                          ~left:left_s ~right:acts_s ());
                    incr y
                  end)
                (List.drop start_s scope_entries |> List.take max_w);
              List.concat_map
                (fun (w : Wire_world_memory.librarian_writer_row) ->
                  w.available_act_tokens)
                keepers
              |> Knowledge_board_view.unique_strings
        in
        let keeper_diff_tokens =
          match Observed.to_option (Knowledge_memory_store.current_memory_diff k) with
          | None -> []
          | Some { body = Wire_memory_diff.World_diff _; _ } -> []
          | Some { body = Wire_memory_diff.Keeper_diff { writer_status; _ }; _ } -> (
              match writer_status with
              | Some
                  (Wire_memory_diff.Keeper_writer_active
                     { state = _; available_act_tokens; snapshot_file = _ }) ->
                  available_act_tokens
              | Some
                  ( Wire_memory_diff.Keeper_writer_none_in_process
                  | Wire_memory_diff.Keeper_writer_none )
              | None ->
                  [])
        in
        let available_tokens =
          Knowledge_board_view.unique_strings (available_tokens @ keeper_diff_tokens)
        in
        if !y < bottom then begin
          let act_specs =
            [
              ("resume", Say.make ~ko:"재개" ~en:"Resume");
              ("adopt", Say.make ~ko:"수용" ~en:"Adopt");
              ("restart_reading", Say.make ~ko:"다시 읽기" ~en:"Restart Reading");
              ("skip_item", Say.make ~ko:"항목 건너뛰기" ~en:"Skip Item");
              ("skip_line", Say.make ~ko:"줄 건너뛰기" ~en:"Skip Line");
            ]
          in
          if available_tokens = [] then
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(H.whisper_style ~theme ())
                 (Say.resolve lang
                    (Say.make
                       ~ko:"복구 액션: 대기 중인 복구 없음 (재개 · 수용 · 다시 읽기 · 건너뛰기)"
                       ~en:"Recovery: no actions needed (Resume · Adopt · Restart · Skip)")))
          else begin
            let act_pills =
              List.map
                (fun (tok, label_say) ->
                  let avail =
                    List.exists
                      (fun t -> String.equal (String.lowercase_ascii t) tok)
                      available_tokens
                  in
                  {
                    H.label = Say.resolve lang label_say;
                    active = avail;
                    tone =
                      Some
                        (if avail then Theme.Status_active
                         else Theme.Status_historical);
                    glyph = None;
                  })
                act_specs
            in
            let act_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
            ignore
              (H.draw_pills ~grid ~rect:act_rect ~theme ~bg:theme.surface_1
                 act_pills)
          end;
          incr y
        end;
        (match k.last_memory_act_answer with
         | Some (kp, ans) when !y < bottom ->
             let tone, summary =
               match ans with
               | Wire_world_memory.Memory_act_done st ->
                   let _, t, l = writer_state_display ~lang st in
                   (t, Printf.sprintf "%s -> %s" kp (Say.resolve lang l))
               | Wire_world_memory.Memory_act_refused { code; detail } ->
                   let d = match detail with Some s -> " · " ^ s | None -> "" in
                   ( Theme.Status_attention
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 거절됨: %s%s" kp code d)
                          ~en:(Printf.sprintf "%s refused: %s%s" kp code d)) )
               | Wire_world_memory.Memory_act_invalid msg ->
                   ( Theme.Status_critical
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 형식 오류: %s" kp msg)
                          ~en:(Printf.sprintf "%s invalid: %s" kp msg)) )
               | Wire_world_memory.Memory_act_no_writer ->
                   ( Theme.Status_historical
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 작성기 없음" kp)
                          ~en:(Printf.sprintf "%s no writer" kp)) )
             in
             ignore
               (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                  ~max_w:content.w ~style:(H.status_style ~theme tone) summary)
         | Some _ | None -> ())
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang obs

let draw_temporal_memory_diff ~(model : Model.t) ~grid ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp ~lang ~now_unix
    ~(k : Knowledge_state.t) ~focused =
  let scope_str =
    match k.memory_diff_keeper with
    | None -> Say.resolve lang (Say.make ~ko:"월드 메모리" ~en:"World Memory")
    | Some kp -> kp
  in
  let win_str =
    match k.memory_diff_window with
    | Knowledge_state.Window_24h -> "24h"
    | Knowledge_state.Window_7d -> "7d"
    | Knowledge_state.Window_30d -> "30d"
    | Knowledge_state.Window_revs { from_rev; to_rev } ->
        Printf.sprintf "rev %d->%d" from_rev to_rev
  in
  let pinned = Knowledge_memory_store.is_memory_diff_pinned k in
  let title, hotkey =
    match k.memory_diff_keeper with
    | Some _ ->
        ( Say.resolve lang
            (Say.make ~ko:"Keeper 기억 탐색기" ~en:"Keeper Memory Explorer")
        , if pinned then
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[w/Esc] 고정 해제 · [M] 차트"
                    ~en:"[w/Esc] Unpin · [M] Chart"))
          else None )
    | None ->
        ( Say.resolve lang
            (Say.make ~ko:"세계 기억" ~en:"World Memory")
        , Some
            (Say.resolve lang
               (if pinned then
                  Say.make ~ko:"[w/Esc] 고정 해제 · [M] 목록/차트"
                    ~en:"[w/Esc] Unpin · [M] List/charts"
                else
                  Say.make ~ko:"[w] 기간 · [m] 범위 · [M] 목록/차트"
                    ~en:"[w] Window · [m] Scope · [M] List/charts")) )
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~subtitle:(Printf.sprintf "%s · %s" scope_str win_str)
         ?hotkey title)
  in
  let content = H.pad_content ~bp inner in
  if Rect.is_empty content then ()
  else
    match k.memory_diff_keeper with
    | Some keeper ->
        Masc_tui_screens_core.Memory_explorer.render_keeper_memory ~grid
          ~rect:content ~theme ~bp ~model ~keeper ~focused
          ~diff_scroll:k.diff_scroll_offset
    | None ->
        Masc_tui_screens_core.Memory_explorer.render_world_diff_body ~grid
          ~rect:content ~theme ~lang ~now:model.freshness.last_mono ~now_unix ~k ~focused
          ~diff_scroll:k.diff_scroll_offset

let draw_memory_subview_card ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~lang ~(k : Knowledge_state.t) ~focused =
  let title =
    match k.memory_subview with
    | Knowledge_state.Mem_health_ledger ->
        Say.resolve lang
          (Say.make ~ko:"기억 상태 · 작업 공간 원장"
             ~en:"Memory Health & Workspace Ledger")
    | Knowledge_state.Mem_context ->
        Say.resolve lang
          (Say.make ~ko:"공유 기억 컨텍스트"
             ~en:"Shared Memory Context")
    | Knowledge_state.Mem_diff_flow ->
        Say.resolve lang (Say.make ~ko:"기억 Diff" ~en:"Memory Diff")
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[v] 하위뷰 · [↑↓] 스크롤 · [r] 새로고침"
                 ~en:"[v] View · [↑↓] Scroll · [r] Refresh"))
         title)
  in
  let content = H.pad_content ~bp inner in
  if not (Rect.is_empty content) then begin
    let lines =
      Memory_detail_lines.knowledge_memory_subview_lines ~width:content.w k
    in
    let max_skip = Int.max 0 (List.length lines - content.h) in
    let skip = Int.min max_skip (Int.max 0 k.memory_subview_scroll) in
    let bg = Color.of_rgb theme.surface_1 in
    let y = ref content.y and bot = Rect.bottom content in
    List.iter
      (fun (ln : Detail_text.styled_line) ->
        if !y < bot then begin
          let put st =
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:st ln.text)
          in
          (match ln.tone with
          | Detail_text.Line_section ->
              Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                ~y:!y ~theme
          | Detail_text.Line_accent ->
              put (H.accent_style ~theme ~attrs:Attr.bold ())
          | Detail_text.Line_error ->
              put (H.status_style ~theme Theme.Status_critical)
          | Detail_text.Line_warn ->
              put (H.status_style ~theme Theme.Status_attention)
          | Detail_text.Line_ok -> put (H.status_style ~theme Theme.Status_ok)
          | Detail_text.Line_plain | Detail_text.Line_selected ->
              put (H.text_style ~theme ()));
          incr y
        end)
      (List.drop skip lines)
  end

let render_memory ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let now_unix = model.freshness.last_wall_unix in
  let top_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let scope_label =
    match k.memory_diff_keeper with
    | None -> Say.resolve lang (Say.make ~ko:"범위: 월드" ~en:"Scope: World")
    | Some kp ->
        Say.resolve lang
          (Say.make ~ko:("범위: " ^ kp) ~en:("Scope: " ^ kp))
  in
  let rev_pill_label, rev_active =
    match k.memory_diff_window with
    | Knowledge_state.Window_revs { from_rev; to_rev } ->
        (Printf.sprintf "rev %d → %d" from_rev to_rev, true)
    | Knowledge_state.Window_24h
    | Knowledge_state.Window_7d
    | Knowledge_state.Window_30d ->
        ("rev A→B", false)
  in
  let pills =
    [
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"기억 읽기" ~en:"Memories");
        active =
          Knowledge_state.equal_memory_subview k.memory_subview
            Knowledge_state.Mem_diff_flow;
        tone = Some Theme.Status_active;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"헬스·원장" ~en:"Health & Ledger");
        active =
          Knowledge_state.equal_memory_subview k.memory_subview
            Knowledge_state.Mem_health_ledger;
        tone = Some Theme.Status_ok;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"컨텍스트" ~en:"Context");
        active =
          Knowledge_state.equal_memory_subview k.memory_subview
            Knowledge_state.Mem_context;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
      {
        H.label = scope_label;
        active = true;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
      {
        H.label = "24h";
        active =
          Knowledge_state.equal_memory_diff_window k.memory_diff_window
            Knowledge_state.Window_24h;
        tone = None;
        glyph = None;
      };
      {
        H.label = "7d";
        active =
          Knowledge_state.equal_memory_diff_window k.memory_diff_window
            Knowledge_state.Window_7d;
        tone = None;
        glyph = None;
      };
      {
        H.label = "30d";
        active =
          Knowledge_state.equal_memory_diff_window k.memory_diff_window
            Knowledge_state.Window_30d;
        tone = None;
        glyph = None;
      };
      {
        H.label = rev_pill_label;
        active = rev_active;
        tone = None;
        glyph = None;
      };
    ]
  in
  ignore
    (H.draw_pills ~grid ~rect:top_rect ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"[v] 하위뷰 · [M] 차트 · [w] 기간"
               ~en:"[v] View · [M] Flow · [w] Window"))
       pills);
  let diagram_open =
    match k.memory_diagram with
    | Some d ->
        Knowledge_memory_store.memory_diagram_matches_scope
          ~keeper_opt:k.memory_diff_keeper d
    | None -> false
  in
  let draw_right ~rect ~focused =
    if diagram_open then
      draw_temporal_memory_diff ~model ~grid ~cache ~rect
        ~theme ~bp ~lang ~now_unix ~k ~focused
    else
      match k.memory_subview with
      | Knowledge_state.Mem_diff_flow ->
          draw_temporal_memory_diff ~model ~grid ~cache ~rect
            ~theme ~bp ~lang ~now_unix ~k ~focused
      | Knowledge_state.Mem_health_ledger | Knowledge_state.Mem_context ->
          draw_memory_subview_card ~grid ~cache ~rect ~theme ~bp ~lang ~k ~focused
  in
  if Model.is_zoomed_active model || diagram_open then
    draw_right ~rect:body_rect ~focused:(Pane_focus.body_has_focus model)
  else
    let left_rect, right_rect =
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.48
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.48 bp body_rect
    in
    draw_world_and_librarian ~grid ~cache ~rect:left_rect ~theme ~bp ~lang
      ~auth_session:model.auth_session ~k ~focused:(Pane_focus.pane_focused model 0);
    draw_right ~rect:right_rect ~focused:(Pane_focus.pane_focused model 1)
