open Json_decode_fields
open Wire_common
open Result.Syntax

let runtime_params_path = Runtime_params_graphql_query.get_path
let runtime_param_set_path = "/api/v1/runtime/params/set"
let runtime_param_clear_path = "/api/v1/runtime/params/clear"

type runtime_param_item = {
  key : string;
  current : Yojson.Safe.t;
  default : Yojson.Safe.t;
  has_override : bool;
  description : string option;
  value_type : string option;
  choices : string list;
}

type runtime_params_snapshot = {
  parameters : runtime_param_item list;
}

let encode_runtime_param_set ~param_key ~value =
  `Assoc [ ("param_key", `String (String.trim param_key)); ("value", value) ]

let encode_runtime_param_clear ~param_key =
  `Assoc [ ("param_key", `String (String.trim param_key)) ]

(* The TUI keeps a param value as JSON: the list prints it and the set form
   starts from it, and a write sends JSON back. A JSON null is GraphQL null. *)
let decode_runtime_param_value ~label = function
  | None -> Ok `Null
  | Some (Runtime_params_graphql_t.RuntimeParamIntValue v) ->
      Ok (`Int v.int_value)
  | Some (Runtime_params_graphql_t.RuntimeParamFloatValue v) ->
      Ok (`Float v.float_value)
  | Some (Runtime_params_graphql_t.RuntimeParamBoolValue v) ->
      Ok (`Bool v.bool_value)
  | Some (Runtime_params_graphql_t.RuntimeParamTextValue v) ->
      Ok (`String v.text_value)
  | Some (Runtime_params_graphql_t.RuntimeParamStructuredValue v) -> (
      try Ok (Yojson.Safe.from_string v.json)
      with Yojson.Json_error detail ->
        Error
          (Printf.sprintf "runtimeParams[].%s is not JSON: %s" label detail))

let decode_runtime_param_item (item : Runtime_params_graphql_t.runtime_param) =
  let* key =
    let trimmed = String.trim item.key in
    if String.equal trimmed "" then
      Error "runtimeParams[].key must not be blank"
    else Ok trimmed
  in
  let* current = decode_runtime_param_value ~label:"current" item.current in
  let* default = decode_runtime_param_value ~label:"default" item.default in
  let description, value_type, choices =
    match item.meta with
    | None -> (None, None, [])
    | Some meta ->
        ( nonblank_opt_str (Some meta.description),
          nonblank_opt_str (Some meta.value_type),
          meta.choices )
  in
  Ok
    {
      key;
      current;
      default;
      has_override = item.has_override;
      description;
      value_type;
      choices;
    }

let decode_runtime_params json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Runtime_params_graphql_t.query_root) =
    try
      Ok
        (Runtime_params_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("runtimeParams GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("runtimeParams GraphQL JSON error: " ^ msg)
  in
  let* parameters =
    decode_list "runtimeParams" decode_runtime_param_item
      root.Runtime_params_graphql_t.runtime_params
  in
  Ok { parameters }
