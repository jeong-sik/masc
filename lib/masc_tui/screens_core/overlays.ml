open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

let palette_modal_rect ~(rect : Rect.t) =
  let desired_w = Int.max 74 (rect.w * 2 / 3) in
  let w = Int.min (Int.max 0 (rect.w - 2)) (Int.min 104 desired_w) in
  let h = Int.min (Int.max 0 (rect.h - 2)) 22 in
  Rect.centered ~outer:rect ~w ~h

(* ---------- Overlay 1: Ctrl+K Universal Command & Entity Palette ---------- *)

type palette_row =
  | Palette_header of string
  | Palette_overflow of string
  | Palette_item of {
      selectable_idx : int option;
      badge : string;
      title : string;
      meta : string;
      tone : Theme.status_token option;
    }

let palette_section_header ~lang = function
  | Update_nav.Pal_sec_commands ->
      Say.resolve lang (Say.make ~ko:"명령" ~en:"Commands")
  | Update_nav.Pal_sec_workspaces ->
      Say.resolve lang (Say.make ~ko:"화면 · 메뉴" ~en:"Screens & Menus")
  | Update_nav.Pal_sec_keepers ->
      Say.resolve lang (Say.make ~ko:"키퍼" ~en:"Keepers")
  | Update_nav.Pal_sec_companies ->
      Say.resolve lang (Say.make ~ko:"조직" ~en:"Companies")
  | Update_nav.Pal_sec_goals_tasks ->
      Say.resolve lang (Say.make ~ko:"목표 · 작업" ~en:"Goals & Tasks")
  | Update_nav.Pal_sec_board_wiki ->
      Say.resolve lang (Say.make ~ko:"보드 · 위키" ~en:"Board & Wiki")
  | Update_nav.Pal_sec_sandboxes ->
      Say.resolve lang (Say.make ~ko:"샌드박스" ~en:"Sandboxes")
  | Update_nav.Pal_sec_settings ->
      Say.resolve lang (Say.make ~ko:"설정 키" ~en:"Settings Keys")
  | Update_nav.Pal_sec_slash ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "슬래시 명령 (%d)" (List.length Slash.all))
           ~en:(Printf.sprintf "Slash Commands (%d)" (List.length Slash.all)))

let equal_palette_section a b =
  match a, b with
  | Update_nav.Pal_sec_commands, Update_nav.Pal_sec_commands
  | Update_nav.Pal_sec_workspaces, Update_nav.Pal_sec_workspaces
  | Update_nav.Pal_sec_keepers, Update_nav.Pal_sec_keepers
  | Update_nav.Pal_sec_companies, Update_nav.Pal_sec_companies
  | Update_nav.Pal_sec_goals_tasks, Update_nav.Pal_sec_goals_tasks
  | Update_nav.Pal_sec_board_wiki, Update_nav.Pal_sec_board_wiki
  | Update_nav.Pal_sec_sandboxes, Update_nav.Pal_sec_sandboxes
  | Update_nav.Pal_sec_settings, Update_nav.Pal_sec_settings
  | Update_nav.Pal_sec_slash, Update_nav.Pal_sec_slash ->
      true
  | ( Update_nav.Pal_sec_commands
    | Update_nav.Pal_sec_workspaces
    | Update_nav.Pal_sec_keepers
    | Update_nav.Pal_sec_companies
    | Update_nav.Pal_sec_goals_tasks
    | Update_nav.Pal_sec_board_wiki
    | Update_nav.Pal_sec_sandboxes
    | Update_nav.Pal_sec_settings
    | Update_nav.Pal_sec_slash )
    , _ ->
      false

let build_universal_palette_rows (m : Model.t) =
  let lang = m.lang in
  let entries, overflow = Update_nav.palette_entries_with_overflow m in
  let overflow_for sec =
    List.find_map
      (fun (s, n) -> if equal_palette_section s sec then Some n else None)
      overflow
  in
  let rows = ref [] in
  let prev_sec = ref None in
  let flush_overflow () =
    match !prev_sec with
    | None -> ()
    | Some sec -> (
        match overflow_for sec with
        | Some n when n > 0 ->
            let msg =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "  +%d개 더 있음 — 검색어를 입력해 좁히세요" n)
                   ~en:(Printf.sprintf "  +%d more — type to narrow" n))
            in
            rows := Palette_overflow msg :: !rows
        | Some _ | None -> ())
  in
  List.iteri
    (fun idx (e : Update_nav.palette_entry) ->
      let changed =
        match !prev_sec with
        | Some s -> not (equal_palette_section s e.section)
        | None -> true
      in
      if changed then begin
        flush_overflow ();
        rows := Palette_header (palette_section_header ~lang e.section) :: !rows;
        prev_sec := Some e.section
      end;
      rows :=
        Palette_item
          {
            selectable_idx = Some idx;
            badge = e.badge;
            title = e.title;
            meta = e.meta;
            tone = e.tone;
          }
        :: !rows)
    entries;
  flush_overflow ();
  List.rev !rows

