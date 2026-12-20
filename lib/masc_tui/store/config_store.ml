open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)

type settings_pane =
  | Pane_tree
  | Pane_inspector

type focus_mode =
  | Changed_and_active
  | All_incl_defaults

type field_counts = {
  visible_count : int;
  total_count : int;
  hidden_count : int;
  changed_count : int;
}

type settings_tree_section = {
  section_id : string;
  category : Wire_config.config_category;
  tab : Nav.settings_tab;
  title : string;
  subtitle : string;
  is_catalog_group : bool;
  badge_count : int;
  changed_count : int;
  dirty_count : int;
  provenance : Wire_config.provenance;
  reload_scope : Wire_config.reload_scope;
  fields : Wire_config.schema_field list;
}

type settings_tree_row =
  | Tree_category of {
      category : Wire_config.config_category;
      tab : Nav.settings_tab;
      collapsed : bool;
      section_count : int;
      field_count : int;
      changed_count : int;
      dirty_count : int;
    }
  | Tree_models_catalog_toggle of {
      expanded : bool;
      model_count : int;
      dirty_count : int;
    }
  | Tree_section of settings_tree_section

type dry_run_state =
  | Dry_run_idle
  | Dry_run_loading
  | Dry_run_ready of Wire_config.patch_response
  | Dry_run_failed of string

type save_state =
  | Save_idle
  | Save_in_flight
  | Save_succeeded of Wire_config.patch_response
  | Save_failed of string

type t = {
  active_tab : Nav.settings_tab;
  target : Wire_config.config_target;
  preferences : Wire_config.tui_preferences Observed.t;
  schema : Wire_config.config_schema Observed.t;
  field_meta : Wire_config.field_entity_meta String_map.t;
  search_query : string;
  dirty_fields : Wire_config.patch_op String_map.t;
  dirty_by_target :
    (Wire_config.config_target * Wire_config.patch_op String_map.t) list;
  discard_confirm_armed : bool;
  dry_run_preview : dry_run_state;
  dry_run_scroll_offset : int;
  save_state : save_state;
  last_snapshot_id : string option;
  new_keeper_name : string;
  focus_mode : focus_mode;
  settings_pane : settings_pane;
  selected_section_idx : int;
  tree_scroll_offset : int;
  collapsed_categories : String_set.t;
  models_catalog_expanded : bool;
  selected_field_index : int;
  scroll_offset : int;
  editing_field_key : string option;
  editing_buffer : string;
  editing_cursor : int;
  live_theme_fallback : string option;
  live_lang_fallback : Say.lang option;
}

let all_categories_ordered =
  [
    Wire_config.Cat_general_ui;
    Wire_config.Cat_providers_models;
    Wire_config.Cat_routing_failover;
    Wire_config.Cat_keepers_companies;
    Wire_config.Cat_sandbox_ssh;
    Wire_config.Cat_voice_integrations;
    Wire_config.Cat_board_memory_candle;
  ]

let default_collapsed_for_tab tab =
  let active_id =
    Wire_config.config_category_to_string
      (Wire_config.category_of_settings_tab tab)
  in
  List.fold_left
    (fun acc cat ->
      let cid = Wire_config.config_category_to_string cat in
      if String.equal cid active_id then acc else String_set.add cid acc)
    String_set.empty all_categories_ordered

let empty =
  {
    active_tab = Nav.Settings_general_ui;
    target = Wire_config.Target_runtime;
    preferences = Observed.unreported;
    schema = Observed.unreported;
    field_meta = String_map.empty;
    search_query = "";
    dirty_fields = String_map.empty;
    dirty_by_target = [];
    discard_confirm_armed = false;
    dry_run_preview = Dry_run_idle;
    dry_run_scroll_offset = 0;
    save_state = Save_idle;
    last_snapshot_id = None;
    new_keeper_name = "";
    focus_mode = Changed_and_active;
    settings_pane = Pane_inspector;
    selected_section_idx = 0;
    tree_scroll_offset = 0;
    collapsed_categories = default_collapsed_for_tab Nav.Settings_general_ui;
    models_catalog_expanded = false;
    selected_field_index = 0;
    scroll_offset = 0;
    editing_field_key = None;
    editing_buffer = "";
    editing_cursor = 0;
    live_theme_fallback = None;
    live_lang_fallback = None;
  }

let contains_ci = Store_scroll.contains_ci
let clamp_index = Store_scroll.clamp_index

let equal_config_target a b =
  match a, b with
  | Wire_config.Target_runtime, Wire_config.Target_runtime
  | Wire_config.Target_keeper_create, Wire_config.Target_keeper_create ->
      true
  | Wire_config.Target_keeper x, Wire_config.Target_keeper y -> String.equal x y
  | Wire_config.Target_runtime, (Wire_config.Target_keeper _ | Wire_config.Target_keeper_create)
  | Wire_config.Target_keeper _, (Wire_config.Target_runtime | Wire_config.Target_keeper_create)
  | Wire_config.Target_keeper_create, (Wire_config.Target_runtime | Wire_config.Target_keeper _) ->
      false

let equal_settings_pane a b =
  match (a, b) with
  | Pane_tree, Pane_tree | Pane_inspector, Pane_inspector -> true
  | Pane_tree, Pane_inspector | Pane_inspector, Pane_tree -> false

let equal_focus_mode a b =
  match (a, b) with
  | Changed_and_active, Changed_and_active
  | All_incl_defaults, All_incl_defaults ->
      true
  | Changed_and_active, All_incl_defaults
  | All_incl_defaults, Changed_and_active ->
      false

let is_two_pane_width ~cols = cols >= 74

let equal_config_category a b =
  String.equal
    (Wire_config.config_category_to_string a)
    (Wire_config.config_category_to_string b)

let strip_toml_quotes s =
  let t = String.trim s in
  let len = String.length t in
  if
    len >= 2
    && ((t.[0] = '"' && t.[len - 1] = '"') || (t.[0] = '\'' && t.[len - 1] = '\''))
  then String.sub t 1 (len - 2)
  else t

let split_table_segments table = Wire_config.split_dotted_segments table

let title_case_segment s =
  String.split_on_char '_' s
  |> List.concat_map (String.split_on_char '-')
  |> List.filter (fun w -> not (String.equal w ""))
  |> List.map String.capitalize_ascii
  |> String.concat " "

let field_label ~lang (f : Wire_config.schema_field) =
  match f.full_key with
  | "tui.theme" -> Say.resolve lang (Say.make ~ko:"테마 프리셋" ~en:"Theme Preset")
  | "tui.language" -> Say.resolve lang (Say.make ~ko:"UI 언어" ~en:"UI Language")
  | "tui.board_sort" ->
      Say.resolve lang (Say.make ~ko:"보드 기본 정렬" ~en:"Default Board Sort")
  | "tui.candle" -> Say.resolve lang (Say.make ~ko:"캔들 스타일" ~en:"Candle Style")
  | "tui.hints_visible" ->
      Say.resolve lang (Say.make ~ko:"하단 단축키 힌트" ~en:"Footer Key Hints")
  | "tui.reduce_motion" ->
      Say.resolve lang (Say.make ~ko:"모션 줄이기" ~en:"Reduce Motion")
  | "tui.opening" ->
      Say.resolve lang (Say.make ~ko:"시작 화면" ~en:"Startup View")
  | "tui.help_hint_shown" ->
      Say.resolve lang (Say.make ~ko:"도움말 힌트 표시 완료" ~en:"Help Hint Shown")
  | "tui.audio_input_device" ->
      Say.resolve lang (Say.make ~ko:"음성 입력 장치" ~en:"Audio Input Device")
  | _ -> Wire_config.field_leaf_label ~lang f

let valid_board_sort_values =
  List.map Wire_knowledge.board_sort_to_string Wire_knowledge.all_board_sorts

let valid_candle_values = [ "painted"; "dotted" ]

let valid_opening_values = [ "overview"; "last"; "keeper" ]

let canonical_theme_name_opt (s : string) =
  let trimmed = String.trim s in
  if String.equal trimmed "" then None
  else
    match Theme.preset_of_name trimmed with
    | Some p -> Some (Theme.preset_name p)
    | None -> None

let tui_friendly_description ~(full_key : string) ~(default : string)
    (existing : string option) =
  let placeholder = "Declared runtime.toml key " ^ full_key in
  match existing with
  | None -> Some default
  | Some d ->
      let trimmed = String.trim d in
      if String.equal trimmed "" || String.equal trimmed placeholder then
        Some default
      else existing

let normalize_enum_field_value ~allowed (v : Wire_config.field_value) :
    Wire_config.field_value =
  match v with
  | Wire_config.Val_string s ->
      let norm = String.lowercase_ascii (String.trim s) in
      if List.exists (String.equal norm) allowed then Wire_config.Val_string norm
      else v
  | Wire_config.Val_bool _
  | Wire_config.Val_int _
  | Wire_config.Val_float _
  | Wire_config.Val_string_list _
  | Wire_config.Val_structured _
  | Wire_config.Val_secret _
  | Wire_config.Val_null ->
      v

let normalize_tui_schema_field ~(prefs : Wire_config.tui_preferences option)
    (f : Wire_config.schema_field) : Wire_config.schema_field =
  match f.full_key with
  | "tui.theme" ->
      let canonical_val = function
        | Wire_config.Val_string s -> (
            match canonical_theme_name_opt s with
            | Some name -> Wire_config.Val_string name
            | None -> Wire_config.Val_string s)
        | ( Wire_config.Val_bool _
          | Wire_config.Val_int _
          | Wire_config.Val_float _
          | Wire_config.Val_string_list _
          | Wire_config.Val_structured _
          | Wire_config.Val_secret _
          | Wire_config.Val_null ) as v ->
            v
      in
      let value =
        match Option.bind prefs (fun p -> Option.bind p.theme canonical_theme_name_opt) with
        | Some name -> Wire_config.Val_string name
        | None -> canonical_val f.value
      in
      {
        f with
        kind =
          Wire_config.Field_enum (List.map Theme.preset_name Theme.all_presets);
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"WCAG >= 4.5:1 Oklab 4-surface contrast theme preset"
            f.description;
        value;
      }
  | "tui.language" ->
      let value =
        match Option.bind prefs (fun p -> p.language) with
        | Some l -> Wire_config.Val_string (Say.lang_code l)
        | None -> f.value
      in
      {
        f with
        kind = Wire_config.Field_enum [ "ko"; "en" ];
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Atomic KO / EN switch across all screens" f.description;
        value;
      }
  | "tui.board_sort" ->
      let value =
        match Option.bind prefs (fun p -> p.board_sort) with
        | Some s -> (
            match Wire_knowledge.board_sort_of_string s with
            | Some sort ->
                Wire_config.Val_string (Wire_knowledge.board_sort_to_string sort)
            | None -> f.value)
        | None -> f.value
      in
      {
        f with
        kind = Wire_config.Field_enum valid_board_sort_values;
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:
              "Default Board feed sort order (recent, hot, trending, updated, \
               discussed)"
            f.description;
        value;
      }
  | "tui.candle" ->
      let value =
        normalize_enum_field_value ~allowed:valid_candle_values f.value
      in
      {
        f with
        kind = Wire_config.Field_enum valid_candle_values;
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Candle illustration style (painted or dotted)"
            f.description;
        value;
      }
  | "tui.opening" ->
      let value =
        normalize_enum_field_value ~allowed:valid_opening_values f.value
      in
      {
        f with
        kind = Wire_config.Field_enum valid_opening_values;
        reload_scope = Wire_config.Restart_required;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:
              "Initial screen opened on launch (overview, last, or keeper; \
               takes effect on next TUI start)"
            f.description;
        value;
      }
  | "tui.hints_visible" ->
      {
        f with
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Show quiet keycap hints in the bottom chrome bar"
            f.description;
      }
  | "tui.reduce_motion" ->
      {
        f with
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Reduce spinner and animation frame cadence" f.description;
      }
  | "tui.help_hint_shown" ->
      {
        f with
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Whether the initial help key hint has been retired"
            f.description;
      }
  | "tui.audio_input_device" ->
      {
        f with
        reload_scope = Wire_config.Hot_reload;
        description =
          tui_friendly_description ~full_key:f.full_key
            ~default:"Audio input device used for Voice PTT recording"
            f.description;
      }
  | _ -> f

