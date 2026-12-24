open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Tab 5: Config (Scoped In-TUI Settings via v2.5 Form.draw, ZERO $EDITOR) --- *)

let map_provenance ~keeper = function
  | Wire_config.Prov_default -> Form.Prov_default
  | Wire_config.Prov_global | Wire_config.Prov_project -> Form.Prov_global_toml
  | Wire_config.Prov_keeper -> Form.Prov_keeper_toml keeper
  | Wire_config.Prov_env_override -> Form.Prov_env "ENV"

let map_reload_scope = function
  | Wire_config.Hot_reload -> Form.Hot_reload
  | Wire_config.Next_turn -> Form.Next_turn
  | Wire_config.Restart_required -> Form.Restart_required

let is_secret_schema_field (f : Wire_config.schema_field) =
  f.secret
  ||
  match f.kind with
  | Wire_config.Field_secret -> true
  | Wire_config.Field_bool
  | Wire_config.Field_int _
  | Wire_config.Field_float _
  | Wire_config.Field_string
  | Wire_config.Field_text
  | Wire_config.Field_enum _
  | Wire_config.Field_string_list
  | Wire_config.Field_structured ->
      false

let form_value_of_schema_field (f : Wire_config.schema_field) =
  if is_secret_schema_field f then
    match f.value with
    | Wire_config.Val_secret { configured = true; _ } ->
        Form.secret_val ~revealed:false "configured"
    | Wire_config.Val_string s when not (String.equal (String.trim s) "") ->
        Form.secret_val ~revealed:false "configured"
    | Wire_config.Val_secret { configured = false; _ }
    | Wire_config.Val_string _
    | Wire_config.Val_bool _
    | Wire_config.Val_int _
    | Wire_config.Val_float _
    | Wire_config.Val_string_list _
    | Wire_config.Val_structured _
    | Wire_config.Val_null ->
        Form.secret_val ~revealed:false ""
  else
    match f.kind, f.value with
    | Wire_config.Field_bool, Wire_config.Val_bool b -> Form.Bool_val b
    | ( Wire_config.Field_bool
      , ( Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.Bool_val false
    | Wire_config.Field_int _, Wire_config.Val_int n -> Form.int_val n
    | ( Wire_config.Field_int _
      , ( Wire_config.Val_bool _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.int_val_of_raw ""
    | Wire_config.Field_float _, Wire_config.Val_float v -> Form.float_val v
    | ( Wire_config.Field_float _
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.float_val_of_raw ""
    | Wire_config.Field_enum opts, Wire_config.Val_string s ->
        let sel =
          let rec find i = function
            | [] -> 0
            | x :: xs -> if String.equal x s then i else find (i + 1) xs
          in
          find 0 opts
        in
        Form.enum_val ~selected:sel (List.map (fun o -> (o, Say.literal o)) opts)
    | ( Wire_config.Field_enum opts
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.enum_val ~selected:0 (List.map (fun o -> (o, Say.literal o)) opts)
    | ( Wire_config.Field_secret
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.secret_val ~revealed:false ""
    | Wire_config.Field_string_list, Wire_config.Val_string_list xs ->
        Form.Text_val (String.concat ", " xs)
    | Wire_config.Field_structured, Wire_config.Val_structured j ->
        let summary =
          match j with
          | `Assoc kvs -> Printf.sprintf "{%d keys}" (List.length kvs)
          | `List xs -> Printf.sprintf "[%d items]" (List.length xs)
          | `String s -> s
          | `Int n -> Int.to_string n
          | `Float v -> Printf.sprintf "%g" v
          | `Bool b -> if b then "true" else "false"
          | `Null -> "(null)"
          | `Intlit s -> s
        in
        Form.Text_val summary
    | Wire_config.Field_text, Wire_config.Val_string s -> Form.Multiline_val s
    | ( Wire_config.Field_string
      | Wire_config.Field_string_list
      | Wire_config.Field_structured ),
      Wire_config.Val_string s ->
        Form.Text_val s
    | Wire_config.Field_text,
      ( Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ) ->
        Form.Multiline_val ""
    | ( Wire_config.Field_string
      | Wire_config.Field_string_list
      | Wire_config.Field_structured ),
      ( Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ) ->
        Form.Text_val ""

let form_value_of_patch_op (f : Wire_config.schema_field) op =
  if is_secret_schema_field f then
    match op with
    | Wire_config.Set_scalar { value; _ } ->
        Form.secret_val ~revealed:false value
    | Wire_config.Set_bool _
    | Wire_config.Set_int _
    | Wire_config.Set_float _
    | Wire_config.Set_string_array _
    | Wire_config.Remove_key _ ->
        Form.secret_val ~revealed:false ""
  else
    match op with
    | Wire_config.Set_bool { value; _ } -> Form.Bool_val value
    | Wire_config.Set_int { value; _ } -> Form.int_val value
    | Wire_config.Set_float { value; _ } -> Form.float_val value
    | Wire_config.Set_scalar { value; _ } -> (
        match f.kind with
        | Wire_config.Field_enum opts ->
            let sel =
              let rec find i = function
                | [] -> 0
                | x :: xs -> if String.equal x value then i else find (i + 1) xs
              in
              find 0 opts
            in
            Form.enum_val ~selected:sel
              (List.map (fun o -> (o, Say.literal o)) opts)
        | Wire_config.Field_secret -> Form.secret_val ~revealed:false value
        | Wire_config.Field_text -> Form.Multiline_val value
        | Wire_config.Field_bool
        | Wire_config.Field_int _
        | Wire_config.Field_float _
        | Wire_config.Field_string
        | Wire_config.Field_string_list
        | Wire_config.Field_structured ->
            Form.Text_val value)
    | Wire_config.Set_string_array { values; _ } ->
        Form.Text_val (String.concat ", " values)
    | Wire_config.Remove_key _ -> Form.Text_val "(removed)"

let parse_hunk_header line =
  let len = String.length line in
  if len < 4 || not (String.equal (String.sub line 0 3) "@@ ") then None
  else
    let parse_num_after ch =
      match String.index_opt line ch with
      | None -> None
      | Some idx ->
          let rec scan j =
            if j < len && line.[j] >= '0' && line.[j] <= '9' then scan (j + 1)
            else j
          in
          let stop = scan (idx + 1) in
          if stop > idx + 1 then
            int_of_string_opt (String.sub line (idx + 1) (stop - idx - 1))
          else None
    in
    match parse_num_after '-', parse_num_after '+' with
    | Some o, Some n -> Some (o, n)
    | _ -> None

let numbered_rows_of_hunk_lines ~old_start ~new_start lines =
  let rec loop o n acc = function
    | [] -> List.rev acc
    | ln :: rest ->
        let len = String.length ln in
        if
          (len >= 4 && String.equal (String.sub ln 0 4) "--- ")
          || (len >= 4 && String.equal (String.sub ln 0 4) "+++ ")
        then loop o n acc rest
        else if len >= 3 && String.equal (String.sub ln 0 3) "@@ " then
          match parse_hunk_header ln with
          | Some (o', n') -> loop o' n' acc rest
          | None -> loop o n acc rest
        else if len > 0 && Char.equal ln.[0] '+' then
          let body = String.sub ln 1 (len - 1) in
          let row =
            { Diff.nrow = Diff.Added body; old_line = None; new_line = Some n }
          in
          loop o (n + 1) (row :: acc) rest
        else if len > 0 && Char.equal ln.[0] '-' then
          let body = String.sub ln 1 (len - 1) in
          let row =
            {
              Diff.nrow = Diff.Removed body;
              old_line = Some o;
              new_line = None;
            }
          in
          loop (o + 1) n (row :: acc) rest
        else
          let body =
            if len > 0 && Char.equal ln.[0] ' ' then String.sub ln 1 (len - 1)
            else ln
          in
          let row =
            {
              Diff.nrow = Diff.Context body;
              old_line = Some o;
              new_line = Some n;
            }
          in
          loop (o + 1) (n + 1) (row :: acc) rest
  in
  loop old_start new_start [] lines

let numbered_of_patch_response (resp : Wire_config.patch_response) =
  if resp.diff_hunks <> [] then
    List.concat_map
      (fun (h : Wire_config.diff_hunk) ->
        numbered_rows_of_hunk_lines ~old_start:h.old_start
          ~new_start:h.new_start h.lines)
      resp.diff_hunks
  else
    let raw_lines =
      String.split_on_char '\n' resp.unified_diff
      |> List.filter (fun ln -> not (String.equal ln ""))
    in
    numbered_rows_of_hunk_lines ~old_start:1 ~new_start:1 raw_lines

let build_keeper_form_state ~(model : Model.t) ~name ~target_matches
    ~suppress_local_diff =
  let cfg = model.config in
  let schema_loaded_for_target =
    match Observed.to_option cfg.schema with
    | Some schema ->
        target_matches
        && Config_store.equal_config_target schema.target
             (Wire_config.Target_keeper name)
    | None -> false
  in
  let schema_fields =
    if schema_loaded_for_target then
      Config_store.keeper_visible_fields ~lang:model.lang cfg
    else []
  in
  let fields =
    if schema_loaded_for_target then
      List.map
        (fun (f : Wire_config.schema_field) ->
          let is_sec = is_secret_schema_field f in
          let initial = form_value_of_schema_field f in
          let staged_val =
            match Config_store.String_map.find_opt f.full_key cfg.dirty_fields with
            | Some op -> form_value_of_patch_op f op
            | None -> initial
          in
          let current_val =
            match cfg.editing_field_key with
            | Some ek when (not is_sec) && String.equal ek f.full_key -> (
                match f.kind with
                | Wire_config.Field_text ->
                    Form.Multiline_val (cfg.editing_buffer ^ "_")
                | Wire_config.Field_bool
                | Wire_config.Field_int _
                | Wire_config.Field_float _
                | Wire_config.Field_string
                | Wire_config.Field_enum _
                | Wire_config.Field_string_list
                | Wire_config.Field_structured
                | Wire_config.Field_secret ->
                    Form.Text_val (cfg.editing_buffer ^ "_"))
            | Some _ | None -> staged_val
          in
          let help =
            let env_help =
              if is_sec then
                match f.value with
                | Wire_config.Val_secret
                    { source = Wire_config.Secret_env env_k; _ } ->
                    Some
                      (Say.make
                         ~ko:("환경변수에서 주입됨: " ^ env_k)
                         ~en:("Injected from env: " ^ env_k))
                | Wire_config.Val_secret
                    {
                      source =
                        Wire_config.Secret_inline_redacted
                        | Wire_config.Secret_unset;
                      _;
                    }
                | Wire_config.Val_bool _
                | Wire_config.Val_int _
                | Wire_config.Val_float _
                | Wire_config.Val_string _
                | Wire_config.Val_string_list _
                | Wire_config.Val_structured _
                | Wire_config.Val_null ->
                    None
              else None
            in
            match env_help with
            | Some _ as h -> h
            | None -> Option.map Say.literal f.description
          in
          let effective_initial =
            if suppress_local_diff then current_val else initial
          in
          let leaf_lbl = Config_store.field_label ~lang:model.lang f in
          let base =
            Form.make_field ~key:f.full_key ~label:(Say.literal leaf_lbl) ?help
              ~provenance:(map_provenance ~keeper:name f.provenance)
              ~reload_scope:(map_reload_scope f.reload_scope)
              ~read_only:((not f.writable) || is_sec)
              effective_initial
          in
          {
            base with
            value = current_val;
            error = Config_store.unread_value_notice cfg f;
          })
        schema_fields
    else
      (* Until the schema of this Keeper is read there is nothing to fill a
         form with. The tab then draws the state of that read, so a read that
         failed is said instead of a form made up from the roster. *)
      []
  in
  (* Single-SSOT filtering already applied by Config_store.keeper_visible_fields:
     pass filter = "" to Form.create so no duplicate Form.filter pass occurs. *)
  let st0 = { (Form.create fields) with filter = "" } in
  let len = Array.length st0.fields in
  let focused =
    if len = 0 then 0
    else if target_matches then
      Store_scroll.clamp_index len cfg.selected_field_index
    else 0
  in
  ( {
      st0 with
      focused;
      editing = target_matches && Option.is_some cfg.editing_field_key;
    }
  , schema_loaded_for_target )

let render_config_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let hdr_rect, rest = Rect.split_v rect ~top_h:1 in
    let target_matches =
      Config_store.equal_config_target model.config.target
        (Wire_config.Target_keeper name)
    in
    let dirty_n =
      if target_matches then Config_store.dirty_count model.config else 0
    in
    let diff_hint =
      if dirty_n > 0 then
        Ops_common.say model ~ko:" · [d] Diff" ~en:" · [d] Diff"
      else ""
    in
    let config_focused = Model.is_keeper_config_active model in
    let hdr_str =
      if config_focused then
        Printf.sprintf "%s %s %s %s %d %s%s"
          (Ops_common.say model ~ko:"키퍼 설정" ~en:"Keeper Settings")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
          (Glyph.to_utf8 Glyph.Separator_dot)
          dirty_n
          (Ops_common.say model
             ~ko:"건 변경 대기 · [↑↓] 필드 · [←→] 값 변경 · [Enter] 편집 · [a] 모델 · [Ctrl+S] 저장 · [ / ] 탭"
             ~en:"staged · [↑↓] Field · [←→] Cycle · [Enter] Edit · [a] Model · [Ctrl+S] Save · [ / ] Tabs")
          diff_hint
      else
        Printf.sprintf "%s %s %s %s %d %s"
          (Ops_common.say model ~ko:"키퍼 설정" ~en:"Keeper Settings")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
          (Glyph.to_utf8 Glyph.Separator_dot)
          dirty_n
          (Ops_common.say model
             ~ko:"건 변경 대기 · [Tab] 설정 편집 포커스"
             ~en:"staged · [Tab] Focus settings editor")
    in
    let hdr_st =
      if dirty_n > 0 then Typography.status ~bg ~bold:true theme Theme.Status_attention
      else Typography.structure ~bg ~bold:true theme
    in
    ignore
      (Ops_common.put_line ~clip:hdr_rect grid ~x:(hdr_rect.x + pad_x)
         ~y:hdr_rect.y
         ~max_w:(Int.max 0 (hdr_rect.w - (2 * pad_x)))
         ~style:hdr_st hdr_str);
    let server_diff_opt =
      if not target_matches then None
      else
        match model.config.dry_run_preview with
        | Config_store.Dry_run_ready resp
          when (String.equal resp.target ("keeper:" ^ name)
                || String.equal resp.target name)
               && (resp.diff_hunks <> []
                   || not (String.equal (String.trim resp.unified_diff) "")) ->
            Some resp
        | Config_store.Dry_run_ready _
        | Config_store.Dry_run_idle
        | Config_store.Dry_run_loading
        | Config_store.Dry_run_failed _ ->
            None
    in
    let diff_h =
      match server_diff_opt with
      | Some _ when rest.h >= 10 -> Int.min 7 (rest.h / 3)
      | Some _ | None -> 0
    in
    let form_rect, diff_rect =
      Rect.split_v rest ~top_h:(Int.max 0 (rest.h - diff_h))
    in
    let form_st, schema_loaded_for_target =
      build_keeper_form_state ~model ~name ~target_matches
        ~suppress_local_diff:(diff_h >= 2)
    in
    let section_header : Form.section_header =
      {
        title =
          Say.make
            ~ko:(Printf.sprintf "%s 키퍼 프로필" name)
            ~en:(Printf.sprintf "%s Keeper Profile" name);
        canonical_prefix = Some (Printf.sprintf "keepers/%s.toml" name);
        provenance = Form.Prov_keeper_toml name;
        reload_scope = Form.Hot_reload;
      }
    in
    if Array.length form_st.fields = 0 then begin
      if
        schema_loaded_for_target
        && not (String.equal (String.trim model.config.search_query) "")
      then begin
        let content = Card.pad_inner ~pad_x form_rect in
        if not (Rect.is_empty content) then
          ignore
            (Ops_common.put_line ~clip:content grid ~x:content.x ~y:content.y
               ~max_w:content.w ~style:(Typography.whisper ~bg theme)
               (Ops_common.say model
                  ~ko:
                    (Printf.sprintf "검색어 \"%s\"에 일치하는 설정이 없습니다 ([Esc] 초기화)"
                       model.config.search_query)
                  ~en:
                    (Printf.sprintf "No settings match \"%s\" ([Esc] Clear)"
                       model.config.search_query)))
      end
      else
        Ops_common.draw_observed_empty grid ~rect:form_rect ~theme
          ~lang:model.lang model.config.schema
          ~empty_msg:
            (Say.make ~ko:"키퍼 설정 스키마를 불러오는 중"
               ~en:"Loading keeper configuration schema")
    end
    else
      ignore
        (Form.draw grid ~rect:form_rect ~theme ~lang:model.lang ~pad_x
           ~section_header ~show_row_badges:false ~show_help_footer:false
           ~focused:
             (Model.is_keeper_config_active model && Model.body_has_focus model)
           form_st);
    match server_diff_opt with
    | Some resp when diff_h >= 2 ->
        let diff_c = Card.pad_inner ~pad_x diff_rect in
        Card.draw_hairline ~pad_x:0 ~bg
          ~label:
            (Ops_common.say model ~ko:"드라이런 TOML Diff 미리보기"
               ~en:"Dry-Run TOML Diff Preview")
          grid ~rect:diff_c ~y:diff_c.y ~theme;
        let numbered = numbered_of_patch_response resp in
        let body =
          Rect.make ~x:diff_c.x ~y:(diff_c.y + 1) ~w:diff_c.w
            ~h:(Int.max 0 (diff_c.h - 1))
        in
        ignore
          (Diff.draw grid ~rect:body ~theme ~language:Code_lexer.Toml
             ~scroll:model.config.dry_run_scroll_offset numbered)
    | Some _ | None -> ()
