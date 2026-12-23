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
                        "…" ^ Grapheme.suffix_within_width ~limit:keep_before before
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
      let focused_sf = List.nth_opt schema_fields form_state.focused in
      let format_wire_value_short = function
        | Wire_config.Val_bool b -> if b then "true" else "false"
        | Wire_config.Val_int n -> Int.to_string n
        | Wire_config.Val_float x -> Printf.sprintf "%g" x
        | Wire_config.Val_string s -> Printf.sprintf "\"%s\"" s
        | Wire_config.Val_string_list xs ->
            Printf.sprintf "[%s]" (String.concat ", " xs)
        | Wire_config.Val_structured j -> summarize_structured_json ~lang j
        | Wire_config.Val_secret _ -> "\"[redacted]\""
        | Wire_config.Val_null -> "(none)"
      in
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
              let shipped_hint =
                match focused_sf with
                | Some sf
                  when Wire_config.equal_value_state sf.value_state
                         Wire_config.Written_unlike_shipped -> (
                    match sf.shipped_value with
                    | Some sv ->
                        let sv_s = format_wire_value_short sv in
                        Some
                          (Say.make
                             ~ko:(Printf.sprintf "기본값(shipped): %s · [Alt+M] 보기 전환" sv_s)
                             ~en:(Printf.sprintf "Shipped: %s · [Alt+M] Toggle view" sv_s))
                    | None -> None)
                | Some _ | None -> None
              in
              let hint =
                match (shipped_hint, theme_preview) with
                | Some h, _ -> h
                | None, Some _ ->
                    Say.make ~ko:"[←→/Enter] 테마 즉시 적용"
                      ~en:"[←→/Enter] Apply theme immediately"
                | None, None ->
                    Say.make
                      ~ko:"[←→] 값 변경 · [Enter] 편집 · [d] Dry-run · [Alt+M] 보기 · [Tab] 트리"
                      ~en:"[←→] Cycle · [Enter] Edit · [d] Dry-run · [Alt+M] View · [Tab] Tree"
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
            { category = _; tab; collapsed; section_count = _; field_count = _; changed_count; dirty_count } ->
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
            let count_s =
              if changed_count > 0 then Printf.sprintf "(%d)" changed_count
              else ""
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
              else if sec.changed_count > 0 then
                ( Printf.sprintf "%d" sec.changed_count,
                  Typography.status ~bg:rbg theme Theme.Status_attention )
              else ("", Typography.whisper ~bg:rbg theme)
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
              (Say.make ~ko:"▸ 속성 검사기 · 활성" ~en:"▸ INSPECTOR · FOCUS")
          else
            Say.resolve lang
              (Say.make ~ko:"  속성 검사기" ~en:"  Inspector")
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
        let counts = Config_store.focus_counts model.config in
        if
          Config_store.equal_focus_mode model.config.focus_mode
            Config_store.Changed_and_active
          && counts.hidden_count > 0
        then begin
          let hidden_s =
            Say.resolve lang (Say.Settings.defaults_hidden counts.hidden_count)
            ^ " · [Alt+M]"
          in
          let hw = Grapheme.display_width hidden_s in
          let min_x = rect.x + pad_x + Grapheme.display_width hdr_lbl + 2 in
          let hx = Rect.right rect - pad_x - hw in
          if hx >= min_x then
            ignore
              (Cell_grid.put_text ~clip:hdr_r grid ~x:hx ~y:rect.y
                 ~style:(Typography.whisper ~bg:hdr_bg theme)
                 hidden_s)
        end;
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
          ~title:(Say.make ~ko:"설정" ~en:"Settings")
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
