open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* ---------- , / Ctrl+, Complete 2-Pane Tree -> Property Inspector Settings ---------- *)

let compact_settings_tab_label ~(lang : Say.lang) ~compact tab =
  if not compact then Say.resolve lang (Nav.settings_tab_label tab)
  else
    match tab with
    | Nav.Settings_general_ui -> Say.resolve lang (Say.make ~ko:"일반·UI" ~en:"General")
    | Nav.Settings_keepers_companies -> Say.resolve lang (Say.make ~ko:"Keeper·조직" ~en:"Keepers")
    | Nav.Settings_sandbox_ssh -> Say.resolve lang (Say.make ~ko:"샌드박스" ~en:"Sandbox")
    | Nav.Settings_voice_integrations -> Say.resolve lang (Say.make ~ko:"음성·연동" ~en:"Voice")
    | Nav.Settings_board_memory_candle -> Say.resolve lang (Say.make ~ko:"기억·Candle" ~en:"Memory")

let settings_tab_number = function
  | Nav.Settings_general_ui -> 1
  | Nav.Settings_keepers_companies -> 2
  | Nav.Settings_sandbox_ssh -> 3
  | Nav.Settings_voice_integrations -> 4
  | Nav.Settings_board_memory_candle -> 5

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
  | Wire_config.Field_enum allowed -> (
      match f.value with
      | Wire_config.Val_string s -> Form.enum_val_of_raw allowed s
      | Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ->
          Form.Text_val "")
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
  | Wire_config.Field_text -> (
      match f.value with
      | Wire_config.Val_string s -> Form.Multiline_val s
      | Wire_config.Val_null -> Form.Multiline_val ""
      | Wire_config.Val_bool b -> Form.Multiline_val (if b then "true" else "false")
      | Wire_config.Val_int n -> Form.Multiline_val (Int.to_string n)
      | Wire_config.Val_float x -> Form.Multiline_val (Printf.sprintf "%g" x)
      | Wire_config.Val_string_list xs -> Form.Multiline_val (String.concat ", " xs)
      | Wire_config.Val_structured j ->
          Form.Multiline_val (summarize_structured_json ~lang j)
      | Wire_config.Val_secret _ -> Form.secret_val ~revealed:false "redacted")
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
    match Wire_board.board_sort_of_string selected_sort with
    | None -> 0
    | Some target ->
        let rec find i = function
          | [] -> 0
          | x :: _ when Wire_board.equal_board_sort x target -> i
          | _ :: rest -> find (i + 1) rest
        in
        find 0 Wire_board.all_board_sorts
  in
  Form.enum_val ~selected
    (List.map
       (fun s ->
         let label = Wire_board.board_sort_to_string s in
         (label, Say.literal label))
       Wire_board.all_board_sorts)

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
        | Wire_config.Field_enum allowed -> Form.enum_val_of_raw allowed value
        | Wire_config.Field_text -> Form.Multiline_val value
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
        (Wire_board.board_sort_to_string m.knowledge.board_sort_by)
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
          | Wire_config.Field_text -> Form.Multiline_val m.config.editing_buffer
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
    | Wire_config.Field_float { lower; upper } ->
        [ Form.Float_range { lower; upper } ]
    | Wire_config.Field_bool
    | Wire_config.Field_string
    | Wire_config.Field_text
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
  let error =
    match Config_store.unread_value_notice m.config f with
    | Some _ as notice -> notice
    | None -> Form.validate_field updated
  in
  { updated with error }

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
  let editing =
    n > 0
    && Option.equal String.equal m.config.editing_field_key
         (Some st0.fields.(focused).key)
  in
  { st0 with focused; editing }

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

let short_value ~lang = function
  | Wire_config.Val_bool b -> Bool.to_string b
  | Wire_config.Val_int n -> Int.to_string n
  | Wire_config.Val_float x -> Printf.sprintf "%g" x
  | Wire_config.Val_string s -> Printf.sprintf "\"%s\"" s
  | Wire_config.Val_string_list xs -> Printf.sprintf "[%s]" (String.concat ", " xs)
  | Wire_config.Val_structured json -> summarize_structured_json ~lang json
  | Wire_config.Val_secret _ -> "\"[redacted]\""
  | Wire_config.Val_null -> "(none)"

