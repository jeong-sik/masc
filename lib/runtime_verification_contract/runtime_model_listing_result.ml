open Result.Syntax
open Json_decode_fields

type identity =
  { account : string
  ; listing_id : string
  ; source_revision : string
  }

type model =
  { model : string
  ; window : int option
  ; takes_tools : bool option
  ; takes_images : bool option
  ; efforts : string list option
  ; thinking_switch : bool
  }

let request { account; listing_id; source_revision } : Yojson.Safe.t =
  `Assoc
    [ "account", `String account
    ; "listing_id", `String listing_id
    ; "expected_revision", `String source_revision
    ]
;;

let receipt { account; listing_id; source_revision } =
  [ "ok", `Bool true
  ; "account", `String account
  ; "listing_id", `String listing_id
  ; "source_revision", `String source_revision
  ]
;;

let distinct names =
  List.length (List.sort_uniq String.compare names) = List.length names
;;

let levels json =
  let* value = required_member json "efforts" in
  match value with
  | `Null -> Ok None
  | _ ->
    let* names = require_string_list json "efforts" in
    if distinct names && List.for_all (fun name -> String.trim name <> "") names
    then Ok (Some names)
    else Error "invalid model effort names"
;;

let model_of_json json =
  let* _ =
    object_fields
      ~context:"listed model"
      ~required:[ "model"; "window"; "takes_tools"; "takes_images"; "efforts"; "thinking_switch" ]
      json
  in
  let* model = required_string_field json "model" in
  let* window = required_nullable_int_field json "window" in
  let* takes_tools = required_nullable_bool_field json "takes_tools" in
  let* takes_images = required_nullable_bool_field json "takes_images" in
  let* efforts = levels json in
  let* thinking_switch = required_bool_field json "thinking_switch" in
  if String.trim model = "" || Option.fold ~none:false ~some:(fun value -> value <= 0) window
  then Error "invalid listed model name or context window"
  else Ok { model; window; takes_tools; takes_images; efforts; thinking_switch }
;;

let read identity json =
  let expected = receipt identity in
  let* fields =
    object_fields
      ~context:"model listing"
      ~required:("models" :: List.map fst expected)
      json
  in
  if not (List.for_all (fun (key, value) -> List.assoc_opt key fields = Some value) expected)
  then Error "the reply does not confirm this model listing"
  else (
    let* items = required_list_field json "models" in
    let* models = decode_list "models" model_of_json items in
    if distinct (List.map (fun row -> row.model) models)
    then Ok models
    else Error "duplicate model name in listing")
;;