let render_palette grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let modal_r = palette_modal_rect ~rect in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let title =
      match model.palette.mode with
      | Model.Palette_commands ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+K · 통합 명령 · 엔티티 팔레트"
               ~en:"Ctrl+K · Universal Command & Entity Palette")
      | Model.Palette_keepers ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+G · 키퍼 빠른 전환" ~en:"Ctrl+G · Keeper Switcher")
      | Model.Palette_discord_replies _ ->
          Say.resolve lang
            (Say.make ~ko:"답장할 Discord 원본 선택" ~en:"Select a Discord message to reply to")
      | Model.Palette_models ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+L · 런타임 · 모델 선택" ~en:"Ctrl+L · Runtime / Model Picker")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          badge = None;
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[Enter] 실행 · [Esc] 닫기"
                    ~en:"[Enter] Run · [Esc] Close"));
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 60 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let anchor_st = Typography.anchor ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let q_left = inner.x + pad_x in
      let q_w = Int.max 0 (inner.w - (2 * pad_x)) in
      let q_row = Rect.make ~x:q_left ~y:inner.y ~w:q_w ~h:1 in
      let prompt = Glyph.to_utf8 Glyph.Prompt_caret ^ " " in
      let p_adv =
        Cell_grid.put_text ~clip:q_row grid ~x:q_left ~y:inner.y ~style:acc_st
          prompt
      in
      let cursor_style =
        Style.make ~fg:(Color.of_rgb theme.selection_fg)
          ~bg:(Color.of_rgb theme.selection_bg) ()
      in
      if String.equal model.palette.query "" then begin
        (* Render block cursor BEFORE placeholder so cell 0 of wide CJK glyphs
           (e.g. '검') is never overwritten by a 1-cell cursor cell. *)
        let cur_x = q_left + p_adv in
        if cur_x < Rect.right q_row then
          Cell_grid.put_ascii ~clip:q_row grid ~x:cur_x ~y:inner.y
            ~style:cursor_style ' ';
        let placeholder_x = cur_x + 2 in
        if placeholder_x < Rect.right q_row then
          let placeholder =
            Say.resolve lang
              (match model.palette.mode with
               | Model.Palette_discord_replies _ ->
                   Say.make ~ko:"작성자, 본문, 원본 ID 검색" ~en:"Search author, message, or source ID"
               | Model.Palette_commands | Model.Palette_keepers | Model.Palette_models ->
                   Say.make ~ko:"검색어 입력 (워크스페이스, 키퍼, 목표, 설정, /명령)..."
                     ~en:"Fuzzy search workspaces, keepers, goals, settings, /commands...")
          in
          ignore
            (Cell_grid.put_text ~clip:q_row grid ~x:placeholder_x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (Rect.right q_row - placeholder_x))
                  placeholder))
      end
      else begin
        let q_adv =
          Cell_grid.put_text ~clip:q_row grid ~x:(q_left + p_adv) ~y:inner.y
            ~style:anchor_st
            (Grapheme.truncate_to_width
               ~max_width:(Int.max 0 (q_w - p_adv - 2))
               model.palette.query)
        in
        let cur_x = q_left + p_adv + q_adv in
        if cur_x < Rect.right q_row then
          Cell_grid.put_ascii ~clip:q_row grid ~x:cur_x ~y:inner.y
            ~style:cursor_style ' '
      end;
      let show_mode_bar =
        inner.h >= 4
        && (match model.palette.mode with
            | Model.Palette_discord_replies _ -> false
            | Model.Palette_commands | Model.Palette_keepers | Model.Palette_models -> true)
      in
      if show_mode_bar then begin
        let mode_y = inner.y + 1 in
        let mode_r = Rect.make ~x:q_left ~y:mode_y ~w:q_w ~h:1 in
        let modes =
          [
            ( Model.Palette_commands
            , Say.resolve lang (Say.make ~ko:"^K 명령·전체" ~en:"^K Commands") );
            ( Model.Palette_keepers
            , Say.resolve lang (Say.make ~ko:"^G 키퍼" ~en:"^G Keepers") );
            ( Model.Palette_models
            , Say.resolve lang (Say.make ~ko:"^L 모델" ~en:"^L Models") );
          ]
        in
        let mx = ref q_left in
        List.iteri
          (fun idx (md, lbl) ->
            if idx > 0 then begin
              let sep = "  " ^ Glyph.to_utf8 Glyph.Separator_dot ^ "  " in
              let adv =
                Cell_grid.put_text ~clip:mode_r grid ~x:!mx ~y:mode_y
                  ~style:whisper_st sep
              in
              mx := !mx + adv
            end;
            let active = Model.equal_palette_mode model.palette.mode md in
            let st =
              if active then Typography.anchor ~bg ~underline:true theme
              else Typography.structure ~bg theme
            in
            let prefix = if active then Glyph.to_utf8 Glyph.Left_rail ^ " " else "" in
            let adv =
              Cell_grid.put_text ~clip:mode_r grid ~x:!mx ~y:mode_y ~style:st
                (prefix ^ lbl)
            in
            mx := !mx + adv)
          modes;
        Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 2) ~theme
      end
      else if inner.h >= 2 then
        Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
      let list_y = inner.y + if show_mode_bar then 3 else 2 in
      let list_h = Int.max 0 (Rect.bottom inner - list_y) in
      if list_h > 0 then begin
        let rows =
          match model.palette.mode with
          | Model.Palette_commands -> build_universal_palette_rows model
          | Model.Palette_discord_replies _ ->
              Update_nav.palette_discord_sources model
              |> List.mapi (fun idx ({ target; speaker; excerpt } : Model.discord_source) ->
                     let id = target.origin.original_message_id in
                     let badge =
                       if String.length id <= 12 then id
                       else "…" ^ String.sub id (String.length id - 10) 10
                     in
                     Palette_item
                       { selectable_idx = Some idx;
                         badge;
                         title = speaker ^ " · " ^ excerpt;
                         meta = target.origin.channel_id;
                         tone = None })
          | Model.Palette_keepers ->
              Update_nav.palette_filtered_keepers model
              |> List.mapi (fun idx (k : Wire_fleet.keeper_summary) ->
                     let g, tone =
                       Render_util.keeper_health_glyph_and_tone k.health
                     in
                     Palette_item
                       {
                         selectable_idx = Some idx;
                         badge = Glyph.to_utf8 g;
                         title = k.name;
                         meta = Printf.sprintf "%s · %s" k.company k.runtime_id;
                         tone = Some tone;
                       })
          | Model.Palette_models ->
              Update_nav.palette_filtered_models model
              |> List.mapi (fun idx (r : Wire_runtime.runtime_option) ->
                     let def = if r.is_default then " [default]" else "" in
                     let mdl =
                       match r.model with Some s -> s | None -> r.provider
                     in
                     Palette_item
                       {
                         selectable_idx = Some idx;
                         badge = r.provider;
                         title = r.id ^ def;
                         meta = mdl;
                         tone =
                           Some
                             (if r.is_default then Theme.Status_ok
                              else Theme.Status_active);
                       })
        in
        if rows = [] then
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:q_left ~y:list_y
               ~style:whisper_st
               (Say.resolve lang
                  (Say.make ~ko:"일치하는 항목이 없습니다."
                     ~en:"No matching items.")))
        else
          let arr = Array.of_list rows in
          let total = Array.length arr in
          let selectable_count =
            List.fold_left
              (fun acc row ->
                match row with
                | Palette_item { selectable_idx = Some _; _ } -> acc + 1
                | Palette_header _
                | Palette_overflow _
                | Palette_item { selectable_idx = None; _ } ->
                    acc)
              0 rows
          in
          let clamped_sel =
            Update_nav.clamp_index selectable_count model.palette.selected
          in
          let selected_row_pos =
            let rec find i =
              if i >= total then 0
              else
                match arr.(i) with
                | Palette_item { selectable_idx = Some si; _ }
                  when selectable_count > 0 && Int.equal si clamped_sel ->
                    i
                | Palette_header _ | Palette_overflow _ | Palette_item _ ->
                    find (i + 1)
            in
            find 0
          in
          let start, _ =
            Table.compute_viewport ~total_rows:total ~viewport_rows:list_h
              ~scroll:model.nav.palette_scroll_offset
              ~selected:(Some selected_row_pos)
          in
          let right_edge = Rect.right inner - pad_x in
          for i = 0 to list_h - 1 do
            let idx = start + i in
            if idx < total then begin
              let py = list_y + i in
              let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
              match arr.(idx) with
              | Palette_header hdr ->
                  Card.draw_hairline ~pad_x ~label:hdr ~focused:false ~bg grid
                    ~rect:inner ~y:py ~theme
              | Palette_overflow msg ->
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:q_left ~y:py
                       ~style:whisper_st
                       (Grapheme.truncate_to_width ~max_width:q_w msg))
              | Palette_item { selectable_idx; badge; title; meta; tone } ->
                  let is_sel =
                    match selectable_idx with
                    | Some si ->
                        selectable_count > 0 && Int.equal si clamped_sel
                    | None -> false
                  in
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let title_st =
                    if is_sel then Typography.anchor ~bg:rbg theme
                    else Typography.primary ~bg:rbg theme
                  in
                  let meta_st = Typography.whisper ~bg:rbg theme in
                  (* Preserve semantic badge colors on calm selection_bg! *)
                  let badge_st =
                    match tone with
                    | Some tok -> Typography.status ~bg:rbg ~bold:true theme tok
                    | None -> Typography.accent ~bg:rbg ~bold:true theme
                  in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_r
                    ~style:(Typography.primary ~bg:rbg theme) ();
                  if is_sel then
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                      Glyph.Left_rail;
                  let bx = inner.x + Int.max 2 pad_x in
                  let badge_w =
                    Int.min 12 (Int.max 4 (Grapheme.display_width badge))
                  in
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:bx ~y:py
                       ~style:badge_st
                       (Grapheme.truncate_to_width ~max_width:badge_w badge));
                  let tx = bx + badge_w + 2 in
                  let meta_w =
                    if String.equal meta "" then 0
                    else Int.min (inner.w / 3) (Grapheme.display_width meta)
                  in
                  let mx = right_edge - meta_w in
                  let tw =
                    Int.max 0
                      ((if meta_w > 0 then mx - 2 else right_edge) - tx)
                  in
                  if tw > 0 then
                    ignore
                      (Cell_grid.put_text ~clip:row_r grid ~x:tx ~y:py
                         ~style:title_st
                         (Grapheme.truncate_to_width ~max_width:tw title));
                  if meta_w > 0 && mx > tx then
                    ignore
                      (Cell_grid.put_text ~clip:row_r grid ~x:mx ~y:py
                         ~style:meta_st
                         (Grapheme.truncate_to_width ~max_width:meta_w meta))
            end
          done
      end
    end

(* ---------- Overlay 3: I / Alt+I Muted Incident & Diagnostics Drawer ---------- *)

let incident_source_label ~lang = function
  | Health.Source_keeper name ->
      Say.resolve lang (Say.make ~ko:("키퍼:" ^ name) ~en:("Keeper:" ^ name))
  | Health.Source_runtime id ->
      Say.resolve lang (Say.make ~ko:("런타임:" ^ id) ~en:("Runtime:" ^ id))
  | Health.Source_sandbox name ->
      Say.resolve lang (Say.make ~ko:("샌드박스:" ^ name) ~en:("Sandbox:" ^ name))
  | Health.Source_client_http ->
      Say.resolve lang (Say.make ~ko:"클라이언트 HTTP" ~en:"Client HTTP")
  | Health.Source_stream ->
      Say.resolve lang (Say.make ~ko:"SSE 스트림" ~en:"SSE Stream")

let incident_status_label ~lang = function
  | Health.Resolved ->
      (Glyph.Historical_incident, Say.resolve lang (Say.make ~ko:"해결됨" ~en:"RESOLVED"))
  | Health.Retried ->
      (Glyph.Recovered, Say.resolve lang (Say.make ~ko:"재시도됨" ~en:"RETRIED"))
  | Health.Superseded ->
      (Glyph.Historical_incident, Say.resolve lang (Say.make ~ko:"대체됨" ~en:"SUPERSEDED"))
  | Health.Dismissed ->
      (Glyph.Live_idle, Say.resolve lang (Say.make ~ko:"숨김" ~en:"DISMISSED"))

