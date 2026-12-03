open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* Single-pass O(N) grapheme-cluster-safe suffix slicer keeping display width <= limit. *)
let suffix_within_width ~limit s =
  if limit <= 0 then ""
  else
    let clean, clusters = Grapheme.segment s in
    let rec take_rev acc_w start_i = function
      | [] -> start_i
      | (c : Grapheme.cluster) :: rest ->
          if acc_w + c.cell_width <= limit then
            take_rev (acc_w + c.cell_width) c.start_offset rest
          else start_i
    in
    let clen = String.length clean in
    let start_i = take_rev 0 clen (List.rev clusters) in
    String.sub clean start_i (clen - start_i)

(* ---------- Shared Modal Geometry Helpers ---------- *)

let center_rect ~(outer : Rect.t) ~w ~h =
  let cw = Int.max 0 (Int.min outer.w w) in
  let ch = Int.max 0 (Int.min outer.h h) in
  let x = outer.x + ((outer.w - cw) / 2) in
  let y = outer.y + ((outer.h - ch) / 2) in
  Rect.make ~x ~y ~w:cw ~h:ch

let palette_modal_rect ~(rect : Rect.t) =
  let desired_w = Int.max 74 (rect.w * 2 / 3) in
  let w = Int.min (Int.max 0 (rect.w - 2)) (Int.min 104 desired_w) in
  let h = Int.min (Int.max 0 (rect.h - 2)) 22 in
  center_rect ~outer:rect ~w ~h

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

(* ---------- Overlay 2: , / Ctrl+, Complete 2-Pane Tree -> Property Inspector Settings ---------- *)

let compact_settings_tab_label ~(lang : Say.lang) ~compact tab =
  if not compact then Say.resolve lang (Nav.settings_tab_label tab)
  else
    match tab with
    | Nav.Settings_general_ui -> Say.resolve lang (Say.make ~ko:"일반·UI" ~en:"General")
    | Nav.Settings_providers_models -> Say.resolve lang (Say.make ~ko:"프로바이더" ~en:"Providers")
    | Nav.Settings_routing_failover -> Say.resolve lang (Say.make ~ko:"라우팅" ~en:"Routing")
    | Nav.Settings_keepers_companies -> Say.resolve lang (Say.make ~ko:"키퍼·조직" ~en:"Keepers")
    | Nav.Settings_sandbox_ssh -> Say.resolve lang (Say.make ~ko:"샌드박스" ~en:"Sandbox")
    | Nav.Settings_voice_integrations -> Say.resolve lang (Say.make ~ko:"음성·연동" ~en:"Voice")
    | Nav.Settings_board_memory_candle -> Say.resolve lang (Say.make ~ko:"기억·캔들" ~en:"Memory")

let settings_tab_number = function
  | Nav.Settings_general_ui -> 1
  | Nav.Settings_providers_models -> 2
  | Nav.Settings_routing_failover -> 3
  | Nav.Settings_keepers_companies -> 4
  | Nav.Settings_sandbox_ssh -> 5
  | Nav.Settings_voice_integrations -> 6
  | Nav.Settings_board_memory_candle -> 7

let form_provenance_of_wire ~target ~env = function
  | Wire_config.Prov_default -> Form.Prov_default
  | Wire_config.Prov_global | Wire_config.Prov_project -> Form.Prov_global_toml
  | Wire_config.Prov_keeper -> (
      match target with
      | Wire_config.Target_keeper name -> Form.Prov_keeper_toml name
      | Wire_config.Target_runtime | Wire_config.Target_keeper_create ->
          Form.Prov_keeper_toml "keeper")
  | Wire_config.Prov_env_override ->
      Form.Prov_env (match env with Some e -> e | None -> "ENV")

let summarize_structured_json ~lang : Yojson.Safe.t -> string = function
  | `Assoc kvs -> Say.resolve lang (Say.Common.keys_summary (List.length kvs))
  | `List xs -> Say.resolve lang (Say.Common.items_summary (List.length xs))
  | `Bool b -> if b then "true" else "false"
  | `Int n -> Int.to_string n
  | `Intlit s -> s
  | `Float f -> Printf.sprintf "%g" f
  | `String s -> Grapheme.truncate_to_width ~max_width:24 s
  | `Null -> "null"

let form_value_of_wire_field ~lang (f : Wire_config.schema_field) =
  match f.kind with
  | Wire_config.Field_bool -> (
      match f.value with
      | Wire_config.Val_bool b -> Form.Bool_val b
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.Bool_val false)
  | Wire_config.Field_int _ -> (
      match f.value with
      | Wire_config.Val_int n -> Form.int_val n
      | Wire_config.Val_float x -> Form.int_val (int_of_float x)
      | Wire_config.Val_string s -> Form.int_val_of_raw s
      | Wire_config.Val_bool _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.int_val_of_raw "")
  | Wire_config.Field_float _ -> (
      match f.value with
      | Wire_config.Val_float x -> Form.float_val x
      | Wire_config.Val_int n -> Form.float_val (float_of_int n)
      | Wire_config.Val_string s -> Form.float_val_of_raw s
      | Wire_config.Val_bool _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.float_val_of_raw "")
  | Wire_config.Field_enum allowed ->
      let cur =
        match f.value with
        | Wire_config.Val_string s -> s
        | Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ->
            ""
      in
      let selected =
        let rec find i = function
          | [] -> 0
          | x :: _ when String.equal x cur -> i
          | _ :: rest -> find (i + 1) rest
        in
        find 0 allowed
      in
      let opts = List.map (fun s -> (s, Say.literal s)) allowed in
      Form.enum_val ~selected opts
  | Wire_config.Field_secret -> (
      match f.value with
      | Wire_config.Val_secret { configured = false; source = _ } ->
          Form.secret_val ~revealed:false ""
      | Wire_config.Val_secret
          { configured = true; source = Wire_config.Secret_env env_name } ->
          Form.Text_val (Printf.sprintf "[env:%s]" env_name)
      | Wire_config.Val_secret
          { configured = true; source = Wire_config.Secret_inline_redacted } ->
          Form.secret_val ~revealed:false "redacted"
      | Wire_config.Val_secret
          { configured = true; source = Wire_config.Secret_unset } ->
          Form.secret_val ~revealed:false ""
      | Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_null ->
          Form.secret_val ~revealed:false "")
  | Wire_config.Field_string -> (
      match f.value with
      | Wire_config.Val_string s -> Form.Text_val s
      | Wire_config.Val_null -> Form.Text_val ""
      | Wire_config.Val_bool b -> Form.Text_val (if b then "true" else "false")
      | Wire_config.Val_int n -> Form.Text_val (Int.to_string n)
      | Wire_config.Val_float x -> Form.Text_val (Printf.sprintf "%g" x)
      | Wire_config.Val_string_list xs -> Form.Text_val (String.concat ", " xs)
      | Wire_config.Val_structured j ->
          Form.Text_val (summarize_structured_json ~lang j)
      | Wire_config.Val_secret _ -> Form.secret_val ~revealed:false "redacted")
  | Wire_config.Field_string_list -> (
      match f.value with
      | Wire_config.Val_string_list xs -> Form.Text_val (String.concat ", " xs)
      | Wire_config.Val_string s -> Form.Text_val s
      | Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.Text_val "")
  | Wire_config.Field_structured -> (
      match f.value with
      | Wire_config.Val_structured j ->
          Form.Text_val (summarize_structured_json ~lang j)
      | Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string _
      | Wire_config.Val_string_list _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.Text_val "{structured}")

let tui_theme_enum_val (selected_name : string) =
  let opts =
    List.map
      (fun p -> (Theme.preset_name p, Theme.preset_label p))
      Theme.all_presets
  in
  let target_name =
    match Theme.preset_of_name selected_name with
    | Some p -> Theme.preset_name p
    | None -> selected_name
  in
  let selected =
    let rec find i = function
      | [] -> 0
      | p :: _ when String.equal (Theme.preset_name p) target_name -> i
      | _ :: rest -> find (i + 1) rest
    in
    find 0 Theme.all_presets
  in
  Form.enum_val ~selected opts

let tui_language_enum_val (selected_code : string) =
  let selected =
    if String.equal (String.lowercase_ascii (String.trim selected_code)) "en"
    then 1
    else 0
  in
  Form.enum_val ~selected
    [
      ("ko", Say.make ~ko:"한국어" ~en:"Korean (KO)");
      ("en", Say.make ~ko:"English" ~en:"English (EN)");
    ]

let tui_board_sort_enum_val (selected_sort : string) =
  let selected =
    match Wire_knowledge.board_sort_of_string selected_sort with
    | None -> 0
    | Some target ->
        let rec find i = function
          | [] -> 0
          | x :: _ when Wire_knowledge.equal_board_sort x target -> i
          | _ :: rest -> find (i + 1) rest
        in
        find 0 Wire_knowledge.all_board_sorts
  in
  Form.enum_val ~selected
    (List.map
       (fun s ->
         let label = Wire_knowledge.board_sort_to_string s in
         (label, Say.literal label))
       Wire_knowledge.all_board_sorts)

let apply_staged_op_to_value ~lang ~full_key ~(kind : Wire_config.field_kind)
    (op : Wire_config.patch_op) =
  match op with
  | Wire_config.Set_bool { value; _ } -> Form.Bool_val value
  | Wire_config.Set_int { value; _ } -> Form.int_val value
  | Wire_config.Set_float { value; _ } -> Form.float_val value
  | Wire_config.Set_string_array { values; _ } ->
      Form.Text_val (String.concat ", " values)
  | Wire_config.Remove_key _ ->
      Form.Text_val ("(" ^ Say.resolve lang Say.Common.removed ^ ")")
  | Wire_config.Set_scalar { value; _ } ->
      if String.equal full_key "tui.theme" then tui_theme_enum_val value
      else if String.equal full_key "tui.language" then
        tui_language_enum_val value
      else if String.equal full_key "tui.board_sort" then
        tui_board_sort_enum_val value
      else
        (match kind with
        | Wire_config.Field_enum allowed ->
            let selected =
              let rec find i = function
                | [] -> 0
                | x :: _ when String.equal x value -> i
                | _ :: rest -> find (i + 1) rest
              in
              find 0 allowed
            in
            Form.enum_val ~selected
              (List.map (fun s -> (s, Say.literal s)) allowed)
        | Wire_config.Field_bool
        | Wire_config.Field_int _
        | Wire_config.Field_float _
        | Wire_config.Field_string
        | Wire_config.Field_string_list
        | Wire_config.Field_structured ->
            Form.Text_val value
        | Wire_config.Field_secret ->
            Form.secret_val ~revealed:false value)

let form_field_of_schema_field ~(m : Model.t) (f : Wire_config.schema_field) :
    Form.field =
  let initial =
    if String.equal f.full_key "tui.theme" then
      tui_theme_enum_val (Theme.preset_name m.theme_preset)
    else if String.equal f.full_key "tui.language" then
      tui_language_enum_val (Say.lang_code m.lang)
    else if String.equal f.full_key "tui.board_sort" then
      tui_board_sort_enum_val
        (Wire_knowledge.board_sort_to_string m.knowledge.board_sort_by)
    else form_value_of_wire_field ~lang:m.lang f
  in
  let value =
    match m.config.editing_field_key with
    | Some ek when String.equal ek f.full_key -> (
        if f.secret then Form.secret_val ~revealed:false m.config.editing_buffer
        else
          match f.kind with
          | Wire_config.Field_int _ ->
              Form.int_val_of_raw m.config.editing_buffer
          | Wire_config.Field_float _ ->
              Form.float_val_of_raw m.config.editing_buffer
          | Wire_config.Field_secret ->
              Form.secret_val ~revealed:false m.config.editing_buffer
          | Wire_config.Field_bool
          | Wire_config.Field_string
          | Wire_config.Field_enum _
          | Wire_config.Field_string_list
          | Wire_config.Field_structured ->
              Form.Text_val m.config.editing_buffer)
    | Some _ | None -> (
        match
          Config_store.String_map.find_opt f.full_key m.config.dirty_fields
        with
        | Some op ->
            apply_staged_op_to_value ~lang:m.lang ~full_key:f.full_key
              ~kind:f.kind op
        | None -> initial)
  in
  let validators =
    match f.kind with
    | Wire_config.Field_int { min; max } -> [ Form.Int_range { min; max } ]
    | Wire_config.Field_float { min; max } -> [ Form.Float_range { min; max } ]
    | Wire_config.Field_bool
    | Wire_config.Field_string
    | Wire_config.Field_enum _
    | Wire_config.Field_string_list
    | Wire_config.Field_structured
    | Wire_config.Field_secret ->
        []
  in
  (* Always use clean KO/EN human leaf labels — ZERO raw truncated dotted keys *)
  let leaf_label =
    Say.make
      ~ko:(Config_store.field_label ~lang:Say.Lang_ko f)
      ~en:(Config_store.field_label ~lang:Say.Lang_en f)
  in
  let provenance =
    if Config_store.is_tui_pref_key f.full_key then Form.Prov_tui_pref
    else form_provenance_of_wire ~target:m.config.target ~env:f.env f.provenance
  in
  let base =
    Form.make_field ~key:f.full_key ~label:leaf_label
      ?help:(Option.map Say.literal f.description)
      ~provenance
      ~reload_scope:f.reload_scope
      ~validators ~read_only:(not f.writable || f.secret) initial
  in
  let updated = { base with value } in
  { updated with error = Form.validate_field updated }

let inspector_schema_fields (m : Model.t) =
  Config_store.inspector_fields m.config

let settings_form_of_model (m : Model.t) : Form.state =
  let schema_fields = inspector_schema_fields m in
  let fields = List.map (form_field_of_schema_field ~m) schema_fields in
  let st0 = Form.create fields in
  let n = Array.length st0.fields in
  let focused =
    if n <= 0 then 0
    else Int.max 0 (Int.min (n - 1) m.config.selected_field_index)
  in
  {
    st0 with
    focused;
    editing = Config_store.is_editing_field m.config;
    filter = "";
  }

let numbered_diff_of_patch_response (resp : Wire_config.patch_response) =
  if resp.diff_hunks <> [] then
    List.concat_map
      (fun (h : Wire_config.diff_hunk) ->
        let old_l = ref h.old_start in
        let new_l = ref h.new_start in
        List.map
          (fun line ->
            let len = String.length line in
            if len > 0 && Char.equal line.[0] '-' then begin
              let cur = !old_l in
              incr old_l;
              {
                Diff.nrow = Diff.Removed (String.sub line 1 (len - 1));
                old_line = Some cur;
                new_line = None;
              }
            end
            else if len > 0 && Char.equal line.[0] '+' then begin
              let cur = !new_l in
              incr new_l;
              {
                Diff.nrow = Diff.Added (String.sub line 1 (len - 1));
                old_line = None;
                new_line = Some cur;
              }
            end
            else begin
              let o = !old_l in
              let n = !new_l in
              incr old_l;
              incr new_l;
              let body =
                if len > 0 && Char.equal line.[0] ' ' then
                  String.sub line 1 (len - 1)
                else line
              in
              {
                Diff.nrow = Diff.Context body;
                old_line = Some o;
                new_line = Some n;
              }
            end)
          h.lines)
      resp.diff_hunks
  else if not (String.equal (String.trim resp.unified_diff) "") then
    let lines = String.split_on_char '\n' resp.unified_diff in
    let old_l = ref 1 in
    let new_l = ref 1 in
    List.filter_map
      (fun line ->
        let len = String.length line in
        if
          String.starts_with ~prefix:"--- " line
          || String.starts_with ~prefix:"+++ " line
          || String.starts_with ~prefix:"@@ " line
        then None
        else if len > 0 && Char.equal line.[0] '-' then begin
          let o = !old_l in
          incr old_l;
          Some
            {
              Diff.nrow = Diff.Removed (String.sub line 1 (len - 1));
              old_line = Some o;
              new_line = None;
            }
        end
        else if len > 0 && Char.equal line.[0] '+' then begin
          let n = !new_l in
          incr new_l;
          Some
            {
              Diff.nrow = Diff.Added (String.sub line 1 (len - 1));
              old_line = None;
              new_line = Some n;
            }
        end
        else begin
          let o = !old_l in
          let n = !new_l in
          incr old_l;
          incr new_l;
          let body =
            if len > 0 && Char.equal line.[0] ' ' then
              String.sub line 1 (len - 1)
            else line
          in
          Some
            {
              Diff.nrow = Diff.Context body;
              old_line = Some o;
              new_line = Some n;
            }
        end)
      lines
  else []

(* Multi-subgroup renderer: uses Wave A's 2-row surface_2 section header +
   Card.draw_hairline ~label sub-group dividers + exception-only chips +
   4-row Tier-4 italic help/diff footer when a Provider/Entity section spans
   2+ sub-groups (e.g. credentials, headers, healthcheck, usage-read). *)

type grouped_inspector_row =
  | Group_divider of string
  | Group_field of int * Form.field

let format_inspector_value ~lang = function
  | Form.Text_val s -> s
  | Form.Multiline_val s ->
      let lines = String.split_on_char '\n' s in
      let first = match lines with h :: _ -> h | [] -> "" in
      let count = List.length lines in
      if count <= 1 then first else Printf.sprintf "%s (+%dL)" first (count - 1)
  | Form.Int_val { raw; _ } | Form.Float_val { raw; _ } -> raw
  | Form.Bool_val b ->
      if b then
        Glyph.to_utf8 Glyph.Check_mark
        ^ " "
        ^ Say.resolve lang (Say.make ~ko:"켜짐" ~en:"ON")
      else
        Glyph.to_utf8 Glyph.Live_idle
        ^ " "
        ^ Say.resolve lang (Say.make ~ko:"꺼짐" ~en:"OFF")
  | Form.Enum_val { selected; options } ->
      if selected >= 0 && selected < Array.length options then
        Printf.sprintf "\xe2\x80\xb9 %s \xe2\x80\xba"
          (Say.resolve lang (snd options.(selected)))
      else "\xe2\x80\xb9\xe2\x80\xba"
  | Form.Secret_val { raw; revealed } ->
      if revealed then raw else Form.masked_display_localized ~lang raw