let map_schema_fields fn (schema : Wire_config.config_schema) :
    Wire_config.config_schema =
  {
    schema with
    sections =
      List.map
        (fun (s : Wire_config.schema_section) ->
          { s with fields = List.map fn s.fields })
        schema.sections;
  }

let normalize_config_schema ~prefs schema =
  map_schema_fields (normalize_tui_schema_field ~prefs) schema

let update_schema_field_value ~full_key ~value t =
  match t.schema with
  | Observed.Value v ->
      let updated_data =
        map_schema_fields
          (fun (f : Wire_config.schema_field) ->
            if String.equal f.full_key full_key then { f with value } else f)
          v.data
      in
      { t with schema = Observed.map (fun _ -> updated_data) t.schema }
  | Observed.Loading _ | Observed.Absent | Observed.Unreported
  | Observed.Failed _ ->
      t

let field_sub_group t (f : Wire_config.schema_field) =
  match String_map.find_opt f.full_key t.field_meta with
  | Some { entity = Wire_config.Entity_binding { model; _ }; _ } ->
      Some ("binding:" ^ model)
  | Some
      { entity =
          ( Wire_config.Entity_provider _ | Wire_config.Entity_model _
          | Wire_config.Entity_lane _ | Wire_config.Entity_exact_lane _
          | Wire_config.Entity_addon_lane _ | Wire_config.Entity_ssh_pool _
          | Wire_config.Entity_section _ )
      ; sub_group
      ; _
      } ->
      sub_group
  | None -> Wire_config.field_sub_group f

let prov_rank = function
  | Wire_config.Prov_default -> 0
  | Wire_config.Prov_global -> 1
  | Wire_config.Prov_project -> 2
  | Wire_config.Prov_keeper -> 3
  | Wire_config.Prov_env_override -> 4

let dominant_provenance fields =
  List.fold_left
    (fun best (f : Wire_config.schema_field) ->
      if prov_rank f.provenance > prov_rank best then f.provenance else best)
    Wire_config.Prov_default fields

let dominant_reload_scope fields =
  List.fold_left
    (fun best (f : Wire_config.schema_field) -> Shared_types.Config_reload_scope.combine best f.reload_scope)
    Wire_config.Hot_reload fields

let field_matches_query ?lang ~q (f : Wire_config.schema_field) =
  contains_ci ~needle:q f.full_key
  || contains_ci ~needle:q f.label
  || contains_ci ~needle:q (field_label ~lang:Say.Lang_ko f)
  || contains_ci ~needle:q (field_label ~lang:Say.Lang_en f)
  || (match lang with
     | Some l -> contains_ci ~needle:q (field_label ~lang:l f)
     | None -> false)
  ||
  match f.description with
  | Some d -> contains_ci ~needle:q d
  | None -> false

let is_changed_field t (f : Wire_config.schema_field) =
  String_map.mem f.full_key t.dirty_fields
  || Wire_config.equal_value_state f.value_state
       Wire_config.Written_unlike_shipped
  ||
  match f.provenance with
  | Wire_config.Prov_env_override -> true
  | Wire_config.Prov_default | Wire_config.Prov_global
  | Wire_config.Prov_project | Wire_config.Prov_keeper ->
      false

let is_model_capability_field t (f : Wire_config.schema_field) =
  let is_model =
    match String_map.find_opt f.full_key t.field_meta with
    | Some { entity = Wire_config.Entity_model _; _ } -> true
    | Some
        {
          entity =
            ( Wire_config.Entity_provider _ | Wire_config.Entity_binding _
            | Wire_config.Entity_lane _ | Wire_config.Entity_exact_lane _
            | Wire_config.Entity_addon_lane _ | Wire_config.Entity_ssh_pool _
            | Wire_config.Entity_section _ );
          _;
        } ->
        false
    | None -> (
        match split_table_segments f.table with
        | "models" :: mid :: _ when not (String.equal mid "") -> true
        | _ -> false)
  in
  is_model
  &&
  match field_sub_group t f with
  | Some sg -> String.equal sg "capabilities"
  | None -> false

let is_field_visible_in_focus t ~category (f : Wire_config.schema_field) =
  let has_search = not (String.equal (String.trim t.search_query) "") in
  if has_search then true
  else
    match t.focus_mode with
    | All_incl_defaults -> true
    | Changed_and_active -> (
        if is_changed_field t f then true
        else
          match t.target with
          | Wire_config.Target_keeper _ -> (
              match f.value_state with
              | Wire_config.Written_unshipped
              | Wire_config.Written_unlike_shipped ->
                  true
              | Wire_config.Optional_unset | Wire_config.Inherited
              | Wire_config.Written_as_shipped -> (
                  match f.provenance with
                  | Wire_config.Prov_keeper -> true
                  | Wire_config.Prov_default | Wire_config.Prov_global
                  | Wire_config.Prov_project | Wire_config.Prov_env_override ->
                      false))
          | Wire_config.Target_keeper_create -> (
              match f.value_state with
              | Wire_config.Optional_unset -> false
              | Wire_config.Inherited | Wire_config.Written_as_shipped
              | Wire_config.Written_unlike_shipped
              | Wire_config.Written_unshipped ->
                  true)
          | Wire_config.Target_runtime -> (
              match f.value_state with
              | Wire_config.Optional_unset | Wire_config.Inherited
              | Wire_config.Written_as_shipped ->
                  false
              | Wire_config.Written_unlike_shipped -> true
              | Wire_config.Written_unshipped ->
                  not
                    (equal_config_category category
                       Wire_config.Cat_providers_models
                    && is_model_capability_field t f)))

let field_focus_rank ~dirty_fields (f : Wire_config.schema_field) =
  if String_map.mem f.full_key dirty_fields then 0
  else
    match f.value_state with
    | Wire_config.Written_unlike_shipped -> 1
    | Wire_config.Optional_unset | Wire_config.Inherited
    | Wire_config.Written_as_shipped | Wire_config.Written_unshipped -> (
        match f.provenance with
        | Wire_config.Prov_env_override -> 2
        | Wire_config.Prov_keeper -> 3
        | Wire_config.Prov_default | Wire_config.Prov_global
        | Wire_config.Prov_project -> (
            match f.value_state with
            | Wire_config.Written_unshipped -> 3
            | Wire_config.Written_as_shipped -> 4
            | Wire_config.Inherited -> 5
            | Wire_config.Optional_unset -> 6
            | Wire_config.Written_unlike_shipped -> 1))

let sort_fields_by_priority t fields =
  List.stable_sort
    (fun a b ->
      Int.compare
        (field_focus_rank ~dirty_fields:t.dirty_fields a)
        (field_focus_rank ~dirty_fields:t.dirty_fields b))
    fields

let focus_counts t =
  match Observed.to_option t.schema with
  | None ->
      { visible_count = 0; total_count = 0; hidden_count = 0; changed_count = 0 }
  | Some schema ->
      if not (equal_config_target schema.target t.target) then
        {
          visible_count = 0;
          total_count = 0;
          hidden_count = 0;
          changed_count = 0;
        }
      else
        let t_no_search = { t with search_query = "" } in
        let total_count, visible_count, changed_count =
          List.fold_left
            (fun acc (s : Wire_config.schema_section) ->
              List.fold_left
                (fun (tot, vis, chg) (f : Wire_config.schema_field) ->
                  let vis' =
                    if
                      is_field_visible_in_focus t_no_search ~category:s.category
                        f
                    then vis + 1
                    else vis
                  in
                  let chg' = if is_changed_field t f then chg + 1 else chg in
                  (tot + 1, vis', chg'))
                acc s.fields)
            (0, 0, 0) schema.sections
        in
        {
          visible_count;
          total_count;
          hidden_count = Int.max 0 (total_count - visible_count);
          changed_count;
        }

