open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers
module Inspection = Sandbox_inspection
module Sandbox = Masc_tui_screens_core.Render_util

let shim_parity_display ?(lang = Say.Lang_en) = function
  | Wire_infra.Shim_matched id ->
      (Glyph.Check_mark, Theme.Status_ok, "match " ^ H.short_hash ~len:7 id)
  | Wire_infra.Shim_mismatch { shim_identity; _ } ->
      ( Glyph.Warning_triangle
      , Theme.Status_attention
      , "mismatch " ^ H.short_hash ~len:7 shim_identity )
  | Wire_infra.Shim_undeclared ->
      let lbl =
        Say.resolve lang (Say.make ~ko:"심 미보고" ~en:"Shim unreported")
      in
      (Glyph.Missing_absent, Theme.Status_historical, lbl)
  | Wire_infra.Shim_unavailable reason ->
      (Glyph.Live_failing, Theme.Status_critical, reason)

let keeper_company_of ~(model : Model.t) keeper =
  match Fleet_state.find_keeper ~name:keeper model.fleet with
  | Some k when not (String.equal (String.trim k.company) "") -> k.company
  | Some _ | None ->
      Option.value ~default:"ungrouped"
        (Wire_keepers_roster.classify_company_single ~group:None keeper)

(* One cleanup result in the inspector: what it did, and when. *)
let cleanup_text ~lang ~now_unix = function
  | Inspection.Not_run_yet ->
      ( Say.resolve lang
          (Say.make ~ko:"서버가 켜진 뒤 정리한 적 없음"
             ~en:"not run since the server started")
      , Theme.Status_historical )
  | Inspection.Declaration_unread reason ->
      ( Say.resolve lang
          (Say.make ~ko:"선언을 읽지 못함" ~en:"declaration unread")
        ^ " · " ^ reason
      , Theme.Status_attention )
  | Inspection.Still_running ->
      ( Say.resolve lang
          (Say.make ~ko:"앞선 정리가 아직 안 끝남"
             ~en:"the earlier cleanup has not returned")
      , Theme.Status_attention )
  | Inspection.Finished result ->
      let step =
        match result.cr_step with
        | Cs_guest_builds -> Say.make ~ko:"빌드 결과" ~en:"build output"
        | Cs_remote_workspace -> Say.make ~ko:"원격 작업 폴더" ~en:"remote workspace"
      in
      let outcome =
        match result.cr_outcome with
        | Co_reclaimed ->
            let count n ko en =
              match n with
              | None -> []
              | Some n -> [ Printf.sprintf "%s %d" (Say.resolve lang (Say.make ~ko ~en)) n ]
            in
            count result.cr_removed "지움" "removed"
            @ (match result.cr_not_removed with
               | None | Some 0 -> []
               | Some _ as left -> count left "못 지움" "not removed")
            |> String.concat " · "
        | Co_deferred ->
            Say.resolve lang (Say.make ~ko:"바빠서 미룸" ~en:"deferred, busy")
        | Co_not_running ->
            Say.resolve lang (Say.make ~ko:"게스트가 꺼져 있음" ~en:"guest not running")
        | Co_failed ->
            Say.resolve lang (Say.make ~ko:"실패" ~en:"failed")
            ^ Option.fold ~none:"" ~some:(fun reason -> " · " ^ reason) result.cr_reason
      in
      ( String.concat " · "
          [ H.format_age ~now_unix result.cr_finished_at
          ; Say.resolve lang step
          ; outcome ]
      , if result.cr_needs_look then Theme.Status_attention
        else Theme.Status_historical )