let format_footer_diff_val ~after = function
  | Form.Text_val s -> Printf.sprintf "\"%s\"" s
  | Form.Multiline_val s -> Printf.sprintf "\"%s\"" (String.escaped s)
  | Form.Int_val { raw; _ } | Form.Float_val { raw; _ } -> raw
  | Form.Bool_val b -> if b then "true" else "false"
  | Form.Enum_val { selected; options } ->
      if selected >= 0 && selected < Array.length options then
        Printf.sprintf "\"%s\"" (fst options.(selected))
      else "\"\""
  | Form.Secret_val { raw; _ } ->
      if String.length raw = 0 then "\"(empty)\""
      else if after then "\"[redacted] (modified)\""
      else "\"[redacted]\""

let grouped_exception_chip ~lang ~(theme : Theme.t) ~bg
    ~(hdr : Form.section_header) (f : Form.field) =
  if not (Form.equal_field_value f.value f.initial) then
    Some
      ( Glyph.to_utf8 Glyph.Live_healthy
        ^ " "
        ^ Say.resolve lang (Say.make ~ko:"수정됨" ~en:"Modified"),
        Typography.status ~bg ~bold:true theme Theme.Status_attention )
  else
    match f.value with
    | Form.Secret_val { revealed = false; _ } ->
        Some
          ( Say.resolve lang (Say.make ~ko:"[비밀·마스킹]" ~en:"[Secret]"),
            Typography.whisper ~bg theme )
    | Form.Text_val _
    | Form.Multiline_val _
    | Form.Int_val _
    | Form.Float_val _
    | Form.Bool_val _
    | Form.Enum_val _
    | Form.Secret_val { revealed = true; _ } -> (
        match f.provenance with
        | Form.Prov_env _
          when not (Form.equal_provenance f.provenance hdr.provenance) ->
            Some
              ( Say.resolve lang (Say.make ~ko:"[환경변수]" ~en:"[Env]"),
                Typography.status ~bg theme Theme.Status_active )
        | Form.Prov_default
          when not (Form.equal_provenance f.provenance hdr.provenance) ->
            Some
              ( Say.resolve lang (Say.make ~ko:"[기본값]" ~en:"[Default]"),
                Typography.whisper ~bg theme )
        | Form.Prov_keeper_toml _
        | Form.Prov_global_toml
        | Form.Prov_tui_pref
        | Form.Prov_env _
        | Form.Prov_default ->
            if not (Form.equal_reload_scope f.reload_scope hdr.reload_scope) then
              Some
                ( Say.resolve lang (Form.reload_scope_label f.reload_scope),
                  Typography.status ~bg theme
                    (Form.reload_scope_token f.reload_scope) )
            else None)

let theme_preview_for_field (field : Form.field) =
  match field.value with
  | Form.Enum_val { options; selected } ->
    if String.equal field.key "tui.theme" && selected >= 0
       && selected < Array.length options then
      Option.map Theme.of_preset (Theme.preset_of_name (fst options.(selected)))
    else None
  | Form.Text_val _ | Form.Multiline_val _ | Form.Int_val _ | Form.Float_val _
  | Form.Bool_val _ | Form.Secret_val _ -> None

let draw_theme_preview grid ~(rect : Rect.t) ~lang ~(theme : Theme.t)
    ~(preview : Theme.t) =
  let bg = Color.of_rgb theme.surface_1 in
  let canvas = Color.of_rgb preview.surface_0 in
  let card = Color.of_rgb preview.surface_2 in
  let selected =
    Style.make ~bg:(Color.of_rgb preview.selection_bg)
      ~fg:(Color.of_rgb preview.selection_fg) ~attrs:Attr.bold ()
  in
  let status_label = Typography.primary ~bg:card preview in
  let status_sample label tone =
    (label, status_label, Some (Typography.status ~bg:card preview tone))
  in
  let samples =
    [
      ( Say.make ~ko:"본문" ~en:"Text",
        Typography.primary ~bg:canvas preview,
        None );
      (Say.make ~ko:"선택" ~en:"Selected", selected, None);
      status_sample (Say.make ~ko:"정상" ~en:"OK") Theme.Status_ok;
      status_sample (Say.make ~ko:"주의" ~en:"Warn") Theme.Status_attention;
      status_sample (Say.make ~ko:"실패" ~en:"Failed") Theme.Status_critical;
    ]
  in
  let caption = Say.resolve lang (Say.make ~ko:"미리보기" ~en:"Preview") ^ "  " in
  let x =
    rect.x
    + Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y
        ~style:(Typography.structure ~bg theme) caption
  in
  let draw_sample x (label, style, swatch) =
    let text = " " ^ Say.resolve lang label ^ " " in
    let width = Grapheme.display_width text in
    if x + width > Rect.right rect then x
    else
      let advance = Cell_grid.put_text ~clip:rect grid ~x ~y:rect.y ~style text in
      Option.iter
        (fun style ->
          Cell_grid.put_glyph ~clip:rect grid ~x ~y:rect.y ~style Glyph.Live_healthy)
        swatch;
      x + advance + 1
  in
  ignore (List.fold_left draw_sample x samples)

let draw_grouped_section_form grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang
    ~pad_x ~(hdr : Form.section_header) ~(form_state : Form.state)
    ~(schema_fields : Wire_config.schema_field list) ~(model : Model.t)
    ~insp_focused =
  if Rect.is_empty rect then ()
  else
    let bg_card = Color.of_rgb theme.surface_1 in
    let bg_hdr = Color.of_rgb theme.surface_2 in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg:bg_card theme) ();
    (* 1. Single 2-row surface_2 Section Provenance & Reload-Scope Header Band *)
    let hdr_h = if rect.h >= 5 then (if rect.h >= 8 then 3 else 2) else 0 in
    if hdr_h >= 2 then begin
      let band_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:2 in
      Cell_grid.fill_rect ~clip:rect grid ~rect:band_r
        ~style:(Typography.primary ~bg:bg_hdr theme) ();
      let px = Int.max 0 (Int.min pad_x ((rect.w - 1) / 2)) in
      let ix = rect.x + px in
      let iw = Int.max 0 (rect.w - (2 * px)) in
      if iw > 0 then begin
        let row0 = Rect.make ~x:ix ~y:rect.y ~w:iw ~h:1 in
        let title = Say.resolve lang hdr.title in
        let pfx =
          match hdr.canonical_prefix with Some s -> String.trim s | None -> ""
        in
        let pw = Grapheme.display_width pfx in
        let tmax = if pw > 0 && iw > pw + 4 then iw - pw - 2 else iw in
        let adv =
          Cell_grid.put_text ~clip:row0 grid ~x:ix ~y:rect.y
            ~style:
              (if insp_focused then Typography.accent ~bg:bg_hdr ~bold:true theme
               else Typography.structure ~bg:bg_hdr ~bold:true theme)
            (Grapheme.truncate_to_width ~max_width:tmax title)
        in
        if pw > 0 && adv + 2 < iw then begin
          let fit_p = Grapheme.truncate_to_width ~max_width:(iw - adv - 2) pfx in
          let fw = Grapheme.display_width fit_p in
          ignore
            (Cell_grid.put_text ~clip:row0 grid ~x:(ix + iw - fw) ~y:rect.y
               ~style:(Typography.whisper ~bg:bg_hdr theme) fit_p)
        end;
        let row1 = Rect.make ~x:ix ~y:(rect.y + 1) ~w:iw ~h:1 in
        let prov_s =
          Say.resolve lang (Say.make ~ko:"출처: " ~en:"Source: ")
          ^ Say.resolve lang (Form.provenance_label hdr.provenance)
        in
        let apply_lbl =
          Typography.sep_dot
          ^ Say.resolve lang (Say.make ~ko:"적용: " ~en:"Apply: ")
        in
        let scope_s = Say.resolve lang (Form.reload_scope_label hdr.reload_scope) in
        let cx = ref ix in
        let a1 =
          Cell_grid.put_text ~clip:row1 grid ~x:!cx ~y:(rect.y + 1)
            ~style:(Typography.structure ~bg:bg_hdr theme) prov_s
        in
        cx := !cx + a1;
        let a2 =
          Cell_grid.put_text ~clip:row1 grid ~x:!cx ~y:(rect.y + 1)
            ~style:(Typography.whisper ~bg:bg_hdr ~italic:false theme) apply_lbl
        in
        cx := !cx + a2;
        ignore
          (Cell_grid.put_text ~clip:row1 grid ~x:!cx ~y:(rect.y + 1)
             ~style:
               (Typography.status ~bg:bg_hdr theme
                  (Form.reload_scope_token hdr.reload_scope))
             scope_s)
      end
    end;
    let body_top = rect.y + hdr_h in
    let body_avail = Int.max 0 (rect.h - hdr_h) in
    let footer_h = if body_avail >= 7 then 4 else 0 in
    let fields_h = Int.max 0 (body_avail - footer_h) in
    let fields_r = Rect.make ~x:rect.x ~y:body_top ~w:rect.w ~h:fields_h in
    let footer_r =
      Rect.make ~x:rect.x ~y:(Rect.bottom fields_r) ~w:rect.w ~h:footer_h
    in
    (* Build virtual row list interleaving Card.draw_hairline sub-group dividers *)
    let items_rev = ref [] in
    let prev_sg = ref None in
    let fields_arr = form_state.fields in
    if schema_fields = [] then
      Array.iteri
        (fun idx f -> items_rev := Group_field (idx, f) :: !items_rev)
        fields_arr
    else
      List.iteri
        (fun idx (sf : Wire_config.schema_field) ->
          if idx < Array.length fields_arr then begin
            let sg = Config_store.field_sub_group model.config sf in
            (match sg with
             | Some g when not (Option.equal String.equal !prev_sg (Some g)) ->
                 items_rev :=
                   Group_divider (Wire_config.sub_group_label ~lang g)
                   :: !items_rev
             | None when Option.is_some !prev_sg ->
                 items_rev :=
                   Group_divider
                     (Say.resolve lang (Say.make ~ko:"일반" ~en:"General"))
                   :: !items_rev
             | Some _ | None -> ());
            prev_sg := sg;
            items_rev := Group_field (idx, fields_arr.(idx)) :: !items_rev
          end)
        schema_fields;
    let rows_arr = Array.of_list (List.rev !items_rev) in
    let total_vrows = Array.length rows_arr in
    let focused_vpos =
      let rec find i =
        if i >= total_vrows then 0
        else
          match rows_arr.(i) with
          | Group_field (idx, _) when Int.equal idx form_state.focused -> i
          | Group_divider _ | Group_field _ -> find (i + 1)
      in
      find 0
    in
    let vrow_heights =
      Array.init total_vrows (fun i ->
          match rows_arr.(i) with
          | Group_divider _ -> 1
          | Group_field (_, f) -> (
              match f.error with Some _ -> 2 | None -> 1))
    in
    let start_vpos =
      if total_vrows = 0 || fields_r.h <= 0 then 0
      else
        let pos = Int.max 0 (Int.min (total_vrows - 1) focused_vpos) in
        let sum_to_pos = ref 0 in
        for i = 0 to pos do
          sum_to_pos := !sum_to_pos + vrow_heights.(i)
        done;
        if !sum_to_pos <= fields_r.h then 0
        else
          let used = ref vrow_heights.(pos) in
          let start = ref pos in
          while !start > 0 && !used + vrow_heights.(!start - 1) <= fields_r.h do
            decr start;
            used := !used + vrow_heights.(!start)
          done;
          !start
    in
    let rpad = Int.max 0 (Int.min pad_x ((fields_r.w - 1) / 4)) in
    let rail_x = fields_r.x + rpad in
    let label_x = rail_x + 2 in
    let usable_w = Int.max 0 (fields_r.w - (2 * rpad)) in
    let label_w = Int.max 12 (Int.min 22 (usable_w / 3)) in
    let right_edge = Rect.right fields_r - rpad in
    let y = ref fields_r.y in
    let bottom = Rect.bottom fields_r in
    for vpos = start_vpos to total_vrows - 1 do
      if !y < bottom then
        match rows_arr.(vpos) with
        | Group_divider label ->
            Card.draw_hairline ~pad_x:rpad ~label ~focused:false ~bg:bg_card
              grid ~rect:fields_r ~y:!y ~theme;
            incr y
        | Group_field (idx, f) ->
            let is_selected = Int.equal idx form_state.focused in
            let is_focused = is_selected && insp_focused in
            let row_bg_rgb =
              if is_focused then theme.selection_bg
              else if is_selected then theme.surface_2
              else theme.surface_1
            in
            let rbg = Color.of_rgb row_bg_rgb in
            let row_r = Rect.make ~x:fields_r.x ~y:!y ~w:fields_r.w ~h:1 in
            Cell_grid.fill_rect ~clip:fields_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_focused then
              Cell_grid.put_glyph ~clip:row_r grid ~x:rail_x ~y:!y
                ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                Glyph.Left_rail;
            let lbl_st =
              if is_focused then Typography.anchor ~bg:rbg theme
              else if is_selected then Typography.primary ~bg:rbg theme
              else Typography.structure ~bg:rbg theme
            in
            ignore
              (Cell_grid.put_text ~clip:row_r grid ~x:label_x ~y:!y
                 ~style:lbl_st
                 (Grapheme.truncate_to_width ~max_width:label_w
                    (Say.resolve lang f.label)));
            let val_x = label_x + label_w + 2 in
            let avail_right = Int.max 0 (right_edge - val_x) in
            let chip = grouped_exception_chip ~lang ~theme ~bg:rbg ~hdr f in
            let chip_w =
              match chip with
              | Some (s, _) -> Grapheme.display_width s
              | None -> 0
            in
            let show_chip = chip_w > 0 && avail_right > chip_w + 8 in
            let val_w =
              if show_chip then avail_right - chip_w - 2 else avail_right
            in
            let val_str = format_inspector_value ~lang f.value in
            let val_fg =
              match f.value with
              | Form.Bool_val true -> theme.status_ok
              | Form.Bool_val false -> theme.text_muted
              | Form.Secret_val { revealed = false; _ } -> theme.status_attention
              | Form.Text_val _
              | Form.Multiline_val _
              | Form.Int_val _
              | Form.Float_val _
              | Form.Enum_val _
              | Form.Secret_val { revealed = true; _ } ->
                  if f.read_only then theme.text_muted
                  else if is_focused then theme.text_bright
                  else theme.text_primary
            in
            let val_attrs =
              if is_focused && form_state.editing then Attr.underline
              else
                match f.value with
                | Form.Bool_val true -> Attr.bold
                | Form.Bool_val false
                | Form.Text_val _
                | Form.Multiline_val _
                | Form.Int_val _
                | Form.Float_val _
                | Form.Enum_val _
                | Form.Secret_val _ ->
                    Attr.none
            in
            let val_st =
              Style.make ~fg:(Color.of_rgb val_fg) ~bg:rbg ~attrs:val_attrs ()
            in
            if val_w > 0 then begin
              let is_editing_this =
                is_focused && form_state.editing
                && Option.equal String.equal model.config.editing_field_key
                     (Some f.key)
              in
              if is_editing_this then begin
                let raw, cur =
                  match f.value with
                  | Form.Secret_val { revealed = false; _ } ->
                      (val_str, String.length val_str)
                  | Form.Text_val _
                  | Form.Multiline_val _
                  | Form.Int_val _
                  | Form.Float_val _
                  | Form.Bool_val _
                  | Form.Enum_val _
                  | Form.Secret_val { revealed = true; _ } ->
                      let buf = model.config.editing_buffer in
                      (buf, Config_store.clamp_edit_cursor buf model.config.editing_cursor)
                in
                let raw_len = String.length raw in
                let before = String.sub raw 0 cur in
                let after = String.sub raw cur (raw_len - cur) in
                let marked = before ^ "▏" ^ after in
                let rendered =
                  if Grapheme.display_width marked <= val_w then marked
                  else
                    let budget = Int.max 1 (val_w - 1) in
                    let keep_before = Int.max 1 ((budget * 2) / 3) in
                    let head_s =
                      if Grapheme.display_width before > keep_before then
                        "…" ^ suffix_within_width ~limit:keep_before before
                      else before
                    in
                    Grapheme.truncate_to_width ~max_width:val_w
                      (head_s ^ "▏" ^ after)
                in
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:val_x ~y:!y
                     ~style:val_st rendered)
              end
              else
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:val_x ~y:!y
                     ~style:val_st
                     (Grapheme.truncate_to_width ~max_width:val_w val_str))
            end;
            (match chip with
             | Some (cs, cst) when show_chip ->
                 ignore
                   (Cell_grid.put_text ~clip:row_r grid
                      ~x:(right_edge - chip_w) ~y:!y ~style:cst cs)
             | Some _ | None -> ());
            incr y;
            (match f.error with
             | Some err when !y < bottom ->
                 let err_r = Rect.make ~x:fields_r.x ~y:!y ~w:fields_r.w ~h:1 in
                 let err_st =
                   Typography.status ~bg:bg_card ~bold:true theme
                     Theme.Status_critical
                 in
                 Cell_grid.put_glyph ~clip:err_r grid ~x:rail_x ~y:!y
                   ~style:err_st Glyph.Left_rail;
                 ignore
                   (Cell_grid.put_text ~clip:err_r grid ~x:label_x ~y:!y
                      ~style:err_st
                      (Grapheme.truncate_to_width
                         ~max_width:(Int.max 0 (right_edge - label_x))
                         (Glyph.to_utf8 Glyph.Live_failing
                          ^ " "
                          ^ Say.resolve lang err)));
                 incr y
             | Some _ | None -> ())
    done;
    (* 3. Dedicated 4-row Tier-4 italic focused field key/help/diff footer *)
    if footer_h >= 3 then begin
      Card.draw_hairline ~pad_x:rpad ~bg:bg_card grid ~rect:footer_r
        ~y:footer_r.y ~theme;
      let focused_f =
        if
          form_state.focused >= 0
          && form_state.focused < Array.length form_state.fields
        then Some form_state.fields.(form_state.focused)
        else None
      in
      let fx = footer_r.x + rpad in
      let fw = Int.max 0 (footer_r.w - (2 * rpad)) in
      match focused_f with
      | None -> ()
      | Some f ->
          let theme_preview = theme_preview_for_field f in
          let y1 = footer_r.y + 1 in
          if y1 < Rect.bottom footer_r then begin
            let r1 = Rect.make ~x:fx ~y:y1 ~w:fw ~h:1 in
            let kp = Say.resolve lang (Say.make ~ko:"키: " ~en:"Key: ") in
            let adv =
              Cell_grid.put_text ~clip:r1 grid ~x:fx ~y:y1
                ~style:(Typography.whisper ~bg:bg_card ~italic:false theme) kp
            in
            ignore
              (Cell_grid.put_text ~clip:r1 grid ~x:(fx + adv) ~y:y1
                 ~style:(Typography.structure ~bg:bg_card theme)
                 (Grapheme.truncate_to_width ~max_width:(Int.max 0 (fw - adv))
                    f.key))
          end;
          let y2 = footer_r.y + 2 in
          let showed_shortcut_hint_on_y2 =
            Option.is_none f.error && Option.is_none f.help
            && Option.is_none theme_preview
          in
          if y2 < Rect.bottom footer_r then begin
            let r2 = Rect.make ~x:fx ~y:y2 ~w:fw ~h:1 in
            match (f.error, theme_preview, f.help) with
            | Some err, _, _ ->
                ignore
                  (Cell_grid.put_text ~clip:r2 grid ~x:fx ~y:y2
                     ~style:
                       (Typography.status ~bg:bg_card ~bold:true theme
                          Theme.Status_critical)
                     (Grapheme.truncate_to_width ~max_width:fw
                        (Glyph.to_utf8 Glyph.Live_failing
                         ^ " "
                         ^ Say.resolve lang err)))
            | None, Some preview, _ ->
                draw_theme_preview grid ~rect:r2 ~lang ~theme ~preview
            | None, None, Some h ->
                ignore
                  (Cell_grid.put_text ~clip:r2 grid ~x:fx ~y:y2
                     ~style:(Typography.whisper ~bg:bg_card theme)
                     (Grapheme.truncate_to_width ~max_width:fw
                        (Say.resolve lang h)))
            | None, None, None ->
                ignore
                  (Cell_grid.put_text ~clip:r2 grid ~x:fx ~y:y2
                     ~style:(Typography.whisper ~bg:bg_card theme)
                     (Grapheme.truncate_to_width ~max_width:fw
                        (Say.resolve lang
                           (Say.make
                              ~ko:"[←→] 값 변경 · [Enter] 편집 · [d] Dry-run · [Ctrl+S] 저장 · [Tab] 트리"
                              ~en:"[←→] Cycle · [Enter] Edit · [d] Dry-run · [Ctrl+S] Save · [Tab] Tree"))))
          end;
          let y3 = footer_r.y + 3 in
          if y3 < Rect.bottom footer_r then begin
            let r3 = Rect.make ~x:fx ~y:y3 ~w:fw ~h:1 in
            if not (Form.equal_field_value f.value f.initial) then begin
              let before_s = format_footer_diff_val ~after:false f.initial in
              let after_s = format_footer_diff_val ~after:true f.value in
              let lbl =
                Say.resolve lang (Say.make ~ko:"변경: " ~en:"Changed: ")
              in
              let cx = ref fx in
              let a0 =
                Cell_grid.put_text ~clip:r3 grid ~x:!cx ~y:y3
                  ~style:(Typography.whisper ~bg:bg_card ~italic:false theme) lbl
              in
              cx := !cx + a0;
              let a1 =
                Cell_grid.put_text ~clip:r3 grid ~x:!cx ~y:y3
                  ~style:
                    (Typography.status ~bg:bg_card theme Theme.Status_critical)
                  before_s
              in
              cx := !cx + a1;
              let a2 =
                Cell_grid.put_text ~clip:r3 grid ~x:!cx ~y:y3
                  ~style:(Typography.whisper ~bg:bg_card ~italic:false theme)
                  " -> "
              in
              cx := !cx + a2;
              ignore
                (Cell_grid.put_text ~clip:r3 grid ~x:!cx ~y:y3
                   ~style:
                     (Typography.status ~bg:bg_card ~bold:true theme
                        Theme.Status_ok)
                   (Grapheme.truncate_to_width
                      ~max_width:(Int.max 0 (fx + fw - !cx))
                      after_s))
            end
            else if not showed_shortcut_hint_on_y2 then
              let hint =
                match theme_preview with
                | Some _ ->
                    Say.make ~ko:"[←→/Enter] 테마 즉시 적용"
                      ~en:"[←→/Enter] Apply theme immediately"
                | None ->
                    Say.make
                      ~ko:"[←→] 값 변경 · [Enter] 편집 · [d] Dry-run · [Tab] 트리"
                      ~en:"[←→] Cycle · [Enter] Edit · [d] Dry-run · [Tab] Tree"
              in
              ignore
                (Cell_grid.put_text ~clip:r3 grid ~x:fx ~y:y3
                   ~style:(Typography.whisper ~bg:bg_card theme)
                   (Grapheme.truncate_to_width ~max_width:fw
                      (Say.resolve lang hint)))
          end
    end