let incident_source_raw = function
  | Health.Source_keeper k -> ("keeper", Some k)
  | Health.Source_runtime r -> ("runtime:" ^ r, None)
  | Health.Source_sandbox s -> ("sandbox:" ^ s, Some s)
  | Health.Source_client_http -> ("client_http", None)
  | Health.Source_stream -> ("sse_stream", None)

let incident_log_level_badge = function
  | Wire_infra.Log_error -> ("ERR", Theme.Status_critical)
  | Wire_infra.Log_warn -> ("WRN", Theme.Status_attention)
  | Wire_infra.Log_info -> ("INF", Theme.Status_ok)
  | Wire_infra.Log_debug -> ("DBG", Theme.Status_historical)

let incident_log_hhmmss ~tz_offset_sec (ts : string) =
  match Wire_common.parse_rfc3339_unix ts with
  | Ok unix_ts ->
      let shifted =
        Int64.add (Int64.of_float (Float.floor unix_ts))
          (Int64.of_int tz_offset_sec)
      in
      let rem = Int64.rem shifted 86400L in
      let day_s =
        Int64.to_int
          (if Int64.compare rem 0L < 0 then Int64.add rem 86400L else rem)
      in
      let h = day_s / 3600 in
      let m = (day_s mod 3600) / 60 in
      let s = day_s mod 60 in
      Printf.sprintf "%02d:%02d:%02d" h m s
  | Error _ ->
      if String.length ts >= 19 && Char.equal ts.[10] 'T' then
        String.sub ts 11 8
      else Grapheme.truncate_to_width ~max_width:8 ts

let draw_incident_related_logs ~tz_offset_sec ~scroll ~grid ~(rect : Rect.t)
    ~(theme : Theme.t) ~bg ~lang ~filter_opt
    (logs : Wire_infra.system_log_entry list) =
  if Rect.is_empty rect then ()
  else
    let matching =
      match filter_opt with
      | None -> logs
      | Some needle ->
          List.filter
            (fun (e : Wire_infra.system_log_entry) ->
              Option.equal String.equal e.keeper (Some needle)
              || String.equal e.module_name needle)
            logs
    in
    if matching = [] then
      ignore
        (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y
           ~style:(Typography.whisper ~bg theme)
           (Say.resolve lang
              (Say.make ~ko:"일치하는 최근 로그 없음" ~en:"No matching tail logs")))
    else
      let skip =
        Int.min
          (Int.max 0 (List.length matching - rect.h))
          (Int.max 0 scroll)
      in
      let y = ref rect.y and bot = Rect.bottom rect in
      List.iter
        (fun (e : Wire_infra.system_log_entry) ->
          if !y < bot then begin
            let lvl_s, tone = incident_log_level_badge e.level in
            let ts = incident_log_hhmmss ~tz_offset_sec e.ts in
            let row_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:1 in
            let tw =
              Cell_grid.put_text ~clip:row_r grid ~x:rect.x ~y:!y
                ~style:(Typography.whisper ~bg theme)
                ts
            in
            let lw =
              Cell_grid.put_text ~clip:row_r grid ~x:(rect.x + tw + 1) ~y:!y
                ~style:(Typography.status ~bg ~bold:true theme tone)
                ("[" ^ lvl_s ^ "]")
            in
            let msg_x = rect.x + tw + lw + 2 in
            let msg_w = Int.max 0 (Rect.right row_r - msg_x) in
            if msg_w > 0 then
              let raw_msg =
                Printf.sprintf "%s: %s" e.module_name
                  (Text_util.sanitize_single_line
                     (Chat_transcript.scrub_secrets_in_text e.message))
              in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:msg_x ~y:!y
                   ~style:(Typography.primary ~bg theme)
                   (Grapheme.truncate_to_width ~max_width:msg_w raw_msg));
            incr y
          end)
        (Store_scroll.drop skip matching)