let draw_sandbox_inspector_body ~row ?(scroll = 0) ~(layout : Inspection.layout) ~grid ~(inner : Rect.t)
    ~(theme : Theme.t) ~bp ~lang ~(model : Model.t) (entry : Infra_store.sandbox_entry)
    =
  if Rect.is_empty inner then ()
  else
    let keeper = Wire_infra.sandbox_keeper entry in
    let company = keeper_company_of ~model keeper in
    let pad_x = H.pad_x ~bp inner in
    let bg = Color.of_rgb theme.surface_1 in
    (* Section 1: Elevated Identity Header Band (surface_2, full-bleed on inner) *)
    let status = Sandbox.sandbox_status ~lang row in
    let right_status =
      let prefix = Option.fold ~none:"" ~some:(fun g -> Glyph.to_utf8 g ^ " ") status.glyph in
      prefix ^ status.state ^ " · " ^ status.tag
    in
    let sub_line =
      let detail =
        match entry with
        | Wire_infra.Sandbox_microvm g -> g.guest_name ^ " · " ^ g.backend
        | Wire_infra.Sandbox_ssh_keeper { pool; _ } ->
            pool.pool_name ^ " (" ^ pool.unix_user ^ ")"
        | Wire_infra.Sandbox_ssh_unbound u -> Option.value ~default:u.backend u.remote_endpoint
        | Wire_infra.Sandbox_docker d -> d.backend ^ " · " ^ Inspection.network_mode d.network_mode
      in
      company ^ " · " ^ detail
    in
    let band_h = layout.band_height in
    Card.draw_section_band ~pad_x grid
      ~rect:(Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:band_h)
      ~theme ~left_title:keeper ~right_meta:right_status
      ?subtitle:(if band_h >= 2 then Some sub_line else None)
      ();
    let content =
      Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
        ~h:(Int.max 0 (inner.h - band_h))
      |> H.pad_content ~bp
    in
    if Rect.is_empty content then ()
    else
      let y = ref content.y in
      let bottom = Rect.bottom content in
      let body_x = content.x in
      let body_w = content.w in
      let key_w = if body_w >= 34 then 10 else 8 in
      let put_row ?value_style key value =
        if !y < bottom then begin
          H.put_kv ~grid ~clip:content ~x:body_x ~y:!y ~max_w:body_w
            ~theme ~key_w ~key ?value_style value;
          incr y
        end
      in
      let draw_row = function
      | Inspection.Spacer -> incr y
      | Heading section ->
          let label =
            match section with
            | Inspection.Resources -> Say.make ~ko:"리소스 · 연결" ~en:"Resources and connection"
            | Metrics -> Say.make ~ko:"24시간 도구 실행" ~en:"Tool calls in 24 hours"
            | Events -> Say.make ~ko:"최근 로그 · 이벤트" ~en:"Recent logs and events"
          in
          H.draw_divider ~grid ~rect:content ~y:!y ~theme ~label:(Say.resolve lang label) ();
          incr y
      | Guest g ->
          put_row
            (Say.resolve lang (Say.make ~ko:"호스트/VM" ~en:"Host/VM"))
            (Printf.sprintf "%s (%s)" g.guest_name g.backend)
      | Socket status ->
          let sg, st, sl = Sandbox.sandbox_socket ~lang status in
          let sock_detail =
            match status with
            | Wire_infra.Socket_present { path_basename = Some b }
            | Wire_infra.Socket_absent { path_basename = Some b } ->
                " · " ^ b
            | Wire_infra.Socket_present { path_basename = None }
            | Wire_infra.Socket_absent { path_basename = None } ->
                ""
            | Wire_infra.Socket_non_socket { file_kind = Some fk } -> " · " ^ fk
            | Wire_infra.Socket_non_socket { file_kind = None } -> ""
            | Wire_infra.Socket_unreadable { detail = Some d } -> " · " ^ d
            | Wire_infra.Socket_unreadable { detail = None } -> ""
          in
          put_row
            ~value_style:(H.status_style ~theme st)
            (Say.resolve lang (Say.make ~ko:"소켓" ~en:"Socket"))
            (Printf.sprintf "%s %s%s" (Glyph.to_utf8 sg) sl sock_detail)
      | Shim parity ->
          let shg, sht, shl =
            shim_parity_display ~lang parity
          in
          put_row
            ~value_style:(H.status_style ~theme sht)
            (Say.resolve lang (Say.make ~ko:"심/패리티" ~en:"Shim"))
            (Printf.sprintf "%s %s" (Glyph.to_utf8 shg) shl)
      | Allocation g ->
          let ram_s =
            let v =
              Format_val.format_observed Format_val.Count
                (Observed.map float_of_int g.memory_mib)
                ~lang
            in
            if Observed.is_value g.memory_mib then v ^ " MiB" else v
          in
          put_row
            (Say.resolve lang (Say.make ~ko:"네트워크" ~en:"Network"))
            (Printf.sprintf "%s · CPU %s · RAM %s"
               (Inspection.network_mode g.network_mode)
               (Format_val.format_observed Format_val.Count
                  (Observed.map float_of_int g.cpus)
                  ~lang)
               ram_s)
      | Volume volume ->
          let vol_style, vol_txt =
            match volume with
            | Wire_infra.Volume_declared name ->
                ( H.status_style ~theme Theme.Status_historical
                , name )
            | Wire_infra.Volume_invalid reason ->
                ( H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention
                , Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ reason )
          in
          put_row ~value_style:vol_style
            (Say.resolve lang (Say.make ~ko:"볼륨" ~en:"Volume"))
            vol_txt
      | Pool pool ->
          put_row
            (Say.resolve lang (Say.make ~ko:"호스트/풀" ~en:"Host/Pool"))
            (Printf.sprintf "%s (%s:%d)" pool.pool_name pool.host pool.port)
      | Account pool ->
          put_row
            (Say.resolve lang (Say.make ~ko:"계정" ~en:"Account"))
            (Printf.sprintf "%s · %s%s" pool.unix_user pool.remote_root
               (if pool.private_home then
                  Say.resolve lang (Say.make ~ko:" (개인)" ~en:" (priv)")
                else ""))
      | Reachability reachability ->
          let r_style, r_txt =
            match reachability with
            | Wire_infra.Ssh_reachable { rtt_ms; _ }
              when (match row with Infra_store.Retained _ -> true
                                | Infra_store.Reported _ | Infra_store.Declared _ -> false) ->
                ( H.status_style ~theme Theme.Status_historical
                , Printf.sprintf "%s · %s"
                    (Say.resolve lang (Say.make ~ko:"이전 관측" ~en:"previous"))
                    (Format_val.format_value Format_val.Milliseconds rtt_ms) )
            | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                ( H.status_style ~theme Theme.Status_ok
                , Printf.sprintf "%s %s · %s"
                    (Glyph.to_utf8 Glyph.Live_healthy)
                    (Say.resolve lang (Say.make ~ko:"연결 가능" ~en:"reachable"))
                    (Format_val.format_value Format_val.Milliseconds rtt_ms) )
            | Wire_infra.Ssh_unreachable { detail; _ } ->
                ( H.status_style ~theme Theme.Status_critical
                , Glyph.to_utf8 Glyph.Live_failing ^ " " ^ detail )
            | Wire_infra.Ssh_probe_pending ->
                ( H.status_style ~theme Theme.Status_active
                , Glyph.to_utf8 Glyph.Transport_reconnecting
                  ^ Say.resolve lang (Say.make ~ko:" 점검 중" ~en:" probing") )
          in
          put_row ~value_style:r_style "SSH" r_txt
      | Sessions pool ->
          if !y < bottom then begin
            let sess_lbl =
              Say.resolve lang (Say.make ~ko:"풀 세션" ~en:"Sessions")
            in
            let active_opt = Observed.to_option pool.active_sessions in
            let sess_txt =
              let active_s =
                Format_val.format_observed Format_val.Count
                  (Observed.map float_of_int pool.active_sessions)
                  ~lang
              in
              if Observed.is_value pool.active_sessions then
                Printf.sprintf "%s/%d" active_s pool.max_sessions
              else if pool.max_sessions > 0 then
                Printf.sprintf "%s (max %d)" active_s pool.max_sessions
              else active_s
            in
            let bw = 10 in
            let draw_bar =
              Option.is_some active_opt && pool.max_sessions > 0 && body_w >= 38
            in
            let kv_max_w =
              if draw_bar then Int.max 0 (body_w - bw - 1) else body_w
            in
            H.put_kv ~grid ~clip:content ~x:body_x ~y:!y ~max_w:kv_max_w
              ~theme ~key_w ~key:sess_lbl sess_txt;
            (match active_opt with
             | Some a when draw_bar ->
                 ignore
                   (Chart.draw_ratio_bar_run ~clip:content grid
                      ~x:(Rect.right content - bw) ~y:!y ~width:bw ~theme ~bg
                      ~unicode:true ~gradient:Chart.Gradient.Thermal
                      ~ratio:(float_of_int a /. float_of_int pool.max_sessions))
             | Some _ | None -> ());
            incr y
          end
      | Dispatch dispatch ->
          let disp = H.json_kv_summary dispatch in
          if disp <> [] then
            put_row
              (Say.resolve lang (Say.make ~ko:"최근 디스패치" ~en:"Dispatch"))
              (disp
              |> List.map (fun (k, v) -> k ^ "=" ^ v)
              |> String.concat " · ")
      | Backend backend ->
          put_row (Say.resolve lang (Say.make ~ko:"백엔드" ~en:"Backend")) backend
      | Binding state ->
          put_row ~value_style:(H.status_style ~theme Theme.Status_attention)
            (Say.resolve lang (Say.make ~ko:"바인딩" ~en:"Binding")) state
      | Endpoint name ->
          put_row (Say.resolve lang (Say.make ~ko:"엔드포인트" ~en:"Endpoint")) name
      | Network mode ->
          put_row (Say.resolve lang (Say.make ~ko:"네트워크" ~en:"Network"))
            (Inspection.network_mode mode)
      | Cleanup cleanup ->
          let text, tone =
            cleanup_text ~lang ~now_unix:model.freshness.last_wall_unix cleanup
          in
          put_row ~value_style:(H.status_style ~theme tone)
            (Say.resolve lang (Say.make ~ko:"정리" ~en:"Cleanup"))
            (H.sanitize_single_line text)
      | Metrics_unavailable why ->
          put_row ~value_style:(H.status_style ~theme Theme.Status_attention)
            (Say.resolve lang (Say.make ~ko:"관측 불가" ~en:"Unavailable"))
            (Say.resolve lang (Inspection.absence_label why))
      | Attributed_only_note ->
          put_row (Say.resolve lang (Say.make ~ko:"범위" ~en:"Coverage"))
            (Say.resolve lang Inspection.coverage_note)
      | Calls m ->
          let fail_rate =
            Wire_tool_series.failure_percent
              ~calls:m.calls ~failures:m.failures ~deferred:m.deferred
          in
          let fail_tone =
            if Option.is_none fail_rate then Theme.Status_historical
            else if m.failures = 0 then Theme.Status_ok else Theme.Status_attention
          in
          let calls_s = Inspection.calls_label ~lang m in
          let bw = 8 in
          let draw_bar =
            Option.is_some fail_rate
            && key_w + 1 + Grapheme.display_width calls_s + 1 + bw <= body_w
          in
          H.put_kv ~grid ~clip:content ~x:body_x ~y:!y
            ~max_w:(if draw_bar then body_w - bw - 1 else body_w)
            ~theme ~key_w
            ~key:(Say.resolve lang (Say.make ~ko:"호출 결과" ~en:"Outcomes"))
            ~value_style:(H.status_style ~theme fail_tone) calls_s;
          if draw_bar then
            Option.iter
              (fun percent ->
                ignore
                  (Chart.draw_ratio_bar_run ~clip:content grid
                     ~x:(Rect.right content - bw) ~y:!y ~width:bw ~theme ~bg
                     ~unicode:true ~gradient:Chart.Gradient.Thermal ~ratio:(percent /. 100.)))
              fail_rate;
          incr y
      | Latency m ->
          put_row
            (Say.resolve lang (Say.make ~ko:"지연시간" ~en:"Latency"))
            (Printf.sprintf "p50 %s · p95 %s · max %s"
               (Format_val.format_observed Format_val.Milliseconds m.p50_ms ~lang)
               (Format_val.format_observed Format_val.Milliseconds m.p95_ms ~lang)
               (Format_val.format_observed Format_val.Milliseconds m.max_ms ~lang))
      | Failures m ->
          let buckets = Tool_failure_display.(rows ~compact:true (of_sandbox m)) in
          ignore
            (H.put_clipped ~grid ~clip:content ~x:body_x ~y:!y ~max_w:key_w
               ~style:(H.secondary_style ~theme ())
               (Say.resolve lang (Say.make ~ko:"오류 분류" ~en:"Failures")));
          let cx = ref (body_x + key_w + 1) in
          let right_e = Rect.right content in
          List.iteri
            (fun i (lbl, cnt, tone) ->
              if !cx < right_e then begin
                if i > 0 then begin
                  let sep = " · " in
                  let sw =
                    H.put_clipped ~grid ~clip:content ~x:!cx ~y:!y
                      ~max_w:(right_e - !cx)
                      ~style:(H.whisper_style ~theme ~italic:false ())
                      sep
                  in
                  cx := !cx + sw
                end;
                let st =
                  if cnt > 0 then H.status_style ~theme ~attrs:Attr.bold tone
                  else H.whisper_style ~theme ~italic:false ()
                in
                let adv =
                  H.put_clipped ~grid ~clip:content ~x:!cx ~y:!y
                    ~max_w:(right_e - !cx) ~style:st
                    (Printf.sprintf "%s %d" lbl cnt)
                in
                cx := !cx + adv
              end)
            buckets;
          incr y
      in
      List.iter (fun row -> if !y < bottom then draw_row row) layout.rows;
      let rem_rows = layout.event_capacity in
      if rem_rows > 0 then begin
        let combined = Infra_store.sandbox_inspector_events ~keeper model.infra in
        if combined = [] then begin
          let empty_box =
            Rect.make ~x:body_x ~y:!y ~w:body_w ~h:rem_rows
          in
          Card.draw_left_rail ~bg ~color:theme.border_inactive grid
            ~x:empty_box.x ~y:empty_box.y ~h:(Int.min 2 rem_rows) ~theme;
          ignore
            (H.put_clipped ~grid ~clip:empty_box ~x:(empty_box.x + 2)
               ~y:empty_box.y ~max_w:(Int.max 0 (empty_box.w - 2))
               ~style:(H.whisper_style ~theme ())
               (Say.resolve lang
                  (Say.make ~ko:"이 Keeper의 기록이 없습니다"
                     ~en:"No retained records for this Keeper")));
          if rem_rows >= 2 then
            let empty_hint =
              if Model.is_zoomed_active model then
                Say.make ~ko:"[e] Keeper 설정 · [S] SSH 풀 · [p] 프로브"
                  ~en:"[e] Keeper Cfg · [S] SSH Pools · [p] Probe"
              else
                Say.make ~ko:"[Enter/z] 확대 보기 · [e] 설정"
                  ~en:"[Enter/z] Zoom · [e] Config"
            in
            ignore
              (H.put_clipped ~grid ~clip:empty_box ~x:(empty_box.x + 2)
                 ~y:(empty_box.y + 1) ~max_w:(Int.max 0 (empty_box.w - 2))
                 ~style:(H.whisper_style ~theme ())
                 (Say.resolve lang empty_hint))
        end
        else begin
          let log_bg_rgb = theme.surface_0 in
          let log_bg = Color.of_rgb log_bg_rgb in
          let box = Rect.make ~x:body_x ~y:!y ~w:body_w ~h:rem_rows in
          Cell_grid.fill_rect ~clip:content grid ~rect:box
            ~style:(H.whisper_style ~theme ~bg:log_bg_rgb ()) ();
          let skip =
            Int.min
              (Int.max 0 (List.length combined - rem_rows))
              (Int.max 0 scroll)
          in
          let ly = ref !y in
          List.iter
            (fun entry ->
              match entry with
              | Infra_store.Entry_log e ->
                  if !ly < bottom then begin
                    let lvl_s, tone = Domain_helpers.log_level_badge e.level in
                    Card.draw_left_rail ~bg:log_bg ~tone grid ~x:box.x ~y:!ly
                      ~h:1 ~theme;
                    let ts =
                      H.format_local_hhmmss ~tz_offset_sec:model.tz_offset_sec
                        e.ts
                    in
                    let x_ts = box.x + 2 in
                    let tw =
                      H.put_clipped ~grid ~clip:box ~x:x_ts ~y:!ly ~max_w:8
                        ~style:(H.whisper_style ~theme ~bg:log_bg_rgb ())
                        ts
                    in
                    let x_lvl = x_ts + tw + 1 in
                    let lw =
                      H.put_clipped ~grid ~clip:box ~x:x_lvl ~y:!ly ~max_w:4
                        ~style:
                          (H.status_style ~theme ~bg:log_bg_rgb ~attrs:Attr.bold
                             tone)
                        lvl_s
                    in
                    let x_msg = x_lvl + lw + 1 in
                    let msg_w = Int.max 0 (Rect.right box - x_msg - 1) in
                    ignore
                      (H.put_clipped ~grid ~clip:box ~x:x_msg ~y:!ly ~max_w:msg_w
                         ~style:(H.text_style ~theme ~bg:log_bg_rgb ())
                         (Timeline_text.message entry));
                    incr ly
                  end
              | Infra_store.Entry_event ev ->
                  if !ly < bottom then begin
                    Card.draw_left_rail ~bg:log_bg ~tone:Theme.Status_active grid
                      ~x:box.x ~y:!ly ~h:1 ~theme;
                    let age =
                      H.format_age ~now_unix:model.freshness.last_wall_unix
                        ev.at_unix
                    in
                    let aw =
                      H.put_clipped ~grid ~clip:box ~x:(box.x + 2) ~y:!ly
                        ~max_w:7
                        ~style:(H.whisper_style ~theme ~bg:log_bg_rgb ())
                        age
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:box ~x:(box.x + 3 + aw) ~y:!ly
                         ~max_w:(Int.max 0 (Rect.right box - (box.x + 4 + aw)))
                         ~style:(H.secondary_style ~theme ~bg:log_bg_rgb ())
                         (Timeline_text.message entry));
                    incr ly
                  end)
            (List.drop skip combined |> List.take rem_rows)
        end
      end