let render_settings_tree_pane grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let bg = Color.of_rgb theme.surface_1 in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg theme) ();
    let rows = Config_store.visible_tree_rows model.config in
    let arr = Array.of_list rows in
    let total = Array.length arr in
    let tree_focused =
      Config_store.equal_settings_pane model.config.settings_pane
        Config_store.Pane_tree
    in
    let body_r =
      if rect.h >= 4 then begin
        let hdr_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:1 in
        let hdr_bg =
          Color.of_rgb (if tree_focused then theme.surface_2 else theme.surface_1)
        in
        Cell_grid.fill_rect ~clip:rect grid ~rect:hdr_r
          ~style:(Typography.primary ~bg:hdr_bg theme) ();
        if tree_focused then
          Cell_grid.put_glyph ~clip:hdr_r grid ~x:rect.x ~y:rect.y
            ~style:(Typography.accent ~bg:hdr_bg ~bold:true theme)
            Glyph.Left_rail;
        let hdr_lbl =
          if tree_focused then
            Say.resolve lang
              (Say.make ~ko:"▸ 탐색 트리 · 활성" ~en:"▸ TREE · FOCUS")
          else
            Say.resolve lang
              (Say.make ~ko:"탐색 트리 [Tab]" ~en:"Tree [Tab]")
        in
        let hdr_st =
          if tree_focused then Typography.accent ~bg:hdr_bg ~bold:true theme
          else Typography.whisper ~bg:hdr_bg theme
        in
        ignore
          (Cell_grid.put_text ~clip:hdr_r grid ~x:(rect.x + 2) ~y:rect.y
             ~style:hdr_st
             (Grapheme.truncate_to_width ~max_width:(Int.max 0 (rect.w - 3))
                hdr_lbl));
        Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      end
      else rect
    in
    let sel_idx =
      if total <= 0 then 0
      else Int.max 0 (Int.min (total - 1) model.config.selected_section_idx)
    in
    let active_sec_id =
      match Config_store.selected_section model.config with
      | Some s -> Some s.section_id
      | None -> None
    in
    let active_sec_row_idx =
      match active_sec_id with
      | None -> None
      | Some sid ->
          let rec find i =
            if i >= total then None
            else
              match arr.(i) with
              | Config_store.Tree_section s
                when String.equal s.section_id sid ->
                  Some i
              | Config_store.Tree_section _
              | Config_store.Tree_category _
              | Config_store.Tree_models_catalog_toggle _ ->
                  find (i + 1)
          in
          find 0
    in
    let effective_sel_idx =
      if tree_focused then sel_idx
      else match active_sec_row_idx with Some i -> i | None -> sel_idx
    in
    let start, _ =
      Table.compute_viewport ~total_rows:total ~viewport_rows:body_r.h
        ~scroll:model.config.tree_scroll_offset
        ~selected:(Some effective_sel_idx)
    in
    let compact_tree = body_r.w <= 25 in
    for i = 0 to body_r.h - 1 do
      let idx = start + i in
      if idx < total then begin
        let py = body_r.y + i in
        let row_r = Rect.make ~x:body_r.x ~y:py ~w:body_r.w ~h:1 in
        match arr.(idx) with
        | Config_store.Tree_category
            { category = _; tab; collapsed; section_count; field_count; dirty_count } ->
            let is_sel = Int.equal idx effective_sel_idx in
            let rbg =
              Color.of_rgb
                (if is_sel && tree_focused then theme.selection_bg
                 else if is_sel then theme.surface_2
                 else theme.surface_1)
            in
            Cell_grid.fill_rect ~clip:body_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_sel && tree_focused then
              Cell_grid.put_glyph ~clip:row_r grid ~x:body_r.x ~y:py
                ~style:
                  (Style.make ~fg:(Color.of_rgb theme.accent) ~bg:rbg
                     ~attrs:Attr.bold ())
                Glyph.Left_rail;
            let chev =
              if collapsed then Glyph.to_utf8 Glyph.Expand_closed
              else Glyph.to_utf8 Glyph.Expand_open
            in
            let num = settings_tab_number tab in
            let lbl =
              compact_settings_tab_label ~lang ~compact:compact_tree tab
            in
            let count_n =
              if field_count > 0 then field_count else section_count
            in
            let count_s =
              if count_n > 0 then Printf.sprintf "(%d)" count_n else ""
            in
            let dirty_s =
              if dirty_count > 0 then Glyph.to_utf8 Glyph.Live_healthy ^ " "
              else ""
            in
            let right_w =
              Grapheme.display_width dirty_s + Grapheme.display_width count_s
            in
            let left_x = body_r.x + 2 in
            let right_edge = Rect.right body_r - 1 in
            let left_max =
              Int.max 0 (right_edge - left_x - right_w - (if right_w > 0 then 1 else 0))
            in
            let txt = Printf.sprintf "%s %d %s" chev num lbl in
            let txt_st =
              if is_sel && tree_focused then Typography.anchor ~bg:rbg theme
              else if is_sel then Typography.structure ~bg:rbg ~bold:true theme
              else Typography.structure ~bg:rbg ~bold:true theme
            in
            if left_max > 0 then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:left_x ~y:py
                   ~style:txt_st
                   (Grapheme.truncate_to_width ~max_width:left_max txt));
            let rx = ref (right_edge - right_w) in
            if dirty_count > 0 && !rx > left_x then begin
              let d_adv =
                Cell_grid.put_text ~clip:row_r grid ~x:!rx ~y:py
                  ~style:
                    (Typography.status ~bg:rbg ~bold:true theme
                       Theme.Status_attention)
                  dirty_s
              in
              rx := !rx + d_adv
            end;
            if String.length count_s > 0 && !rx > left_x then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:!rx ~y:py
                   ~style:(Typography.whisper ~bg:rbg theme) count_s)
        | Config_store.Tree_models_catalog_toggle
            { expanded; model_count; dirty_count } ->
            let is_sel = Int.equal idx effective_sel_idx in
            let rbg =
              Color.of_rgb
                (if is_sel && tree_focused then theme.selection_bg
                 else if is_sel then theme.surface_2
                 else theme.surface_1)
            in
            Cell_grid.fill_rect ~clip:body_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_sel && tree_focused then
              Cell_grid.put_glyph ~clip:row_r grid ~x:body_r.x ~y:py
                ~style:
                  (Style.make ~fg:(Color.of_rgb theme.accent) ~bg:rbg
                     ~attrs:Attr.bold ())
                Glyph.Left_rail;
            let chev =
              if expanded then Glyph.to_utf8 Glyph.Expand_open
              else Glyph.to_utf8 Glyph.Expand_closed
            in
            let lbl =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%s 모델 카탈로그 (%d개)" chev model_count)
                   ~en:(Printf.sprintf "%s Models Catalog (%d)" chev model_count))
            in
            let left_x = body_r.x + 3 in
            let right_edge = Rect.right body_r - 1 in
            let dirty_w = if dirty_count > 0 then 2 else 0 in
            let max_w = Int.max 0 (right_edge - left_x - dirty_w) in
            let st =
              if is_sel && tree_focused then Typography.anchor ~bg:rbg theme
              else Typography.whisper ~bg:rbg theme
            in
            if max_w > 0 then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:left_x ~y:py ~style:st
                   (Grapheme.truncate_to_width ~max_width:max_w lbl));
            if dirty_count > 0 then
              Cell_grid.put_glyph ~clip:row_r grid ~x:(right_edge - 1) ~y:py
                ~style:
                  (Typography.status ~bg:rbg ~bold:true theme
                     Theme.Status_attention)
                Glyph.Live_healthy
        | Config_store.Tree_section sec ->
            let is_sel = Int.equal idx effective_sel_idx in
            let rbg =
              Color.of_rgb
                (if is_sel && tree_focused then theme.selection_bg
                 else if is_sel then theme.surface_2
                 else theme.surface_1)
            in
            Cell_grid.fill_rect ~clip:body_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_sel && tree_focused then
              Cell_grid.put_glyph ~clip:row_r grid ~x:body_r.x ~y:py
                ~style:
                  (Style.make ~fg:(Color.of_rgb theme.accent) ~bg:rbg
                     ~attrs:Attr.bold ())
                Glyph.Left_rail;
            let indent = if sec.is_catalog_group then 4 else 3 in
            let left_x = body_r.x + indent in
            let right_edge = Rect.right body_r - 1 in
            let right_str, right_st =
              if sec.dirty_count > 0 then
                ( Glyph.to_utf8 Glyph.Live_healthy,
                  Typography.status ~bg:rbg ~bold:true theme
                    Theme.Status_attention )
              else
                ( Printf.sprintf "%d" sec.badge_count,
                  Typography.whisper ~bg:rbg theme )
            in
            let rw = Grapheme.display_width right_str in
            let max_w = Int.max 0 (right_edge - left_x - rw - 1) in
            let title_st =
              if is_sel && tree_focused then Typography.anchor ~bg:rbg theme
              else if is_sel then Typography.structure ~bg:rbg ~bold:true theme
              else Typography.primary ~bg:rbg theme
            in
            if max_w > 0 then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:left_x ~y:py
                   ~style:title_st
                   (Grapheme.truncate_to_width ~max_width:max_w sec.title));
            if rw > 0 && right_edge - rw > left_x then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:(right_edge - rw) ~y:py
                   ~style:right_st right_str)
      end
    done

let render_dry_run_pane ?(scroll = 0) grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~lang ~pad_x ~(dry_run_preview : Config_store.dry_run_state) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg theme) ();
    Card.draw_hairline ~pad_x ~label:"Dry-run TOML Diff" ~focused:false ~bg
      grid ~rect ~y:rect.y ~theme;
    let content = Rect.inset ~left:pad_x ~right:pad_x rect in
    let y = ref (rect.y + 1) in
    let bottom = Rect.bottom rect in
    let put style txt =
      if !y < bottom && content.w > 0 then begin
        let rr = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
        ignore
          (Cell_grid.put_text ~clip:rr grid ~x:content.x ~y:!y ~style
             (Grapheme.truncate_to_width ~max_width:content.w txt));
        incr y
      end
    in
    match dry_run_preview with
    | Config_store.Dry_run_idle -> ()
    | Config_store.Dry_run_loading ->
        put (Typography.status ~bg ~bold:true theme Theme.Status_attention)
          (Say.resolve lang
             (Say.make
                ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " TOML Diff 검증 중 (dry_run)...")
                ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Computing TOML dry_run diff...")))
    | Config_store.Dry_run_failed err ->
        put (Typography.status ~bg ~bold:true theme Theme.Status_critical)
          (Printf.sprintf "%s dry_run: %s" (Glyph.to_utf8 Glyph.Live_failing) err)
    | Config_store.Dry_run_ready resp ->
        let rel =
          Say.resolve lang
            (Form.reload_scope_label resp.reload_scope)
        in
        put (Typography.status ~bg ~bold:true theme Theme.Status_ok)
          (Say.resolve lang
             (Say.make
                ~ko:(Printf.sprintf "%s Dry-run 검증 통과 · %s"
                       (Glyph.to_utf8 Glyph.Check_mark) rel)
                ~en:(Printf.sprintf "%s Dry-run valid · %s"
                       (Glyph.to_utf8 Glyph.Check_mark) rel)));
        List.iter
          (fun w ->
            put (Typography.status ~bg ~bold:true theme Theme.Status_attention)
              (Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Warning_triangle) w))
          resp.validation_warnings;
        let diff_rows = numbered_diff_of_patch_response resp in
        if diff_rows <> [] && !y < bottom && content.w > 0 then
          let diff_r =
            Rect.make ~x:content.x ~y:!y ~w:content.w ~h:(Int.max 0 (bottom - !y))
          in
          ignore
            (Diff.draw grid ~rect:diff_r ~theme ~language:Code_lexer.Toml
               ~scroll diff_rows)

let section_base_provenance ~target (sec : Config_store.settings_tree_section) =
  (* Prefer file-level provenance (Global/Project/Keeper TOML) as the section
     header when any non-env field carries it, so single env-overridden secrets
     render cleanly as exception chips instead of relabeling the whole entity
     as "Env:ENV". *)
  let file_prov =
    List.find_map
      (fun (f : Wire_config.schema_field) ->
        match f.provenance with
        | Wire_config.Prov_keeper ->
            Some (form_provenance_of_wire ~target ~env:f.env f.provenance)
        | Wire_config.Prov_global | Wire_config.Prov_project ->
            Some Form.Prov_global_toml
        | Wire_config.Prov_default | Wire_config.Prov_env_override -> None)
      sec.fields
  in
  match file_prov with
  | Some p -> p
  | None ->
      let first_env =
        List.find_map (fun (f : Wire_config.schema_field) -> f.env) sec.fields
      in
      form_provenance_of_wire ~target ~env:first_env sec.provenance