let tree_sections t =
  match Observed.to_option t.schema with
  | None -> []
  | Some schema ->
      let q = String.trim t.search_query in
      let all_fields_with_cat =
        List.concat_map
          (fun (s : Wire_config.schema_section) ->
            List.map (fun f -> (s.category, f)) s.fields)
          schema.sections
      in
      let known_provider_ids : (string, unit) Hashtbl.t = Hashtbl.create 32 in
      let provider_titles : (string, string) Hashtbl.t = Hashtbl.create 32 in
      List.iter
        (fun (_, (f : Wire_config.schema_field)) ->
          match split_table_segments f.table with
          | "providers" :: pid :: rest when not (String.equal pid "") ->
              Hashtbl.replace known_provider_ids pid ();
              let leaf = String.lowercase_ascii (strip_toml_quotes f.key) in
              if
                rest = []
                && (String.equal leaf "display-name"
                   || String.equal leaf "display_name")
              then (
                match f.value with
                | Wire_config.Val_string s
                  when not (String.equal (String.trim s) "") ->
                    Hashtbl.replace provider_titles pid (String.trim s)
                | Wire_config.Val_string _
                | Wire_config.Val_bool _
                | Wire_config.Val_int _
                | Wire_config.Val_float _
                | Wire_config.Val_string_list _
                | Wire_config.Val_structured _
                | Wire_config.Val_secret _
                | Wire_config.Val_null ->
                    ())
          | _ -> ())
        all_fields_with_cat;
      let is_hex8_token s =
        String.length s = 8
        &&
        let rec loop i =
          if i >= 8 then true
          else
            match s.[i] with
            | '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> loop (i + 1)
            | _ -> false
        in
        loop 0
      in
      let is_raw_or_titlecased_hex_slug ~pid disp =
        let d = String.trim disp in
        if String.equal d "" || String.equal d pid then true
        else
          let tokens_of s =
            String.lowercase_ascii s
            |> String.split_on_char '_'
            |> List.concat_map (String.split_on_char '-')
            |> List.concat_map (String.split_on_char ' ')
            |> List.filter (fun w -> not (String.equal w ""))
          in
          match List.rev (tokens_of pid) with
          | last :: _ when is_hex8_token last ->
              List.equal String.equal (tokens_of d) (tokens_of pid)
          | _ -> false
      in
      let usable_display_name ~pid raw =
        let trimmed = String.trim raw in
        if String.equal trimmed "" || is_raw_or_titlecased_hex_slug ~pid trimmed
        then None
        else Some trimmed
      in
      let provider_title ?explicit pid =
        let display_name =
          match Option.bind explicit (usable_display_name ~pid) with
          | Some _ as d -> d
          | None ->
              Option.bind
                (Hashtbl.find_opt provider_titles pid)
                (usable_display_name ~pid)
        in
        Wire_runtime.human_provider_id_label ?display_name pid
      in
      let classify_field cat (f : Wire_config.schema_field) =
        let from_meta =
          match String_map.find_opt f.full_key t.field_meta with
          | Some { entity; entity_title; _ } -> (
              let key = Wire_config.entity_group_key entity in
              match entity with
              | Wire_config.Entity_provider pid
              | Wire_config.Entity_binding { provider = pid; _ } ->
                  Some
                    ( key
                    , Wire_config.Cat_providers_models
                    , provider_title ~explicit:entity_title pid
                    , "providers." ^ pid
                    , false )
              | Wire_config.Entity_model mid ->
                  Some
                    ( key
                    , Wire_config.Cat_providers_models
                    , entity_title
                    , "models." ^ mid
                    , true )
              | Wire_config.Entity_lane _ | Wire_config.Entity_exact_lane _
              | Wire_config.Entity_addon_lane _ | Wire_config.Entity_ssh_pool _
              | Wire_config.Entity_section _ ->
                  let subtitle =
                    if String.equal (String.trim f.table) "" then key
                    else f.table
                  in
                  Some (key, cat, entity_title, subtitle, false))
          | None -> None
        in
        match from_meta with
        | Some res -> res
        | None -> (
        match split_table_segments f.table with
        | "providers" :: pid :: _ when not (String.equal pid "") ->
            ( "provider:" ^ pid
            , Wire_config.Cat_providers_models
            , provider_title pid
            , "providers." ^ pid
            , false )
        | pid :: _ when Hashtbl.mem known_provider_ids pid ->
            ( "provider:" ^ pid
            , Wire_config.Cat_providers_models
            , provider_title pid
            , "providers." ^ pid
            , false )
        | "models" :: mid :: _ when not (String.equal mid "") ->
            ( "model:" ^ mid
            , Wire_config.Cat_providers_models
            , mid
            , "models." ^ mid
            , true )
        | "runtime" :: "lanes" :: lid :: _ when not (String.equal lid "") ->
            ( "lane:" ^ lid
            , Wire_config.Cat_routing_failover
            , lid
            , "runtime.lanes." ^ lid
            , false )
        | "runtime" :: "exact_output_lanes" :: lid :: _
          when not (String.equal lid "") ->
            ( "exact_lane:" ^ lid
            , Wire_config.Cat_routing_failover
            , "Exact · " ^ lid
            , "runtime.exact_output_lanes." ^ lid
            , false )
        | "runtime" :: "addon_exact_lanes" :: lid :: _
          when not (String.equal lid "") ->
            ( "addon_lane:" ^ lid
            , Wire_config.Cat_routing_failover
            , "Addon · " ^ lid
            , "runtime.addon_exact_lanes." ^ lid
            , false )
        | "runtime" :: "assignments" :: _ ->
            ( "runtime:assignments"
            , Wire_config.Cat_routing_failover
            , "Keeper Assignments"
            , "runtime.assignments"
            , false )
        | "runtime" :: _ ->
            ( "runtime:default"
            , Wire_config.Cat_routing_failover
            , "Default Routing"
            , "runtime"
            , false )
        | "fusion" :: _ ->
            ("fusion", Wire_config.Cat_routing_failover, "Fusion", "fusion", false)
        | "exec" :: "ssh" :: ("pools" | "endpoints") :: pool :: _
          when not (String.equal pool "") ->
            ( "ssh_pool:" ^ pool
            , Wire_config.Cat_sandbox_ssh
            , "SSH · " ^ pool
            , "exec.ssh.pools." ^ pool
            , false )
        | "exec" :: "ssh" :: _ ->
            ("ssh:global", Wire_config.Cat_sandbox_ssh, "SSH Global", "exec.ssh", false)
        | "sandbox" :: _ ->
            ("sandbox", Wire_config.Cat_sandbox_ssh, "Sandbox", "sandbox", false)
        | "voice" :: _ ->
            ("voice", Wire_config.Cat_voice_integrations, "Voice TTS/STT", "voice", false)
        | "slack" :: _ ->
            ("slack", Wire_config.Cat_voice_integrations, "Slack", "slack", false)
        | "discord" :: _ ->
            ("discord", Wire_config.Cat_voice_integrations, "Discord", "discord", false)
        | "browser" :: _ ->
            ("browser", Wire_config.Cat_voice_integrations, "Browser", "browser", false)
        | "candle" :: _ ->
            ("candle", Wire_config.Cat_board_memory_candle, "Candle", "candle", false)
        | "board" :: _ ->
            ("board", Wire_config.Cat_board_memory_candle, "Board", "board", false)
        | "typesafeai" :: _ ->
            ("typesafeai", Wire_config.Cat_board_memory_candle, "TypeSafeAI", "typesafeai", false)
        | "web_search" :: _ ->
            ("web_search", Wire_config.Cat_board_memory_candle, "Web Search", "web_search", false)
        | "skills" :: _ ->
            ("skills", Wire_config.Cat_board_memory_candle, "Skills", "skills", false)
        | "repositories" :: _ ->
            ("repositories", Wire_config.Cat_board_memory_candle, "Repositories", "repositories", false)
        | "tui" :: _ ->
            ("tui", Wire_config.Cat_general_ui, "TUI & Display", "tui", false)
        | "turn" :: _ ->
            ("turn", Wire_config.Cat_keepers_companies, "Keeper Turns", "turn", false)
        | "wire_capture" :: _ ->
            ("wire_capture", Wire_config.Cat_general_ui, "Wire Capture", "wire_capture", false)
        | "keeper" :: _ ->
            let cat_str = Wire_config.config_category_to_string cat in
            ( "keeper:" ^ cat_str
            , cat
            , "Keeper (" ^ title_case_segment cat_str ^ ")"
            , "keeper"
            , false )
        | top :: _ ->
            let cat_str = Wire_config.config_category_to_string cat in
            if not (String.equal top "") then
              let title =
                if equal_config_category cat Wire_config.Cat_providers_models
                then provider_title top
                else title_case_segment top
              in
              ( cat_str ^ ":" ^ top
              , cat
              , title
              , top
              , false )
            else
              ( cat_str ^ ":general"
              , cat
              , title_case_segment cat_str
              , cat_str
              , false )
        | [] ->
            let cat_str = Wire_config.config_category_to_string cat in
            ( cat_str ^ ":general"
            , cat
            , title_case_segment cat_str
            , cat_str
            , false ))
      in
      let order = ref [] in
      let groups :
          ( string
          , Wire_config.config_category * string * string * bool * Wire_config.schema_field list )
          Hashtbl.t =
        Hashtbl.create 64
      in
      List.iter
        (fun (cat, f) ->
          let sid, eff_cat, title, subtitle, is_cat = classify_field cat f in
          let matches =
            if String.equal q "" then
              is_field_visible_in_focus t ~category:eff_cat f
            else
              contains_ci ~needle:q title
              || contains_ci ~needle:q subtitle
              || field_matches_query ~q f
          in
          if matches then
            match Hashtbl.find_opt groups sid with
            | Some (c, ttl, sub, isc, rev_fs) ->
                Hashtbl.replace groups sid (c, ttl, sub, isc, f :: rev_fs)
            | None ->
                order := sid :: !order;
                Hashtbl.replace groups sid (eff_cat, title, subtitle, is_cat, [ f ]))
        all_fields_with_cat;
      List.rev !order
      |> List.filter_map (fun sid ->
             match Hashtbl.find_opt groups sid with
             | None -> None
             | Some (category, title, subtitle, is_catalog_group, rev_fields) ->
                 let fields = sort_fields_by_priority t (List.rev rev_fields) in
                 let changed_count =
                   List.fold_left
                     (fun n (f : Wire_config.schema_field) ->
                       if is_changed_field t f then n + 1 else n)
                     0 fields
                 in
                 let dirty_count =
                   List.fold_left
                     (fun n (f : Wire_config.schema_field) ->
                       if String_map.mem f.full_key t.dirty_fields then n + 1
                       else n)
                     0 fields
                 in
                 Some
                   {
                     section_id = sid;
                     category;
                     tab = Wire_config.settings_tab_of_category category;
                     title;
                     subtitle;
                     is_catalog_group;
                     badge_count = List.length fields;
                     changed_count;
                     dirty_count;
                     provenance = dominant_provenance fields;
                     reload_scope = dominant_reload_scope fields;
                     fields;
                   })

let visible_tree_rows t =
  let sections = tree_sections t in
  let has_search = not (String.equal (String.trim t.search_query) "") in
  let has_loaded_schema = Option.is_some (Observed.to_option t.schema) in
  let is_focused_mode = equal_focus_mode t.focus_mode Changed_and_active in
  List.concat_map
    (fun cat ->
      let cat_sections =
        List.filter
          (fun (s : settings_tree_section) -> equal_config_category s.category cat)
          sections
      in
      if
        cat_sections = []
        && (has_search || (is_focused_mode && has_loaded_schema))
      then []
      else
        let cid = Wire_config.config_category_to_string cat in
        let collapsed =
          (not has_search) && String_set.mem cid t.collapsed_categories
        in
        let field_count =
          List.fold_left (fun n s -> n + s.badge_count) 0 cat_sections
        in
        let changed_count =
          List.fold_left (fun n s -> n + s.changed_count) 0 cat_sections
        in
        let dirty_count =
          List.fold_left (fun n s -> n + s.dirty_count) 0 cat_sections
        in
        let header =
          Tree_category
            {
              category = cat;
              tab = Wire_config.settings_tab_of_category cat;
              collapsed;
              section_count = List.length cat_sections;
              field_count;
              changed_count;
              dirty_count;
            }
        in
        if collapsed then [ header ]
        else
          let regular, catalog =
            List.partition (fun s -> not s.is_catalog_group) cat_sections
          in
          let regular_rows = List.map (fun s -> Tree_section s) regular in
          let catalog_rows =
            match catalog with
            | [] -> []
            | models ->
                let expanded = has_search || t.models_catalog_expanded in
                let cat_dirty =
                  List.fold_left (fun n s -> n + s.dirty_count) 0 models
                in
                let toggle =
                  Tree_models_catalog_toggle
                    {
                      expanded;
                      model_count = List.length models;
                      dirty_count = cat_dirty;
                    }
                in
                if expanded then
                  toggle :: List.map (fun s -> Tree_section s) models
                else [ toggle ]
          in
          header :: (regular_rows @ catalog_rows))
    all_categories_ordered