let render_incidents_drawer grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let drawer_w =
    if rect.w >= 110 then Int.min 94 (rect.w * 2 / 3)
    else Int.max 0 (rect.w - 2)
  in
  let drawer_h = Int.max 0 (rect.h - 2) in
  let drawer_r =
    if rect.w >= 110 then
      Rect.make ~x:(Rect.right rect - drawer_w - 1) ~y:(rect.y + 1) ~w:drawer_w
        ~h:drawer_h
    else Rect.centered ~outer:rect ~w:drawer_w ~h:drawer_h
  in
  if Rect.is_empty drawer_r then ()
  else
    let lang = model.lang in
    let active_n = Incidents.active_count model.incidents in
    let selected_inc = Incidents.selected_entry model.incidents in
    let zoomed = model.incidents.zoomed && Option.is_some selected_inc in
    let title =
      match zoomed, selected_inc with
      | true, Some inc ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "%s 장애 상세 #%d (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident) inc.id)
               ~en:(Printf.sprintf "%s Incident Detail #%d (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident) inc.id))
      | true, None | false, (Some _ | None) ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "%s 장애 · 진단 이력 (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident))
               ~en:(Printf.sprintf "%s Incident & Diagnostics Ledger (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident)))
    in
    let dismissed_tag =
      if model.incidents.show_dismissed then
        Say.resolve lang (Say.make ~ko:" · 숨김 포함" ~en:" · +dismissed")
      else ""
    in
    let badge : Card.badge =
      if model.incidents.clear_confirm_armed then
        {
          glyph = Some Glyph.Warning_triangle;
          text =
            Say.resolve lang
              (Say.make ~ko:"[c/D] 재입력 시 전체 삭제" ~en:"[c/D] again to clear");
          tone = Some Theme.Status_critical;
        }
      else if zoomed then
        {
          glyph = Some Glyph.Historical_incident;
          text =
            (if model.incidents.show_raw_json then "[Space] Json_tree ON"
             else "[Space] Json_tree");
          tone =
            Some
              (if model.incidents.show_raw_json then Theme.Status_active
               else Theme.Status_historical);
        }
      else
        {
          glyph = Some Glyph.Historical_incident;
          text =
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "활성 %d%s" active_n dismissed_tag)
                 ~en:(Printf.sprintf "%d active%s" active_n dismissed_tag));
          tone = Some Theme.Status_historical;
        }
    in
    let hotkey =
      if zoomed then
        Say.resolve lang
          (Say.make
             ~ko:"[Space] JSON · [o] 이동 · [Esc]"
             ~en:"[Space] JSON · [o] Jump · [Esc]")
      else
        Say.resolve lang
          (Say.make
             ~ko:"[Enter/z] 상세 · [d] 숨김 · [Esc]"
             ~en:"[Enter/z] Expand · [d] Dismiss · [Esc]")
    in
    let inner =
      Card.draw ~cache grid ~rect:drawer_r ~theme
        {
          (Card.default_spec ~title) with
          badge = Some badge;
          hotkey = Some hotkey;
          focused = model.terminal_focused;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 56 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let hist_st =
        Typography.status ~bg ~bold:true theme Theme.Status_historical
      in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let entries = Incidents.visible_entries model.incidents in
      let hdr_r =
        Rect.make ~x:(inner.x + pad_x) ~y:inner.y
          ~w:(Int.max 0 (inner.w - (2 * pad_x)))
          ~h:1
      in
      let note =
        Say.resolve lang
          (Say.make
             ~ko:"과거/해결 이력은 실시간 상태 표시줄을 붉게 물들이지 않습니다."
             ~en:"Historical Channel-3 trail — never taints live SSOT health.")
      in
      if zoomed then begin
        if hdr_r.w > 8 then
          ignore
            (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:hdr_r.w note))
      end
      else begin
        let q_inc = String.trim model.incidents.filter_query in
        let tail_window ~max_w s =
          if Grapheme.display_width s <= max_w then s
          else
            let keep = Int.max 1 (max_w - 1) in
            "…" ^ Grapheme.suffix_within_width ~limit:keep s
        in
        let max_q_w = Int.max 8 (hdr_r.w / 2) in
        let filter_pill, filter_st =
          if model.nav.filter_focused then
            ( Printf.sprintf " / %s▏ "
                (tail_window ~max_w:max_q_w model.incidents.filter_query),
              Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme )
          else if not (String.equal q_inc "") then
            ( Printf.sprintf " / %s (%d) "
                (tail_window ~max_w:max_q_w q_inc) (List.length entries),
              Typography.accent ~bg:(Color.of_rgb theme.surface_1) ~bold:true
                theme )
          else
            ( Say.resolve lang (Say.make ~ko:"[/] 필터" ~en:"[/] Filter"),
              whisper_st )
        in
        let fp_w = Grapheme.display_width filter_pill in
        let note_max = Int.max 0 (hdr_r.w - fp_w - 2) in
        if note_max > 8 then
          ignore
            (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:note_max note));
        let fpx = Int.max hdr_r.x (Rect.right hdr_r - fp_w) in
        ignore
          (Cell_grid.put_text ~clip:hdr_r grid ~x:fpx ~y:inner.y
             ~style:filter_st
             (Grapheme.truncate_to_width ~max_width:hdr_r.w filter_pill))
      end;
      let content_r =
        Rect.make ~x:inner.x ~y:(inner.y + 1) ~w:inner.w
          ~h:(Int.max 0 (inner.h - 1))
      in
      if entries = [] then
        ignore
          (Cell_grid.put_text ~clip:content_r grid ~x:(content_r.x + pad_x)
             ~y:(content_r.y + 1) ~style:whisper_st
             (Say.resolve lang
                (Say.make
                   ~ko:(Glyph.to_utf8 Glyph.Live_healthy ^ " 기록된 과거 장애 이력이 없습니다.")
                   ~en:(Glyph.to_utf8 Glyph.Live_healthy ^ " No historical incidents recorded."))))
      else if zoomed then begin
        match selected_inc with
        | None -> ()
        | Some inc ->
            let d_pad = Card.pad_inner ~pad_x content_r in
            if not (Rect.is_empty d_pad) then begin
              let src_raw, filter_opt = incident_source_raw inc.source in
              let embedded_json = Render_util.extract_embedded_json inc.detail in
              if model.incidents.show_raw_json then begin
                let _, st_lbl = incident_status_label ~lang inc.status in
                let detail_fields =
                  match embedded_json with
                  | Some (prefix_opt, parsed_json) ->
                      let pref_field =
                        match prefix_opt with
                        | Some p when not (String.equal p "") ->
                            [
                              ( "detail_prefix"
                              , `String (Render_util.redact_plain_text_secrets p)
                              );
                            ]
                        | Some _ | None -> []
                      in
                      pref_field @ [ ("detail", parsed_json) ]
                  | None ->
                      [
                        ( "detail"
                        , `String
                            (Render_util.redact_plain_text_secrets inc.detail) );
                      ]
                in
                let json =
                  `Assoc
                    ([
                       ("id", `Int inc.id);
                       ( "occurred_at"
                       , `String
                           (Wire_common.format_unix_rfc3339 inc.occurred_at_unix)
                       );
                       ("source", `String src_raw);
                       ("status", `String st_lbl);
                       ("summary", `String (Say.resolve lang inc.summary));
                     ]
                    @ detail_fields)
                in
                let lines =
                  Json_tree.flatten ~max_depth:5 ~redact_secrets:true json
                in
                ignore
                  (Json_tree.draw grid ~rect:d_pad ~theme
                     ~scroll:model.incidents.detail_scroll_offset lines)
              end
              else begin
                let g, st_lbl = incident_status_label ~lang inc.status in
                let src = incident_source_label ~lang inc.source in
                let ts_s = Wire_common.format_unix_rfc3339 inc.occurred_at_unix in
                let head =
                  Printf.sprintf "%s [%s] %s · %s · %s" (Glyph.to_utf8 g) st_lbl
                    src (Say.resolve lang inc.summary) ts_s
                in
                ignore
                  (Cell_grid.put_text ~clip:d_pad grid ~x:d_pad.x ~y:d_pad.y
                     ~style:hist_st
                     (Grapheme.truncate_to_width ~max_width:d_pad.w head));
                let payload_r =
                  Rect.make ~x:d_pad.x ~y:(d_pad.y + 1) ~w:d_pad.w
                    ~h:(Int.max 0 (d_pad.h - 1))
                in
                if not (Rect.is_empty payload_r) then begin
                  let y = ref payload_r.y and bot = Rect.bottom payload_r in
                  let rem = Int.max 0 (bot - !y) in
                  let detail_h = Int.max 0 (rem / 2) in
                  let detail_max =
                    if detail_h <= 0 then 0
                    else
                      match embedded_json with
                      | Some (prefix_opt, parsed_json) ->
                          let used =
                            match prefix_opt with
                            | Some p when not (String.equal p "") && detail_h >= 2
                              ->
                                1
                            | Some _ | None -> 0
                          in
                          let tree_h = Int.max 1 (detail_h - used) in
                          let lines =
                            Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                              parsed_json
                          in
                          Int.max 0 (List.length lines - tree_h)
                      | None ->
                          let safe_detail =
                            Render_util.redact_plain_text_secrets inc.detail
                          in
                          let total_md =
                            List.length
                              (Markdown.render_lines ~theme ~width:payload_r.w
                                 ~osc8:caps.osc8_hyperlinks safe_detail)
                          in
                          Int.max 0 (total_md - detail_h)
                  in
                  let top_scroll =
                    Int.min detail_max model.incidents.detail_scroll_offset
                  in
                  let log_scroll =
                    Int.max 0 (model.incidents.detail_scroll_offset - detail_max)
                  in
                  if detail_h > 0 then begin
                    (match embedded_json with
                     | Some (prefix_opt, parsed_json) ->
                         let used = ref 0 in
                         (match prefix_opt with
                          | Some prefix
                            when not (String.equal prefix "")
                                 && detail_h >= 2 && !used < detail_h ->
                              let safe_prefix =
                                Render_util.redact_plain_text_secrets prefix
                              in
                              let prefix_r =
                                Rect.make ~x:payload_r.x ~y:(!y + !used)
                                  ~w:payload_r.w ~h:1
                              in
                              ignore
                                (Cell_grid.put_text ~clip:prefix_r grid
                                   ~x:payload_r.x ~y:(!y + !used)
                                   ~style:struct_st
                                   (Grapheme.truncate_to_width
                                      ~max_width:payload_r.w safe_prefix));
                              incr used
                          | Some _ | None -> ());
                         let tree_h = Int.max 0 (detail_h - !used) in
                         if tree_h > 0 then begin
                           let tree_rect =
                             Rect.make ~x:payload_r.x ~y:(!y + !used)
                               ~w:payload_r.w ~h:tree_h
                           in
                           let lines =
                             Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                               parsed_json
                           in
                           ignore
                             (Json_tree.draw grid ~rect:tree_rect ~theme
                                ~scroll:top_scroll lines)
                         end
                     | None ->
                         let md_rect =
                           Rect.make ~x:payload_r.x ~y:!y ~w:payload_r.w
                             ~h:detail_h
                         in
                         let safe_detail =
                           Render_util.redact_plain_text_secrets inc.detail
                         in
                         ignore
                           (Markdown.draw grid ~rect:md_rect ~theme
                              ~osc8:caps.osc8_hyperlinks ~scroll:top_scroll
                              safe_detail));
                    y := !y + detail_h
                  end;
                  if !y < bot then begin
                    let lbl =
                      Say.resolve lang
                        (Say.make ~ko:"연관 로그" ~en:"Related Logs")
                    in
                    Card.draw_hairline ~pad_x:0 ~bg ~label:lbl grid
                      ~rect:payload_r ~y:!y ~theme;
                    incr y;
                    let log_area =
                      Rect.make ~x:payload_r.x ~y:!y ~w:payload_r.w
                        ~h:(Int.max 0 (bot - !y))
                    in
                    draw_incident_related_logs
                      ~tz_offset_sec:model.tz_offset_sec ~scroll:log_scroll
                      ~grid ~rect:log_area ~theme ~bg ~lang ~filter_opt
                      model.infra.logs
                  end
                end
              end
            end
      end
      else
        let list_r, detail_r =
          if content_r.h >= 10 then
            match
              Layout.split_v ~gap:1 content_r
                [ Layout.Ratio 0.45; Layout.Flex 1 ]
            with
            | [ l; d ] -> (l, d)
            | _ -> (content_r, Rect.empty)
          else (content_r, Rect.empty)
        in
        let arr = Array.of_list entries in
        let total = Array.length arr in
        let sel =
          Int.max 0 (Int.min (total - 1) model.incidents.selected_index)
        in
        let start, _ =
          Table.compute_viewport ~total_rows:total ~viewport_rows:list_r.h
            ~scroll:model.incidents.scroll_offset ~selected:(Some sel)
        in
        let right_edge = Rect.right list_r - pad_x in
        for i = 0 to list_r.h - 1 do
          let idx = start + i in
          if idx < total then begin
            let inc = arr.(idx) in
            let py = list_r.y + i in
            let row_r = Rect.make ~x:list_r.x ~y:py ~w:list_r.w ~h:1 in
            let is_sel = Int.equal idx sel in
            let rbg =
              Color.of_rgb
                (if is_sel then theme.selection_bg else theme.surface_2)
            in
            let main_st =
              if is_sel then Typography.anchor ~bg:rbg theme
              else Typography.primary ~bg:rbg theme
            in
            let badge_st =
              Typography.status ~bg:rbg ~bold:true theme Theme.Status_historical
            in
            let age_st = Typography.whisper ~bg:rbg theme in
            Cell_grid.fill_rect ~clip:list_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_sel then
              Cell_grid.put_glyph ~clip:row_r grid ~x:list_r.x ~y:py
                ~style:badge_st Glyph.Left_rail;
            let g, st_lbl = incident_status_label ~lang inc.status in
            let src = incident_source_label ~lang inc.source in
            let age =
              match
                Render_util.format_relative_age
                  ~now_unix:model.freshness.last_wall_unix
                  ~at_unix:inc.occurred_at_unix
              with
              | Some a -> a
              | None -> (
                  match
                    Render_util.format_hhmm_with_offset
                      ~tz_offset_sec:model.tz_offset_sec inc.occurred_at_unix
                  with
                  | Some hh -> hh
                  | None -> "")
            in
            let lx = list_r.x + Int.max 2 pad_x in
            let prefix =
              Printf.sprintf "%s [%s] %s · " (Glyph.to_utf8 g) st_lbl src
            in
            let p_adv =
              Cell_grid.put_text ~clip:row_r grid ~x:lx ~y:py ~style:badge_st
                prefix
            in
            let age_w = Grapheme.display_width age in
            let ax = right_edge - age_w in
            let sw = Int.max 0 (ax - (lx + p_adv) - 1) in
            if sw > 2 then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:(lx + p_adv) ~y:py
                   ~style:main_st
                   (Grapheme.truncate_to_width ~max_width:sw
                      (Say.resolve lang inc.summary)));
            if age_w > 0 && ax > lx + p_adv then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:ax ~y:py ~style:age_st
                   age)
          end
        done;
        if not (Rect.is_empty detail_r) then begin
          Card.draw_hairline ~pad_x ~bg grid ~rect:content_r
            ~y:(Int.max content_r.y (detail_r.y - 1))
            ~theme;
          let d_pad = Card.pad_inner ~pad_x detail_r in
          match Incidents.selected_entry model.incidents with
          | None -> ()
          | Some inc ->
              let g, st_lbl = incident_status_label ~lang inc.status in
              let src = incident_source_label ~lang inc.source in
              let head =
                Printf.sprintf "%s [%s] %s · %s" (Glyph.to_utf8 g) st_lbl src
                  (Say.resolve lang inc.summary)
              in
              ignore
                (Cell_grid.put_text ~clip:d_pad grid ~x:d_pad.x ~y:d_pad.y
                   ~style:hist_st
                   (Grapheme.truncate_to_width ~max_width:d_pad.w head));
              let payload_r =
                Rect.make ~x:d_pad.x ~y:(d_pad.y + 1) ~w:d_pad.w
                  ~h:(Int.max 0 (d_pad.h - 1))
              in
              if not (Rect.is_empty payload_r) then
                match Render_util.extract_embedded_json inc.detail with
                | Some (prefix_opt, json) ->
                    let tree_r =
                      match prefix_opt with
                      | Some prefix when payload_r.h >= 2 ->
                          let safe_prefix =
                            Render_util.redact_plain_text_secrets prefix
                          in
                          let prefix_r =
                            Rect.make ~x:payload_r.x ~y:payload_r.y
                              ~w:payload_r.w ~h:1
                          in
                          ignore
                            (Cell_grid.put_text ~clip:prefix_r grid
                               ~x:payload_r.x ~y:payload_r.y ~style:struct_st
                               (Grapheme.truncate_to_width
                                  ~max_width:payload_r.w safe_prefix));
                          Rect.make ~x:payload_r.x ~y:(payload_r.y + 1)
                            ~w:payload_r.w ~h:(payload_r.h - 1)
                      | Some _ | None -> payload_r
                    in
                    let lines =
                      Json_tree.flatten ~max_depth:4 ~redact_secrets:true json
                    in
                    ignore
                      (Json_tree.draw grid ~rect:tree_r ~theme
                         ~scroll:model.incidents.detail_scroll_offset lines)
                | None ->
                    let safe_detail =
                      Render_util.redact_plain_text_secrets inc.detail
                    in
                    ignore
                      (Markdown.draw grid ~rect:payload_r ~theme
                         ~osc8:caps.osc8_hyperlinks
                         ~scroll:model.incidents.detail_scroll_offset
                         safe_detail)
        end
    end