let render_settings_inspector_pane grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = if rect.w >= 50 then 2 else 1 in
    let insp_focused =
      (not (Config_store.is_two_pane_width ~cols:model.viewport.cols))
      || Config_store.equal_settings_pane model.config.settings_pane
           Config_store.Pane_inspector
    in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg theme) ();
    (* Pane Focus Header Bar so Tab switch between Tree and Inspector is unmistakable *)
    let rect =
      if rect.h >= 4 then begin
        let hdr_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:1 in
        let hdr_bg =
          Color.of_rgb (if insp_focused then theme.surface_2 else theme.surface_1)
        in
        Cell_grid.fill_rect ~clip:rect grid ~rect:hdr_r
          ~style:(Typography.primary ~bg:hdr_bg theme) ();
        if insp_focused then
          Cell_grid.put_glyph ~clip:hdr_r grid ~x:rect.x ~y:rect.y
            ~style:(Typography.accent ~bg:hdr_bg ~bold:true theme)
            Glyph.Left_rail;
        let hdr_lbl =
          if insp_focused then
            Say.resolve lang
              (Say.make ~ko:"▸ 속성 검사기 · 활성  [←→] 값 변경 · [Enter] 편집 · [Del] 삭제"
                 ~en:"▸ INSPECTOR · FOCUS  [←→] Cycle · [Enter] Edit · [Del] Remove")
          else
            Say.resolve lang
              (Say.make ~ko:"  속성 검사기  [Tab]으로 포커스 이동"
                 ~en:"  Inspector  [Tab] to focus")
        in
        let hdr_st =
          if insp_focused then Typography.accent ~bg:hdr_bg ~bold:true theme
          else Typography.whisper ~bg:hdr_bg theme
        in
        ignore
          (Cell_grid.put_text ~clip:hdr_r grid ~x:(rect.x + pad_x) ~y:rect.y
             ~style:hdr_st
             (Grapheme.truncate_to_width
                ~max_width:(Int.max 0 (rect.w - (2 * pad_x)))
                hdr_lbl));
        Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      end
      else rect
    in
    (* Optional 1-row New Keeper Name input banner when Target_keeper_create *)
    let rect =
      match model.config.target with
      | Wire_config.Target_keeper_create when rect.h >= 5 ->
          let kr = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:1 in
          let editing_name = Config_store.is_editing_new_keeper_name model.config in
          let kbg =
            Color.of_rgb (if editing_name then theme.selection_bg else theme.surface_2)
          in
          Cell_grid.fill_rect ~clip:rect grid ~rect:kr
            ~style:(Typography.primary ~bg:kbg theme) ();
          let kst, ktxt =
            if editing_name then
              ( Typography.anchor ~bg:kbg theme
              , Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "새 키퍼 이름: %s_  [Enter] 확정 · [Esc] 취소"
                            model.config.editing_buffer)
                     ~en:(Printf.sprintf "New keeper name: %s_  [Enter] Confirm · [Esc] Cancel"
                            model.config.editing_buffer)) )
            else if String.equal (String.trim model.config.new_keeper_name) "" then
              ( Typography.status ~bg:kbg ~bold:true theme Theme.Status_attention
              , Say.resolve lang
                  (Say.make
                     ~ko:"△ 새 키퍼 이름 미지정 — [n] 키로 이름을 입력하세요"
                     ~en:"△ New keeper name unset — press [n] to enter name") )
            else
              ( Typography.status ~bg:kbg ~bold:true theme Theme.Status_ok
              , Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "✓ 새 키퍼: %s  ([n] 변경 · [d] 검증 · [Ctrl+S] 생성)"
                            model.config.new_keeper_name)
                     ~en:(Printf.sprintf "✓ New keeper: %s  ([n] Rename · [d] Diff · [Ctrl+S] Create)"
                            model.config.new_keeper_name)) )
          in
          ignore
            (Cell_grid.put_text ~clip:kr grid ~x:(rect.x + pad_x) ~y:rect.y
               ~style:kst
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (rect.w - (2 * pad_x)))
                  ktxt));
          Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      | Wire_config.Target_keeper_create
      | Wire_config.Target_runtime
      | Wire_config.Target_keeper _ ->
          rect
    in
    (* Optional 1-row Save Receipt / Snapshot Banner at top when present *)
    let save_banner_opt =
      match model.config.save_state with
      | Config_store.Save_in_flight ->
          Some
            ( Typography.status ~bg ~bold:true theme Theme.Status_attention,
              Say.resolve lang
                (Say.make
                   ~ko:(Glyph.to_utf8 Glyph.Live_working ^ " 원자적 저장 중...")
                   ~en:(Glyph.to_utf8 Glyph.Live_working ^ " Saving atomically..."))
            )
      | Config_store.Save_succeeded resp ->
          let sid =
            match resp.snapshot_id with Some s -> s | None -> resp.new_sha256
          in
          let rel =
            Say.resolve lang
              (Form.reload_scope_label resp.reload_scope)
          in
          Some
            ( Typography.status ~bg ~bold:true theme Theme.Status_ok,
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%s 저장됨 · snapshot:%s · %s"
                          (Glyph.to_utf8 Glyph.Check_mark) sid rel)
                   ~en:(Printf.sprintf "%s Saved · snapshot:%s · %s"
                          (Glyph.to_utf8 Glyph.Check_mark) sid rel)) )
      | Config_store.Save_failed err ->
          Some
            ( Typography.status ~bg ~bold:true theme Theme.Status_critical,
              Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Live_failing) err )
      | Config_store.Save_idle -> (
          match model.config.last_snapshot_id with
          | Some sid ->
              Some
                ( Typography.status ~bg theme Theme.Status_ok,
                  Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "%s 최근 스냅샷: %s"
                              (Glyph.to_utf8 Glyph.Check_mark) sid)
                       ~en:(Printf.sprintf "%s Last snapshot: %s"
                              (Glyph.to_utf8 Glyph.Check_mark) sid)) )
          | None -> None)
    in
    let work_r =
      match save_banner_opt with
      | Some (st, txt) when rect.h >= 6 ->
          let br = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:1 in
          Cell_grid.fill_rect ~clip:rect grid ~rect:br
            ~style:(Typography.primary ~bg:(Color.of_rgb theme.surface_2) theme)
            ();
          ignore
            (Cell_grid.put_text ~clip:br grid ~x:(rect.x + pad_x) ~y:rect.y
               ~style:
                 { st with bg = Color.of_rgb theme.surface_2 }
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (rect.w - (2 * pad_x)))
                  txt));
          Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      | Some _ | None -> rect
    in
    let has_dry_run =
      match model.config.dry_run_preview with
      | Config_store.Dry_run_idle -> false
      | Config_store.Dry_run_loading
      | Config_store.Dry_run_ready _
      | Config_store.Dry_run_failed _ ->
          true
    in
    let form_r, dry_r =
      if has_dry_run && work_r.h >= 10 then
        let desired_dry =
          match model.config.dry_run_preview with
          | Config_store.Dry_run_ready resp ->
              let n_rows = List.length (numbered_diff_of_patch_response resp) in
              Int.min (work_r.h / 2) (Int.max 5 (n_rows + 3))
          | Config_store.Dry_run_loading | Config_store.Dry_run_failed _ -> 3
          | Config_store.Dry_run_idle -> 0
        in
        let top_h = Int.max 5 (work_r.h - desired_dry) in
        Rect.split_v work_r ~top_h
      else (work_r, Rect.empty)
    in
    let schema_fields = inspector_schema_fields model in
    let form_state = settings_form_of_model model in
    let section_header : Form.section_header =
      match Config_store.selected_section model.config with
      | Some sec ->
          {
            title = Say.literal sec.title;
            canonical_prefix = Some sec.subtitle;
            provenance =
              section_base_provenance ~target:model.config.target sec;
            reload_scope = sec.reload_scope;
          }
      | None ->
          if Nav.equal_settings_tab model.config.active_tab Nav.Settings_general_ui
          then
            {
              title = Say.make ~ko:"일반 · UI 환경설정" ~en:"General & UI Preferences";
              canonical_prefix = Some "tui";
              provenance = Form.Prov_tui_pref;
              reload_scope = Form.Hot_reload;
            }
          else
            {
              title = Nav.settings_tab_label model.config.active_tab;
              canonical_prefix = None;
              provenance = Form.Prov_default;
              reload_scope = Form.Hot_reload;
            }
    in
    if Array.length form_state.fields = 0 then begin
      (* Calm empty / loading state inside Right Inspector *)
      let msg =
        match model.config.schema with
        | Observed.Loading _ ->
            Say.resolve lang
              (Say.make
                 ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " 설정 스키마 불러오는 중...")
                 ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Loading configuration schema..."))
        | Observed.Failed { reason; _ } ->
            Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Live_failing) reason
        | Observed.Value _ | Observed.Absent | Observed.Unreported ->
            if not (String.equal (String.trim model.config.search_query) "") then
              Say.resolve lang
                (Say.make ~ko:"검색어와 일치하는 설정 항목이 없습니다."
                   ~en:"No configuration fields match the search query.")
            else
              Say.resolve lang
                (Say.make ~ko:"왼쪽 트리에서 카테고리 또는 엔티티를 선택하세요."
                   ~en:"Select a category or entity from the left tree.")
      in
      let st =
        match model.config.schema with
        | Observed.Failed _ ->
            Typography.status ~bg ~bold:true theme Theme.Status_critical
        | Observed.Loading _ | Observed.Value _ | Observed.Absent
        | Observed.Unreported ->
            Typography.whisper ~bg theme
      in
      ignore
        (Cell_grid.put_text ~clip:form_r grid ~x:(form_r.x + pad_x)
           ~y:(form_r.y + 1) ~style:st
           (Grapheme.truncate_to_width
              ~max_width:(Int.max 0 (form_r.w - (2 * pad_x)))
              msg))
    end
    else
      draw_grouped_section_form grid ~rect:form_r ~theme ~lang ~pad_x
        ~hdr:section_header ~form_state ~schema_fields ~model ~insp_focused;
    if not (Rect.is_empty dry_r) then
      render_dry_run_pane ~scroll:model.config.dry_run_scroll_offset grid
        ~rect:dry_r ~theme ~lang ~pad_x
        ~dry_run_preview:model.config.dry_run_preview

let format_build_summary (model : Model.t) =
  let tui_lbl = Model.tui_build_label model in
  let server_lbl = Model.server_build_label model in
  let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
  match (String.equal tui_lbl "", server_lbl) with
  | true, None -> None
  | false, None -> Some ("TUI " ^ tui_lbl)
  | true, Some srv -> Some ("Server " ^ srv)
  | false, Some srv ->
      let mark =
        if Model.build_commit_mismatch model then
          " " ^ Glyph.to_utf8 Glyph.Warning_triangle
        else ""
      in
      Some (Printf.sprintf "TUI %s%sServer %s%s" tui_lbl sep srv mark)

let render_settings grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~active_tab =
  (* Full overlay rect so underlying workspace chrome never bleeds at col 0 / right wall *)
  let modal_r = rect in
  if Rect.is_empty modal_r then ()
  else
    match Rbac_policy.decide_overlay model.auth_session (Nav.Settings active_tab) with
    | Rbac.Denied reason ->
        Render_util.draw_locked_panel grid ~cache ~rect:modal_r ~theme ~model
          ~title:(Say.make ~ko:"설정 · Configuration" ~en:"Settings · Configuration")
          ~reason
    | Rbac.Allowed ->
    let lang = model.lang in
    let dirty_n = Config_store.dirty_count model.config in
    let tui_lbl = Model.tui_build_label model in
    let server_lbl = Model.server_build_label model in
    let show_server_in_subtitle = modal_r.w >= 132 && dirty_n = 0 in
    let subtitle =
      if show_server_in_subtitle then format_build_summary model
      else if not (String.equal tui_lbl "") then Some ("TUI " ^ tui_lbl)
      else
        match server_lbl with
        | Some srv -> Some ("Server " ^ srv)
        | None -> None
    in
    let title =
      if modal_r.w < 110 && Option.is_some subtitle then
        Say.resolve lang (Say.make ~ko:"설정" ~en:"Settings")
      else
        Say.resolve lang
          (Say.make ~ko:"설정 · Configuration" ~en:"Settings · Configuration")
    in
    let badge =
      if dirty_n > 0 then
        Some
          {
            Card.glyph = Some Glyph.Live_healthy;
            text =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "변경 %d건" dirty_n)
                   ~en:(Printf.sprintf "%d modified" dirty_n));
            tone = Some Theme.Status_attention;
          }
      else None
    in
    let hotkey =
      if modal_r.w < 110 then
        Say.resolve lang
          (Say.make ~ko:"[^S] 저장 · [d] 검증 · [Esc] 닫기"
             ~en:"[^S] Save · [d] Diff · [Esc] Close")
      else
        Say.resolve lang
          (Say.make ~ko:"[d] Dry-run · [Ctrl+S] 저장 · [Esc] 닫기"
             ~en:"[d] Dry-run · [Ctrl+S] Save · [Esc] Close")
    in
    let tree_focused =
      modal_r.w >= 74
      && Config_store.equal_settings_pane model.config.settings_pane
           Config_store.Pane_tree
    in
    let footer_hint =
      if tree_focused then
        if modal_r.w >= 96 then
          Say.resolve lang
            (Say.make
               ~ko:"[↑↓] 이동 · [←→] 접기/펼치기 · [Enter] 열기 · [Tab] 검사기 · [/] 검색 · [?]"
               ~en:"[↑↓] Move · [←→] Fold/Unfold · [Enter] Open · [Tab] Inspector · [/] Search · [?]")
        else
          Say.resolve lang
            (Say.make ~ko:"[↑↓] 이동 · [←→] 접기/펼치기 · [Tab] 검사기"
               ~en:"[↑↓] Move · [←→] Fold/Unfold · [Tab] Inspector")
      else if modal_r.w >= 96 then
        Say.resolve lang
          (Say.make
             ~ko:"[↑↓] 항목 · [←→] 값 변경 · [Enter] 편집 · [Tab] 트리 · [Del] 삭제 · [/] 검색 · [?]"
             ~en:"[↑↓] Field · [←→] Cycle · [Enter] Edit · [Tab] Tree · [Del] Remove · [/] Search · [?]")
      else if modal_r.w >= 74 then
        Say.resolve lang
          (Say.make ~ko:"[↑↓] 항목 · [←→] 값 변경 · [Enter] 편집 · [Tab] 트리"
             ~en:"[↑↓] Field · [←→] Cycle · [Enter] Edit · [Tab] Tree")
      else
        Say.resolve lang
          (Say.make ~ko:"[↑↓] 항목 · [←→] 값 변경 · [Enter] 편집 · [/] 검색"
             ~en:"[↑↓] Field · [←→] Cycle · [Enter] Edit · [/] Search")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          subtitle;
          badge;
          hotkey = Some hotkey;
          footer_hint = Some footer_hint;
          focused = true;
          elevated = false;
        }
    in
    if not (Rect.is_empty inner) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let pill_bg = Color.of_rgb theme.surface_2 in
      let pad_x = if inner.w >= 96 then 2 else 1 in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      (* Row 0: Target Switcher + Global / Search Pill + Dirty / Keycap Strip *)
      let top_r = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
      let tx = ref (inner.x + pad_x) in
      let target_prefix =
        Say.resolve lang (Say.make ~ko:"대상: " ~en:"Target: ")
      in
      let p_adv =
        Cell_grid.put_text ~clip:top_r grid ~x:!tx ~y:inner.y ~style:struct_st
          target_prefix
      in
      tx := !tx + p_adv;
      let target_pill =
        match model.config.target with
        | Wire_config.Target_runtime -> " runtime.toml "
        | Wire_config.Target_keeper name -> Printf.sprintf " keeper:%s " name
        | Wire_config.Target_keeper_create ->
            let kn =
              if Config_store.is_editing_new_keeper_name model.config then
                model.config.editing_buffer ^ "_"
              else if String.equal (String.trim model.config.new_keeper_name) ""
              then "<new: press n>"
              else model.config.new_keeper_name
            in
            Printf.sprintf " + %s " kn
      in
      let tp_adv =
        Cell_grid.put_text ~clip:top_r grid ~x:!tx ~y:inner.y
          ~style:(Typography.accent ~bg:pill_bg ~bold:true theme)
          (" " ^ Glyph.to_utf8 Glyph.Live_healthy)
      in
      tx := !tx + tp_adv;
      let tn_adv =
        Cell_grid.put_text ~clip:top_r grid ~x:!tx ~y:inner.y
          ~style:(Typography.anchor ~bg:pill_bg theme)
          target_pill
      in
      tx := !tx + tn_adv + 2;
      (* Global / Search Pill with live cross-section match count *)
      let q_trimmed = String.trim model.config.search_query in
      let match_sec_count, match_field_count =
        if String.equal q_trimmed "" then (0, 0)
        else
          let secs = Config_store.tree_sections model.config in
          let f_tot =
            List.fold_left
              (fun acc (s : Config_store.settings_tree_section) ->
                acc + s.badge_count)
              0 secs
          in
          (List.length secs, f_tot)
      in
      let search_txt, search_st =
        if model.nav.filter_focused then
          let count_tag =
            if String.equal q_trimmed "" then ""
            else
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf " (%d섹션·%d항목)" match_sec_count
                          match_field_count)
                   ~en:(Printf.sprintf " (%d sec · %d)" match_sec_count
                          match_field_count))
          in
          ( Printf.sprintf " / %s_%s " model.config.search_query count_tag,
            Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme )
        else if not (String.equal q_trimmed "") then
          ( Printf.sprintf " / %s · %d " q_trimmed match_field_count,
            Typography.accent ~bg:pill_bg ~bold:true theme )
        else
          ( Say.resolve lang
              (Say.make ~ko:"[/] 모든 설정 검색..." ~en:"[/] Search all settings..."),
            whisper_st )
      in
      let right_edge = Rect.right inner - pad_x in
      let right_dirty_txt =
        if dirty_n > 0 then
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "%s 변경 %d건"
                      (Glyph.to_utf8 Glyph.Live_healthy) dirty_n)
               ~en:(Printf.sprintf "%s %d modified"
                      (Glyph.to_utf8 Glyph.Live_healthy) dirty_n))
        else ""
      in
      let rd_w = Grapheme.display_width right_dirty_txt in
      let show_dirty = rd_w > 0 && right_edge - rd_w > !tx + 4 in
      let dirty_x = right_edge - rd_w in
      let server_row_txt, server_row_st =
        if not show_server_in_subtitle then
          match server_lbl with
          | Some srv ->
              let mismatch = Model.build_commit_mismatch model in
              let txt =
                if mismatch then
                  Printf.sprintf "Server %s %s" srv
                    (Glyph.to_utf8 Glyph.Warning_triangle)
                else "Server " ^ srv
              in
              (txt, if mismatch then attn_st else whisper_st)
          | None -> ("", whisper_st)
        else ("", whisper_st)
      in
      let srv_w = Grapheme.display_width server_row_txt in
      let server_right_edge = if show_dirty then dirty_x - 2 else right_edge in
      let server_x = server_right_edge - srv_w in
      let show_server_row = srv_w > 0 && server_x >= !tx + 14 in
      let reserved_left_edge =
        if show_server_row then server_x - 2
        else if show_dirty then dirty_x - 2
        else right_edge
      in
      let search_max_w = Int.max 0 (reserved_left_edge - !tx) in
      if search_max_w > 6 then
        ignore
          (Cell_grid.put_text ~clip:top_r grid ~x:!tx ~y:inner.y ~style:search_st
             (Grapheme.truncate_to_width ~max_width:search_max_w search_txt));
      if show_server_row then
        ignore
          (Cell_grid.put_text ~clip:top_r grid ~x:server_x ~y:inner.y
             ~style:server_row_st server_row_txt);
      if show_dirty then
        ignore
          (Cell_grid.put_text ~clip:top_r grid ~x:dirty_x ~y:inner.y
             ~style:attn_st right_dirty_txt);
      (* Row 1: Subtle border_subtle horizontal hairline *)
      if inner.h >= 2 then
        Card.draw_hairline ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
      (* Rows 2..end: 2-Pane Tree -> Property Inspector *)
      let body_r =
        Rect.make ~x:inner.x ~y:(inner.y + 2) ~w:inner.w
          ~h:(Int.max 0 (inner.h - 2))
      in
      if not (Rect.is_empty body_r) then begin
        if body_r.w >= 72 then
          let tree_w = if body_r.w >= 100 then 32 else 24 in
          let tree_r = Rect.make ~x:body_r.x ~y:body_r.y ~w:tree_w ~h:body_r.h in
          let div_x = Rect.right tree_r in
          let insp_x = div_x + 1 in
          let insp_r =
            Rect.make ~x:insp_x ~y:body_r.y
              ~w:(Int.max 0 (Rect.right body_r - insp_x))
              ~h:body_r.h
          in
          render_settings_tree_pane grid ~rect:tree_r ~theme ~model;
          Card.draw_v_hairline ~bg grid ~x:div_x ~y:body_r.y ~h:body_r.h ~theme;
          render_settings_inspector_pane grid ~rect:insp_r ~theme ~model
        else begin
          (* Micro (<72 cols): 1-row breadcrumb picker + full-width Property Inspector *)
          let crumb_r = Rect.make ~x:body_r.x ~y:body_r.y ~w:body_r.w ~h:1 in
          let sec_title =
            match Config_store.selected_section model.config with
            | Some s -> s.title
            | None ->
                Say.resolve lang (Nav.settings_tab_label model.config.active_tab)
          in
          let crumb =
            Printf.sprintf "%s %d %s %s %s"
              (Glyph.to_utf8 Glyph.Expand_open)
              (settings_tab_number model.config.active_tab)
              (compact_settings_tab_label ~lang ~compact:true
                 model.config.active_tab)
              (Glyph.to_utf8 Glyph.Prompt_caret)
              sec_title
          in
          ignore
            (Cell_grid.put_text ~clip:crumb_r grid ~x:(crumb_r.x + 1) ~y:crumb_r.y
               ~style:(Typography.accent ~bg ~bold:true theme)
               (Grapheme.truncate_to_width ~max_width:(Int.max 0 (crumb_r.w - 2))
                  crumb));
          let insp_r =
            Rect.make ~x:body_r.x ~y:(body_r.y + 1) ~w:body_r.w
              ~h:(Int.max 0 (body_r.h - 1))
          in
          render_settings_inspector_pane grid ~rect:insp_r ~theme ~model
        end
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
    else center_rect ~outer:rect ~w:drawer_w ~h:drawer_h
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
            "…" ^ suffix_within_width ~limit:keep s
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
  let modal_r = center_rect ~outer:rect ~w ~h in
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