(* What the shipped file says, where this one says something else. *)
let shipped_note ~lang (field : Wire_config.schema_field) =
  match field.value_state with
  | Wire_config.Written_unlike_shipped ->
      Option.map
        (fun shipped ->
          let shipped = short_value ~lang shipped in
          Say.make
            ~ko:(Printf.sprintf "기본값(shipped): %s · [Alt+M] 보기 전환" shipped)
            ~en:(Printf.sprintf "Shipped: %s · [Alt+M] Toggle view" shipped))
        field.shipped_value
  | Wire_config.Optional_unset
  | Wire_config.Inherited
  | Wire_config.Written_as_shipped
  | Wire_config.Written_unshipped ->
      None

let footer_of_field grid ~lang ~theme (field : Form.field) schema_field : Form.footer =
  let preview = theme_preview_for_field field in
  let note =
    match Option.bind schema_field (shipped_note ~lang), preview with
    | Some shipped, _ -> shipped
    | None, Some _ ->
        Say.make ~ko:"[←→/Enter] 테마 즉시 적용" ~en:"[←→/Enter] Apply theme immediately"
    | None, None ->
        Say.make
          ~ko:"[←→] 값 변경 · [Enter] 편집 · [d] Dry-run · [Ctrl+S] 저장 · [Alt+M] 보기 · [Tab] 트리"
          ~en:"[←→] Cycle · [Enter] Edit · [d] Dry-run · [Ctrl+S] Save · [Alt+M] View · [Tab] Tree"
  in
  {
    note;
    sample =
      Option.map
        (fun preview rect -> draw_theme_preview grid ~rect ~lang ~theme ~preview)
        preview;
  }

(* The row over a pane says whether the keys go to it. *)
let draw_pane_heading grid ~(row : Rect.t) ~(theme : Theme.t) ~focused ~pad_x ?note
    label =
  let bg = Color.of_rgb (if focused then theme.surface_2 else theme.surface_1) in
  Cell_grid.fill_rect ~clip:row grid ~rect:row ~style:(Typography.primary ~bg theme) ();
  if focused then
    Cell_grid.put_glyph ~clip:row grid ~x:row.x ~y:row.y
      ~style:(Typography.accent ~bg ~bold:true theme)
      Glyph.Left_rail;
  let inside = Card.pad_inner ~pad_x row in
  let label_end =
    inside.x
    + Cell_grid.put_text ~clip:inside grid ~x:inside.x ~y:inside.y
        ~style:
          (if focused then Typography.accent ~bg ~bold:true theme
           else Typography.whisper ~bg theme)
        (Grapheme.truncate_to_width ~max_width:inside.w label)
  in
  Option.iter
    (fun note ->
      let x = Rect.right inside - Grapheme.display_width note in
      if x >= label_end + 2 then
        ignore
          (Cell_grid.put_text ~clip:inside grid ~x ~y:inside.y
             ~style:(Typography.whisper ~bg theme) note
            : int))
    note