(* ---------- Overlay 6: ? Dynamic SSOT Help (2-Column with v-hairline & keycaps) ---------- *)

type help_line =
  | Help_header of string
  | Help_entry of Keymap.help_entry
  | Help_blank

let render_help_column grid ~(rect : Rect.t) ~(theme : Theme.t) ?(scroll = 0)
    (groups : Keymap.help_group list) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let keycap_bg = Color.of_rgb theme.surface_1 in
    let key_st = Typography.anchor ~bg:keycap_bg theme in
    let desc_st = Typography.primary ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let lines =
      List.concat_map
        (fun (grp : Keymap.help_group) ->
          (Help_header grp.title
           :: List.map (fun e -> Help_entry e) grp.entries)
          @ [ Help_blank ])
        groups
    in
    let arr = Array.of_list lines in
    let total = Array.length arr in
    let max_scroll = Int.max 0 (total - rect.h) in
    let start = Int.max 0 (Int.min max_scroll scroll) in
    for i = 0 to rect.h - 1 do
      let idx = start + i in
      if idx < total then
        let py = rect.y + i in
        match arr.(idx) with
        | Help_blank -> ()
        | Help_header title ->
            Card.draw_hairline ~pad_x:0 ~label:title ~focused:false ~bg grid
              ~rect ~y:py ~theme
        | Help_entry e ->
            let rr = Rect.make ~x:rect.x ~y:py ~w:rect.w ~h:1 in
            let keys_s = " " ^ String.concat "/" e.keys ^ " " in
            let base_key_w = Int.min 20 (Int.max 9 (rect.w / 2)) in
            let keys_w = Grapheme.display_width keys_s in
            let desc_w = Grapheme.display_width e.desc in
            let min_desc_w = Int.min desc_w 10 in
            let max_key_w = Int.max base_key_w (rect.w - min_desc_w - 2) in
            let key_col_w = Int.min max_key_w (Int.max base_key_w keys_w) in
            ignore
              (Cell_grid.put_text ~clip:rr grid ~x:(rect.x + 1) ~y:py
                 ~style:key_st
                 (Grapheme.truncate_to_width ~max_width:key_col_w keys_s));
            let dx = rect.x + 2 + key_col_w in
            let slash_s =
              match e.slash_twin with Some s -> " " ^ s | None -> ""
            in
            let slash_w = Grapheme.display_width slash_s in
            let sx = Rect.right rect - slash_w in
            let dw =
              Int.max 0
                ((if slash_w > 0 && sx > dx + 8 then sx - 1
                  else Rect.right rect)
                 - dx)
            in
            if dw > 0 then
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:dx ~y:py ~style:desc_st
                   (Grapheme.truncate_to_width ~max_width:dw e.desc));
            if slash_w > 0 && sx > dx + 8 then
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:sx ~y:py ~style:whisper_st
                   slash_s)
    done