(* ---------- Overlay 5: Inline Action & /btw Side-Query Modal ---------- *)

let inline_action_title ~lang (kind : Nav.inline_action_kind) =
  match kind with
  | Nav.Board_goal_proposal ->
      Say.resolve lang
        (Say.make ~ko:"#goals 보드 제안 작성" ~en:"Board #goals Proposal")
  | Nav.Goal_confirmation_proof ->
      Say.resolve lang
        (Say.make ~ko:"목표 완료 확정 증명 입력"
           ~en:"Goal Confirmation Proof")
  | Nav.Memory_act_form ->
      Say.resolve lang
        (Say.make ~ko:"사서 기억 복구 (/memory/act)" ~en:"Memory Recovery Act")
  | Nav.Wiki_edit_form ->
      Say.resolve lang (Say.make ~ko:"위키 문서 편집" ~en:"Edit Wiki Page")
  | Nav.Fusion_launch_form ->
      Say.resolve lang (Say.make ~ko:"퓨전 패널 실행" ~en:"Launch Fusion Panel")
  | Nav.Runtime_assign_form ->
      Say.resolve lang
        (Say.make ~ko:"키퍼 런타임 배정 / 기본 경로"
           ~en:"Assign Keeper Runtime / Default Route")
  | Nav.Setup_account_key_form ->
      Say.resolve lang
        (Say.make ~ko:"프로바이더 API 키 등록" ~en:"Register Provider API Key")
  | Nav.Setup_login_start_form ->
      Say.resolve lang
        (Say.make ~ko:"공식 CLI 계정 로그인" ~en:"Start Official CLI Login")
  | Nav.Ma_provider_login_form ->
      Say.resolve lang
        (Say.make ~ko:"다중 계정 CLI 로그인" ~en:"Multi-Account CLI Login")
  | Nav.Ma_provider_key_add_form ->
      Say.resolve lang
        (Say.make ~ko:"개인 프로바이더 API 키 등록"
           ~en:"Register Personal Provider API Key")
  | Nav.Ma_provider_key_replace_form { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "개인 API 키 교체 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Rotate Personal API Key · %s (%s)" integration_id
                provider_account_id))
  | Nav.Ma_provider_key_remove_confirm { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "개인 API 키 계정 삭제 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Remove Personal Key Account · %s (%s)"
                integration_id provider_account_id))
  | Nav.Ma_provider_verify_form { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "프로바이더 계정 검증 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Verify Provider Account · %s (%s)" integration_id
                provider_account_id))
  | Nav.Ma_keeper_create_form ->
      Say.resolve lang
        (Say.make ~ko:"개인 키퍼 생성" ~en:"Create Personal Keeper")
  | Nav.Ma_keeper_assign_form { keeper_id } ->
      Say.resolve lang
        (Say.make
           ~ko:("런타임 배정 · " ^ keeper_id)
           ~en:("Assign Runtime · " ^ keeper_id))
  | Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id } ->
      let target =
        match expected_conversation_id with
        | Some id -> keeper_id ^ " · " ^ id
        | None -> keeper_id
      in
      Say.resolve lang
        (Say.make
           ~ko:("메시지 전송 · " ^ target)
           ~en:("Send Turn · " ^ target))
  | Nav.Btw_query ->
      Say.resolve lang (Say.make ~ko:"임시 질문 (/btw)" ~en:"Side-Query (/btw)")
  | Nav.Gate_reject id ->
      Say.resolve lang
        (Say.make ~ko:("게이트 거절 · " ^ id) ~en:("Gate Reject · " ^ id))
  | Nav.Verification_reject id ->
      Say.resolve lang
        (Say.make ~ko:("검증 거절 · " ^ id) ~en:("Verification Reject · " ^ id))
  | Nav.Harness_overrule id ->
      Say.resolve lang
        (Say.make ~ko:("판정 재정의 · " ^ id) ~en:("Harness Overrule · " ^ id))
  | Nav.Task_cancel id ->
      Say.resolve lang
        (Say.make ~ko:("작업 취소 · " ^ id) ~en:("Cancel Task · " ^ id))
  | Nav.Goal_drop id ->
      Say.resolve lang
        (Say.make ~ko:("목표 중단(Drop) · " ^ id) ~en:("Drop Goal · " ^ id))
  | Nav.Schedule_form ->
      Say.resolve lang (Say.make ~ko:"새 일정 생성" ~en:"Create Schedule")
  | Nav.Connector_form ->
      Say.resolve lang (Say.make ~ko:"새 커넥터 연결" ~en:"Add Connector")
  | Nav.Repo_add_form ->
      Say.resolve lang (Say.make ~ko:"저장소 추가" ~en:"Add Repository")
  | Nav.Board_new_post ->
      Say.resolve lang (Say.make ~ko:"보드 새 글 작성" ~en:"New Board Post")
  | Nav.Board_comment { post_id; parent_id } -> (
      match parent_id with
      | Some pid ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "대댓글 작성 (%s)" pid)
               ~en:(Printf.sprintf "Reply to Comment (%s)" pid))
      | None ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "타래 댓글 작성 (%s)" post_id)
               ~en:(Printf.sprintf "Add Comment (%s)" post_id)))
  | Nav.Github_token_form keeper ->
      Say.resolve lang
        (Say.make
           ~ko:("GitHub PAT 등록 (마스킹) · " ^ keeper)
           ~en:("GitHub PAT Token (Masked) · " ^ keeper))
  | Nav.Code_finder_form ->
      Say.resolve lang (Say.make ~ko:"코드 파일 퍼지 검색" ~en:"Fuzzy File Finder")
  | Nav.Code_search_form ->
      Say.resolve lang (Say.make ~ko:"워크스페이스 코드 검색 (rg)" ~en:"Workspace Code Search")
  | Nav.Runtime_lane_create ->
      Say.resolve lang
        (Say.make ~ko:"새 런타임 레인 생성" ~en:"Create Runtime Lane")
  | Nav.Runtime_lane_edit { lane_id; exact_output; _ } ->
      let prefix = if exact_output then "exact/" else "" in
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "레인 후보 편집 · %s%s" prefix lane_id)
           ~en:(Printf.sprintf "Edit Lane Candidates · %s%s" prefix lane_id))
  | Nav.Runtime_lane_delete { lane_id; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:("레인 삭제 확인 · " ^ lane_id)
           ~en:("Delete Runtime Lane · " ^ lane_id))
  | Nav.Task_create_form ->
      Say.resolve lang (Say.make ~ko:"새 작업 생성" ~en:"Create Task")
  | Nav.Task_transition_form { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("작업 상태 전환 · " ^ task_id)
           ~en:("Transition Task · " ^ task_id))
  | Nav.Task_link_goal { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("작업 → 목표 연결 · " ^ task_id)
           ~en:("Link Task to Goal · " ^ task_id))
  | Nav.Goal_upsert_form None ->
      Say.resolve lang (Say.make ~ko:"새 목표 생성" ~en:"Create Goal")
  | Nav.Goal_upsert_form (Some goal_id) ->
      Say.resolve lang
        (Say.make ~ko:("목표 편집 · " ^ goal_id) ~en:("Edit Goal · " ^ goal_id))
  | Nav.Board_delete_post { post_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("게시글 삭제 확인 · " ^ post_id)
           ~en:("Delete Board Post · " ^ post_id))
  | Nav.Keeper_lifecycle_form { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 라이프사이클 · @" ^ keeper)
           ~en:("Keeper Lifecycle · @" ^ keeper))
  | Nav.Keeper_purge_confirm { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 영구 삭제 · @" ^ keeper)
           ~en:("Purge Keeper · @" ^ keeper))
  | Nav.Addon_attach_form ->
      Say.resolve lang
        (Say.make ~ko:"레인 애드온 연결 (Attach)" ~en:"Attach Lane Addon")
  | Nav.Addon_detach_confirm { title; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 분리 확인 · " ^ title)
           ~en:("Detach Lane Addon · " ^ title))
  | Nav.Addon_invoke_action { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 액션 호출 · " ^ instance_id)
           ~en:("Invoke Addon Action · " ^ instance_id))
  | Nav.Setup_login_input_form { login_id } ->
      Say.resolve lang
        (Say.make ~ko:("OAuth 로그인 입력 · " ^ login_id)
           ~en:("OAuth Login Input · " ^ login_id))
  | Nav.Keeper_control_confirm { keeper; action } -> (
      match action with
      | Nav.Keeper_act_shutdown ->
          Say.resolve lang
            (Say.make ~ko:("키퍼 종료 확인 · " ^ keeper)
               ~en:("Confirm Keeper Shutdown · " ^ keeper))
      | Nav.Keeper_act_reset ->
          Say.resolve lang
            (Say.make ~ko:("키퍼 리셋 확인 · " ^ keeper)
               ~en:("Confirm Keeper Reset · " ^ keeper))
      | Nav.Keeper_act_apply_purge ->
          Say.resolve lang
            (Say.make ~ko:("체크포인트 정리 적용 확인 · " ^ keeper)
               ~en:("Confirm Checkpoint Purge · " ^ keeper))
      | Nav.Keeper_act_delete_history ->
          Say.resolve lang
            (Say.make ~ko:("체크포인트 이력 삭제 확인 · " ^ keeper)
               ~en:("Confirm Checkpoint History Delete · " ^ keeper)))
  | Nav.Keeper_clear_form keeper ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 대화 이력 초기화 · " ^ keeper)
           ~en:("Clear Keeper History · " ^ keeper))
  | Nav.Discord_reply_form { message_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("Discord 원본 답장 · " ^ message_id)
           ~en:("Reply to Discord message · " ^ message_id))
  | Nav.Keeper_operator_note_form keeper ->
      Say.resolve lang
        (Say.make ~ko:("다음 턴 운영자 노트 · " ^ keeper)
           ~en:("Next-Turn Operator Note · " ^ keeper))
  | Nav.Tool_execute_form { tool_name = Some tool_name; _ } ->
      Say.resolve lang
        (Say.make ~ko:("MCP 도구 실행 · " ^ tool_name)
           ~en:("Execute MCP Tool · " ^ tool_name))
  | Nav.Tool_execute_form { tool_name = None; _ } ->
      Say.resolve lang (Say.make ~ko:"MCP 도구 실행" ~en:"Execute MCP Tool")
  | Nav.Skill_create_form ->
      Say.resolve lang (Say.make ~ko:"새 스킬 생성" ~en:"Create New Skill")
  | Nav.Skill_edit_form { reference } ->
      Say.resolve lang
        (Say.make ~ko:("스킬 편집 · " ^ reference) ~en:("Edit Skill · " ^ reference))
  | Nav.Skill_delete_confirm { reference } ->
      Say.resolve lang
        (Say.make ~ko:("스킬 삭제 확인 · " ^ reference)
           ~en:("Confirm Skill Delete · " ^ reference))
  | Nav.Prompt_override_form { key } ->
      Say.resolve lang
        (Say.make ~ko:("프롬프트 오버라이드 · " ^ key)
           ~en:("Prompt Override · " ^ key))
  | Nav.Preset_create_form ->
      Say.resolve lang (Say.make ~ko:"새 프리셋 생성" ~en:"Create Prompt Preset")
  | Nav.Runtime_param_set_form { param_key } ->
      Say.resolve lang
        (Say.make ~ko:("런타임 파라미터 설정 · " ^ param_key)
           ~en:("Set Runtime Param · " ^ param_key))
  | Nav.Default_route_edit ->
      Say.resolve lang (Say.make ~ko:"기본 런타임 변경" ~en:"Edit Default Runtime")
  | Nav.Lane_rename_form { lane } ->
      Say.resolve lang
        (Say.make ~ko:("레인 이름 변경 · " ^ lane) ~en:("Rename Lane · " ^ lane))
  | Nav.Addon_decl_form { file_name; mode; _ } ->
      let m_ko, m_en =
        match mode with `Create -> ("생성", "Create") | `Save -> ("편집", "Edit")
      in
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "애드온 선언 %s · %s" m_ko file_name)
           ~en:(Printf.sprintf "%s Addon Declaration · %s" m_en file_name))
  | Nav.Addon_act_form { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 액션 실행 · " ^ instance_id)
           ~en:("Run Addon Action · " ^ instance_id))
  | Nav.Browser_interact_form { tab_id; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "브라우저 인터랙션 · #%d" tab_id)
           ~en:(Printf.sprintf "Browser Interact · #%d" tab_id))

let form_of_inline_modal (modal : Model.inline_modal_state) =
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        let validators = if f.required then [ Form.Required ] else [] in
        let value =
          if f.secret then Form.secret_val f.value
          else if Model.modal_field_multiline f then Form.Multiline_val f.value
          else Form.Text_val f.value
        in
        let help = Model.modal_field_help ~key:f.key in
        Form.make_field ~key:f.key ~label:f.label ?help ~validators
          ~provenance:Form.Prov_tui_pref ~reload_scope:Form.Hot_reload value)
      modal.fields
  in
  let st = Form.create fields in
  let n = Array.length st.fields in
  let focused =
    if n <= 0 then 0 else Int.max 0 (Int.min (n - 1) modal.active_field)
  in
  { st with focused; editing = not modal.submitting }