let selected_tree_row t =
  let rows = visible_tree_rows t in
  List.nth_opt rows (clamp_index (List.length rows) t.selected_section_idx)

let first_section_index_for_tab tab t =
  let rows = visible_tree_rows t in
  let target_cat = Wire_config.category_of_settings_tab tab in
  let rec find i = function
    | [] -> None
    | Tree_section s :: _ when equal_config_category s.category target_cat ->
        Some i
    | (Tree_section _ | Tree_category _ | Tree_models_catalog_toggle _) :: rest ->
        find (i + 1) rest
  in
  match find 0 rows with
  | Some idx -> idx
  | None ->
      let rec find_cat i = function
        | [] -> 0
        | Tree_category { category; _ } :: _
          when equal_config_category category target_cat ->
            i
        | (Tree_category _ | Tree_section _ | Tree_models_catalog_toggle _)
          :: rest ->
            find_cat (i + 1) rest
      in
      find_cat 0 rows

let selected_section t =
  let rows = visible_tree_rows t in
  match List.nth_opt rows (clamp_index (List.length rows) t.selected_section_idx) with
  | Some (Tree_section s) -> Some s
  | Some (Tree_category { category; _ }) ->
      List.find_opt
        (fun (s : settings_tree_section) -> equal_config_category s.category category)
        (tree_sections t)
  | Some (Tree_models_catalog_toggle _) ->
      List.find_opt (fun (s : settings_tree_section) -> s.is_catalog_group)
        (tree_sections t)
  | None ->
      let active_cat = Wire_config.category_of_settings_tab t.active_tab in
      let secs = tree_sections t in
      (match
         List.find_opt
           (fun (s : settings_tree_section) ->
             equal_config_category s.category active_cat)
           secs
       with
      | Some _ as hit -> hit
      | None -> List.nth_opt secs 0)

let selected_section_fields t =
  match selected_section t with Some s -> s.fields | None -> []

let set_tab active_tab t =
  let active_cid =
    Wire_config.config_category_to_string
      (Wire_config.category_of_settings_tab active_tab)
  in
  let collapsed_categories =
    String_set.remove active_cid (default_collapsed_for_tab active_tab)
  in
  let next =
    {
      t with
      active_tab;
      collapsed_categories;
      selected_field_index = 0;
      scroll_offset = 0;
      editing_field_key = None;
      editing_buffer = "";
    }
  in
  let selected_section_idx = first_section_index_for_tab active_tab next in
  { next with selected_section_idx; tree_scroll_offset = 0 }

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_settings_tab t.active_tab
    | Keymap.Prev -> Nav.prev_settings_tab t.active_tab
  in
  set_tab next_tab t

let set_target target t =
  if equal_config_target target t.target then t
  else
    (* Preserve staged edits per target so switching away and back never
       silently discards unsaved patches. *)
    let without_old =
      List.filter (fun (tg, _) -> not (equal_config_target tg t.target))
        t.dirty_by_target
    in
    let dirty_by_target =
      if String_map.is_empty t.dirty_fields then without_old
      else (t.target, t.dirty_fields) :: without_old
    in
    let restored_dirty =
      match
        List.find_opt
          (fun (tg, _) -> equal_config_target tg target)
          dirty_by_target
      with
      | Some (_, m) -> m
      | None -> String_map.empty
    in
    {
      t with
      target;
      schema = Observed.unreported;
      field_meta = String_map.empty;
      dirty_fields = restored_dirty;
      dirty_by_target;
      discard_confirm_armed = false;
      dry_run_preview = Dry_run_idle;
      dry_run_scroll_offset = 0;
      save_state = Save_idle;
      selected_section_idx = 0;
      tree_scroll_offset = 0;
      selected_field_index = 0;
      scroll_offset = 0;
      editing_field_key = None;
      editing_buffer = "";
      editing_cursor = 0;
    }

let set_new_keeper_name new_keeper_name t = { t with new_keeper_name }

let set_search_query search_query t =
  let next =
    {
      t with
      search_query;
      selected_section_idx = 0;
      tree_scroll_offset = 0;
      selected_field_index = 0;
      scroll_offset = 0;
    }
  in
  let rows = visible_tree_rows next in
  let first_sec =
    let rec find i = function
      | [] -> 0
      | Tree_section _ :: _ -> i
      | (Tree_category _ | Tree_models_catalog_toggle _) :: rest ->
          find (i + 1) rest
    in
    find 0 rows
  in
  { next with selected_section_idx = first_sec }

let set_pane settings_pane t = { t with settings_pane }

let adjust_scroll = Store_scroll.adjust_scroll

let move_tree_selection ?viewport_rows ~delta t =
  let rows = visible_tree_rows t in
  let len = List.length rows in
  let selected_section_idx = clamp_index len (t.selected_section_idx + delta) in
  let section_changed = not (Int.equal selected_section_idx t.selected_section_idx) in
  let tree_scroll_offset =
    adjust_scroll ?viewport_rows ~scroll:t.tree_scroll_offset
      selected_section_idx
  in
  let active_tab =
    match List.nth_opt rows selected_section_idx with
    | Some (Tree_category { tab; _ }) -> tab
    | Some (Tree_section s) -> s.tab
    | Some (Tree_models_catalog_toggle _) -> Nav.Settings_providers_models
    | None -> t.active_tab
  in
  {
    t with
    active_tab;
    selected_section_idx;
    tree_scroll_offset;
    selected_field_index =
      (if section_changed then 0 else t.selected_field_index);
    scroll_offset = (if section_changed then 0 else t.scroll_offset);
  }

let apply_preferences ~observed_at preferences t =
  let schema =
    match t.schema with
    | Observed.Value v ->
        let updated =
          map_schema_fields
            (fun (f : Wire_config.schema_field) ->
              if String_map.mem f.full_key t.dirty_fields then f
              else normalize_tui_schema_field ~prefs:(Some preferences) f)
            v.data
        in
        Observed.map (fun _ -> updated) t.schema
    | Observed.Loading _ | Observed.Absent | Observed.Unreported
    | Observed.Failed _ ->
        t.schema
  in
  {
    t with
    preferences =
      Observed.settle (Observed.answer ~observed_at preferences) t.preferences;
    schema;
  }

let sync_live_tui_values ?theme_preset ?lang ?board_sort t =
  let theme_str = Option.map Theme.preset_name theme_preset in
  let lang_str = Option.map Say.lang_code lang in
  let board_sort_str =
    Option.bind board_sort (fun s ->
        Option.map Wire_knowledge.board_sort_to_string
          (Wire_knowledge.board_sort_of_string s))
  in
  let t1 =
    match theme_str with
    | Some v when not (String_map.mem "tui.theme" t.dirty_fields) ->
        update_schema_field_value ~full_key:"tui.theme"
          ~value:(Wire_config.Val_string v) t
    | Some _ | None -> t
  in
  let t2 =
    match lang_str with
    | Some v when not (String_map.mem "tui.language" t1.dirty_fields) ->
        update_schema_field_value ~full_key:"tui.language"
          ~value:(Wire_config.Val_string v) t1
    | Some _ | None -> t1
  in
  let t3 =
    match board_sort_str with
    | Some v when not (String_map.mem "tui.board_sort" t2.dirty_fields) ->
        update_schema_field_value ~full_key:"tui.board_sort"
          ~value:(Wire_config.Val_string v) t2
    | Some _ | None -> t2
  in
  let preferences =
    match t3.preferences with
    | Observed.Value v ->
        let p = v.data in
        let p =
          match theme_str with
          | Some s when not (String_map.mem "tui.theme" t3.dirty_fields) ->
              { p with theme = Some s }
          | Some _ | None -> p
        in
        let p =
          match lang with
          | Some l when not (String_map.mem "tui.language" t3.dirty_fields) ->
              { p with language = Some l }
          | Some _ | None -> p
        in
        let p =
          match board_sort_str with
          | Some s when not (String_map.mem "tui.board_sort" t3.dirty_fields) ->
              { p with board_sort = Some s }
          | Some _ | None -> p
        in
        Observed.map (fun _ -> p) t3.preferences
    | Observed.Loading _ | Observed.Absent | Observed.Unreported
    | Observed.Failed _ ->
        t3.preferences
  in
  let live_theme_fallback =
    match theme_str with
    | Some _ as s when not (String_map.mem "tui.theme" t3.dirty_fields) -> s
    | Some _ | None -> t3.live_theme_fallback
  in
  let live_lang_fallback =
    match lang with
    | Some _ as l when not (String_map.mem "tui.language" t3.dirty_fields) -> l
    | Some _ | None -> t3.live_lang_fallback
  in
  { t3 with preferences; live_theme_fallback; live_lang_fallback }

let field_meta_map_of_list pairs =
  List.fold_left
    (fun acc (k, v) -> String_map.add k v acc)
    String_map.empty pairs

let preserve_selection_after_schema_update ~prev_sec_id ~prev_field_key next =
  let rows = visible_tree_rows next in
  let sec_idx =
    match prev_sec_id with
    | Some sid -> (
        let rec find i = function
          | [] -> None
          | Tree_section s :: _ when String.equal s.section_id sid -> Some i
          | (Tree_section _ | Tree_category _ | Tree_models_catalog_toggle _) :: rest ->
              find (i + 1) rest
        in
        match find 0 rows with
        | Some i -> i
        | None -> first_section_index_for_tab next.active_tab next)
    | None -> first_section_index_for_tab next.active_tab next
  in
  let next1 = { next with selected_section_idx = sec_idx } in
  let fields =
    match selected_section next1 with
    | Some s -> s.fields
    | None -> []
  in
  let field_idx =
    match prev_field_key with
    | Some fk ->
        let rec find i = function
          | [] -> 0
          | (f : Wire_config.schema_field) :: _ when String.equal f.full_key fk ->
              i
          | _ :: rest -> find (i + 1) rest
        in
        find 0 fields
    | None -> 0
  in
  let tree_scroll_offset = Int.min next1.tree_scroll_offset sec_idx in
  let scroll_offset = Int.min next1.scroll_offset field_idx in
  {
    next1 with
    tree_scroll_offset;
    selected_field_index = field_idx;
    scroll_offset;
  }

