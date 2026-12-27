open Masc_tui_core
open Json_decode_fields
open Wire_common

open Result.Syntax

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create

let tui_preferences_path = "/api/v1/tui/preferences"
let tui_preferences_read_path = Tui_preferences_graphql_query.get_path

let config_schema_path = function
  | Target_runtime -> "/api/v1/config/schema?target=runtime"
  | Target_keeper name ->
      "/api/v1/config/schema?target=" ^ percent_encode ("keeper:" ^ name)
  | Target_keeper_create -> "/api/v1/config/schema?target=keeper_create"

let config_patch_path = "/api/v1/config/patch"

type tui_preferences = {
  theme : string option;
  language : Say.lang option;
  board_sort : string option;
  reduce_motion : bool option;
  hints_visible : bool option;
  coalesce_queued_input : bool option;
  send_on_stop : bool option;
  audio_input_device : string option;
  pele_timeout_s : float option;
}

let default_pele_timeout_s = 0.0

type tui_preference_change =
  | Pref_theme of string option
  | Pref_language of Say.lang
  | Pref_board_sort of string

let nonblank_preference = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let decode_tui_preferences json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Tui_preferences_graphql_t.query_root) =
    try
      Ok
        (Tui_preferences_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("tuiPreferences GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("tuiPreferences GraphQL JSON error: " ^ msg)
  in
  let row = root.Tui_preferences_graphql_t.tui_preferences in
  (* [language] is the word stored in runtime.toml; one this build does not
     know is an error, not a default. *)
  let* language =
    match nonblank_preference row.Tui_preferences_graphql_t.language with
    | None -> Ok None
    | Some word -> (
        match Say.lang_of_code word with
        | Some lang -> Ok (Some lang)
        | None -> Error (Printf.sprintf "unknown language value %S" word))
  in
  let* () =
    match row.Tui_preferences_graphql_t.pele_timeout_s with
    | Some seconds when seconds < 0.0 ->
        Error "pele_timeout_s must be nonnegative"
    | Some _ | None -> Ok ()
  in
  Ok
    {
      theme = nonblank_preference row.Tui_preferences_graphql_t.theme;
      language;
      board_sort = nonblank_preference row.Tui_preferences_graphql_t.board_sort;
      reduce_motion = row.Tui_preferences_graphql_t.reduce_motion;
      hints_visible = row.Tui_preferences_graphql_t.hints_visible;
      coalesce_queued_input =
        row.Tui_preferences_graphql_t.coalesce_queued_input;
      send_on_stop = row.Tui_preferences_graphql_t.send_on_stop;
      audio_input_device =
        nonblank_preference row.Tui_preferences_graphql_t.audio_input_device;
      pele_timeout_s = row.Tui_preferences_graphql_t.pele_timeout_s;
    }

let encode_tui_preference_change = function
  | Pref_theme None ->
      `Assoc [ ("change", `String "theme"); ("theme", `Null) ]
  | Pref_theme (Some name) ->
      `Assoc [ ("change", `String "theme"); ("theme", `String name) ]
  | Pref_language lang ->
      `Assoc
        [
          ("change", `String "language");
          ("language", `String (Say.lang_code lang));
        ]
  | Pref_board_sort sort ->
      (* [lib/tui_preference.ml] reads key ["sort"] for ["change": "board_sort"]. *)
      `Assoc [ ("change", `String "board_sort"); ("sort", `String sort) ]

type config_category =
  | Cat_general_ui
  | Cat_keepers_companies
  | Cat_sandbox_ssh
  | Cat_voice_integrations
  | Cat_board_memory_candle

let category_of_settings_tab = function
  | Nav.Settings_general_ui -> Cat_general_ui
  | Nav.Settings_keepers_companies -> Cat_keepers_companies
  | Nav.Settings_sandbox_ssh -> Cat_sandbox_ssh
  | Nav.Settings_voice_integrations -> Cat_voice_integrations
  | Nav.Settings_board_memory_candle -> Cat_board_memory_candle

let settings_tab_of_category = function
  | Cat_general_ui -> Nav.Settings_general_ui
  | Cat_keepers_companies -> Nav.Settings_keepers_companies
  | Cat_sandbox_ssh -> Nav.Settings_sandbox_ssh
  | Cat_voice_integrations -> Nav.Settings_voice_integrations
  | Cat_board_memory_candle -> Nav.Settings_board_memory_candle

(* Where the fields of a section are changed. The server files accounts, models
   and orders in sections of their own; the Models screen changes those. *)
type section_home =
  | Settings of config_category
  | Models_screen

let section_home_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "general_ui" | "observability_ops" -> Some (Settings Cat_general_ui)
  | "runtime_providers" | "routing_failover" -> Some Models_screen
  | "keepers_companies" | "keepers_autonomy" ->
      Some (Settings Cat_keepers_companies)
  | "sandbox_ssh" | "sandbox_infra" -> Some (Settings Cat_sandbox_ssh)
  | "voice_integrations" | "economy_connectors" ->
      Some (Settings Cat_voice_integrations)
  | "board_memory_candle" | "memory_knowledge" ->
      Some (Settings Cat_board_memory_candle)
  | _ -> None

let config_category_to_string = function
  | Cat_general_ui -> "general_ui"
  | Cat_keepers_companies -> "keepers_companies"
  | Cat_sandbox_ssh -> "sandbox_ssh"
  | Cat_voice_integrations -> "voice_integrations"
  | Cat_board_memory_candle -> "board_memory_candle"

type provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

type value_state =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped

let value_state_of_string = function
  | "optional_unset" -> Some Optional_unset
  | "inherited" -> Some Inherited
  | "written_as_shipped" -> Some Written_as_shipped
  | "written_unlike_shipped" -> Some Written_unlike_shipped
  | "written_unshipped" -> Some Written_unshipped
  | _ -> None

let value_state_to_string = function
  | Optional_unset -> "optional_unset"
  | Inherited -> "inherited"
  | Written_as_shipped -> "written_as_shipped"
  | Written_unlike_shipped -> "written_unlike_shipped"
  | Written_unshipped -> "written_unshipped"

let equal_value_state a b =
  match (a, b) with
  | Optional_unset, Optional_unset
  | Inherited, Inherited
  | Written_as_shipped, Written_as_shipped
  | Written_unlike_shipped, Written_unlike_shipped
  | Written_unshipped, Written_unshipped ->
      true
  | ( Optional_unset,
      ( Inherited | Written_as_shipped | Written_unlike_shipped
      | Written_unshipped ) )
  | ( Inherited,
      ( Optional_unset | Written_as_shipped | Written_unlike_shipped
      | Written_unshipped ) )
  | ( Written_as_shipped,
      ( Optional_unset | Inherited | Written_unlike_shipped | Written_unshipped ) )
  | ( Written_unlike_shipped,
      ( Optional_unset | Inherited | Written_as_shipped | Written_unshipped ) )
  | ( Written_unshipped,
      ( Optional_unset | Inherited | Written_as_shipped | Written_unlike_shipped ) ) ->
      false

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

type secret_source =
  | Secret_env of string
  | Secret_inline_redacted
  | Secret_unset

type float_bound = Shared_types.Config_field_kind.bound =
  | Inclusive of float
  | Exclusive of float

type field_kind =
  | Field_bool
  | Field_int of { min : int option; max : int option }
  | Field_float of { lower : float_bound option; upper : float_bound option }
  | Field_string
  | Field_text
  | Field_enum of string list
  | Field_network_mode of { options : string list; policy_backends : string list }
  | Field_string_list
  | Field_structured
  | Field_secret

type field_value =
  | Val_bool of bool
  | Val_int of int
  | Val_float of float
  | Val_string of string
  | Val_string_list of string list
  | Val_structured of Yojson.Safe.t
  | Val_secret of { configured : bool; source : secret_source }
  | Val_null

type schema_field = {
  table : string;
  key : string;
  full_key : string;
  label : string;
  env : string option;
  description : string option;
  kind : field_kind;
  value : field_value;
  default_value : field_value option;
  provenance : provenance;
  value_state : value_state;
  shipped_value : field_value option;
  reload_scope : reload_scope;
  secret : bool;
  writable : bool;
}

type schema_section = {
  id : string;
  category : config_category;
  title : string;
  fields : schema_field list;
}

type config_schema = {
  target : config_target;
  keeper : string option;
  file_exists : bool;
  file_sha256 : string;
  sections : schema_section list;
}

let provenance_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "default" -> Some Prov_default
  | "global" -> Some Prov_global
  | "project" | "runtime_toml" -> Some Prov_project
  | "keeper" | "keeper_toml" -> Some Prov_keeper
  | "env_override" -> Some Prov_env_override
  | _ -> None

let decode_secret_state json =
  match json with
  | `Assoc _ ->
      let* kind = required_nonblank_string json "kind" in
      let* () =
        if String.equal kind "secret_state" then Ok ()
        else
          Error
            (Printf.sprintf
               "secret field must have kind=\"secret_state\", got %S" kind)
      in
      let* configured = required_bool_field json "configured" in
      let* source_opt = optional_nonblank_string json "source" in
      let* source =
        match source_opt with
        | None | Some "unset" -> Ok Secret_unset
        | Some "inline_redacted" -> Ok Secret_inline_redacted
        | Some s when String.starts_with ~prefix:"env:" s ->
            let var_name = String.sub s 4 (String.length s - 4) in
            if String.equal (String.trim var_name) "" then
              Error "secret env source must name an environment variable"
            else Ok (Secret_env var_name)
        | Some other ->
            Error (Printf.sprintf "unknown secret source %S" other)
      in
      Ok (Val_secret { configured; source })
  | `String _ ->
      Error
        "secret redaction violation: raw string value is forbidden for secret field"
  | bad -> field_type_error "secret value" "a secret_state object" bad

let decode_int_range json =
  match optional_object_field json "range" with
  | Error _ as err -> err
  | Ok None -> Ok (None, None)
  | Ok (Some r) ->
      let* min_v = optional_int_field r "min_inclusive" in
      let* max_v = optional_int_field r "max_inclusive" in
      Ok (min_v, max_v)

let decode_float_range json =
  match optional_object_field json "range" with
  | Error _ as err -> err
  | Ok None -> Ok (None, None)
  | Ok (Some r) ->
      (* The server names each end twice and fills at most one of the pair. *)
      let end_of ~inclusive_key ~exclusive_key =
        let* on = optional_finite_float r inclusive_key in
        let* inside = optional_finite_float r exclusive_key in
        match (on, inside) with
        | Some v, None -> Ok (Some (Inclusive v))
        | None, Some v -> Ok (Some (Exclusive v))
        | None, None -> Ok None
        | Some _, Some _ ->
            Error
              (Printf.sprintf "float range fills both %s and %s" inclusive_key
                 exclusive_key)
      in
      let* lower =
        end_of ~inclusive_key:"min_inclusive" ~exclusive_key:"min_exclusive"
      in
      let* upper =
        end_of ~inclusive_key:"max_inclusive" ~exclusive_key:"max_exclusive"
      in
      Ok (lower, upper)

let keeper_network_key = "keeper.network_mode"

let decode_field_kind ~full_key json =
  let* type_str = required_nonblank_string json "type" in
  match type_str with
  | "boolean" -> Ok Field_bool
  | "integer" ->
      let* min, max = decode_int_range json in
      Ok (Field_int { min; max })
  | "float" ->
      let* lower, upper = decode_float_range json in
      Ok (Field_float { lower; upper })
  | "string" -> Ok Field_string
  | "text" -> Ok Field_text
  (* A runtime or lane id is picked here as one of the listed values. *)
  | "enum" | "runtime_target" ->
      let* options = required_string_list json "enum_values" in
      if options = [] then Error "enum field must list at least one option"
      else if String.equal full_key keeper_network_key then
        let* policy_backends = required_string_list json "policy_backends" in
        Ok (Field_network_mode { options; policy_backends })
      else Ok (Field_enum options)
  | "string_list" -> Ok Field_string_list
  | "structured" -> Ok Field_structured
  | "secret" -> Ok Field_secret
  | other -> Error (Printf.sprintf "unknown config field type %S" other)

let is_secret_kind = function
  | Field_secret -> true
  | Field_bool | Field_int _ | Field_float _ | Field_string | Field_text
  | Field_enum _ | Field_network_mode _ | Field_string_list | Field_structured ->
      false

let parse_bool_string s =
  match String.lowercase_ascii (String.trim s) with
  | "true" -> Some true
  | "false" -> Some false
  | _ -> None

let decode_field_value ~kind ~secret ~allow_display_string raw =
  let is_secret = secret || is_secret_kind kind in
  if is_secret then decode_secret_state raw
  else
    match (kind, raw) with
    | _, `Null -> Ok Val_null
    | Field_bool, `Bool b -> Ok (Val_bool b)
    | Field_bool, `String s -> (
        match parse_bool_string s with
        | Some b -> Ok (Val_bool b)
        | None when allow_display_string -> Ok (Val_string s)
        | None -> Error (Printf.sprintf "invalid boolean value %S" s))
    | Field_int _, `Int i -> Ok (Val_int i)
    | Field_int _, `String s -> (
        match int_of_string_opt (String.trim s) with
        | Some i -> Ok (Val_int i)
        | None when allow_display_string -> Ok (Val_string s)
        | None -> Error (Printf.sprintf "invalid integer value %S" s))
    | Field_float _, `Float f when Float.is_finite f -> Ok (Val_float f)
    | Field_float _, `Int i -> Ok (Val_float (Float.of_int i))
    | Field_float _, `String s -> (
        match float_of_string_opt (String.trim s) with
        | Some f when Float.is_finite f -> Ok (Val_float f)
        | Some _ | None ->
            if allow_display_string then Ok (Val_string s)
            else Error (Printf.sprintf "invalid float value %S" s))
    | (Field_string | Field_text), `String s -> Ok (Val_string s)
    | (Field_enum options | Field_network_mode { options; _ }), `String s ->
        if List.mem s options then Ok (Val_string s)
        else if allow_display_string then Ok (Val_string s)
        else Error (Printf.sprintf "enum value %S is not in allowed options" s)
    | Field_string_list, `List items ->
        let* strs =
          decode_list "current_value"
            (function
              | `String s -> Ok s
              | bad -> field_type_error "string_list element" "a string" bad)
            items
        in
        Ok (Val_string_list strs)
    | Field_string_list, `String s when allow_display_string ->
        Ok (Val_string s)
    | Field_structured, (`Assoc _ | `List _ | `String _ as v) ->
        Ok (Val_structured v)
    | Field_secret, _ -> decode_secret_state raw
    | (Field_bool | Field_int _ | Field_float _ | Field_string | Field_text
       | Field_enum _ | Field_network_mode _ | Field_string_list | Field_structured),
      bad ->
        field_type_error "field value" "matching field type" bad