(* One row for the counts, then one per file on the open reply form. *)
let discord_file_rows (model : Model.t) kind =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  match Update_nav.discord_reply_files model kind with
  | [] ->
      [ ( `Hint
        , say ~ko:"첨부: [Ctrl+V] 클립보드 이미지 또는 파일 경로 붙여넣기"
            ~en:"Attachments: [Ctrl+V] clipboard image or paste file path" )
      ]
  | files ->
      (* The counts head the list, so a short window hides no file's state. *)
      let count wanted =
        List.length
          (List.filter
             (fun (file : Discord_reply_store.file) -> wanted file.upload)
             files)
      in
      let uploading =
        count (function
          | Discord_reply_store.Uploading -> true
          | Discord_reply_store.Uploaded _
          | Discord_reply_store.Upload_failed _ -> false)
      in
      let failed =
        count (function
          | Discord_reply_store.Upload_failed _ -> true
          | Discord_reply_store.Uploading
          | Discord_reply_store.Uploaded _ -> false)
      in
      let total = List.length files in
      let limit = Wire_discord_reply.max_files in
      let header =
        say
          ~ko:
            (Printf.sprintf
               "첨부 %d/%d · 업로드 중 %d · 실패 %d · [Ctrl+D] 빼기" total
               limit uploading failed)
          ~en:
            (Printf.sprintf
               "Files %d/%d · uploading %d · failed %d · [Ctrl+D] remove"
               total limit uploading failed)
      in
      let row (file : Discord_reply_store.file) =
        match file.upload with
        | Discord_reply_store.Uploading ->
            ( `Waiting
            , say ~ko:("업로드 중: " ^ file.name)
                ~en:("Uploading: " ^ file.name) )
        | Discord_reply_store.Uploaded attachment ->
            (`Ready, Wire_attachment.format_chip attachment)
        | Discord_reply_store.Upload_failed reason ->
            let reason = Say.resolve model.lang reason in
            ( `Broken
            , say
                ~ko:(Printf.sprintf "실패: %s · %s" file.name reason)
                ~en:(Printf.sprintf "Failed: %s · %s" file.name reason) )
      in
      (`Hint, header) :: List.map row files

(* The rows under the Discord reply form: its files while it takes a reply, and
   the duplicate warning while it offers to drop an unrecorded operation. *)
let discord_reply_rows (model : Model.t) kind (modal : Model.inline_modal_state) =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  if
    Option.is_none (Discord_reply_store.target_of_form kind) || modal.submitting
  then []
  else
    let attempt = Update_nav.discord_reply_attempt model kind in
    match Discord_reply_store.discard_outcome attempt with
    | Some outcome ->
        let warnings =
          [ ( `Warning
            , say ~ko:"버리기 전에 Discord 원본을 확인하세요."
                ~en:"Check Discord before you drop this reply." )
          ; ( `Warning
            , say ~ko:"앞선 요청이 늦게 도착하면 답장이 두 번 올라갈 수 있습니다."
                ~en:"A late request can post the reply twice." )
          ]
        in
        (match outcome with
         | Discord_reply_store.Refills_form -> warnings
         | Discord_reply_store.Empties_form ->
             warnings
             @ [ ( `Warning
                 , say ~ko:"연결이 바뀌어 보냈던 글과 파일은 사라집니다. 버리면 다시 써야 합니다."
                     ~en:"The connection changed, so the text and files are gone. Dropping means writing again." )
               ])
    | None ->
        if Discord_reply_store.can_resend attempt then
          [ ( `Warning
            , say ~ko:"Enter 로 같은 작업을 다시 보내는 것이 안전합니다."
                ~en:"Resending the same operation with Enter is the safe way." )
          ; ( `Hint
            , say ~ko:"서버가 다시 보낸 요청을 거절하면 그때 버리고 새로 쓸 수 있습니다."
                ~en:"If the server refuses the resend, you can drop it and write again." )
          ]
        else if List.is_empty modal.fields then []
        else discord_file_rows model kind

let render_inline_action_modal grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~kind =
  let lang = model.lang in
  let modal =
    match model.inline_modal with
    | Some m -> m
    | None -> Model.inline_modal_for kind
  in
  let discord_status =
    Update_nav.discord_reply_attempt model kind
    |> Option.map Discord_reply_store.status
  in
  let discord_rows = discord_reply_rows model kind modal in
  let focused_field = List.nth_opt modal.fields modal.active_field in
  let has_focused_help =
    match focused_field with
    | Some f -> Option.is_some (Model.modal_field_help ~key:f.key)
    | None -> false
  in
  let editing =
    not modal.submitting
    &&
    (not (Nav.equal_inline_action_kind kind Nav.Btw_query)
    ||
    match model.drafts.btw with
    | Drafts.Btw_idle -> true
    | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_answered _
    | Drafts.Btw_failed _ -> false)
  in
  let multiline_field =
    match focused_field with
    | Some field when editing && Model.modal_field_multiline field -> Some field
    | Some _ | None -> None
  in
  let extra_text_rows =
    match multiline_field with
    | Some field -> Form.inline_text_rows field.value - 1
    | None -> 0
  in
  let w = Int.min (Int.max 0 (rect.w - 4)) 84 in
  let desired_h =
    match kind with
    | Nav.Btw_query -> (
        match model.drafts.btw with
        | Drafts.Btw_idle | Drafts.Btw_sending _ ->
            7 + if Option.is_some modal.error then 1 else 0
        | Drafts.Btw_streaming _ | Drafts.Btw_answered _ | Drafts.Btw_failed _ ->
            Int.min (Int.max 13 (rect.h * 65 / 100)) (Int.max 7 (rect.h - 4)))
    | Nav.Code_finder_form -> 14 + if has_focused_help then 1 else 0
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Harness_overrule _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirmation_proof
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Fusion_launch_form
    | Nav.Runtime_assign_form
    | Nav.Setup_account_key_form
    | Nav.Setup_login_start_form
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_add_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Ma_provider_verify_form _
    | Nav.Ma_keeper_create_form
    | Nav.Ma_keeper_assign_form _
    | Nav.Ma_keeper_turn_form _
    | Nav.Board_comment _
    | Nav.Github_token_form _
    | Nav.Code_search_form
    | Nav.Keeper_control_confirm _
    | Nav.Keeper_clear_form _
    | Nav.Keeper_operator_note_form _
    | Nav.Discord_reply_form _
    | Nav.Tool_execute_form _
    | Nav.Skill_create_form
    | Nav.Skill_edit_form _
    | Nav.Skill_delete_confirm _
    | Nav.Prompt_override_form _
    | Nav.Preset_create_form
    | Nav.Runtime_param_set_form _
    | Nav.Default_route_edit
    | Nav.Lane_rename_form _
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _
    | Nav.Runtime_lane_create
    | Nav.Runtime_lane_edit _
    | Nav.Runtime_lane_delete _
    | Nav.Task_create_form
    | Nav.Task_transition_form _
    | Nav.Task_link_goal _
    | Nav.Goal_upsert_form _
    | Nav.Board_delete_post _
    | Nav.Keeper_lifecycle_form _
    | Nav.Keeper_purge_confirm _
    | Nav.Addon_attach_form
    | Nav.Addon_detach_confirm _
    | Nav.Addon_invoke_action _
    | Nav.Setup_login_input_form _ ->
        Int.max 7 (List.length modal.fields + 6 + if has_focused_help then 1 else 0)
  in
  let h =
    Int.min
      (Int.max 0 (rect.h - 2))
      (desired_h + extra_text_rows + List.length discord_rows)
  in
  let x = rect.x + ((rect.w - w) / 2) in
  let y = Int.max rect.y (Rect.bottom rect - h - 1) in
  let modal_r = Rect.make ~x ~y ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let title = inline_action_title ~lang kind in
    let loading_note = Option.is_some modal.note_prefill_id in
    let hotkey =
      match kind with
      | Nav.Btw_query -> (
          match model.drafts.btw with
          | Drafts.Btw_idle ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 질문 · [Esc] 취소"
                   ~en:"[Enter] Submit · [Esc] Cancel")
          | Drafts.Btw_sending _ ->
              Say.resolve lang (Say.make ~ko:"[Esc] 취소" ~en:"[Esc] Cancel")
          | Drafts.Btw_streaming _ ->
              Say.resolve lang
                (Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [Esc] 닫기"
                   ~en:"[↑↓] Scroll · [y] Copy · [Esc] Close")
          | Drafts.Btw_answered _ ->
              Say.resolve lang
                (Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [Enter/Esc] 닫기"
                   ~en:"[↑↓] Scroll · [y] Copy · [Enter/Esc] Close")
          | Drafts.Btw_failed _ ->
              Say.resolve lang
                (Say.make ~ko:"[Enter/Esc] 닫기" ~en:"[Enter/Esc] Close"))
      | Nav.Discord_reply_form _ ->
          if modal.submitting then Say.resolve lang (Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close")
          else if
            Discord_reply_store.can_discard
              (Update_nav.discord_reply_attempt model kind)
          then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 결과 확인 · [Ctrl+D] 버리고 새 답장 · [Esc] 닫기"
                 ~en:"[Enter] Delivery status · [Ctrl+D] Drop and rewrite · [Esc] Close")
          else if
            Discord_reply_store.can_resend
              (Update_nav.discord_reply_attempt model kind)
          then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 같은 작업 다시 보내기 · [Esc] 닫기"
                 ~en:"[Enter] Resend the same operation · [Esc] Close")
          else if modal.fields = [] then
            Say.resolve lang (Say.make ~ko:"[Enter] 결과 확인 · [Esc] 닫기" ~en:"[Enter] Delivery status · [Esc] Close")
          else
            Say.resolve lang (Say.make ~ko:"[Tab] 필드 · [Enter] Discord에 전송 · [Esc] 닫기" ~en:"[Tab] Field · [Enter] Send to Discord · [Esc] Close")
      | Nav.Keeper_operator_note_form _ ->
          Say.resolve lang
            (if modal.submitting then Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close"
             else if loading_note then
               Say.make ~ko:"바로 입력 · [Esc] 닫기" ~en:"Type to edit · [Esc] Close"
             else Say.make ~ko:"[Enter] 저장 · [Esc] 닫기" ~en:"[Enter] Save · [Esc] Close")
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Fusion_launch_form
      | Nav.Runtime_assign_form
      | Nav.Setup_account_key_form
      | Nav.Setup_login_start_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Runtime_param_set_form _
      | Nav.Default_route_edit
      | Nav.Lane_rename_form _
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Runtime_lane_create
      | Nav.Runtime_lane_edit _
      | Nav.Runtime_lane_delete _
      | Nav.Task_create_form
      | Nav.Task_transition_form _
      | Nav.Task_link_goal _
      | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _
      | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ->
          Say.resolve lang
            (Say.make ~ko:"[Tab] 필드 · [Enter] 제출 · [Esc] 취소"
               ~en:"[Tab] Field · [Enter] Submit · [Esc] Cancel")
    in
    let hotkey =
      if Option.is_some multiline_field then
        hotkey
        ^ Say.resolve lang
            (Say.make ~ko:" · [Shift+Enter] 줄바꿈" ~en:" · [Shift+Enter] New line")
      else hotkey
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey = Some hotkey;
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 48 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let crit_st =
        Typography.status ~bg ~bold:true theme Theme.Status_critical
      in
      let padded = Card.pad_inner ~pad_x inner in
      let draw_btw_header ~style ~max_s header_txt =
        let header_txt =
          String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c) header_txt
        in
        let scroll_badge =
          if max_s > 0 then
            let cur = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
            Printf.sprintf " [%d/%d]" cur max_s
          else ""
        in
        let bw = Grapheme.display_width scroll_badge in
        let hdr_w = Int.max 0 (padded.w - bw) in
        ignore
          (Cell_grid.put_text ~clip:padded grid ~x:padded.x ~y:padded.y ~style
             (Grapheme.truncate_to_width ~max_width:hdr_w header_txt));
        if bw > 0 && padded.w > bw + 4 then
          ignore
            (Cell_grid.put_text ~clip:padded grid
               ~x:(Rect.right padded - bw) ~y:padded.y
               ~style:(Typography.whisper ~bg theme) scroll_badge)
      in
      match kind with
      | Nav.Btw_query -> (
          match model.drafts.btw with
          | Drafts.Btw_idle ->
              let err_rows = if Option.is_some modal.error then 1 else 0 in
              let form_r =
                Rect.make ~x:inner.x ~y:inner.y ~w:inner.w
                  ~h:(Int.max 0 (inner.h - err_rows))
              in
              let form_st = form_of_inline_modal modal in
              ignore
                (Form.draw grid ~rect:form_r ~theme ~lang ~pad_x
                   ~elevated:true ~edit_cursor:model.nav.modal_edit_cursor
                   ~show_row_badges:false form_st);
              (match modal.error with
              | Some err when err_rows = 1 ->
                  let sy = Rect.bottom inner - 1 in
                  let sr = Rect.make ~x:padded.x ~y:sy ~w:padded.w ~h:1 in
                  ignore
                    (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                       ~style:crit_st
                       (Grapheme.truncate_to_width ~max_width:padded.w
                          (Glyph.to_utf8 Glyph.Live_failing ^ " "
                           ^ Chat_transcript.scrub_secrets_in_text err)))
              | Some _ | None -> ())
          | Drafts.Btw_sending { keeper; prompt; _ } ->
              draw_btw_header ~style:acc_st ~max_s:0 ("Q: " ^ prompt);
              if padded.h >= 2 then
                ignore
                  (Cell_grid.put_text ~clip:padded grid ~x:padded.x
                     ~y:(padded.y + 1) ~style:attn_st
                     (Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "%s @%s 응답 요청 중..."
                                  (Glyph.to_utf8 Glyph.Transport_reconnecting)
                                  keeper)
                           ~en:(Printf.sprintf "%s Asking @%s..."
                                  (Glyph.to_utf8 Glyph.Transport_reconnecting)
                                  keeper))))
          | Drafts.Btw_streaming { keeper; prompt; buffer; _ } ->
              let max_s = Update_nav.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
              draw_btw_header ~style:acc_st ~max_s
                (Printf.sprintf "%s @%s · %s"
                   (Glyph.to_utf8 Glyph.Live_working) keeper prompt);
              if padded.h >= 3 then begin
                Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1)
                  ~theme;
                let md_r =
                  Rect.make ~x:padded.x ~y:(padded.y + 2) ~w:padded.w
                    ~h:(Int.max 0 (padded.h - 2))
                in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme ~scroll
                     ~osc8:caps.osc8_hyperlinks
                     (Chat_transcript.scrub_secrets_in_text buffer))
              end
          | Drafts.Btw_answered { keeper; prompt; reply } ->
              let max_s = Update_nav.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
              draw_btw_header ~style:ok_st ~max_s
                (Printf.sprintf "%s @%s · %s"
                   (Glyph.to_utf8 Glyph.Live_healthy) keeper prompt);
              if padded.h >= 3 then begin
                Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1)
                  ~theme;
                let md_r =
                  Rect.make ~x:padded.x ~y:(padded.y + 2) ~w:padded.w
                    ~h:(Int.max 0 (padded.h - 2))
                in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme ~scroll
                     ~osc8:caps.osc8_hyperlinks
                     (Chat_transcript.scrub_secrets_in_text reply))
              end
          | Drafts.Btw_failed { keeper; prompt; reason } ->
              draw_btw_header ~style:acc_st ~max_s:0 ("Q: " ^ prompt);
              if padded.h >= 2 then
                ignore
                  (Cell_grid.put_text ~clip:padded grid ~x:padded.x
                     ~y:(padded.y + 1) ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:padded.w
                        (Printf.sprintf "%s @%s: %s"
                           (Glyph.to_utf8 Glyph.Live_failing) keeper
                           (Chat_transcript.scrub_secrets_in_text reason)))))
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Fusion_launch_form
      | Nav.Runtime_assign_form
      | Nav.Setup_account_key_form
      | Nav.Setup_login_start_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Keeper_operator_note_form _
      | Nav.Discord_reply_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Runtime_param_set_form _
      | Nav.Default_route_edit
      | Nav.Lane_rename_form _
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Runtime_lane_create
      | Nav.Runtime_lane_edit _
      | Nav.Runtime_lane_delete _
      | Nav.Task_create_form
      | Nav.Task_transition_form _
      | Nav.Task_link_goal _
      | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _
      | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ->
          let status_rows =
            if modal.submitting || loading_note || Option.is_some modal.error
               || Option.is_some discord_status then 1
            else 0
          in
          let extra_rows =
            match modal.kind with
            | Nav.Code_finder_form ->
                Int.max 0 (Int.min 7 (inner.h - status_rows - 4))
            | Nav.Discord_reply_form _ ->
                Int.max 0
                  (Int.min (List.length discord_rows)
                     (inner.h - status_rows - 4))
            | Nav.Connector_form
                | Nav.Runtime_lane_create
                | Nav.Runtime_lane_edit _
                | Nav.Task_create_form
                | Nav.Task_link_goal _
                | Nav.Addon_invoke_action _
                | Nav.Ma_keeper_assign_form _
            | Nav.Fusion_launch_form
            | Nav.Board_new_post ->
                if inner.h - status_rows >= 6 then 1 else 0
            | Nav.Board_goal_proposal
            | Nav.Goal_confirmation_proof
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Runtime_assign_form
            | Nav.Setup_account_key_form
            | Nav.Setup_login_start_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Harness_overrule _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Schedule_form
                | Nav.Repo_add_form
                | Nav.Board_comment _
                | Nav.Github_token_form _
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_create_form
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Prompt_override_form _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Addon_detach_confirm _
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Ma_keeper_create_form
                | Nav.Ma_keeper_turn_form _ ->
                0
          in
          let form_r =
            Rect.make ~x:inner.x ~y:inner.y ~w:inner.w
              ~h:(Int.max 0 (inner.h - status_rows - extra_rows))
          in
          let form_st = form_of_inline_modal modal in
          ignore
            (Form.draw grid ~rect:form_r ~theme ~lang ~pad_x ~elevated:true
               ~edit_cursor:model.nav.modal_edit_cursor
               ~show_row_badges:false form_st);
          if extra_rows > 0 then begin
            let ey = Rect.bottom form_r in
            let er =
              Rect.make ~x:padded.x ~y:ey ~w:padded.w ~h:extra_rows
            in
            let whisper_st = Typography.whisper ~bg theme in
            match modal.kind with
            | Nav.Code_finder_form ->
                let q = Model.modal_field_value ~key:"query" modal in
                let matches = Update_nav.code_fuzzy_matches ~query:q model in
                if matches = [] then
                  ignore
                    (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                       ~style:whisper_st
                       (Grapheme.truncate_to_width ~max_width:er.w
                          (Say.resolve lang
                             (Say.make ~ko:"일치하는 파일 없음 (직접 경로 입력 후 Enter)"
                                ~en:"No matching files (type path + Enter)"))))
                else
                  List.iteri
                    (fun idx path ->
                      if idx < extra_rows then
                        let st = if idx = 0 then acc_st else Typography.primary ~bg theme in
                        let prefix = if idx = 0 then "▸ " else "  " in
                        ignore
                          (Cell_grid.put_text ~clip:er grid ~x:er.x
                             ~y:(er.y + idx) ~style:st
                             (Grapheme.truncate_to_width ~max_width:er.w
                                (prefix ^ path))))
                    matches
            | Nav.Connector_form ->
                let connector_id = Model.modal_field_value ~key:"connector" modal in
                let hint =
                  match Model.connector_form_names_scope modal with
                  | None ->
                      Say.resolve lang (Say.make ~ko:"대상 종류를 선택하세요" ~en:"Choose the target kind")
                  | Some scope ->
                      let manual = Say.resolve lang
                        (Say.make ~ko:"ID 직접 입력 가능" ~en:"You can enter an ID") in
                      (match Runtime_store.connector_name_page ~connector_id ~scope model.runtime with
                      | Observed.Loading _ ->
                          Say.resolve lang
                            (Say.make ~ko:"목록 읽는 중" ~en:"Loading names") ^ " · " ^ manual
                      | Observed.Failed _ | Observed.Value { reading = Observed.Read_failed _; _ } ->
                          Say.resolve lang
                            (Say.make ~ko:"목록을 읽지 못함" ~en:"Names unavailable") ^ " · " ^ manual
                      | Observed.Absent | Observed.Unreported
                      | Observed.Value
                          { data = { mappings = []; _ };
                            reading = (Observed.Idle | Observed.Reading _); _ } -> manual
                      | Observed.Value
                          { data = page; reading = (Observed.Idle | Observed.Reading _); _ } ->
                          let id = Model.modal_field_value ~key:"channel" modal in
                          let shown =
                            match List.find_opt (fun (name : Wire_runtime.connector_name_mapping) ->
                                    String.equal name.id id) page.mappings with
                            | Some name -> Printf.sprintf "%s (%s)" name.name name.id
                            | None ->
                                page.mappings |> List.map (fun (name : Wire_runtime.connector_name_mapping) -> name.name)
                                |> List.take 3 |> String.concat ", "
                          in
                          let cycle = Say.resolve lang
                            (Say.make ~ko:"[←→] 대상 선택" ~en:"[←→] Choose target") in
                          if page.has_more then cycle ^ " · " ^ shown ^ " · " ^ manual
                          else cycle ^ " · " ^ shown)
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Fusion_launch_form ->
                let hint =
                  if model.runtime.fusion_config_auth_denied then
                    Say.resolve lang
                      (Say.make ~ko:"프리셋 목록은 CanAdmin 권한 필요 (직접 입력 가능)"
                         ~en:"Presets require CanAdmin (manual preset entry supported)")
                  else
                    match Observed.to_option model.runtime.fusion_config with
                    | Some cfg when cfg.presets <> [] ->
                        let names =
                          cfg.presets
                          |> List.map (fun (p : Wire_runtime.fusion_preset_option) ->
                                 p.name)
                          |> String.concat ", "
                        in
                        "[←→] Presets: " ^ names
                    | Some _ | None -> "[←→] Presets (loading...)"
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Runtime_lane_create | Nav.Runtime_lane_edit _ ->
                let rts = Runtime_store.runtime_options model.runtime in
                let hint =
                  if rts = [] then
                    Say.resolve lang
                      (Say.make ~ko:"가용 런타임 목록 로딩 중..."
                         ~en:"Available runtimes loading...")
                  else
                    let sample =
                      rts
                      |> List.filteri (fun i _ -> i < 5)
                      |> List.map (fun (r : Wire_runtime.runtime_option) -> r.id)
                      |> String.concat ", "
                    in
                    "Runtimes: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Task_create_form | Nav.Task_link_goal _ ->
                let goals = Work_store.goals model.work in
                let hint =
                  match goals with
                  | [] ->
                      Say.resolve lang
                        (Say.make ~ko:"로드된 목표 없음"
                           ~en:"No goals loaded")
                  | _ ->
                      let sample =
                        goals
                        |> List.filteri (fun i _ -> i < 4)
                        |> List.map (fun (g : Wire_work.goal) -> g.id)
                        |> String.concat ", "
                      in
                      "Goals: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Addon_invoke_action { action_names; _ } ->
                let hint =
                  match action_names with
                  | [] ->
                      Say.resolve lang
                        (Say.make ~ko:"선언된 액션 목록 없음 (직접 입력)"
                           ~en:"No declared action_names (enter action name manually)")
                  | xs -> "[←→] Actions: " ^ String.concat ", " xs
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Ma_keeper_assign_form _ ->
                let rts = Account_store.all_runtimes model.account in
                let hint =
                  match rts with
                  | [] ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"보유 런타임 없음 ([@] 계정에서 프로바이더 연결 또는 직접 입력)"
                           ~en:"No owned runtimes loaded (press [@] Account or enter runtime_id)")
                  | xs ->
                      let sample =
                        xs
                        |> List.filteri (fun i _ -> i < 5)
                        |> List.map (fun (r : Wire_account.provider_runtime) ->
                               r.runtime_id)
                        |> String.concat ", "
                      in
                      "[←→] Runtimes: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Board_new_post ->
                let chips =
                  List.map Wire_attachment.format_chip
                    modal.board_attachments.files
                in
                let pending = List.length modal.board_attachments.pending_uploads in
                let up_s =
                  if pending > 0 then
                    [
                      Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "업로드 중(%d)…"
                                  pending)
                           ~en:(Printf.sprintf "Uploading(%d)…"
                                  pending));
                    ]
                  else []
                in
                let hint =
                  match chips @ up_s with
                  | [] ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"첨부: [Ctrl+V] 클립보드 이미지 또는 파일 경로 붙여넣기"
                           ~en:"Attachments: [Ctrl+V] clipboard image or paste file path")
                  | parts ->
                      "📎 " ^ String.concat " " parts ^ " · [Ctrl+V]"
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:(if chips <> [] then acc_st else whisper_st)
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Discord_reply_form _ ->
                List.iteri
                  (fun idx (tone, line) ->
                    if idx < extra_rows then
                      let style =
                        match tone with
                        | `Hint -> whisper_st
                        | `Ready -> acc_st
                        | `Waiting | `Warning -> attn_st
                        | `Broken -> crit_st
                      in
                      let line =
                        String.map
                          (function '\r' | '\n' | '\t' -> ' ' | c -> c)
                          (Chat_transcript.scrub_secrets_in_text line)
                      in
                      ignore
                        (Cell_grid.put_text ~clip:er grid ~x:er.x
                           ~y:(er.y + idx) ~style
                           (Grapheme.truncate_to_width ~max_width:er.w line)))
                  discord_rows
            | Nav.Board_goal_proposal
            | Nav.Goal_confirmation_proof
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Runtime_assign_form
            | Nav.Setup_account_key_form
            | Nav.Setup_login_start_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Harness_overrule _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Schedule_form
                | Nav.Repo_add_form
                | Nav.Board_comment _
                | Nav.Github_token_form _
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_create_form
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Prompt_override_form _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Addon_detach_confirm _
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Ma_keeper_create_form
                | Nav.Ma_keeper_turn_form _ ->
                ()
          end;
          if status_rows = 1 then begin
            let sy = Rect.bottom inner - 1 in
            let sr = Rect.make ~x:padded.x ~y:sy ~w:padded.w ~h:1 in
            match modal.error with
            | Some err ->
                let clean_err =
                  Masc_tui_store.Chat_transcript.scrub_secrets_in_text err
                in
                ignore
                  (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                     ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:padded.w
                        (Glyph.to_utf8 Glyph.Live_failing ^ " " ^ clean_err)))
            | None when Option.is_some discord_status ->
                Option.iter
                  (fun (state, label) ->
                    let style =
                      match state with
                      | `Delivered -> ok_st | `Pending -> attn_st | `Failed -> crit_st
                    in
                    ignore
                      (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy ~style
                         (Grapheme.truncate_to_width ~max_width:padded.w (Say.resolve lang label))))
                  discord_status
            | None ->
                if modal.submitting || loading_note then (
                  let status =
                    if loading_note then
                      Say.make ~ko:"운영자 노트 조회 중…" ~en:"Reading operator note…"
                    else Say.make ~ko:"서버에 전송 중…" ~en:"Submitting…"
                  in
                  let glyph =
                    (match kind with
                    | Nav.Keeper_operator_note_form _ ->
                        Masc_tui_store.Chat_transcript.progress_glyph model
                    | _ -> Glyph.Live_working) [@warning "-4"]
                  in
                  ignore
                    (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                       ~style:attn_st
                       (Glyph.to_utf8 glyph ^ " " ^ Say.resolve lang status)))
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
  let modal_r = center_rect ~outer:rect ~w ~h in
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