let set_focus_mode focus_mode t =
  if equal_focus_mode focus_mode t.focus_mode then t
  else
    let prev_sec_id =
      Option.map (fun s -> s.section_id) (selected_section t)
    in
    let prev_field_key =
      match selected_section t with
      | Some s ->
          Option.map
            (fun (f : Wire_config.schema_field) -> f.full_key)
            (List.nth_opt s.fields
               (clamp_index (List.length s.fields) t.selected_field_index))
      | None -> None
    in
    preserve_selection_after_schema_update ~prev_sec_id ~prev_field_key
      { t with focus_mode }

let toggle_focus_mode t =
  let next_mode =
    match t.focus_mode with
    | Changed_and_active -> All_incl_defaults
    | All_incl_defaults -> Changed_and_active
  in
  set_focus_mode next_mode t

let apply_schema ?field_meta ~observed_at (schema : Wire_config.config_schema) t =
  if equal_config_target schema.target t.target then
    let prev_sec_id =
      Option.map (fun s -> s.section_id) (selected_section t)
    in
    let prev_field_key =
      match selected_section t with
      | Some s ->
          Option.map
            (fun (f : Wire_config.schema_field) -> f.full_key)
            (List.nth_opt s.fields
               (clamp_index (List.length s.fields) t.selected_field_index))
      | None -> None
    in
    let field_meta =
      match field_meta with
      | Some pairs -> field_meta_map_of_list pairs
      | None -> String_map.empty
    in
    let normalized_schema =
      normalize_config_schema ~prefs:(Observed.to_option t.preferences) schema
    in
    let next =
      {
        t with
        schema =
          Observed.settle (Observed.answer ~observed_at normalized_schema) t.schema;
        field_meta;
      }
    in
    preserve_selection_after_schema_update ~prev_sec_id ~prev_field_key next
  else t

let mark_dry_run_loading t =
  { t with dry_run_preview = Dry_run_loading; dry_run_scroll_offset = 0 }
let mark_save_in_flight t = { t with save_state = Save_in_flight }

let clear_in_flight t =
  let dry_run_preview =
    match t.dry_run_preview with
    | Dry_run_loading -> Dry_run_idle
    | Dry_run_idle | Dry_run_ready _ | Dry_run_failed _ -> t.dry_run_preview
  in
  let save_state =
    match t.save_state with
    | Save_in_flight -> Save_idle
    | Save_idle | Save_succeeded _ | Save_failed _ -> t.save_state
  in
  { t with dry_run_preview; save_state }

let apply_patch_response ?target ~dry_run (resp : Wire_config.patch_response) t =
  let req_target = Option.value target ~default:t.target in
  let matches_current = equal_config_target req_target t.target in
  if dry_run then
    if matches_current then
      { t with dry_run_preview = Dry_run_ready resp; dry_run_scroll_offset = 0 }
    else t
  else
    let last_snapshot_id =
      match resp.snapshot_id with
      | Some _ as sid -> sid
      | None -> t.last_snapshot_id
    in
    let dirty_by_target =
      List.filter (fun (tg, _) -> not (equal_config_target tg req_target))
        t.dirty_by_target
    in
    if matches_current then
      {
        t with
        dirty_fields = String_map.empty;
        dirty_by_target;
        discard_confirm_armed = false;
        dry_run_preview = Dry_run_idle;
        dry_run_scroll_offset = 0;
        save_state = Save_succeeded resp;
        last_snapshot_id;
        schema = Observed.invalidate t.schema;
      }
    else { t with dirty_by_target; last_snapshot_id }

let apply_patch_error ?target ~dry_run reason t =
  let req_target = Option.value target ~default:t.target in
  if not (equal_config_target req_target t.target) then t
  else if dry_run then
    { t with dry_run_preview = Dry_run_failed reason; dry_run_scroll_offset = 0 }
  else { t with save_state = Save_failed reason }

let visible_fields t =
  match Observed.to_option t.schema with
  | None -> []
  | Some schema ->
      let q = String.trim t.search_query in
      let active_cat = Wire_config.category_of_settings_tab t.active_tab in
      let sections =
        if String.equal q "" then
          List.filter
            (fun (s : Wire_config.schema_section) ->
              equal_config_category s.category active_cat)
            schema.sections
        else schema.sections
      in
      let fields =
        List.concat_map
          (fun (s : Wire_config.schema_section) ->
            List.filter
              (fun f ->
                is_field_visible_in_focus t ~category:s.category f
                && (String.equal q "" || field_matches_query ~q f))
              s.fields)
          sections
      in
      sort_fields_by_priority t fields

let keeper_visible_fields ?lang t =
  match Observed.to_option t.schema with
  | None -> []
  | Some schema ->
      if not (equal_config_target schema.target t.target) then []
      else
        let q = String.trim t.search_query in
        let fields =
          List.concat_map
            (fun (s : Wire_config.schema_section) ->
              List.filter
                (fun f ->
                  is_field_visible_in_focus t ~category:s.category f
                  && (String.equal q "" || field_matches_query ?lang ~q f))
                s.fields)
            schema.sections
        in
        sort_fields_by_priority t fields

let keeper_selected_field ?lang t =
  let fs = keeper_visible_fields ?lang t in
  List.nth_opt fs (clamp_index (List.length fs) t.selected_field_index)

let is_tui_pref_key = function
  | "tui.theme"
  | "tui.language"
  | "tui.board_sort"
  | "tui.hints_visible"
  | "tui.reduce_motion"
  | "tui.audio_input_device" ->
      true
  | _ -> false

let default_tui_preferences : Wire_config.tui_preferences =
  {
    theme = Some (Theme.preset_name Theme.Midnight);
    language = Some Say.Lang_ko;
    board_sort = None;
    reduce_motion = Some false;
    hints_visible = Some true;
    coalesce_queued_input = None;
    send_on_stop = None;
    audio_input_device = Some "default";
    pele_timeout_s = None;
  }