let render_help_overlay grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let w = Int.min (Int.max 0 (rect.w - 4)) 128 in
  let h = Int.min (Int.max 0 (rect.h - 2)) 28 in
  let modal_r = Rect.centered ~outer:rect ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let title =
      Say.resolve lang
        (Say.make ~ko:"? · 동적 단축키 도움말 (SSOT)"
           ~en:"? · Dynamic SSOT Keymap Help")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[↑↓] 스크롤 · [Esc / ?] 닫기"
                    ~en:"[↑↓] Scroll · [Esc / ?] Close"));
          focused = true;
          elevated = true;
        }
    in
    let pad_x = if inner.w >= 72 then 2 else 1 in
    let content0 = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content0) then begin
      let tui_lbl = Model.tui_build_label model in
      let server_lbl = Model.server_build_label model in
      let has_build_bar =
        ((not (String.equal tui_lbl "")) || Option.is_some server_lbl)
        && content0.h >= 4
      in
      let content =
        if not has_build_bar then content0
        else begin
          let bg = Color.of_rgb theme.surface_2 in
          let bar_r =
            Rect.make ~x:content0.x ~y:content0.y ~w:content0.w ~h:1
          in
          let right_edge = Rect.right bar_r in
          let struct_st = Typography.structure ~bg theme in
          let primary_st = Typography.primary ~bg theme in
          let whisper_st = Typography.whisper ~bg theme in
          let mismatch = Model.build_commit_mismatch model in
          let attn_st =
            Typography.status ~bg ~bold:true theme Theme.Status_attention
          in
          let cx = ref bar_r.x in
          let put_seg st txt =
            let rem = right_edge - !cx in
            if rem > 0 then begin
              let fitted = Grapheme.truncate_to_width ~max_width:rem txt in
              let adv =
                Cell_grid.put_text ~clip:bar_r grid ~x:!cx ~y:bar_r.y ~style:st
                  fitted
              in
              cx := !cx + adv
            end
          in
          if not (String.equal tui_lbl "") then begin
            put_seg struct_st "TUI ";
            put_seg primary_st tui_lbl
          end;
          (match server_lbl with
           | None -> ()
           | Some srv ->
               if not (String.equal tui_lbl "") then
                 put_seg whisper_st
                   (" " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " ");
               put_seg struct_st "Server ";
               put_seg (if mismatch then attn_st else primary_st) srv);
          if mismatch then begin
            let full_tag =
              Printf.sprintf "%s %s"
                (Glyph.to_utf8 Glyph.Warning_triangle)
                (Say.resolve lang
                   (Say.make ~ko:"커밋 불일치" ~en:"commit mismatch"))
            in
            let full_w = Grapheme.display_width full_tag in
            if !cx + 2 + full_w <= right_edge then
              ignore
                (Cell_grid.put_text ~clip:bar_r grid ~x:(right_edge - full_w)
                   ~y:bar_r.y ~style:attn_st full_tag)
            else if !cx + 2 <= right_edge then
              put_seg attn_st (" " ^ Glyph.to_utf8 Glyph.Warning_triangle)
          end;
          let header_h =
            if content0.h >= 6 then begin
              Card.draw_hairline ~pad_x ~bg grid ~rect:inner
                ~y:(content0.y + 1) ~theme;
              2
            end
            else 1
          in
          Rect.make ~x:content0.x ~y:(content0.y + header_h) ~w:content0.w
            ~h:(Int.max 0 (content0.h - header_h))
        end
      in
      let scroll = model.nav.help_scroll_offset in
      let groups =
        Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang
        |> List.filter_map (fun (g : Keymap.help_group) ->
               let entries =
                 List.filter
                   (fun (e : Keymap.help_entry) ->
                     Rbac_policy.can_run_keymap_action_in_model model e.action)
                   g.entries
               in
               if entries = [] then None else Some { g with entries })
      in
      let is_left_cat = function
        | Keymap.Cat_navigation | Keymap.Cat_actions -> true
        | Keymap.Cat_overlays | Keymap.Cat_composer | Keymap.Cat_approval ->
            false
      in
      let left_groups =
        List.filter (fun (g : Keymap.help_group) -> is_left_cat g.category)
          groups
      in
      let right_groups =
        List.filter
          (fun (g : Keymap.help_group) -> not (is_left_cat g.category))
          groups
      in
      if content.w >= 72 then
        match Layout.split_h ~gap:3 content [ Layout.Flex 1; Layout.Flex 1 ] with
        | [ l_r; r_r ] ->
            render_help_column grid ~rect:l_r ~theme ~scroll left_groups;
            Card.draw_v_hairline ~bg:(Color.of_rgb theme.surface_2) grid
              ~x:(Rect.right l_r + 1) ~y:content.y ~h:content.h ~theme;
            render_help_column grid ~rect:r_r ~theme ~scroll right_groups
        | _ -> ()
      else
        let prioritized = right_groups @ left_groups in
        render_help_column grid ~rect:content ~theme ~scroll prioritized
    end

(* ---------- Dedicated Question/Ask Answer Modal ---------- *)

let ask_modal_rect ~(rect : Rect.t) =
  let max_w = Int.max 0 (rect.w - 2) in
  let max_h = Int.max 0 (rect.h - 2) in
  let desired_w = Int.max 66 (rect.w * 3 / 4) in
  let w = Int.min max_w (Int.min 96 desired_w) in
  let desired_h = Int.max 16 (rect.h - 4) in
  let h = Int.min max_h (Int.min 32 desired_h) in
  Rect.centered ~outer:rect ~w ~h

let split_graphemes_for_caret ~max_w ~cursor text =
  let norm_text, clusters = Grapheme.segment text in
  let len = String.length norm_text in
  let target = Int.max 0 (Int.min len cursor) in
  let snap =
    List.fold_left
      (fun best (c : Grapheme.cluster) ->
        if c.end_offset <= target then c.end_offset else best)
      0 clusters
  in
  let before_clusters =
    List.filter (fun (c : Grapheme.cluster) -> c.end_offset <= snap) clusters
  in
  let full_before = String.sub norm_text 0 snap in
  let full_after = String.sub norm_text snap (len - snap) in
  if max_w <= 1 then ("", "")
  else
    let caret_budget = Int.max 0 (max_w - 1) in
    let w_before = Grapheme.display_width full_before in
    let w_after = Grapheme.display_width full_after in
    if w_before + w_after <= caret_budget then (full_before, full_after)
    else
      (* Keep cursor visible inside viewport width *)
      let max_before =
        Int.min w_before (Int.max 0 (caret_budget - Int.min 6 w_after))
      in
      let before_arr = Array.of_list before_clusters in
      let start_off = ref snap in
      let bw = ref 0 in
      let i = ref (Array.length before_arr - 1) in
      while !i >= 0 do
        let c = before_arr.(!i) in
        if !bw + c.cell_width <= max_before then begin
          start_off := c.start_offset;
          bw := !bw + c.cell_width;
          decr i
        end
        else i := -1
      done;
      let vis_before = String.sub norm_text !start_off (snap - !start_off) in
      let rem_after = Int.max 0 (caret_budget - !bw) in
      let vis_after =
        Grapheme.truncate_to_width ~ellipsis:"" ~max_width:rem_after full_after
      in
      (vis_before, vis_after)