let draw_tree_row grid ~(row : Rect.t) ~(theme : Theme.t) ~lang ~selected ~focused entry =
  let bg =
    Color.of_rgb
      (if not selected then theme.surface_1
       else if focused then theme.selection_bg
       else theme.surface_2)
  in
  let changed = Typography.status ~bg theme Theme.Status_attention in
  let unsaved = Typography.status ~bg ~bold:true theme Theme.Status_attention in
  let dot = Glyph.to_utf8 Glyph.Live_healthy in
  let indent, name, resting, marks =
    match entry with
    | Config_store.Tree_category { tab; collapsed; changed_count; dirty_count; _ } ->
        let chevron = if collapsed then Glyph.Expand_closed else Glyph.Expand_open in
        ( 2,
          Printf.sprintf "%s %d %s" (Glyph.to_utf8 chevron) (settings_tab_number tab)
            (compact_settings_tab_label ~lang ~compact:(row.w <= 25) tab),
          Typography.structure ~bg ~bold:true theme,
          (if dirty_count > 0 then [ dot ^ " ", unsaved ] else [])
          @
          if changed_count > 0 then
            [ Printf.sprintf "(%d)" changed_count, Typography.whisper ~bg theme ]
          else [] )
    | Config_store.Tree_section section ->
        ( 3,
          Say.resolve lang (Config_store.section_title_say section),
          Typography.primary ~bg theme,
          if section.dirty_count > 0 then [ dot, unsaved ]
          else if section.changed_count > 0 then
            [ Int.to_string section.changed_count, changed ]
          else [] )
  in
  let name_style =
    if not selected then resting
    else if focused then Typography.anchor ~bg theme
    else Typography.structure ~bg ~bold:true theme
  in
  Cell_grid.fill_rect ~clip:row grid ~rect:row ~style:(Typography.primary ~bg theme) ();
  if selected && focused then
    Cell_grid.put_glyph ~clip:row grid ~x:row.x ~y:row.y
      ~style:(Typography.accent ~bg ~bold:true theme)
      Glyph.Left_rail;
  let put x (text, style) =
    x + Cell_grid.put_text ~clip:row grid ~x ~y:row.y ~style text
  in
  let marks_w =
    List.fold_left (fun w (text, _) -> w + Grapheme.display_width text) 0 marks
  in
  let marks_x = Rect.right row - 1 - marks_w in
  let name_x = row.x + indent in
  let gap = if marks_w > 0 then 1 else 0 in
  let max_width = Int.max 0 (marks_x - gap - name_x) in
  ignore (put name_x (Grapheme.truncate_to_width ~max_width name, name_style) : int);
  ignore (List.fold_left put marks_x marks : int)