let draw_sandbox_inspector ?(scroll = 0) ~grid ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp ~lang ~(model : Model.t)
    (entry_opt : Infra_store.sandbox_row option)
    (obs : Wire_infra.sandboxes_snapshot Observed.t) ~focused =
  let module U = Masc_tui_screens_core.Render_util in
  let inf = model.infra in
  let resolved_entry_opt =
    match entry_opt with
    | None -> None
    | Some selected ->
        let keeper = Infra_store.sandbox_row_keeper selected in
        match Infra_store.resolve_sandbox ~keeper inf with
        | Some (_, source) -> Some (selected, keeper, source)
        | None -> Some (selected, keeper, Some Infra_store.Keeper_roster)
  in
  let subtitle =
    match (resolved_entry_opt, inf.sandbox_target) with
    | Some (entry, _, _), _ -> Some (Infra_store.sandbox_row_keeper entry)
    | None, Infra_store.Target_keeper keeper -> Some keeper
    | None, Infra_store.Browse_sandboxes -> None
  in
  let badge =
    if (focused || inf.show_raw_json)
       && (match resolved_entry_opt with
           | Some ((Infra_store.Reported _ | Infra_store.Retained _), _, _) -> true
           | Some (Infra_store.Declared _, _, _) | None -> false) then
      Some
        (H.make_badge
           ~tone:
             (if inf.show_raw_json then Theme.Status_active
              else Theme.Status_historical)
           (if inf.show_raw_json then "[Space] Json_tree ON"
            else "[Space] Json_tree"))
    else None
  in
  let zoomed = Model.is_zoomed_active model in
  let hotkey =
    Option.map
      (fun _ ->
        Say.resolve lang
          (if zoomed then
             Say.make ~ko:"[e] Keeper 설정 · [o] Keeper · [S] SSH 풀 · [p] 프로브"
               ~en:"[e] Keeper Cfg · [o] Keeper · [S] SSH Pools · [p] Probe"
           else
             Say.make ~ko:"[Enter/z] 확대 · [e] 설정 · [p] 프로브"
               ~en:"[Enter/z] Zoom · [e] Config · [p] Probe"))
      resolved_entry_opt
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle ?badge ~focused ?hotkey
         (Say.resolve lang (Say.make ~ko:"샌드박스 인스펙터" ~en:"Sandbox Inspector")))
  in
  if Rect.is_empty inner then ()
  else
    match resolved_entry_opt with
    | None ->
        let rect = H.pad_content ~bp inner in
        (match (inf.sandbox_target, obs) with
        | Infra_store.Target_keeper _, Observed.Value _ ->
            H.draw_empty_notice ~grid ~rect ~theme
              (Say.resolve lang
                 (Say.make ~ko:"목록에 이 Keeper의 샌드박스가 없습니다"
                    ~en:"No sandbox row for this Keeper"))
        | Infra_store.Browse_sandboxes, _
        | Infra_store.Target_keeper _,
          (Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _) ->
            H.draw_observed_placeholder ~grid ~rect ~theme ~lang obs)
    | Some (Infra_store.Declared { profile; _ }, keeper, fallback) ->
        let rect = H.pad_content ~bp inner in
        let notice_h = U.draw_sandbox_detail_notice grid ~rect ~theme ~lang ~keeper ~infra:inf ~fallback in
        let _, rect = Rect.split_v rect ~top_h:notice_h in
        let profile = Wire_keepers_roster.sandbox_profile_label profile in
        H.draw_empty_notice ~grid ~rect ~theme
          (Say.resolve lang (Say.make
             ~ko:("등록 프로필 · " ^ profile) ~en:("Declared profile · " ^ profile)))
    | Some (((Infra_store.Reported entry | Infra_store.Retained entry) as row), keeper, fallback) ->
        let notice_h =
          U.draw_sandbox_detail_notice grid ~rect:(H.pad_content ~bp inner)
            ~theme ~lang ~keeper ~infra:inf ~fallback
        in
        let _, inner = Rect.split_v inner ~top_h:notice_h in
        if inf.show_raw_json then
          let lines =
            Inspection.json_lines entry
          in
          ignore
            (Json_tree.draw grid ~rect:(H.pad_content ~bp inner) ~theme ~scroll
               lines)
        else
          let layout = Inspection.layout ~zoomed ~height:inner.h ~infra:inf entry in
          let body_rect =
            match layout.chart with
            | None -> inner
            | Some (top_h, measurement) ->
                let top_rect, body = Rect.split_v inner ~top_h in
                let failures = Tool_failure_display.of_sandbox measurement in
                let title = Say.make ~ko:"24시간 도구 실패 원인" ~en:"Tool failures in 24 hours" in
                ignore
                  (Chart.draw grid ~rect:(H.pad_content ~bp top_rect) ~theme
                     ~caps:H.default_caps ~lang ~show_title:false
                     (Tool_failure_display.chart ~title failures));
                body
          in
          draw_sandbox_inspector_body ~row ~layout ~scroll ~grid ~inner:body_rect
            ~theme ~bp ~lang ~model entry