(* ---------- Overlay 7: System / Auth / Media Gate Overlay ---------- *)

let render_system_gate grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~gate =
  let lang = model.lang in
  let modal_r =
    match gate, model.image_inspector with
    | Nav.Media_viewer, Some _ -> Model.inspector_modal_rect ~outer:rect
    | Nav.Media_viewer, None
    | (Nav.Server_offline | Nav.Auth_gate | Nav.Micro_viewport), (Some _ | None)
      ->
        let w = Int.min (Int.max 0 (rect.w - 4)) 78 in
        let h = Int.min (Int.max 0 (rect.h - 2)) 15 in
        center_rect ~outer:rect ~w ~h
  in
  if Rect.is_empty modal_r then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let anchor_st = Typography.anchor ~bg theme in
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
    let draw_lines (inner : Rect.t) ~rail_tone lines =
      let pad_x = if inner.w >= 48 then 2 else 1 in
      let pad_y = if inner.h >= 7 then 1 else 0 in
      let content = Card.pad_inner ~pad_x ~pad_y inner in
      if not (Rect.is_empty content) then begin
        (match rail_tone with
         | Some tone ->
             Card.draw_left_rail ~bg ~tone grid ~x:content.x ~y:content.y
               ~h:(Int.min 2 content.h) ~theme
         | None -> ());
        let tx =
          match rail_tone with Some _ -> content.x + 2 | None -> content.x
        in
        let tw = Int.max 0 (Rect.right content - tx) in
        let y = ref content.y in
        List.iter
          (fun (st, txt) ->
            if !y < Rect.bottom content then begin
              let rr = Rect.make ~x:tx ~y:!y ~w:tw ~h:1 in
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:tx ~y:!y ~style:st
                   (Grapheme.truncate_to_width ~max_width:tw txt));
              incr y
            end)
          lines
      end
    in
    match gate with
    | Nav.Server_offline ->
        let is_mismatch =
          match (model.server_identity.mismatch_state, model.freshness.observer) with
          | (Model.Mismatch_recovering | Model.Mismatch_halted), _
          | _, Health.Workspace_mismatch _ ->
              true
          | Model.Mismatch_none,
            ( Health.Connecting
            | Health.Live _
            | Health.Reconnecting _
            | Health.Stale _
            | Health.Disconnected _ ) ->
              false
        in
        if is_mismatch then begin
          let title =
            Say.resolve lang
              (Say.make ~ko:"워크스페이스 불일치 복구 (409)"
                 ~en:"Workspace Mismatch Recovery (409)")
          in
          let inner =
            Card.draw ~cache grid ~rect:modal_r ~theme
              {
                (Card.default_spec ~title) with
                badge =
                  Some
                    {
                      glyph = Some Glyph.Warning_triangle;
                      text = "409";
                      tone = Some Theme.Status_critical;
                    };
                focused = true;
                elevated = true;
              }
          in
          let exp_obs =
            match model.freshness.observer with
            | Health.Workspace_mismatch { expected_instance; observed_instance } ->
                Printf.sprintf "Expected: %s · Observed: %s" expected_instance
                  observed_instance
            | Health.Connecting
            | Health.Live _
            | Health.Reconnecting _
            | Health.Stale _
            | Health.Disconnected _ ->
                Say.resolve lang
                  (Say.make ~ko:"서버 인스턴스가 재시작되었거나 다른 워크스페이스입니다."
                     ~en:"Server restarted or points to a different workspace instance.")
          in
          let state_line =
            match model.server_identity.mismatch_state with
            | Model.Mismatch_recovering ->
                ( attn_st,
                  Say.resolve lang
                    (Say.make ~ko:"◌ 자동 핸드셰이크 재동기화 중..."
                       ~en:"◌ Automatic handshake resync in progress...") )
            | Model.Mismatch_halted | Model.Mismatch_none ->
                ( crit_st,
                  Say.resolve lang
                    (Say.make ~ko:"✕ 자동 복구 한도 도달 — 수동 재연결 필요"
                       ~en:"✕ Auto-recovery halted — manual re-handshake required") )
          in
          draw_lines inner ~rail_tone:(Some Theme.Status_critical)
            [
              (anchor_st, exp_obs);
              state_line;
              (whisper_st, "");
              ( ok_st,
                Say.resolve lang
                  (Say.make ~ko:"[r] 워크스페이스 핸드셰이크 재시도  ·  [Ctrl+Q] 종료"
                     ~en:"[r] Retry workspace handshake  ·  [Ctrl+Q] Quit") );
            ]
        end
        else begin
          let title =
            Say.resolve lang (Say.make ~ko:"서버 오프라인" ~en:"Server Offline")
          in
          let inner =
            Card.draw ~cache grid ~rect:modal_r ~theme
              {
                (Card.default_spec ~title) with
                badge =
                  Some
                    {
                      glyph = Some Glyph.Live_idle;
                      text =
                        Say.resolve lang (Say.make ~ko:"연결 끊김" ~en:"OFFLINE");
                      tone = Some Theme.Status_critical;
                    };
                focused = true;
                elevated = true;
              }
          in
          let reason_line =
            match model.freshness.observer with
            | Health.Disconnected { reason; _ }
            | Health.Reconnecting { reason; _ } ->
                Render_util.string_of_transport_error ~lang reason
            | Health.Connecting
            | Health.Live _
            | Health.Stale _
            | Health.Workspace_mismatch _ ->
                Say.resolve lang
                  (Say.make ~ko:"MASC 서버에 연결할 수 없습니다."
                     ~en:"Unable to reach the MASC server.")
          in
          let autostart_line =
            if model.server_identity.autostart_attempted then
              Say.resolve lang
                (Say.make ~ko:"로컬 서버 자동 시작을 시도했습니다."
                   ~en:"Local server autostart was attempted.")
            else
              Say.resolve lang
                (Say.make ~ko:"로컬 MASC 서버를 시작하거나 재연결하세요."
                   ~en:"Start the local MASC server or retry connection.")
          in
          draw_lines inner ~rail_tone:(Some Theme.Status_critical)
            [
              (crit_st, Glyph.to_utf8 Glyph.Live_failing ^ " " ^ reason_line);
              (whisper_st, autostart_line);
              (whisper_st, "");
              ( ok_st,
                Say.resolve lang
                  (Say.make ~ko:"[s] 로컬 서버 시작  ·  [r] 재시도  ·  [Ctrl+Q] 종료"
                     ~en:"[s] Start local server  ·  [r] Retry  ·  [Ctrl+Q] Quit") );
            ]
        end
    | Nav.Auth_gate ->
        let title, badge, detail, remediation =
          match model.server_starting with
          | Some { step; _ } ->
              let detail =
                match step with
                | Some step -> Server_boot.progress step
                | None ->
                    Say.make ~ko:"서버 응답을 기다리는 중입니다."
                      ~en:"Waiting for the server to respond."
              in
              ( Say.make ~ko:"서버 시작 중" ~en:"Server starting"
              , Say.make ~ko:"연결 대기" ~en:"Waiting"
              , detail
              , Say.make ~ko:"서버가 준비되면 자동으로 연결합니다."
                  ~en:"The TUI will connect when the server is ready." )
          | None ->
              ( Rbac.auth_gate_title model.auth_session
              , Rbac.session_badge ~compact:true model.auth_session
              , Rbac.auth_gate_detail model.auth_session
              , Rbac.auth_gate_remediation model.auth_session )
        in
        let title = Say.resolve lang title in
        let badge_text = Say.resolve lang badge in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    glyph = Some Glyph.Locked;
                    text = badge_text;
                    tone = Some Theme.Status_attention;
                  };
              focused = true;
              elevated = true;
            }
        in
        let mode_str =
          match model.server_starting, model.auth_session with
          | Some _, _ ->
              Say.resolve lang (Say.make ~ko:"시작 중" ~en:"starting")
          | None, (Rbac.Probing_health | Rbac.Probing_identity _) ->
              Say.resolve lang (Say.make ~ko:"확인 중" ~en:"probing")
          | None, (Rbac.Signed_in _ | Rbac.Signed_out _ | Rbac.Auth_unavailable _) ->
              Say.resolve lang (Say.make ~ko:"다중 계정" ~en:"multi-account")
        in
        let scope_info =
          match model.server_identity.health with
          | Some { scope = Wire_common.Public_health; version; _ } ->
              Printf.sprintf "Server %s (%s)" version mode_str
          | Some { scope = Wire_common.Full_health ws; version; _ } ->
              Printf.sprintf "Server %s (%s) · %s" version mode_str ws.base_path
          | None ->
              Printf.sprintf "Mode: %s" mode_str
        in
        let detail_line =
          match model.server_starting with
          | Some _ -> (attn_st, Say.resolve lang detail)
          | None -> (crit_st, Glyph.to_utf8 Glyph.Locked ^ " " ^ Say.resolve lang detail)
        in
        let token_lines =
          if model.account.token_editor.active then
            let masked =
              Account_store.masked_draft_display model.account.token_editor
            in
            let prompt =
              Say.resolve lang
                (Say.make ~ko:"Bearer / PAT (마스킹): "
                   ~en:"Bearer / PAT (masked): ")
            in
            let err_lines =
              match model.account.token_editor.error with
              | Some err -> [ (crit_st, err) ]
              | None -> []
            in
            [ (anchor_st, prompt ^ masked ^ " ") ]
            @ err_lines
            @ [
                ( acc_st,
                  Say.resolve lang
                    (Say.make
                       ~ko:"[Enter] 토큰 적용 및 재시도  ·  [Ctrl+U] 지우기  ·  [Esc] 취소"
                       ~en:"[Enter] Apply token & retry  ·  [Ctrl+U] Wipe  ·  [Esc] Cancel") );
              ]
          else if model.account.clear_token_armed then
            [
              (attn_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"토큰 해제 확인: 한 번 더 [c]를 누르면 토큰 해제 · [Esc] 취소"
                     ~en:"Press [c] again to clear token, [Esc] to cancel"));
              ( acc_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"[c] 해제 확정  ·  [Esc] 취소  ·  [Ctrl+Q] 종료"
                     ~en:"[c] Confirm Clear  ·  [Esc] Cancel  ·  [Ctrl+Q] Quit") );
            ]
          else
            [
              (whisper_st, "");
              ( acc_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"[t] 토큰/PAT 입력  ·  [c] 토큰 해제  ·  [f] 파일/환경  ·  [r] 재확인  ·  [Ctrl+Q] 종료"
                     ~en:"[t] Enter/Rotate Token  ·  [c] Clear Token  ·  [f] File/Env  ·  [r] Retry  ·  [Ctrl+Q] Quit") );
            ]
        in
        draw_lines inner ~rail_tone:(Some Theme.Status_attention)
          ([
             (anchor_st, scope_info);
             detail_line;
             (whisper_st, Say.resolve lang remediation);
           ]
          @ token_lines)
    | Nav.Media_viewer when Option.is_some model.image_inspector -> (
        match model.image_inspector with
        | None -> ()
        | Some st ->
            let total = List.length st.images in
            let zoom_pct = int_of_float (Float.round (st.zoom *. 100.0)) in
            let title =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "이미지 인스펙터 (%d/%d)" (st.index + 1)
                          (Int.max 1 total))
                   ~en:(Printf.sprintf "Image Inspector (%d/%d)" (st.index + 1)
                          (Int.max 1 total)))
            in
            let inner =
              Card.draw ~cache grid ~rect:modal_r ~theme
                {
                  (Card.default_spec ~title) with
                  badge =
                    Some
                      {
                        glyph = None;
                        text = Printf.sprintf "%d%%" zoom_pct;
                        tone = Some Theme.Status_active;
                      };
                  hotkey =
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:"[+/-] 확대 · [hjkl] 이동 · [</>] 전환 · [Esc]"
                            ~en:"[+/-] Zoom · [hjkl] Pan · [</>] Prev/Next · [Esc]"));
                  footer_hint =
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:"[0] 원본 · [o] 열기 · [e] 저장 · [y] ID복사 · [r] 재조회"
                            ~en:"[0] Reset · [o] Open · [e] Save · [y] Copy ID · [r] Reload"));
                  focused = true;
                  elevated = true;
                }
            in
            let pad_x = if inner.w >= 48 then 2 else 1 in
            let content = Card.pad_inner ~pad_x inner in
            if not (Rect.is_empty content) then begin
              let img_opt = Model.current_inspected_image st in
              let meta_line =
                match img_opt with
                | None ->
                    Say.resolve lang
                      (Say.make ~ko:"선택된 이미지 없음" ~en:"No image selected")
                | Some img ->
                    let name =
                      Option.value img.filename
                        ~default:
                          (Option.value img.attachment_id ~default:img.media_path)
                    in
                    let dims_s =
                      match img.width, img.height with
                      | Some w, Some h when w > 0 && h > 0 ->
                          Printf.sprintf "%dx%d" w h
                      | Some _, (Some _ | None) | None, (Some _ | None) -> (
                          match st.fetched with
                          | Observed.Value
                              { data = { dims = Some (w, h); _ }; _ } ->
                              Printf.sprintf "%dx%d" w h
                          | Observed.Value { data = { dims = None; _ }; _ }
                          | Observed.Loading _
                          | Observed.Failed _
                          | Observed.Absent
                          | Observed.Unreported ->
                              "")
                    in
                    let bytes_s =
                      match img.bytes with
                      | Some b when b > 0 ->
                          if b >= 1024 * 1024 then
                            Printf.sprintf "%.1fMiB"
                              (float_of_int b /. 1048576.0)
                          else if b >= 1024 then
                            Printf.sprintf "%dKiB" (b / 1024)
                          else Printf.sprintf "%dB" b
                      | Some _ | None -> ""
                    in
                    let mime_s = Option.value img.mime_type ~default:"" in
                    let parts =
                      List.filter
                        (fun s -> not (String.equal s ""))
                        [ name; mime_s; dims_s; bytes_s ]
                    in
                    String.concat " · " parts
              in
              let hdr_r = Rect.make ~x:content.x ~y:content.y ~w:content.w ~h:1 in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:hdr_r.y
                   ~style:anchor_st
                   (Grapheme.truncate_to_width ~max_width:hdr_r.w meta_line));
              if content.h >= 2 then
                Card.draw_hairline ~bg ~pad_x:0 grid
                  ~rect:(Rect.make ~x:content.x ~y:(content.y + 1) ~w:content.w ~h:1)
                  ~y:(content.y + 1) ~theme;
              let canvas = Model.inspector_canvas_rect_of_modal modal_r in
              if not (Rect.is_empty canvas) then
                match st.fetched with
                | Observed.Loading _ ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:whisper_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make ~ko:"◌ 이미지 불러오는 중…"
                                  ~en:"◌ Loading image…"))))
                | Observed.Failed { reason; _ } ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:crit_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make
                                  ~ko:("이미지 로드 실패: " ^ reason ^ " · [r] 재시도")
                                  ~en:("Failed to load image: " ^ reason ^ " · [r] Retry")))))
                | Observed.Absent | Observed.Unreported ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:whisper_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make ~ko:"[r] 이미지 불러오기"
                                  ~en:"[r] Load image"))))
                | Observed.Value { data = { dims; decoded_rgba; _ }; _ } -> (
                    match decoded_rgba with
                    | Ok img ->
                        let vw =
                          Model.inspector_viewport_window
                            ~img_px:(img.width, img.height) ~zoom:st.zoom
                            ~pan_x:st.pan_x ~pan_y:st.pan_y ~cols:canvas.w
                            ~rows:canvas.h
                        in
                        Halfblock.draw_rgba grid ~rect:canvas
                          ~bg_rgb:theme.surface_2
                          ~viewport:
                            {
                              Halfblock.src_x = vw.x;
                              src_y = vw.y;
                              src_w = vw.width;
                              src_h = vw.height;
                            }
                          img
                    | Error err ->
                        let dim_hint =
                          match dims with
                          | Some (w, h) -> Printf.sprintf " (%dx%d)" w h
                          | None -> ""
                        in
                        ignore
                          (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x
                             ~y:canvas.y ~style:whisper_st
                             (Grapheme.truncate_to_width ~max_width:canvas.w
                                (Printf.sprintf
                                   "Image preview unavailable%s (%s) · [o] Open externally"
                                   dim_hint err))))
            end)
    | Nav.Media_viewer ->
        let title =
          Say.resolve lang
            (Say.make ~ko:"미디어 · 아티팩트 뷰어" ~en:"Media & Artifact Viewer")
        in
        let sel_art = Model.focused_artifact model in
        let fmt_tok, ext_tok =
          match sel_art with
          | Some a -> (
              match Wire_knowledge.artifact_format_of_entry a with
              | `Html -> ("HTML", ".html")
              | `Markdown -> ("MD", ".md"))
          | None -> ("MD", ".md")
        in
        let view_mode_lbl =
          match model.knowledge.artifact_view_mode with
          | `Document -> Say.resolve lang (Say.make ~ko:"문서" ~en:"Doc")
          | `Raw_source -> Say.resolve lang (Say.make ~ko:"원본" ~en:"Raw")
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    glyph = None;
                    text = Printf.sprintf "%s · %s" fmt_tok view_mode_lbl;
                    tone = Some Theme.Status_active;
                  };
              hotkey =
                Some
                  (Say.resolve lang
                     (Say.make
                        ~ko:
                          (Printf.sprintf
                             "[v] 문서/원본 · [y] %s 복사 · [e] %s 저장 · [Esc]"
                             fmt_tok ext_tok)
                        ~en:
                          (Printf.sprintf
                             "[v] Doc/Raw · [y] Copy %s · [e] Export %s · [Esc]"
                             fmt_tok ext_tok)));
              footer_hint =
                Some
                  (Say.resolve lang
                     (Say.make ~ko:"[r] 재조회 · [o] 열기 · [H] SHA"
                        ~en:"[r] Retry · [o] Open · [H] SHA"));
              focused = true;
              elevated = true;
            }
        in
        let pad_x = if inner.w >= 48 then 2 else 1 in
        let content = Card.pad_inner ~pad_x inner in
        if not (Rect.is_empty content) then begin
          match sel_art with
          | None ->
              draw_lines inner ~rail_tone:(Some Theme.Status_active)
                [
                  ( whisper_st,
                    Say.resolve lang
                      (Say.make ~ko:"선택된 미디어 또는 아티팩트가 없습니다."
                         ~en:"No media or artifact selected.") );
                  ( pri_st,
                    Say.resolve lang
                      (Say.make ~ko:"[Esc] 돌아가기" ~en:"[Esc] Return") );
                ]
          | Some art ->
              let detail_opt =
                Knowledge_store.artifact_detail_for_entry art model.knowledge
              in
              let raw_body =
                match detail_opt with Some d -> d.content | None -> ""
              in
              let body_h_est = Int.max 0 (content.h - 3) in
              let is_json_art = Knowledge_store.is_json_artifact art in
              let json_pretty_lines =
                match
                  ( model.knowledge.artifact_view_mode
                  , Wire_knowledge.artifact_format_of_entry art )
                with
                | `Document, `Markdown
                  when is_json_art && not (String.equal (String.trim raw_body) "") ->
                    let pretty =
                      match Yojson.Safe.from_string raw_body with
                      | j -> Yojson.Safe.pretty_to_string j
                      | exception Yojson.Json_error _ -> raw_body
                    in
                    Some (String.split_on_char '\n' pretty)
                | `Document, (`Html | `Markdown) | `Raw_source, (`Html | `Markdown) ->
                    None
              in
              let total_lines_est =
                if String.equal (String.trim raw_body) "" then 0
                else
                  match
                    ( model.knowledge.artifact_view_mode
                    , Wire_knowledge.artifact_format_of_entry art )
                  with
                  | `Document, `Html ->
                      List.length
                        (Html_doc.render_lines ~theme ~width:content.w ~lang
                           raw_body)
                  | `Document, `Markdown -> (
                      match json_pretty_lines with
                      | Some lines -> List.length lines
                      | None ->
                          List.length
                            (Markdown.render_lines ~theme ~width:content.w
                               raw_body))
                  | `Raw_source, (`Html | `Markdown) ->
                      List.length (String.split_on_char '\n' raw_body)
              in
              let scroll_suffix =
                if total_lines_est > body_h_est && body_h_est > 0 then
                  let max_s = Int.max 0 (total_lines_est - body_h_est) in
                  let cur_line =
                    1 + Int.min max_s (Int.max 0 model.knowledge.detail_scroll_offset)
                  in
                  Printf.sprintf " · [%d/%d]" cur_line total_lines_est
                else ""
              in
              let y = ref content.y and bot = Rect.bottom content in
              let put_hdr st txt =
                if !y < bot then begin
                  let rr = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
                  ignore
                    (Cell_grid.put_text ~clip:rr grid ~x:content.x ~y:!y
                       ~style:st
                       (Grapheme.truncate_to_width ~max_width:content.w txt));
                  incr y
                end
              in
              put_hdr anchor_st art.title;
              put_hdr struct_st
                (Printf.sprintf "ID: %s · r%d · %s · %s · SHA: %s%s" art.id
                   art.revision art.body.mime
                   (Format_val.format_value Format_val.Bytes
                      (float_of_int art.body.bytes))
                   (Grapheme.truncate_to_width ~max_width:14 art.body.sha256)
                   scroll_suffix);
              if !y < bot then begin
                Card.draw_hairline ~pad_x:0 ~bg grid ~rect:content ~y:!y ~theme;
                incr y
              end;
              let body_r =
                Rect.make ~x:content.x ~y:!y ~w:content.w
                  ~h:(Int.max 0 (bot - !y))
              in
              if not (Rect.is_empty body_r) then begin
                if String.equal (String.trim raw_body) "" then
                  match
                    Knowledge_store.artifact_detail_failure_for_entry art
                      model.knowledge
                  with
                  | Some reason ->
                      ignore
                        (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x
                           ~y:body_r.y ~style:acc_st
                           (Say.resolve lang
                              (Say.make
                                 ~ko:
                                   (Printf.sprintf "본문 조회 실패: %s · [r] 재시도"
                                      reason)
                                 ~en:
                                   (Printf.sprintf
                                      "Body fetch failed: %s · [r] retry" reason))))
                  | None ->
                      ignore
                        (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x
                           ~y:body_r.y ~style:whisper_st
                           (Say.resolve lang
                              (Say.make ~ko:"본문 불러오는 중 또는 미리보기 없음"
                                 ~en:"Loading body or no inline preview")))
                else
                  let scroll = Int.max 0 model.knowledge.detail_scroll_offset in
                  match
                    ( model.knowledge.artifact_view_mode
                    , Wire_knowledge.artifact_format_of_entry art )
                  with
                  | `Document, `Html ->
                      ignore
                        (Html_doc.draw grid ~rect:body_r ~theme ~lang ~scroll
                           raw_body)
                  | `Document, `Markdown -> (
                      match json_pretty_lines with
                      | Some lines ->
                          let max_s =
                            Int.max 0 (List.length lines - Int.max 1 body_r.h)
                          in
                          let skip = Int.min max_s scroll in
                          let by = ref body_r.y in
                          List.iter
                            (fun ln ->
                              if !by < Rect.bottom body_r then begin
                                let rr =
                                  Rect.make ~x:body_r.x ~y:!by ~w:body_r.w ~h:1
                                in
                                ignore
                                  (Cell_grid.put_text ~clip:rr grid ~x:body_r.x
                                     ~y:!by ~style:pri_st
                                     (Grapheme.truncate_to_width
                                        ~max_width:body_r.w ln));
                                incr by
                              end)
                            (Store_scroll.drop skip lines)
                      | None ->
                          ignore
                            (Markdown.draw grid ~rect:body_r ~theme
                               ~osc8:caps.osc8_hyperlinks ~scroll raw_body))
                  | `Raw_source, _ ->
                      let lines = String.split_on_char '\n' raw_body in
                      let max_s =
                        Int.max 0 (List.length lines - Int.max 1 body_r.h)
                      in
                      let skip = Int.min max_s scroll in
                      let by = ref body_r.y in
                      List.iter
                        (fun ln ->
                          if !by < Rect.bottom body_r then begin
                            let rr =
                              Rect.make ~x:body_r.x ~y:!by ~w:body_r.w ~h:1
                            in
                            ignore
                              (Cell_grid.put_text ~clip:rr grid ~x:body_r.x
                                 ~y:!by ~style:pri_st
                                 (Grapheme.truncate_to_width ~max_width:body_r.w
                                    ln));
                            incr by
                          end)
                        (Store_scroll.drop skip lines)
              end
        end
    | Nav.Micro_viewport ->
        let title =
          Say.resolve lang
            (Say.make ~ko:"마이크로 뷰포트 가드" ~en:"Micro Viewport Guard")
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              focused = true;
              elevated = true;
            }
        in
        let draft_n =
          (if Drafts.has_non_empty_draft model.drafts then 1 else 0)
          + Drafts.other_keepers_draft_count model.drafts
        in
        let gcols = Cell_grid.cols grid in
        let grows = Cell_grid.rows grid in
        draw_lines inner ~rail_tone:(Some Theme.Status_attention)
          [
            ( attn_st,
              Printf.sprintf "%s Viewport %dx%d (< 80x24)"
                (Glyph.to_utf8 Glyph.Warning_triangle) gcols grows );
            ( pri_st,
              Printf.sprintf "%s Action Queue: %d"
                (Glyph.to_utf8 Glyph.Action_required)
                (Attention.count model.attention) );
            ( whisper_st,
              Printf.sprintf "Protected drafts: %d · Resize >= 80x24" draft_n );
          ]