let render_settings_tree_pane grid ~(heading : Rect.t) ~(tree : Rect.t)
    ~(theme : Theme.t) ~(model : Model.t) =
  let lang = model.lang in
  let config = model.config in
  let focused =
    Config_store.equal_settings_pane config.settings_pane Config_store.Pane_tree
  in
  if not (Rect.is_empty heading) then
    draw_pane_heading grid ~row:heading ~theme ~focused ~pad_x:2
      (Say.resolve lang
         (if focused then Say.make ~ko:"▸ 탐색 트리 · 활성" ~en:"▸ TREE · FOCUS"
          else Say.make ~ko:"탐색 트리 [Tab]" ~en:"Tree [Tab]"));
  Cell_grid.fill_rect ~clip:tree grid ~rect:tree
    ~style:(Typography.primary ~bg:(Color.of_rgb theme.surface_1) theme)
    ();
  let rows = Array.of_list (Config_store.visible_tree_rows config) in
  let shown_section = Config_store.selected_section config in
  let holds_shown_section = function
    | Config_store.Tree_category _ -> false
    | Config_store.Tree_section { section_id; _ } ->
        Option.exists
          (fun (shown : Config_store.settings_tree_section) ->
            String.equal shown.section_id section_id)
          shown_section
  in
  let selected =
    match if focused then None else Array.find_index holds_shown_section rows with
    | Some row -> row
    | None -> Text_util.clamp_index (Array.length rows) config.selected_section_idx
  in
  let start, _ =
    Table.compute_viewport ~total_rows:(Array.length rows) ~viewport_rows:tree.h
      ~scroll:config.tree_scroll_offset ~selected:(Some selected)
  in
  for line = 0 to Int.min tree.h (Array.length rows - start) - 1 do
    let index = start + line in
    draw_tree_row grid
      ~row:{ tree with y = tree.y + line; h = 1 }
      ~theme ~lang ~focused
      ~selected:(Int.equal index selected)
      rows.(index)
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
    let heading, rect = Rect.split_v rect ~top_h:(if rect.h >= 4 then 1 else 0) in
    if not (Rect.is_empty heading) then begin
      let hidden = (Config_store.focus_counts model.config).hidden_count in
      let note =
        if
          hidden > 0
          && Config_store.equal_focus_mode model.config.focus_mode
               Config_store.Changed_and_active
        then
          Some (Say.resolve lang (Say.Settings.defaults_hidden hidden) ^ " · [Alt+M]")
        else None
      in
      draw_pane_heading grid ~row:heading ~theme ~focused:insp_focused ~pad_x ?note
        (Say.resolve lang
           (if insp_focused then
              Say.make ~ko:"▸ 속성 검사기 · 활성" ~en:"▸ INSPECTOR · FOCUS"
            else Say.make ~ko:"  속성 검사기" ~en:"  Inspector"))
    end;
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
                     ~ko:(Printf.sprintf "새 Keeper 이름: %s_  [Enter] 확정 · [Esc] 취소"
                            model.config.editing_buffer)
                     ~en:(Printf.sprintf "New Keeper name: %s_  [Enter] Confirm · [Esc] Cancel"
                            model.config.editing_buffer)) )
            else if String.equal (String.trim model.config.new_keeper_name) "" then
              ( Typography.status ~bg:kbg ~bold:true theme Theme.Status_attention
              , Say.resolve lang
                  (Say.make
                     ~ko:"△ 새 Keeper 이름 미지정 — [n] 키로 이름을 입력하세요"
                     ~en:"△ New Keeper name unset — press [n] to enter name") )
            else
              ( Typography.status ~bg:kbg ~bold:true theme Theme.Status_ok
              , Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "✓ 새 Keeper: %s  ([n] 변경 · [d] 검증 · [Ctrl+S] 생성)"
                            model.config.new_keeper_name)
                     ~en:(Printf.sprintf "✓ New Keeper: %s  ([n] Rename · [d] Diff · [Ctrl+S] Create)"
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
      | Config_store.Save_in_flight _ ->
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
            title = Config_store.section_title_say sec;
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
                (Say.make
                   ~ko:
                     "검색어와 일치하는 설정 항목이 없습니다. 모델과 계정은 [Ctrl+L] 모델 화면에 있습니다."
                   ~en:
                     "No configuration fields match. Models and accounts are on the [Ctrl+L] Models screen.")
            else
              let counts = Config_store.focus_counts model.config in
              if
                Config_store.equal_focus_mode model.config.focus_mode
                  Config_store.Changed_and_active
                && counts.hidden_count > 0
              then
                Say.resolve lang (Say.Settings.defaults_hidden counts.hidden_count)
                ^ " · [Alt+M] "
                ^ Say.resolve lang Say.Settings.all_incl_defaults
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
    else begin
      let focused = form_state.focused in
      let footer =
        footer_of_field grid ~lang ~theme form_state.fields.(focused)
          (List.nth_opt schema_fields focused)
      in
      ignore
        (Form.draw grid ~rect:form_r ~theme ~lang ~pad_x ~section_header ~footer
           ~focused:insp_focused ~edit_cursor:model.config.editing_cursor form_state
          : int)
    end;
    if not (Rect.is_empty dry_r) then
      render_dry_run_pane ~scroll:model.config.dry_run_scroll_offset grid
        ~rect:dry_r ~theme ~lang ~pad_x
        ~dry_run_preview:model.config.dry_run_preview

let format_build_summary (model : Model.t) =
  let tui_lbl = Server_build_label.tui_build_label model in
  let server_lbl = Server_build_label.server_build_label model in
  let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
  match (String.equal tui_lbl "", server_lbl) with
  | true, None -> None
  | false, None -> Some ("TUI " ^ tui_lbl)
  | true, Some srv -> Some ("Server " ^ srv)
  | false, Some srv ->
      let mark =
        if Server_build_label.build_commit_mismatch model then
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
          ~title:(Say.make ~ko:"설정" ~en:"Settings")
          ~reason
    | Rbac.Allowed ->
    let lang = model.lang in
    let dirty_n = Config_store.dirty_count model.config in
    let tui_lbl = Server_build_label.tui_build_label model in
    let server_lbl = Server_build_label.server_build_label model in
    let show_server_in_subtitle = modal_r.w >= 132 && dirty_n = 0 in
    let subtitle =
      if show_server_in_subtitle then format_build_summary model
      else if not (String.equal tui_lbl "") then Some ("TUI " ^ tui_lbl)
      else
        match server_lbl with
        | Some srv -> Some ("Server " ^ srv)
        | None -> None
    in
    let title = Say.resolve lang (Say.make ~ko:"설정" ~en:"Settings") in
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
      Say.resolve lang
        (Say.make ~ko:"[Ctrl+S] 저장 · [Esc]" ~en:"[Ctrl+S] Save · [Esc]")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          subtitle;
          badge;
          hotkey = Some hotkey;
          footer_hint = None;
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
      let layout = Settings_layout.view modal_r in
      (* Target, focus counts, search, server build and unsaved changes *)
      let top_r = layout.bar in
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
      (* Focus mode indicator: [변경·핵심 N / 전체 M] vs [전체 기본값 포함 M] *)
      let counts = Config_store.focus_counts model.config in
      let focus_pill_txt, focus_pill_st =
        match model.config.focus_mode with
        | Config_store.Changed_and_active ->
            let txt =
              if counts.total_count > 0 then
                Say.resolve lang
                  (Say.Settings.header_focus_counts ~visible:counts.visible_count
                     ~total:counts.total_count)
              else
                "[" ^ Say.resolve lang Say.Settings.changed_and_active ^ "]"
            in
            (txt, Typography.accent ~bg:pill_bg ~bold:true theme)
        | Config_store.All_incl_defaults ->
            let txt =
              if counts.total_count > 0 then
                Printf.sprintf "[%s %d]"
                  (Say.resolve lang Say.Settings.all_incl_defaults)
                  counts.total_count
              else
                "[" ^ Say.resolve lang Say.Settings.all_incl_defaults ^ "]"
            in
            (txt, Typography.structure ~bg:pill_bg theme)
      in
      let right_edge = Rect.right inner - pad_x in
      let focus_max_w = Int.max 0 (right_edge - !tx - 8) in
      let fp_w = Grapheme.display_width focus_pill_txt in
      if fp_w > 0 && focus_max_w >= 8 then begin
        let fp_adv =
          Cell_grid.put_text ~clip:top_r grid ~x:!tx ~y:inner.y
            ~style:focus_pill_st
            (Grapheme.truncate_to_width ~max_width:focus_max_w focus_pill_txt)
        in
        tx := !tx + fp_adv + 2
      end;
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
              let mismatch = Server_build_label.build_commit_mismatch model in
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
      Card.draw_hairline ~bg grid ~rect:layout.rule ~y:layout.rule.y ~theme;
      match layout.panes with
      | Settings_layout.Tree_beside_fields { heading; tree; rule_x; fields } ->
          render_settings_tree_pane grid ~heading ~tree ~theme ~model;
          Card.draw_v_hairline ~bg grid ~x:rule_x ~y:fields.y ~h:fields.h ~theme;
          render_settings_inspector_pane grid ~rect:fields ~theme ~model
      | Settings_layout.Fields_alone { crumb; fields } ->
          let section =
            match Config_store.selected_section model.config with
            | Some s -> Config_store.section_title_say s
            | None -> Nav.settings_tab_label model.config.active_tab
          in
          let where =
            Printf.sprintf "%s %d %s %s %s"
              (Glyph.to_utf8 Glyph.Expand_open)
              (settings_tab_number model.config.active_tab)
              (compact_settings_tab_label ~lang ~compact:true model.config.active_tab)
              (Glyph.to_utf8 Glyph.Prompt_caret)
              (Say.resolve lang section)
          in
          let inside = Card.pad_inner ~pad_x:1 crumb in
          ignore
            (Cell_grid.put_text ~clip:inside grid ~x:inside.x ~y:inside.y
               ~style:(Typography.accent ~bg ~bold:true theme)
               (Grapheme.truncate_to_width ~max_width:inside.w where)
              : int);
          render_settings_inspector_pane grid ~rect:fields ~theme ~model
    end