let general_ui_fallback_schema_fields t : Wire_config.schema_field list =
  let obs_prefs = Observed.to_option t.preferences in
  let prefs = Option.value obs_prefs ~default:default_tui_preferences in
  let theme_val =
    match
      Option.bind obs_prefs (fun p ->
          Option.bind p.theme canonical_theme_name_opt)
    with
    | Some name -> name
    | None -> (
        match Option.bind t.live_theme_fallback canonical_theme_name_opt with
        | Some name -> name
        | None -> Theme.preset_name Theme.Midnight)
  in
  let lang_val =
    let live_lang =
      match Option.bind obs_prefs (fun p -> p.language) with
      | Some _ as l -> l
      | None -> t.live_lang_fallback
    in
    match live_lang with
    | Some Say.Lang_en -> "en"
    | Some Say.Lang_ko | None -> "ko"
  in
  let hints_val = Option.value prefs.hints_visible ~default:true in
  let reduce_val = Option.value prefs.reduce_motion ~default:false in
  let audio_val = Option.value prefs.audio_input_device ~default:"default" in
  let mk ~key ~label ~desc ~kind ~value : Wire_config.schema_field =
    {
      table = "tui";
      key;
      full_key = "tui." ^ key;
      label;
      env = None;
      description = Some desc;
      kind;
      value;
      default_value = None;
      provenance = Wire_config.Prov_global;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  [
    mk ~key:"theme" ~label:"Theme Preset"
      ~desc:"WCAG >= 4.5:1 Oklab 4-surface contrast theme preset"
      ~kind:(Wire_config.Field_enum (List.map Theme.preset_name Theme.all_presets))
      ~value:(Wire_config.Val_string theme_val);
    mk ~key:"language" ~label:"UI Language"
      ~desc:"Atomic KO / EN switch across all screens"
      ~kind:(Wire_config.Field_enum [ "ko"; "en" ])
      ~value:(Wire_config.Val_string lang_val);
    mk ~key:"hints_visible" ~label:"Footer Key Hints"
      ~desc:"Show quiet keycap hints in the bottom chrome bar"
      ~kind:Wire_config.Field_bool ~value:(Wire_config.Val_bool hints_val);
    mk ~key:"reduce_motion" ~label:"Reduce Motion"
      ~desc:"Reduce spinner and animation frame cadence"
      ~kind:Wire_config.Field_bool ~value:(Wire_config.Val_bool reduce_val);
    mk ~key:"audio_input_device" ~label:"Audio Input Device"
      ~desc:"Audio input device used for Voice PTT recording"
      ~kind:Wire_config.Field_string ~value:(Wire_config.Val_string audio_val);
  ]

let has_schema_fields_in_cat cat t =
  match Observed.to_option t.schema with
  | None -> false
  | Some schema ->
      List.exists
        (fun (s : Wire_config.schema_section) ->
          equal_config_category s.category cat && s.fields <> [])
        schema.sections

let inspector_fields t =
  let base =
    match selected_section_fields t with
    | _ :: _ as fs -> fs
    | [] -> visible_fields t
  in
  if base <> [] then base
  else if
    Nav.equal_settings_tab t.active_tab Nav.Settings_general_ui
    && String.equal (String.trim t.search_query) ""
    && not (has_schema_fields_in_cat Wire_config.Cat_general_ui t)
  then general_ui_fallback_schema_fields t
  else []

let clamp_inspector_selection t =
  let len = List.length (inspector_fields t) in
  let selected_field_index = clamp_index len t.selected_field_index in
  let scroll_offset =
    if len <= 0 then 0 else Int.min t.scroll_offset selected_field_index
  in
  { t with selected_field_index; scroll_offset }

let enter_inspector t =
  clamp_inspector_selection { t with settings_pane = Pane_inspector }

let leave_inspector t = { t with settings_pane = Pane_tree }

let toggle_pane t =
  match t.settings_pane with
  | Pane_tree -> enter_inspector t
  | Pane_inspector -> leave_inspector t

let toggle_tree_node t =
  match selected_tree_row t with
  | None -> t
  | Some (Tree_category { category; collapsed; _ }) ->
      let cid = Wire_config.config_category_to_string category in
      let collapsed_categories =
        if collapsed then String_set.remove cid t.collapsed_categories
        else String_set.add cid t.collapsed_categories
      in
      { t with collapsed_categories }
  | Some (Tree_models_catalog_toggle { expanded; _ }) ->
      { t with models_catalog_expanded = not expanded }
  | Some (Tree_section _) -> enter_inspector t

let collapse_or_leave t =
  match t.settings_pane with
  | Pane_inspector -> leave_inspector t
  | Pane_tree -> (
      match selected_tree_row t with
      | Some (Tree_category { category; collapsed = false; _ }) ->
          let cid = Wire_config.config_category_to_string category in
          {
            t with
            collapsed_categories = String_set.add cid t.collapsed_categories;
          }
      | Some (Tree_models_catalog_toggle { expanded = true; _ }) ->
          { t with models_catalog_expanded = false }
      | Some (Tree_section s) ->
          let cid = Wire_config.config_category_to_string s.category in
          let rows = visible_tree_rows t in
          let cat_idx =
            let rec find i = function
              | [] -> 0
              | Tree_category { category; _ } :: _
                when equal_config_category category s.category ->
                  i
              | (Tree_category _ | Tree_section _ | Tree_models_catalog_toggle _)
                :: rest ->
                  find (i + 1) rest
            in
            find 0 rows
          in
          let tree_scroll_offset =
            if cat_idx < t.tree_scroll_offset then cat_idx
            else t.tree_scroll_offset
          in
          {
            t with
            collapsed_categories = String_set.add cid t.collapsed_categories;
            selected_section_idx = cat_idx;
            tree_scroll_offset;
          }
      | Some (Tree_category { collapsed = true; _ })
      | Some (Tree_models_catalog_toggle { expanded = false; _ })
      | None ->
          t)

let expand_or_enter t =
  match t.settings_pane with
  | Pane_inspector -> t
  | Pane_tree -> (
      match selected_tree_row t with
      | Some (Tree_category { category; collapsed = true; _ }) ->
          let cid = Wire_config.config_category_to_string category in
          {
            t with
            collapsed_categories = String_set.remove cid t.collapsed_categories;
          }
      | Some (Tree_models_catalog_toggle { expanded = false; _ }) ->
          { t with models_catalog_expanded = true }
      | Some (Tree_category { collapsed = false; _ })
      | Some (Tree_models_catalog_toggle { expanded = true; _ })
      | Some (Tree_section _) ->
          enter_inspector t
      | None -> t)

let selected_field t =
  let fs = inspector_fields t in
  List.nth_opt fs (clamp_index (List.length fs) t.selected_field_index)

let apply_tui_pref_op ~observed_at ~full_key op t =
  let prefs0 =
    match Observed.to_option t.preferences with
    | Some p -> p
    | None ->
        {
          default_tui_preferences with
          theme =
            (match t.live_theme_fallback with
            | Some _ as s -> s
            | None -> default_tui_preferences.theme);
          language =
            (match t.live_lang_fallback with
            | Some _ as l -> l
            | None -> default_tui_preferences.language);
        }
  in
  let prefs, schema_sync_opt =
    match op with
    | Wire_config.Set_scalar { value; _ } ->
        if String.equal full_key "tui.theme" then
          let canonical =
            match Theme.preset_of_name value with
            | Some p -> Theme.preset_name p
            | None -> value
          in
          ( { prefs0 with theme = Some canonical }
          , Some ("tui.theme", Wire_config.Val_string canonical) )
        else if String.equal full_key "tui.language" then
          let lang =
            if String.equal (String.lowercase_ascii (String.trim value)) "en"
            then Say.Lang_en
            else Say.Lang_ko
          in
          ( { prefs0 with language = Some lang }
          , Some ("tui.language", Wire_config.Val_string (Say.lang_code lang)) )
        else if String.equal full_key "tui.board_sort" then
          match Wire_knowledge.board_sort_of_string value with
          | Some sort ->
              let norm = Wire_knowledge.board_sort_to_string sort in
              ( { prefs0 with board_sort = Some norm }
              , Some ("tui.board_sort", Wire_config.Val_string norm) )
          | None -> (prefs0, None)
        else if String.equal full_key "tui.audio_input_device" then
          ({ prefs0 with audio_input_device = Some value }, None)
        else (prefs0, None)
    | Wire_config.Set_bool { value; _ } ->
        if String.equal full_key "tui.hints_visible" then
          ({ prefs0 with hints_visible = Some value }, None)
        else if String.equal full_key "tui.reduce_motion" then
          ({ prefs0 with reduce_motion = Some value }, None)
        else (prefs0, None)
    | Wire_config.Set_int _
    | Wire_config.Set_float _
    | Wire_config.Set_string_array _
    | Wire_config.Remove_key _ ->
        (prefs0, None)
  in
  let live_theme_fallback =
    if String.equal full_key "tui.theme" then prefs.theme
    else t.live_theme_fallback
  in
  let live_lang_fallback =
    if String.equal full_key "tui.language" then prefs.language
    else t.live_lang_fallback
  in
  let next =
    {
      t with
      preferences = Observed.settle (Observed.answer ~observed_at prefs) t.preferences;
      live_theme_fallback;
      live_lang_fallback;
    }
  in
  match schema_sync_opt with
  | Some (fk, v) -> update_schema_field_value ~full_key:fk ~value:v next
  | None -> next

let stage_patch ~full_key op t =
  let dirty_fields = String_map.add full_key op t.dirty_fields in
  let dirty_by_target =
    (t.target, dirty_fields)
    :: List.filter (fun (tg, _) -> not (equal_config_target tg t.target))
         t.dirty_by_target
  in
  {
    t with
    dirty_fields;
    dirty_by_target;
    discard_confirm_armed = false;
    dry_run_preview = Dry_run_idle;
    dry_run_scroll_offset = 0;
  }

let unstage_patch ~full_key t =
  let dirty_fields = String_map.remove full_key t.dirty_fields in
  let without =
    List.filter (fun (tg, _) -> not (equal_config_target tg t.target))
      t.dirty_by_target
  in
  let dirty_by_target =
    if String_map.is_empty dirty_fields then without
    else (t.target, dirty_fields) :: without
  in
  {
    t with
    dirty_fields;
    dirty_by_target;
    discard_confirm_armed = false;
    dry_run_preview = Dry_run_idle;
    dry_run_scroll_offset = 0;
  }

let clear_dirty t =
  let dirty_by_target =
    List.filter (fun (tg, _) -> not (equal_config_target tg t.target))
      t.dirty_by_target
  in
  {
    t with
    dirty_fields = String_map.empty;
    dirty_by_target;
    discard_confirm_armed = false;
    dry_run_preview = Dry_run_idle;
    dry_run_scroll_offset = 0;
    editing_field_key = None;
    editing_buffer = "";
    editing_cursor = 0;
  }

let dirty_count t = String_map.cardinal t.dirty_fields
let arm_discard_confirm t = { t with discard_confirm_armed = true }
let disarm_discard_confirm t = { t with discard_confirm_armed = false }

(* Why [v] falls outside a float range, or [None] when it is inside. *)
let float_range_miss ~lower ~upper v =
  let below =
    match lower with
    | Some (Wire_config.Inclusive lo) when v < lo ->
        Some (Printf.sprintf "Value %g below minimum %g" v lo)
    | Some (Wire_config.Exclusive lo) when v <= lo ->
        Some (Printf.sprintf "Value %g must be above %g" v lo)
    | Some (Wire_config.Inclusive _ | Wire_config.Exclusive _) | None -> None
  in
  match below with
  | Some _ -> below
  | None -> (
      match upper with
      | Some (Wire_config.Inclusive hi) when v > hi ->
          Some (Printf.sprintf "Value %g above maximum %g" v hi)
      | Some (Wire_config.Exclusive hi) when v >= hi ->
          Some (Printf.sprintf "Value %g must be below %g" v hi)
      | Some (Wire_config.Inclusive _ | Wire_config.Exclusive _) | None -> None)

let step_field ~delta (f : Wire_config.schema_field) t =
  if not f.writable then
    Error (Printf.sprintf "Field %s is read-only" f.full_key)
  else if f.secret then
    Error
      (Printf.sprintf
         "Secret %s cannot be edited inline; set via environment variable"
         f.full_key)
  else
    match f.kind with
    | Wire_config.Field_secret ->
        Error
          (Printf.sprintf
             "Secret %s cannot be edited inline; set via environment variable"
             f.full_key)
    | Wire_config.Field_structured ->
        Error
          (Printf.sprintf
             "Structured field %s requires opt-in Ctrl+E editor" f.full_key)
    | Wire_config.Field_enum allowed -> (
        match allowed with
        | [] -> Ok (t, false)
        | first :: _ ->
            let orig_val =
              match f.value with
              | Wire_config.Val_string s -> Some s
              | Wire_config.Val_bool _
              | Wire_config.Val_int _
              | Wire_config.Val_float _
              | Wire_config.Val_string_list _
              | Wire_config.Val_structured _
              | Wire_config.Val_secret _
              | Wire_config.Val_null ->
                  None
            in
            let current_val =
              match String_map.find_opt f.full_key t.dirty_fields with
              | Some (Wire_config.Set_scalar { value; _ }) -> value
              | Some
                  ( Wire_config.Set_bool _
                  | Wire_config.Set_int _
                  | Wire_config.Set_float _
                  | Wire_config.Set_string_array _
                  | Wire_config.Remove_key _ )
              | None ->
                  Option.value orig_val ~default:first
            in
            let len = List.length allowed in
            let cur_idx =
              let rec find i = function
                | [] -> 0
                | x :: xs -> if String.equal x current_val then i else find (i + 1) xs
              in
              find 0 allowed
            in
            let next_idx = ((cur_idx + delta) mod len + len) mod len in
            let next_val =
              Option.value (List.nth_opt allowed next_idx) ~default:first
            in
            if Option.equal String.equal (Some next_val) orig_val then
              Ok (unstage_patch ~full_key:f.full_key t, true)
            else
              let op =
                Wire_config.Set_scalar
                  { table = f.table; key = f.key; value = next_val }
              in
              Ok (stage_patch ~full_key:f.full_key op t, true))
    | Wire_config.Field_bool ->
        let orig_val =
          match f.value with
          | Wire_config.Val_bool b -> Some b
          | Wire_config.Val_int _
          | Wire_config.Val_float _
          | Wire_config.Val_string _
          | Wire_config.Val_string_list _
          | Wire_config.Val_structured _
          | Wire_config.Val_secret _
          | Wire_config.Val_null ->
              None
        in
        let current_val =
          match String_map.find_opt f.full_key t.dirty_fields with
          | Some (Wire_config.Set_bool { value; _ }) -> value
          | Some
              ( Wire_config.Set_scalar _
              | Wire_config.Set_int _
              | Wire_config.Set_float _
              | Wire_config.Set_string_array _
              | Wire_config.Remove_key _ )
          | None -> (
              match orig_val with Some b -> b | None -> false)
        in
        let next_val = not current_val in
        if Option.equal Bool.equal (Some next_val) orig_val then
          Ok (unstage_patch ~full_key:f.full_key t, true)
        else
          let op =
            Wire_config.Set_bool
              { table = f.table; key = f.key; value = next_val }
          in
          Ok (stage_patch ~full_key:f.full_key op t, true)
    | Wire_config.Field_int { min = min_v; max = max_v } ->
        let orig_val =
          match f.value with
          | Wire_config.Val_int n -> Some n
          | Wire_config.Val_bool _
          | Wire_config.Val_float _
          | Wire_config.Val_string _
          | Wire_config.Val_string_list _
          | Wire_config.Val_structured _
          | Wire_config.Val_secret _
          | Wire_config.Val_null ->
              None
        in
        let current_val =
          match String_map.find_opt f.full_key t.dirty_fields with
          | Some (Wire_config.Set_int { value; _ }) -> value
          | Some
              ( Wire_config.Set_scalar _
              | Wire_config.Set_bool _
              | Wire_config.Set_float _
              | Wire_config.Set_string_array _
              | Wire_config.Remove_key _ )
          | None -> (
              match orig_val with
              | Some n -> n
              | None -> Option.value min_v ~default:0)
        in
        let next_raw = current_val + delta in
        let next_val =
          let lo = match min_v with Some m -> max m next_raw | None -> next_raw in
          match max_v with Some hi -> min hi lo | None -> lo
        in
        if Option.equal Int.equal (Some next_val) orig_val then
          Ok (unstage_patch ~full_key:f.full_key t, true)
        else
          let op =
            Wire_config.Set_int
              { table = f.table; key = f.key; value = next_val }
          in
          Ok (stage_patch ~full_key:f.full_key op t, true)
    | Wire_config.Field_float { lower; upper } ->
        let orig_val =
          match f.value with
          | Wire_config.Val_float v -> Some v
          | Wire_config.Val_bool _
          | Wire_config.Val_int _
          | Wire_config.Val_string _
          | Wire_config.Val_string_list _
          | Wire_config.Val_structured _
          | Wire_config.Val_secret _
          | Wire_config.Val_null ->
              None
        in
        let current_val =
          match String_map.find_opt f.full_key t.dirty_fields with
          | Some (Wire_config.Set_float { value; _ }) -> value
          | Some
              ( Wire_config.Set_scalar _
              | Wire_config.Set_bool _
              | Wire_config.Set_int _
              | Wire_config.Set_string_array _
              | Wire_config.Remove_key _ )
          | None -> (
              match (orig_val, lower) with
              | Some v, _ -> v
              | None, Some (Wire_config.Inclusive v | Wire_config.Exclusive v)
                ->
                  v
              | None, None -> 0.0)
        in
        let next_raw =
          Float.round ((current_val +. (Float.of_int delta *. 0.1)) *. 1000.0)
          /. 1000.0
        in
        (* An end the value may sit on stops the step there. A step onto or
           past an end the value must stay inside is refused with the reason;
           a step back to the file's value is not a write and is never
           refused. *)
        let next_val =
          let lo =
            match lower with
            | Some (Wire_config.Inclusive m) -> Float.max m next_raw
            | Some (Wire_config.Exclusive _) | None -> next_raw
          in
          match upper with
          | Some (Wire_config.Inclusive hi) -> Float.min hi lo
          | Some (Wire_config.Exclusive _) | None -> lo
        in
        let matches_orig =
          match orig_val with
          | Some ov -> Float.abs (next_val -. ov) < 1e-6
          | None -> false
        in
        if matches_orig then Ok (unstage_patch ~full_key:f.full_key t, true)
        else (
          match float_range_miss ~lower ~upper next_val with
          | Some reason -> Error reason
          | None ->
              let op =
                Wire_config.Set_float
                  { table = f.table; key = f.key; value = next_val }
              in
              Ok (stage_patch ~full_key:f.full_key op t, true))
    | Wire_config.Field_string | Wire_config.Field_text
    | Wire_config.Field_string_list ->
        Ok (t, false)

let preserve_selected_field_in ~fields ~full_key next =
  let rec find i = function
    | [] -> None
    | (f : Wire_config.schema_field) :: _ when String.equal f.full_key full_key ->
        Some i
    | _ :: rest -> find (i + 1) rest
  in
  match find 0 fields with
  | None -> next
  | Some idx ->
      {
        next with
        selected_field_index = idx;
        scroll_offset = Int.min next.scroll_offset idx;
      }

let step_selected_field ~delta t =
  match selected_field t with
  | None -> Error "No configuration field selected"
  | Some f ->
      Result.map
        (fun (next, changed) ->
          ( preserve_selected_field_in ~fields:(inspector_fields next)
              ~full_key:f.full_key next
          , changed ))
        (step_field ~delta f t)

let step_keeper_field ?lang ~delta t =
  match keeper_selected_field ?lang t with
  | None -> Error "No configuration field selected"
  | Some f ->
      Result.map
        (fun (next, changed) ->
          ( preserve_selected_field_in
              ~fields:(keeper_visible_fields ?lang next)
              ~full_key:f.full_key next
          , changed ))
        (step_field ~delta f t)

let build_patch_request ~dry_run t =
  let ops =
    String_map.fold (fun _ op acc -> op :: acc) t.dirty_fields [] |> List.rev
  in
  let empty_ops_allowed =
    match t.target with
    | Wire_config.Target_keeper_create -> true
    | Wire_config.Target_runtime | Wire_config.Target_keeper _ -> false
  in
  match ops with
  | [] when not empty_ops_allowed ->
      Error "No staged configuration changes to patch"
  | _ -> (
      match t.target with
      | Wire_config.Target_keeper_create
        when String.equal (String.trim t.new_keeper_name) "" ->
          Error "New keeper name is required before creating keeper config"
      | Wire_config.Target_runtime
      | Wire_config.Target_keeper _
      | Wire_config.Target_keeper_create -> (
          let sha_res =
            match Observed.to_option t.schema with
            | Some s ->
                if not (equal_config_target s.target t.target) then
                  Error "Loaded configuration schema does not match active target"
                else Ok (if s.file_exists then Some s.file_sha256 else None)
            | None -> (
                match t.target with
                | Wire_config.Target_keeper_create -> Ok None
                | Wire_config.Target_runtime | Wire_config.Target_keeper _ ->
                    Error "Configuration schema is still loading for active target")
          in
          match sha_res with
          | Error _ as err -> err
          | Ok expected_sha256 ->
              let keeper_name =
                match t.target with
                | Wire_config.Target_runtime -> None
                | Wire_config.Target_keeper name -> Some name
                | Wire_config.Target_keeper_create ->
                    Some (String.trim t.new_keeper_name)
              in
              Ok
                {
                  Wire_config.target = t.target;
                  keeper_name;
                  expected_sha256;
                  dry_run;
                  ops;
                }))

let string_of_field_value = function
  | Wire_config.Val_bool b -> if b then "true" else "false"
  | Wire_config.Val_int n -> Int.to_string n
  | Wire_config.Val_float f -> Float.to_string f
  | Wire_config.Val_string s -> s
  | Wire_config.Val_string_list xs -> String.concat ", " xs
  | Wire_config.Val_structured json -> Yojson.Safe.to_string json
  | Wire_config.Val_secret _ -> ""
  | Wire_config.Val_null -> ""

let string_of_staged_op = function
  | Wire_config.Set_scalar { value; _ } -> value
  | Wire_config.Set_int { value; _ } -> Int.to_string value
  | Wire_config.Set_float { value; _ } -> Float.to_string value
  | Wire_config.Set_bool { value; _ } -> if value then "true" else "false"
  | Wire_config.Set_string_array { values; _ } -> String.concat ", " values
  | Wire_config.Remove_key _ -> ""

let new_keeper_name_field_key = "__masc_new_keeper_name__"

let is_editing_field t = Option.is_some t.editing_field_key

let is_editing_new_keeper_name t =
  match t.editing_field_key with
  | Some k -> String.equal k new_keeper_name_field_key
  | None -> false

let begin_edit_new_keeper_name t =
  {
    t with
    editing_field_key = Some new_keeper_name_field_key;
    editing_buffer = t.new_keeper_name;
    editing_cursor = String.length t.new_keeper_name;
    discard_confirm_armed = false;
  }

let stage_remove_field (f : Wire_config.schema_field) t =
  if not f.writable then
    Error (Printf.sprintf "Field %s is read-only" f.full_key)
  else
    match String_map.find_opt f.full_key t.dirty_fields with
    | Some (Wire_config.Remove_key _) ->
        Ok (unstage_patch ~full_key:f.full_key t)
    | Some
        ( Wire_config.Set_scalar _
        | Wire_config.Set_int _
        | Wire_config.Set_float _
        | Wire_config.Set_bool _
        | Wire_config.Set_string_array _ )
    | None ->
        let op = Wire_config.Remove_key { table = f.table; key = f.key } in
        Ok (stage_patch ~full_key:f.full_key op t)

let stage_remove_selected t =
  match selected_field t with
  | None -> Error "No configuration field selected"
  | Some f ->
      Result.map
        (fun next ->
          preserve_selected_field_in ~fields:(inspector_fields next)
            ~full_key:f.full_key next)
        (stage_remove_field f t)

let stage_remove_keeper_selected ?lang t =
  match keeper_selected_field ?lang t with
  | None -> Error "No configuration field selected"
  | Some f ->
      Result.map
        (fun next ->
          preserve_selected_field_in
            ~fields:(keeper_visible_fields ?lang next)
            ~full_key:f.full_key next)
        (stage_remove_field f t)

let begin_edit_field ?(step_enum = true) (f : Wire_config.schema_field) t =
  if not f.writable then
    Error (Printf.sprintf "Field %s is read-only" f.full_key)
  else if f.secret then
    Error
      (Printf.sprintf
         "Secret %s cannot be edited inline; set via environment variable"
         f.full_key)
  else
    match f.kind with
    | Wire_config.Field_secret ->
        Error
          (Printf.sprintf
             "Secret %s cannot be edited inline; set via environment variable"
             f.full_key)
    | Wire_config.Field_structured ->
        Error
          (Printf.sprintf
             "Structured field %s requires opt-in Ctrl+E editor" f.full_key)
    | Wire_config.Field_bool ->
        Result.map fst (step_field ~delta:1 f t)
    | Wire_config.Field_enum _ when step_enum ->
        Result.map fst (step_field ~delta:1 f t)
    | Wire_config.Field_int _
    | Wire_config.Field_float _
    | Wire_config.Field_string
    | Wire_config.Field_text
    | Wire_config.Field_enum _
    | Wire_config.Field_string_list ->
        let initial_buf =
          match String_map.find_opt f.full_key t.dirty_fields with
          | Some staged -> string_of_staged_op staged
          | None -> string_of_field_value f.value
        in
        Ok
          {
            t with
            editing_field_key = Some f.full_key;
            editing_buffer = initial_buf;
            editing_cursor = String.length initial_buf;
            discard_confirm_armed = false;
          }

let begin_edit_selected t =
  match selected_field t with
  | None -> Error "No configuration field selected"
  | Some f -> begin_edit_field ~step_enum:true f t

let begin_edit_keeper_selected ?lang t =
  match keeper_selected_field ?lang t with
  | None -> Error "No configuration field selected"
  | Some f -> begin_edit_field ~step_enum:true f t

let clamp_edit_cursor = Masc_tui_core.Text_util.clamp_utf8_cursor
let prev_utf8_boundary = Masc_tui_core.Text_util.prev_utf8_boundary
let next_utf8_boundary = Masc_tui_core.Text_util.next_utf8_boundary

let update_edit_buffer editing_buffer t =
  {
    t with
    editing_buffer;
    editing_cursor = String.length editing_buffer;
    discard_confirm_armed = false;
  }

let append_edit_char s t =
  if String.equal s "" then t
  else
    let buf = t.editing_buffer in
    let c = clamp_edit_cursor buf t.editing_cursor in
    let before = String.sub buf 0 c in
    let after = String.sub buf c (String.length buf - c) in
    {
      t with
      editing_buffer = before ^ s ^ after;
      editing_cursor = c + String.length s;
      discard_confirm_armed = false;
    }

let backspace_edit_buffer t =
  let s = t.editing_buffer in
  let c = clamp_edit_cursor s t.editing_cursor in
  if c <= 0 then t
  else
    let prev = prev_utf8_boundary s c in
    let before = String.sub s 0 prev in
    let after = String.sub s c (String.length s - c) in
    {
      t with
      editing_buffer = before ^ after;
      editing_cursor = prev;
      discard_confirm_armed = false;
    }

let delete_edit_forward t =
  let s = t.editing_buffer in
  let len = String.length s in
  let c = clamp_edit_cursor s t.editing_cursor in
  if c >= len then t
  else
    let nxt = next_utf8_boundary s c in
    let before = String.sub s 0 c in
    let after = String.sub s nxt (len - nxt) in
    {
      t with
      editing_buffer = before ^ after;
      editing_cursor = c;
      discard_confirm_armed = false;
    }

let kill_edit_line_start t =
  let s = t.editing_buffer in
  let c = clamp_edit_cursor s t.editing_cursor in
  if c <= 0 then t
  else
    let after = String.sub s c (String.length s - c) in
    {
      t with
      editing_buffer = after;
      editing_cursor = 0;
      discard_confirm_armed = false;
    }

let kill_edit_word t =
  let s = t.editing_buffer in
  let c = clamp_edit_cursor s t.editing_cursor in
  if c <= 0 then t
  else
    let is_sp ch = Char.equal ch ' ' || Char.equal ch '\t' in
    let rec skip_sp i =
      if i <= 0 then 0 else if is_sp s.[i - 1] then skip_sp (i - 1) else i
    in
    let rec skip_w i =
      if i <= 0 then 0
      else if is_sp s.[i - 1] then i
      else skip_w (prev_utf8_boundary s i)
    in
    let start = skip_w (skip_sp c) in
    let before = String.sub s 0 start in
    let after = String.sub s c (String.length s - c) in
    {
      t with
      editing_buffer = before ^ after;
      editing_cursor = start;
      discard_confirm_armed = false;
    }

let move_edit_cursor dir t =
  let s = t.editing_buffer in
  let len = String.length s in
  let c = clamp_edit_cursor s t.editing_cursor in
  let editing_cursor =
    match dir with
    | `Left -> prev_utf8_boundary s c
    | `Right -> next_utf8_boundary s c
    | `Home -> 0
    | `End -> len
  in
  { t with editing_cursor }

let cancel_edit_field t =
  { t with editing_field_key = None; editing_buffer = ""; editing_cursor = 0 }

let parse_strict_bool s =
  match String.lowercase_ascii (String.trim s) with
  | "true" -> Ok true
  | "false" -> Ok false
  | other -> Error (Printf.sprintf "Expected true or false, got %S" other)

let is_valid_keeper_name s =
  let len = String.length s in
  len > 0 && len <= 64
  &&
  let rec check i =
    if i >= len then true
    else
      match s.[i] with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> check (i + 1)
      | _ -> false
  in
  check 0

let op_matches_field_value (op : Wire_config.patch_op)
    (value : Wire_config.field_value) =
  match op, value with
  | Wire_config.Set_scalar { value = next; _ }, Wire_config.Val_string orig ->
      String.equal next orig
  | Wire_config.Set_bool { value = next; _ }, Wire_config.Val_bool orig ->
      Bool.equal next orig
  | Wire_config.Set_int { value = next; _ }, Wire_config.Val_int orig ->
      Int.equal next orig
  | Wire_config.Set_float { value = next; _ }, Wire_config.Val_float orig ->
      Float.equal next orig
  | ( Wire_config.Set_string_array { values = next; _ }
    , Wire_config.Val_string_list orig ) ->
      List.equal String.equal next orig
  | ( ( Wire_config.Set_scalar _
      | Wire_config.Set_bool _
      | Wire_config.Set_int _
      | Wire_config.Set_float _
      | Wire_config.Set_string_array _
      | Wire_config.Remove_key _ )
    , ( Wire_config.Val_string _
      | Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ) ) ->
      false

let commit_edit_field t =
  match t.editing_field_key with
  | None -> Error "Not currently editing a field"
  | Some key when String.equal key new_keeper_name_field_key ->
      let trimmed = String.trim t.editing_buffer in
      if not (is_valid_keeper_name trimmed) then
        Error
          "Keeper name must be 1..64 ASCII letters, digits, '-' or '_'"
      else
        let updated = set_new_keeper_name trimmed t in
        Ok
          {
            updated with
            editing_field_key = None;
            editing_buffer = "";
            editing_cursor = 0;
          }
  | Some key -> (
      let all_fields =
        (match Observed.to_option t.schema with
        | Some s ->
            List.concat_map
              (fun (sec : Wire_config.schema_section) -> sec.fields)
              s.sections
        | None -> [])
        @ general_ui_fallback_schema_fields t
      in
      let field_opt =
        List.find_opt
          (fun (f : Wire_config.schema_field) -> String.equal f.full_key key)
          all_fields
      in
      match field_opt with
      | None -> Error (Printf.sprintf "Field %s is no longer visible" key)
      | Some f -> (
          let raw = String.trim t.editing_buffer in
          let op_res =
            match f.kind with
            | Wire_config.Field_bool ->
                Result.map
                  (fun value ->
                    Wire_config.Set_bool { table = f.table; key = f.key; value })
                  (parse_strict_bool raw)
            | Wire_config.Field_int { min = min_v; max = max_v } -> (
                match int_of_string_opt raw with
                | None -> Error (Printf.sprintf "Expected integer, got %S" raw)
                | Some v ->
                    let check_min =
                      match min_v with
                      | Some lo when v < lo ->
                          Error (Printf.sprintf "Value %d below minimum %d" v lo)
                      | Some _ | None -> Ok ()
                    in
                    let check_max =
                      match max_v with
                      | Some hi when v > hi ->
                          Error (Printf.sprintf "Value %d above maximum %d" v hi)
                      | Some _ | None -> Ok ()
                    in
                    Result.bind check_min (fun () ->
                        Result.map
                          (fun () ->
                            Wire_config.Set_int
                              { table = f.table; key = f.key; value = v })
                          check_max))
            | Wire_config.Field_float { lower; upper } -> (
                match float_of_string_opt raw with
                | None -> Error (Printf.sprintf "Expected number, got %S" raw)
                | Some v when not (Float.is_finite v) ->
                    Error "Value must be a finite number"
                | Some v -> (
                    match float_range_miss ~lower ~upper v with
                    | Some reason -> Error reason
                    | None ->
                        Ok
                          (Wire_config.Set_float
                             { table = f.table; key = f.key; value = v })))
            | Wire_config.Field_string | Wire_config.Field_text ->
                Ok
                  (Wire_config.Set_scalar
                     { table = f.table; key = f.key; value = t.editing_buffer })
            | Wire_config.Field_enum allowed ->
                if List.exists (String.equal raw) allowed then
                  Ok
                    (Wire_config.Set_scalar
                       { table = f.table; key = f.key; value = raw })
                else
                  Error
                    (Printf.sprintf "Expected one of [%s], got %S"
                       (String.concat ", " allowed)
                       raw)
            | Wire_config.Field_string_list ->
                let values =
                  if String.equal raw "" then []
                  else
                    String.split_on_char ',' raw
                    |> List.map String.trim
                    |> List.filter (fun s -> not (String.equal s ""))
                in
                Ok
                  (Wire_config.Set_string_array
                     { table = f.table; key = f.key; values })
            | Wire_config.Field_structured ->
                Error "Structured fields cannot be committed from scalar editor"
            | Wire_config.Field_secret ->
                Error "Secret fields cannot be committed inline"
          in
          match op_res with
          | Error _ as err -> err
          | Ok op ->
              let staged =
                if op_matches_field_value op f.value then
                  unstage_patch ~full_key:f.full_key t
                else stage_patch ~full_key:f.full_key op t
              in
              let staged_fields =
                match selected_field t with
                | Some cur when String.equal cur.full_key f.full_key ->
                    inspector_fields staged
                | Some _ | None -> (
                    match keeper_selected_field t with
                    | Some cur when String.equal cur.full_key f.full_key ->
                        keeper_visible_fields staged
                    | Some _ | None -> [])
              in
              let staged =
                preserve_selected_field_in ~fields:staged_fields
                  ~full_key:f.full_key staged
              in
              Ok
                {
                  staged with
                  editing_field_key = None;
                  editing_buffer = "";
                  editing_cursor = 0;
                }))

let move_selection ?viewport_rows ~delta t =
  match t.settings_pane with
  | Pane_tree -> move_tree_selection ?viewport_rows ~delta t
  | Pane_inspector ->
      let len = List.length (inspector_fields t) in
      let selected_field_index =
        clamp_index len (t.selected_field_index + delta)
      in
      let scroll_offset =
        adjust_scroll ?viewport_rows ~scroll:t.scroll_offset
          selected_field_index
      in
      { t with selected_field_index; scroll_offset }

let move_keeper_selection ?viewport_rows ?lang ?(fallback_count = 5) ~delta t =
  let schema_matches_target =
    match Observed.to_option t.schema with
    | Some s -> equal_config_target s.target t.target
    | None -> false
  in
  let len =
    if schema_matches_target then List.length (keeper_visible_fields ?lang t)
    else max 0 fallback_count
  in
  let selected_field_index =
    clamp_index len (t.selected_field_index + delta)
  in
  let scroll_offset =
    adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_field_index
  in
  { t with selected_field_index; scroll_offset }

let move_dry_run_scroll ~max_scroll ~delta t =
  let dry_run_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (t.dry_run_scroll_offset + delta)
  in
  { t with dry_run_scroll_offset }

let mark_stale_all t =
  {
    t with
    preferences = Observed.invalidate t.preferences;
    schema = Observed.invalidate t.schema;
  }