let value_fits_kind ~kind value =
  match (kind, value) with
  | Field_secret, _
  | _, (Val_null | Val_secret _)
  | Field_bool, Val_bool _
  | Field_int _, Val_int _
  | Field_float _, (Val_float _ | Val_int _)
  | (Field_string | Field_text), Val_string _
  | Field_string_list, Val_string_list _
  | Field_structured, Val_structured _ ->
      true
  | (Field_enum options | Field_network_mode { options; _ }), Val_string s -> List.mem s options
  | Field_bool, (Val_int _ | Val_float _ | Val_string _ | Val_string_list _ | Val_structured _)
  | Field_int _, (Val_bool _ | Val_float _ | Val_string _ | Val_string_list _ | Val_structured _)
  | Field_float _, (Val_bool _ | Val_string _ | Val_string_list _ | Val_structured _)
  | (Field_string | Field_text),
    (Val_bool _ | Val_int _ | Val_float _ | Val_string_list _ | Val_structured _)
  | (Field_enum _ | Field_network_mode _), (Val_bool _ | Val_int _ | Val_float _ | Val_string_list _ | Val_structured _)
  | Field_string_list, (Val_bool _ | Val_int _ | Val_float _ | Val_string _ | Val_structured _)
  | Field_structured, (Val_bool _ | Val_int _ | Val_float _ | Val_string _ | Val_string_list _) ->
      false