(* ---------- Dedicated Question/Ask Answer Modal ---------- *)

let ask_modal_rect ~(rect : Rect.t) =
  let max_w = Int.max 0 (rect.w - 2) in
  let max_h = Int.max 0 (rect.h - 2) in
  let desired_w = Int.max 66 (rect.w * 3 / 4) in
  let w = Int.min max_w (Int.min 96 desired_w) in
  let desired_h = Int.max 16 (rect.h - 4) in
  let h = Int.min max_h (Int.min 32 desired_h) in
  center_rect ~outer:rect ~w ~h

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
            render_settings grid ~cache ~rect ~theme ~model ~active_tab
        | Nav.Incidents ->
            render_incidents_drawer grid ~cache ~rect ~theme ~model
        | Nav.Queue_context active_tab ->
            render_queue_context_drawer grid ~cache ~rect ~theme ~model
              ~active_tab
        | Nav.Inline_action kind ->
            render_inline_action_modal grid ~cache ~rect ~theme ~model ~kind
        | Nav.Ask_answer ->
            render_ask_answer_modal grid ~cache ~rect ~theme ~model
        | Nav.Help -> render_help_overlay grid ~cache ~rect ~theme ~model
        | Nav.System_gate gate ->
            render_system_gate grid ~cache ~rect ~theme ~model ~gate
