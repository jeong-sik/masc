open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol

let is_secret_field (f : Wire_config.schema_field) =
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
  | Wire_config.Field_network_mode _
  | Wire_config.Field_string_list
  | Wire_config.Field_structured ->
      false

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

let reload_scope_of_wire (scope : Wire_config.reload_scope) : Form.reload_scope =
  scope

let summarize_structured_json ~lang : Yojson.Safe.t -> string = function
  | `Assoc kvs -> Say.resolve lang (Say.Common.keys_summary (List.length kvs))
  | `List xs -> Say.resolve lang (Say.Common.items_summary (List.length xs))
  | `Bool b -> if b then "true" else "false"
  | `Int n -> Int.to_string n
  | `Intlit s -> s
  | `Float f -> Printf.sprintf "%g" f
  | `String s -> Grapheme.truncate_to_width ~max_width:24 s
  | `Null -> "null"

let secret_form_value (v : Wire_config.field_value) =
  match v with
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
  | Wire_config.Val_string s when not (String.equal (String.trim s) "") ->
      Form.secret_val ~revealed:false "redacted"
  | Wire_config.Val_string _
  | Wire_config.Val_bool _
  | Wire_config.Val_int _
  | Wire_config.Val_float _
  | Wire_config.Val_string_list _
  | Wire_config.Val_structured _
  | Wire_config.Val_null ->
      Form.secret_val ~revealed:false ""

let form_value_of_wire_field ~lang (f : Wire_config.schema_field) =
  if is_secret_field f then secret_form_value f.value
  else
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
    | Wire_config.Field_enum allowed
    | Wire_config.Field_network_mode { options = allowed; _ } -> (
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
    | Wire_config.Field_secret -> secret_form_value f.value
    | Wire_config.Field_text -> (
        match f.value with
        | Wire_config.Val_string s -> Form.Multiline_val s
        | Wire_config.Val_null -> Form.Multiline_val ""
        | Wire_config.Val_bool b ->
            Form.Multiline_val (if b then "true" else "false")
        | Wire_config.Val_int n -> Form.Multiline_val (Int.to_string n)
        | Wire_config.Val_float x -> Form.Multiline_val (Printf.sprintf "%g" x)
        | Wire_config.Val_string_list xs ->
            Form.Multiline_val (String.concat ", " xs)
        | Wire_config.Val_structured j ->
            Form.Multiline_val (summarize_structured_json ~lang j)
        | Wire_config.Val_secret _ -> Form.secret_val ~revealed:false "redacted")
    | Wire_config.Field_string -> (
        match f.value with
        | Wire_config.Val_string s -> Form.Text_val s
        | Wire_config.Val_null -> Form.Text_val ""
        | Wire_config.Val_bool b ->
            Form.Text_val (if b then "true" else "false")
        | Wire_config.Val_int n -> Form.Text_val (Int.to_string n)
        | Wire_config.Val_float x -> Form.Text_val (Printf.sprintf "%g" x)
        | Wire_config.Val_string_list xs ->
            Form.Text_val (String.concat ", " xs)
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