(* A value some file holds. One the row's kind cannot read stays in its row as
   it was written, because a person opens this screen to correct it and one bad
   row must not keep the others from opening. [value_fits_kind] tells it from a
   value that was read. A secret row still refuses anything but its state. *)
let decode_written_value ~kind ~secret raw =
  match decode_field_value ~kind ~secret ~allow_display_string:false raw with
  | Ok _ as read -> read
  | Error _ as refused when secret || is_secret_kind kind -> refused
  | Error _ -> (
      match raw with
      | `String s -> Ok (Val_string s)
      | other -> Ok (Val_structured other))

let is_safe_secret_default_display s =
  match String.lowercase_ascii (String.trim s) with
  | "" | "(unset)" | "unset" | "(none)" | "none" | "(empty)" | "empty"
  | "[redacted]" | "redacted" | "(redacted)" | "<unset>" | "<none>" ->
      true
  | _ -> false

type entity =
  | Entity_ssh_pool of string
  | Entity_section of string

let decode_entity json =
  let* kind = required_nonblank_string json "kind" in
  let id () = required_nonblank_string json "id" in
  match kind with
  | "ssh_pool" -> Result.map (fun id -> Entity_ssh_pool id) (id ())
  | "section" -> Result.map (fun id -> Entity_section id) (id ())
  | other -> Error (Printf.sprintf "unknown entity kind %S" other)

let entity_group_key = function
  | Entity_ssh_pool pool -> "ssh_pool:" ^ pool
  | Entity_section sid -> sid

type field_entity_meta = {
  entity : entity;
  entity_title : string;
}

let decode_schema_field_with_meta json =
  (* [table] may be empty [""] for root-level or env-only registry settings. *)
  let* table = required_string_field json "table" in
  let* key = required_nonblank_string json "key" in
  let* full_key =
    match optional_nonblank_string json "full_key" with
    | Ok (Some fk) -> Ok fk
    | Ok None ->
        Ok (if String.equal table "" then key else table ^ "." ^ key)
    | Error _ as err -> err
  in
  let* label =
    match optional_nonblank_string json "label" with
    | Ok (Some l) -> Ok l
    | Ok None -> Ok full_key
    | Error _ as err -> err
  in
  let* meta =
    if not (has_field json "entity") then
      if has_field json "entity_title" then
        Error (Printf.sprintf "field %s names an entity title without an entity" full_key)
      else Ok None
    else
      let* entity = decode_entity (member "entity" json) in
      let* entity_title = required_nonblank_string json "entity_title" in
      Ok (Some { entity; entity_title })
  in
  let* env = optional_nonblank_string json "env" in
  let* description = optional_nonblank_string json "description" in
  let* problem = optional_nonblank_string json "problem" in
  (* What keeps the setting from working is the first thing its help says. *)
  let description =
    match problem, description with
    | None, _ -> description
    | Some _, None -> problem
    | Some problem, Some description -> Some (problem ^ ". " ^ description)
  in
  let* kind = decode_field_kind ~full_key json in
  let* secret = required_bool_field json "secret" in
  let* writable = required_bool_field json "writable" in
  let* raw_val = required_member json "current_value" in
  let is_secret = secret || is_secret_kind kind in
  let* value = decode_written_value ~kind ~secret raw_val in
  let* default_value =
    if not (has_field json "default_value") then Ok None
    else
      match member "default_value" json with
      | `Null -> Ok None
      | `String s when is_secret ->
          if is_safe_secret_default_display s then Ok None
          else
            Error
              "secret redaction violation: raw string value is forbidden for secret field"
      | raw_def ->
          (* [Config_schema_projection] can emit descriptive text for non-numeric
             [default_value] rows when the registry default is not directly typed. *)
          let* dv =
            decode_field_value ~kind ~secret ~allow_display_string:true raw_def
          in
          Ok (Some dv)
  in
  let* provenance = decode_enum ~field:"provenance" provenance_of_string json in
  let* value_state =
    decode_enum ~field:"value_state" value_state_of_string json
  in
  let* shipped_value =
    if not (has_field json "shipped_value") then Ok None
    else
      match member "shipped_value" json with
      | `Null -> Ok None
      | raw_shipped ->
          let* sv = decode_written_value ~kind ~secret raw_shipped in
          Ok (Some sv)
  in
  let* reload_scope =
    decode_enum ~field:"reload_scope" Shared_types.Config_reload_scope.of_string json
  in
  let field =
    {
      table;
      key;
      full_key;
      label;
      env;
      description;
      kind;
      value;
      default_value;
      provenance;
      value_state;
      shipped_value;
      reload_scope;
      secret = secret || is_secret_kind kind;
      writable;
    }
  in
  Ok (field, Option.map (fun meta -> (full_key, meta)) meta)

let strip_quotes s =
  let t = String.trim s in
  let len = String.length t in
  if
    len >= 2
    && ((t.[0] = '"' && t.[len - 1] = '"') || (t.[0] = '\'' && t.[len - 1] = '\''))
  then String.sub t 1 (len - 2)
  else t

let split_dotted_segments raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  if len = 0 then []
  else
    let buf = Buffer.create len in
    let acc = ref [] in
    let in_dq = ref false in
    let in_sq = ref false in
    let escaped = ref false in
    for i = 0 to len - 1 do
      let c = trimmed.[i] in
      if !escaped then (
        Buffer.add_char buf c;
        escaped := false)
      else if !in_dq then (
        Buffer.add_char buf c;
        if c = '\\' then escaped := true else if c = '"' then in_dq := false)
      else if !in_sq then (
        Buffer.add_char buf c;
        if c = '\'' then in_sq := false)
      else
        match c with
        | '"' ->
            in_dq := true;
            Buffer.add_char buf c
        | '\'' ->
            in_sq := true;
            Buffer.add_char buf c
        | '.' ->
            acc := strip_quotes (Buffer.contents buf) :: !acc;
            Buffer.clear buf
        | _ -> Buffer.add_char buf c
    done;
    acc := strip_quotes (Buffer.contents buf) :: !acc;
    List.rev !acc

(* Settings keeps the context limit in a Keeper's own file and the order
   chosen while creating a Keeper. *)
let decode_field_left_to_settings target json =
  let* table = required_string_field json "table" in
  match split_dotted_segments table, target with
  | "keeper" :: _, (Target_runtime | Target_keeper _ | Target_keeper_create)
  | "runtime" :: "assignments" :: _, Target_keeper_create ->
      Result.map Option.some (decode_schema_field_with_meta json)
  | _, (Target_runtime | Target_keeper _ | Target_keeper_create) -> Ok None

let decode_schema_section_with_meta target json =
  let* id = required_nonblank_string json "id" in
  let* home =
    match section_home_of_string id with
    | Some home -> Ok home
    | None -> Error (Printf.sprintf "unknown config category id %S" id)
  in
  let* title = required_nonblank_string json "title" in
  let* field_items = required_list_field json "fields" in
  let* category, decoded =
    match home with
    | Settings category ->
        let* decoded =
          decode_list "fields" decode_schema_field_with_meta field_items
        in
        Ok (category, decoded)
    | Models_screen ->
        let* left =
          decode_list "fields" (decode_field_left_to_settings target) field_items
        in
        Ok (Cat_keepers_companies, List.filter_map Fun.id left)
  in
  let fields = List.map fst decoded in
  let metas = List.filter_map snd decoded in
  Ok ({ id; category; title; fields }, metas)

let decode_target json =
  match required_member json "target" with
  | Error _ as err -> err
  | Ok (`String "runtime") -> Ok Target_runtime
  | Ok (`String "keeper_create") -> Ok Target_keeper_create
  | Ok (`String s) when String.starts_with ~prefix:"keeper:" s ->
      let name = String.trim (String.sub s 7 (String.length s - 7)) in
      if String.equal name "" then
        Error "keeper config target must specify a non-empty keeper name"
      else Ok (Target_keeper name)
  | Ok (`Assoc _ as obj) -> (
      let* kind = required_nonblank_string obj "kind" in
      match kind with
      | "runtime" | "runtime_toml" -> Ok Target_runtime
      | "keeper" | "keeper_toml" ->
          let* keeper = required_nonblank_string obj "keeper" in
          Ok (Target_keeper keeper)
      | "keeper_create" -> Ok Target_keeper_create
      | other -> Error (Printf.sprintf "unknown config target kind %S" other))
  | Ok bad -> field_type_error "target" "a config target string or object" bad

let decode_config_schema_with_meta json =
  let* _, body = unwrap_v2_or_raw json in
  let* target = decode_target body in
  let* keeper = optional_nonblank_string body "keeper" in
  let* file_exists = required_bool_field body "file_exists" in
  let* file_sha256 = required_nonblank_string body "file_sha256" in
  let* cat_items = required_list_field body "categories" in
  let* decoded =
    decode_list "categories" (decode_schema_section_with_meta target) cat_items
  in
  let sections = List.map fst decoded in
  let metas = List.concat_map snd decoded in
  Ok ({ target; keeper; file_exists; file_sha256; sections }, metas)

let decode_config_schema json =
  Result.map fst (decode_config_schema_with_meta json)

let title_case_key raw =
  let clean = strip_quotes raw in
  let parts =
    String.split_on_char '_' clean
    |> List.concat_map (String.split_on_char '-')
    |> List.filter (fun s -> not (String.equal s ""))
  in
  match parts with
  | [] -> clean
  | _ ->
      List.map
        (fun w ->
          let lw = String.lowercase_ascii w in
          match lw with
          | "api" | "url" | "ssh" | "tts" | "stt" | "ui" | "cli" | "id" | "tls"
          | "http" | "mcp" | "vm" | "gc" | "ms" ->
              String.uppercase_ascii lw
          | _ -> String.capitalize_ascii lw)
        parts
      |> String.concat " "

let field_leaf_label ~lang (f : schema_field) =
  let pick ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let clean_key = strip_quotes f.key in
  match String.lowercase_ascii clean_key with
  | "endpoint" | "endpoint_url" | "base_url" | "base-url" ->
      pick ~ko:"엔드포인트 URL" ~en:"Endpoint URL"
  | "timeout-s" | "timeout_s" | "request-timeout-s" | "request_timeout_s" ->
      pick ~ko:"요청 타임아웃 (초)" ~en:"Request Timeout (s)"
  | "max-retries" | "max_retries" -> pick ~ko:"최대 재시도" ~en:"Max Retries"
  | "enabled" -> pick ~ko:"활성화" ~en:"Enabled"
  | "model" -> pick ~ko:"API 모델명" ~en:"API Model ID"
  | "max-output-tokens" | "max_output_tokens" ->
      pick ~ko:"최대 출력 토큰" ~en:"Max Output Tokens"
  | "temperature" -> pick ~ko:"온도 (Temperature)" ~en:"Temperature"
  | "host" -> pick ~ko:"호스트" ~en:"Host"
  | "port" -> pick ~ko:"포트" ~en:"Port"
  | "user" | "unix_user" -> pick ~ko:"계정" ~en:"User"
  | "max_sessions" -> pick ~ko:"최대 동시 세션" ~en:"Max Sessions"
  | "max-concurrent" | "max_concurrent" ->
      pick ~ko:"최대 동시 실행" ~en:"Max Concurrent"
  | "tts_provider" -> pick ~ko:"TTS 엔진" ~en:"TTS Provider"
  | "voice_id" -> pick ~ko:"음성 ID" ~en:"Voice ID"
  | "model_id" -> pick ~ko:"모델 ID" ~en:"Model ID"
  | "theme" -> pick ~ko:"테마" ~en:"Theme"
  | "locale" -> pick ~ko:"언어" ~en:"Locale"
  | "refresh_ms" -> pick ~ko:"갱신 주기 (ms)" ~en:"Refresh (ms)"
  | "activation_mode" -> pick ~ko:"활성화 모드" ~en:"Activation Mode"
  | "instructions" -> pick ~ko:"시스템 지시문" ~en:"Instructions"
  | "runtime" -> pick ~ko:"쓸 순서" ~en:"Order"
  | "max_context_override" ->
      pick ~ko:"컨텍스트 크기 (토큰)" ~en:"Context Size (tokens)"
  | "sandbox_profile" -> pick ~ko:"샌드박스 프로필" ~en:"Sandbox Profile"
  | "network_mode" -> pick ~ko:"네트워크 모드" ~en:"Network Mode"
  | "microvm_backend" -> pick ~ko:"microVM 백엔드" ~en:"microVM Backend"
  | "remote_endpoint" -> pick ~ko:"원격 SSH 엔드포인트" ~en:"Remote Endpoint"
  | "mention_targets" -> pick ~ko:"멘션 대상" ~en:"Mention Targets"
  | "board_interests" -> pick ~ko:"관심 Board" ~en:"Board Interests"
  | _ ->
      if
        not (String.equal f.label "")
        && not (String.equal f.label f.full_key)
        && not (String.contains f.label '.')
      then f.label
      else title_case_key clean_key

type patch_op =
  | Set_scalar of { table : string; key : string; value : string }
  | Set_int of { table : string; key : string; value : int }
  | Set_float of { table : string; key : string; value : float }
  | Set_bool of { table : string; key : string; value : bool }
  | Set_string_array of { table : string; key : string; values : string list }
  | Remove_key of { table : string; key : string }

type patch_request = {
  target : config_target;
  keeper_name : string option;
  expected_sha256 : string option;
  dry_run : bool;
  ops : patch_op list;
}

type diff_hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  header : string;
  lines : string list;
}