let render_ask_answer_modal grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  match model.ask_modal with
  | None -> ()
  | Some modal ->
      let modal_r = ask_modal_rect ~rect in
      if Rect.is_empty modal_r then ()
      else
        let lang = model.lang in
        let q_count = List.length modal.ask.questions in
        let live_status = Model.ask_live_status model modal.ask.ask_id in
        let all_done = Model.ask_modal_all_answered modal in
        let title =
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "@%s · 질문 답변" modal.ask.keeper)
               ~en:(Printf.sprintf "@%s · Answer Ask" modal.ask.keeper))
        in
        let is_sending =
          modal.submitting
          || Model.equal_ask_live_status live_status Model.Ask_live_in_flight
        in
        let badge_tone =
          match live_status with
          | Model.Ask_live_closed -> Theme.Status_critical
          | Model.Ask_live_in_flight -> Theme.Status_attention
          | Model.Ask_live_open ->
              if modal.submitting then Theme.Status_attention
              else if Option.is_some modal.error then Theme.Status_critical
              else if all_done then Theme.Status_ok
              else Theme.Status_attention
        in
        let badge_text =
          Printf.sprintf "Q %d/%d"
            (Int.min (Int.max 1 q_count) (modal.question_idx + 1))
            (Int.max 1 q_count)
        in
        let hotkey =
          match live_status with
          | Model.Ask_live_closed ->
              Say.resolve lang
                (Say.make ~ko:"[C] 채팅 · [Esc] 닫기"
                   ~en:"[C] Chat · [Esc] Close")
          | Model.Ask_live_in_flight ->
              Say.resolve lang
                (Say.make ~ko:"전송 중 · [Esc] 닫기"
                   ~en:"Sending · [Esc] Close")
          | Model.Ask_live_open when modal.submitting ->
              Say.resolve lang
                (Say.make ~ko:"전송 중 · [Esc] 닫기"
                   ~en:"Sending · [Esc] Close")
          | Model.Ask_live_open when modal.editing_free_text ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 확정 · [Esc] 선택으로"
                   ~en:"[Enter] Confirm · [Esc] Back")
          | Model.Ask_live_open ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 확인/제출 · [C] 채팅 · [Esc] 닫기"
                   ~en:"[Enter] Confirm/Submit · [C] Chat · [Esc] Close")
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    Card.glyph = Some Glyph.Action_required;
                    text = badge_text;
                    tone = Some badge_tone;
                  };
              hotkey = Some hotkey;
              focused = true;
              elevated = true;
            }
        in
        if not (Rect.is_empty inner) then begin
          let pad_x = if inner.w >= 48 then 2 else 1 in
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
          let content_w = Int.max 0 (inner.w - (2 * pad_x)) in
          let x0 = inner.x + pad_x in
          let y = ref inner.y in
          let bot = Rect.bottom inner in
          (* 1. Honest Live Status / Submitting / Error Banner *)
          let draw_banner ~tone msg =
            if !y < bot then begin
              let br = Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:1 in
              let b_bg = Color.of_rgb theme.surface_1 in
              Cell_grid.fill_rect ~clip:br grid ~rect:br
                ~style:(Typography.primary ~bg:b_bg theme) ();
              ignore
                (Cell_grid.put_text ~clip:br grid ~x:x0 ~y:!y
                   ~style:(Typography.status ~bg:b_bg ~bold:true theme tone)
                   (Grapheme.truncate_to_width ~max_width:content_w msg));
              incr y
            end
          in
          (match live_status with
          | Model.Ask_live_closed ->
              draw_banner ~tone:Theme.Status_critical
                (Say.resolve lang
                   (Say.make
                      ~ko:"⊘ 이미 응답되었거나 철회된 질문입니다 — 제출 비활성화"
                      ~en:"⊘ This Ask was already answered or withdrawn — submission disabled"))
          | Model.Ask_live_in_flight ->
              draw_banner ~tone:Theme.Status_attention
                (Say.resolve lang
                   (Say.make ~ko:"… 응답 전송 중입니다..."
                      ~en:"… Submission in flight..."))
          | Model.Ask_live_open when modal.submitting ->
              draw_banner ~tone:Theme.Status_attention
                (Say.resolve lang
                   (Say.make ~ko:"… 응답 전송 중입니다..."
                      ~en:"… Submission in flight..."))
          | Model.Ask_live_open -> (
              match modal.error with
              | Some err ->
                  draw_banner ~tone:Theme.Status_critical
                    (Printf.sprintf "✕ %s"
                       (Chat_transcript.scrub_secrets_in_text
                          (Say.resolve lang err)))
              | None -> ()));
          (* 2. Question Progress Chips Row *)
          if q_count > 0 && !y < bot then begin
            let chip_r = Rect.make ~x:x0 ~y:!y ~w:content_w ~h:1 in
            let cx = ref x0 in
            List.iteri
              (fun idx (qi : Wire_work.ask_question) ->
                if !cx < x0 + content_w then begin
                  let is_act = Int.equal idx modal.question_idx in
                  let mark, mark_st =
                    match Model.ask_question_response modal qi with
                    | Some Wire_work.Ask_skipped -> ("⊘", whisper_st)
                    | Some (Wire_work.Ask_chose _ | Wire_work.Ask_wrote _) ->
                        ("✓", ok_st)
                    | None -> ("○", attn_st)
                  in
                  let lbl = Printf.sprintf "Q%d %s" (idx + 1) mark in
                  if is_act then begin
                    let a0 =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:acc_st (Glyph.to_utf8 Glyph.Left_rail ^ " ")
                    in
                    cx := !cx + a0;
                    let a1 =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:(Typography.anchor ~bg ~underline:true theme) lbl
                    in
                    cx := !cx + a1 + 2
                  end
                  else begin
                    let a =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:mark_st lbl
                    in
                    cx := !cx + a + 2
                  end
                end)
              modal.ask.questions;
            if q_count > 1 then begin
              let nav_hint =
                Say.resolve lang
                  (Say.make ~ko:"[ / ]·Tab 질문 전환" ~en:"[ / ]·Tab Questions")
              in
              let hw = Grapheme.display_width nav_hint in
              let hx = x0 + content_w - hw in
              if hx > !cx then
                ignore
                  (Cell_grid.put_text ~clip:chip_r grid ~x:hx ~y:!y
                     ~style:whisper_st nav_hint)
            end;
            incr y;
            if !y < bot then begin
              Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:!y ~theme;
              incr y
            end
          end;
          (* 3. Active Question Prompt + Interactive Rows + Footer *)
          match Model.ask_modal_current_question modal with
          | None ->
              if !y < bot then
                ignore
                  (Cell_grid.put_text ~clip:inner grid ~x:x0 ~y:!y
                     ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:content_w
                        (Say.resolve lang
                           (Say.make ~ko:"표시할 질문이 없습니다."
                              ~en:"No questions available in this Ask."))))
          | Some q ->
              let draft = Model.ask_question_draft_for modal q in
              let rows = Model.ask_modal_rows q in
              let total_rows = List.length rows in
              let footer_h = if bot - !y >= 5 then 1 else 0 in
              let body_bot = Int.max !y (bot - footer_h) in
              let body_h = Int.max 0 (body_bot - !y) in
              let sep_h = if body_h >= 6 then 1 else 0 in
              let avail_h = Int.max 0 (body_h - sep_h) in
              let min_rows_h =
                Int.min (Int.max 2 total_rows) (Int.max 2 ((avail_h + 1) / 2))
              in
              let md_h =
                if avail_h <= min_rows_h then 0
                else Int.min (avail_h - min_rows_h) (Int.max 2 (avail_h / 3))
              in
              let prompt_overflow = ref None in
              if md_h > 0 then begin
                let prompt_md =
                  Model.ask_modal_prompt_markdown ~compact:(md_h <= 4)
                    modal.ask q
                in
                let total_md_lines =
                  List.length
                    (Markdown.render_lines ~theme ~width:content_w
                       ~osc8:caps.osc8_hyperlinks prompt_md)
                in
                let md_max_scroll = Int.max 0 (total_md_lines - md_h) in
                let eff_scroll =
                  Int.max 0 (Int.min md_max_scroll modal.prompt_scroll)
                in
                if total_md_lines > md_h then
                  prompt_overflow := Some (eff_scroll + 1, md_max_scroll + 1);
                let md_r = Rect.make ~x:x0 ~y:!y ~w:content_w ~h:md_h in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme
                     ~osc8:caps.osc8_hyperlinks ~scroll:eff_scroll prompt_md);
                y := !y + md_h
              end;
              if sep_h > 0 && !y < body_bot then begin
                let base_lbl =
                  match q.mode with
                  | Wire_work.Ask_single ->
                      Say.resolve lang
                        (Say.make ~ko:"선택지 (단일 선택)"
                           ~en:"Choices (single-select)")
                  | Wire_work.Ask_multi ->
                      Say.resolve lang
                        (Say.make ~ko:"선택지 (다중 선택 · Space 토글)"
                           ~en:"Choices (multi-select · Space toggle)")
                in
                let mode_lbl =
                  match !prompt_overflow with
                  | Some (cur_p, tot_p) ->
                      Printf.sprintf "%s · %s %d/%d [J/K]" base_lbl
                        (Say.resolve lang (Say.make ~ko:"본문" ~en:"Prompt"))
                        cur_p tot_p
                  | None -> base_lbl
                in
                Card.draw_hairline ~pad_x ~bg ~label:mode_lbl ~focused:false
                  grid ~rect:inner ~y:!y ~theme;
                incr y
              end;
              let list_h = Int.max 0 (body_bot - !y) in
              let start_idx =
                if total_rows <= list_h || list_h <= 0 then 0
                else
                  let s = modal.cursor - (list_h / 2) in
                  Int.max 0 (Int.min (total_rows - list_h) s)
              in
              let rows_arr = Array.of_list rows in
              for offset = 0 to list_h - 1 do
                let row_idx = start_idx + offset in
                if row_idx < total_rows && !y + offset < body_bot then begin
                  let ry = !y + offset in
                  let row_r = Rect.make ~x:inner.x ~y:ry ~w:inner.w ~h:1 in
                  let is_cur = Int.equal row_idx modal.cursor in
                  let r_bg =
                    if is_cur then Color.of_rgb theme.selection_bg else bg
                  in
                  Cell_grid.fill_rect ~clip:row_r grid ~rect:row_r
                    ~style:(Typography.primary ~bg:r_bg theme) ();
                  if is_cur then
                    Card.draw_left_rail ~bg:r_bg
                      ~tone:
                        (if modal.editing_free_text then Theme.Status_ok
                         else Theme.Status_active)
                      grid ~x:(x0 - 1) ~y:ry ~theme ~h:1;
                  let text_r = Rect.make ~x:x0 ~y:ry ~w:content_w ~h:1 in
                  let row_pri =
                    if is_cur then Typography.primary ~bg:r_bg ~bold:true theme
                    else { pri_st with bg = r_bg }
                  in
                  let row_wh = { whisper_st with bg = r_bg } in
                  let row_ok = { ok_st with bg = r_bg } in
                  let row_acc = { acc_st with bg = r_bg } in
                  match rows_arr.(row_idx) with
                  | Model.Ask_row_choice (idx, ch) ->
                      let selected =
                        Model.equal_ask_answer_mode draft.mode
                          Model.Ask_mode_choices
                        && List.exists (String.equal ch.choice_id)
                             draft.choice_ids
                      in
                      let mark =
                        match q.mode with
                        | Wire_work.Ask_single -> if selected then "●" else "○"
                        | Wire_work.Ask_multi ->
                            if selected then "[x]" else "[ ]"
                      in
                      let key_s =
                        match Model.ask_choice_hotkey_char idx with
                        | Some kc -> Printf.sprintf "[%c] " kc
                        | None -> ""
                      in
                      let cx = ref x0 in
                      let a0 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:(if selected then row_ok else row_acc)
                          (mark ^ " ")
                      in
                      cx := !cx + a0;
                      let a1 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:row_acc key_s
                      in
                      cx := !cx + a1;
                      let rem_w = Int.max 0 (x0 + content_w - !cx) in
                      let a2 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:row_pri
                          (Grapheme.truncate_to_width ~max_width:rem_w ch.label)
                      in
                      cx := !cx + a2;
                      (match ch.description with
                      | Some desc
                        when not (String.equal (String.trim desc) "") ->
                          let rem2 = Int.max 0 (x0 + content_w - !cx) in
                          if rem2 > 4 then
                            ignore
                              (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                                 ~style:row_wh
                                 (Grapheme.truncate_to_width ~max_width:rem2
                                    (" — " ^ desc)))
                      | Some _ | None -> ())
                  | Model.Ask_row_free_text ->
                      let is_active_ft =
                        Model.equal_ask_answer_mode draft.mode
                          Model.Ask_mode_free_text
                        && not (String.equal (String.trim draft.free_text) "")
                      in
                      let prefix =
                        if modal.editing_free_text then "✎ "
                        else if is_active_ft then "✓ ✎ "
                        else "✎ [i] "
                      in
                      let cx = ref x0 in
                      let a0 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:
                            (if modal.editing_free_text || is_active_ft then
                               row_ok
                             else row_acc)
                          prefix
                      in
                      cx := !cx + a0;
                      let rem_w = Int.max 0 (x0 + content_w - !cx) in
                      if modal.editing_free_text then begin
                        let vis_before, vis_after =
                          split_graphemes_for_caret ~max_w:rem_w
                            ~cursor:draft.free_text_cursor draft.free_text
                        in
                        let ab =
                          Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                            ~style:row_pri vis_before
                        in
                        cx := !cx + ab;
                        let ac =
                          Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                            ~style:row_ok "│"
                        in
                        cx := !cx + ac;
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_pri vis_after)
                      end
                      else if not (String.equal (String.trim draft.free_text) "")
                      then
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_pri
                             (Grapheme.truncate_to_width ~max_width:rem_w
                                draft.free_text))
                      else
                        let ph =
                          match q.free_text_hint with
                          | Some h when not (String.equal (String.trim h) "") ->
                              h
                          | Some _ | None ->
                              Say.resolve lang
                                (Say.make ~ko:"직접 입력 ([i] 또는 [Enter])"
                                   ~en:"Type custom answer ([i] or [Enter])")
                        in
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_wh
                             (Grapheme.truncate_to_width ~max_width:rem_w ph))
                  | Model.Ask_row_skip ->
                      let is_skipped =
                        Model.equal_ask_answer_mode draft.mode
                          Model.Ask_mode_skipped
                      in
                      let lbl =
                        Say.resolve lang
                          (Say.make ~ko:"이 질문 건너뛰기"
                             ~en:"Skip this question")
                      in
                      let txt =
                        if is_skipped then "⊘ [✓] " ^ lbl else "⊘ " ^ lbl
                      in
                      ignore
                        (Cell_grid.put_text ~clip:text_r grid ~x:x0 ~y:ry
                           ~style:(if is_skipped then row_ok else row_wh)
                           (Grapheme.truncate_to_width ~max_width:content_w txt))
                end
              done;
              (* 4. Bottom Keycap Footer *)
              if footer_h > 0 && body_bot < bot then begin
                let fr = Rect.make ~x:x0 ~y:body_bot ~w:content_w ~h:1 in
                let hint =
                  match live_status with
                  | Model.Ask_live_closed ->
                      Say.resolve lang
                        (Say.make ~ko:"[C] 키퍼 채팅 · [Esc] 닫기"
                           ~en:"[C] Keeper Chat · [Esc] Close")
                  | Model.Ask_live_in_flight ->
                      Say.resolve lang
                        (Say.make ~ko:"응답 전송 중... · [Esc] 닫기"
                           ~en:"Submitting... · [Esc] Close")
                  | Model.Ask_live_open when is_sending ->
                      Say.resolve lang
                        (Say.make ~ko:"응답 전송 중... · [Esc] 닫기"
                           ~en:"Submitting... · [Esc] Close")
                  | Model.Ask_live_open ->
                      if modal.editing_free_text then
                        Say.resolve lang
                          (Say.make
                             ~ko:"[←→/Home/End] 커서 · [Enter] 확정 · [Ctrl+Enter] 제출 · [Esc] 선택으로"
                             ~en:"[←→/Home/End] Cursor · [Enter] Confirm · [Ctrl+Enter] Submit · [Esc] Back")
                      else
                        let parts =
                          [
                            Say.resolve lang
                              (Say.make ~ko:"[↑↓/jk] 이동" ~en:"[↑↓/jk] Move");
                            Say.resolve lang
                              (Say.make ~ko:"[Space] 선택" ~en:"[Space] Toggle");
                            Say.resolve lang
                              (Say.make ~ko:"[Enter] 확인" ~en:"[Enter] Confirm");
                          ]
                          @ (if Option.is_some !prompt_overflow then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[J/K] 본문" ~en:"[J/K] Prompt");
                               ]
                             else [])
                          @ (if q.allow_free_text then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[i] 입력" ~en:"[i] Type");
                               ]
                             else [])
                          @ (if q_count > 1 then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[ / ]·Tab 질문"
                                      ~en:"[ / ]·Tab Q");
                               ]
                             else [])
                          @ [
                              Say.resolve lang
                                (Say.make ~ko:"[^↵] 전체제출" ~en:"[^↵] Submit");
                              Say.resolve lang
                                (Say.make ~ko:"[C] 채팅" ~en:"[C] Chat");
                            ]
                        in
                        String.concat " · " parts
                in
                ignore
                  (Cell_grid.put_text ~clip:fr grid ~x:x0 ~y:body_bot
                     ~style:struct_st
                     (Grapheme.truncate_to_width ~max_width:content_w hint))
              end
        end

