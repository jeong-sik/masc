open Json_decode_fields

type model = { model : string; window : int option; takes_tools : bool option }

let ( let* ) = Result.bind
let path = "/api/v1/runtime/models/listed"
let body ~account : Yojson.Safe.t = `Assoc [ ("account", `String account) ]

let model json =
  let* model = required_string_field json "model" in
  let* window = required_nullable_int_field json "window" in
  let* takes_tools = required_nullable_bool_field json "takes_tools" in
  Ok { model; window; takes_tools }

let decode json =
  let* items = required_list_field json "models" in
  decode_list "models" model items