type patch_response = {
  applied : bool;
  dry_run : bool;
  target : string;
  changed : bool;
  before_sha256 : string;
  new_sha256 : string;
  snapshot_id : string option;
  snapshot_path : string option;
  reload_scope : reload_scope;
  diff_hunks : diff_hunk list;
  validation_warnings : string list;
}

let keeper_config_file name = Printf.sprintf "keepers/%s.toml" name

(* The request selects a Keeper, while the response names the file whose
   contents were compared. A save also returns a diff. *)
let is_keeper_preview ~name ~target (response : patch_response) =
  match target with
  | Target_keeper selected ->
      String.equal selected name
      && response.dry_run && not response.applied
      && String.equal response.target (keeper_config_file name)
      && response.diff_hunks <> []
  | Target_runtime | Target_keeper_create -> false

let encode_target = function
  | Target_runtime -> `String "runtime"
  | Target_keeper name -> `String ("keeper:" ^ name)
  | Target_keeper_create -> `String "keeper_create"

let encode_patch_op = function
  | Set_scalar { table; key; value } ->
      `Assoc
        [
          ("op", `String "set_scalar");
          ("table", `String table);
          ("key", `String key);
          ("value", `String value);
        ]
  | Set_int { table; key; value } ->
      `Assoc
        [
          ("op", `String "set_int");
          ("table", `String table);
          ("key", `String key);
          ("value", `Int value);
        ]
  | Set_float { table; key; value } ->
      `Assoc
        [
          ("op", `String "set_float");
          ("table", `String table);
          ("key", `String key);
          ("value", `Float value);
        ]
  | Set_bool { table; key; value } ->
      `Assoc
        [
          ("op", `String "set_bool");
          ("table", `String table);
          ("key", `String key);
          ("value", `Bool value);
        ]
  | Set_string_array { table; key; values } ->
      (* Server parses all set_* ops from the single ["value"] field. *)
      `Assoc
        [
          ("op", `String "set_string_array");
          ("table", `String table);
          ("key", `String key);
          ("value", `List (List.map (fun v -> `String v) values));
        ]
  | Remove_key { table; key } ->
      `Assoc
        [
          ("op", `String "remove_key");
          ("table", `String table);
          ("key", `String key);
        ]

let encode_patch_request req =
  let sha_json =
    match req.expected_sha256 with None -> `Null | Some s -> `String s
  in
  let keeper_field =
    match req.keeper_name with
    | None -> []
    | Some k -> [ ("keeper_name", `String k) ]
  in
  `Assoc
    ([
       ("target", encode_target req.target);
       ("expected_sha256", sha_json);
       ("dry_run", `Bool req.dry_run);
       ("ops", `List (List.map encode_patch_op req.ops));
     ]
    @ keeper_field)

let decode_diff_hunk json =
  let* old_start = required_nonnegative_int_field json "old_start" in
  let* old_count = required_nonnegative_int_field json "old_count" in
  let* new_start = required_nonnegative_int_field json "new_start" in
  let* new_count = required_nonnegative_int_field json "new_count" in
  let* header = required_string_field json "header" in
  let* lines = required_string_list json "lines" in
  Ok { old_start; old_count; new_start; new_count; header; lines }

let decode_patch_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* applied = required_bool_field body "applied" in
  let* dry_run = required_bool_field body "dry_run" in
  let* target = required_nonblank_string body "target" in
  let* changed = required_bool_field body "changed" in
  let* before_sha256 = required_nonblank_string body "before_sha256" in
  let* new_sha256 = required_nonblank_string body "new_sha256" in
  let* snapshot_id = optional_nonblank_string body "snapshot_id" in
  let* snapshot_path = optional_nonblank_string body "snapshot_path" in
  let* reload_scope =
    decode_enum ~field:"reload_scope" Shared_types.Config_reload_scope.of_string body
  in
  let* hunk_items = required_list_field body "diff_hunks" in
  let* diff_hunks = decode_list "diff_hunks" decode_diff_hunk hunk_items in
  let* validation_warnings =
    optional_string_list body "validation_warnings"
  in
  Ok
    {
      applied;
      dry_run;
      target;
      changed;
      before_sha256;
      new_sha256;
      snapshot_id;
      snapshot_path;
      reload_scope;
      diff_hunks;
      validation_warnings;
    }
