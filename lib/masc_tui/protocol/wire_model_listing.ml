open Wire_models
open Json_decode_fields

type model = {
  model : string;
  window : int option;
  takes_tools : bool option;
  takes_images : bool option;
  efforts : effort list option;
  thinking_switch : bool;
}

type answer = Models of model list | Declined of Wire_models_answer.refusal list

open Result.Syntax
let path = "/api/v1/runtime/models/listed"
let body ~account : Yojson.Safe.t = `Assoc [ ("account", `String account) ]

let efforts json =
  let* stated = required_member json "efforts" in
  match stated with
  | `Null -> Ok None
  | _ -> Result.map Option.some (Wire_models_answer.efforts json "efforts")

let model json =
  let* model = required_string_field json "model" in
  let* window = required_nullable_int_field json "window" in
  let* takes_tools = required_nullable_bool_field json "takes_tools" in
  let* takes_images = required_nullable_bool_field json "takes_images" in
  let* efforts = efforts json in
  let* thinking_switch = required_bool_field json "thinking_switch" in
  Ok { model; window; takes_tools; takes_images; efforts; thinking_switch }

let decode ~status json =
  let* () = if status = 200 then Ok () else Error "unexpected model listing status" in
  let* items = required_list_field json "models" in
  let* models = decode_list "models" model items in
  Ok (Models models)

let decode_declined ~status json =
  let* answer = Wire_models_answer.decode_declined ~status json in
  match answer with
  | Refused refusals -> Ok (Declined refusals)
  | Saved _ | Revision_conflict -> Error "code: nothing was to be saved"