(* ---------- Public Overlay Dispatcher (Exhaustive on Nav.overlay) ---------- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  match model.nav.overlay with
  | None -> ()
  | Some overlay ->
      if Rect.is_empty rect then ()
      else
        let theme = Theme.of_preset model.theme_preset in
        match overlay with
        | Nav.Palette -> render_palette grid ~cache ~rect ~theme ~model
        | Nav.Account -> Overlay_account.render grid ~cache ~rect ~theme ~model
        | Nav.Settings active_tab ->
            Overlay_settings.render_settings grid ~cache ~rect ~theme ~model
              ~active_tab
        | Nav.Incidents ->
            render_incidents_drawer grid ~cache ~rect ~theme ~model
        | Nav.Queue_context active_tab ->
            Overlay_queue_context.render_queue_context_drawer grid ~cache ~rect
              ~theme ~model ~active_tab
        | Nav.Inline_action kind ->
            Overlay_inline_action.render_inline_action_modal grid ~cache ~rect
              ~theme ~model ~kind
        | Nav.Ask_answer ->
            render_ask_answer_modal grid ~cache ~rect ~theme ~model
        | Nav.Help -> render_help_overlay grid ~cache ~rect ~theme ~model
        | Nav.System_gate gate ->
            Overlay_system_gate.render_system_gate grid ~cache ~rect ~theme
              ~model ~gate
