open Wire_models
open Wire_models_write
open Json_decode_fields

type place = { owner : owner option; step : int option }
type named = Order_name | Account_name | Model_name of { service : string }

type refusal =
  | Unknown_service of { place : place; service : string }
  | Unknown_window of { place : place; service : string; model : string }
  | Effort_not_taken of { place : place; takes : effort list }
  | Window_too_small of { place : place; window : int; floor : int }
  | Request_refused of { place : place; detail : string }
  | Nobody_answers of { place : place }
  | Accounts_undecided of { service : string; accounts : string list }
  | Order_in_use of {
      order : string;
      keepers : string list;
      default : bool;
      spare : bool;
      fusion_seats : string list;
    }
  | Order_exists of { order : string }
  | Order_absent of { order : string }
  | Model_in_use of {
      service : string;
      model : string;
      orders : string list;
    }
  | Differs_only_in_case of { named : named; name : string; known : string }
  | Invalid of { path : string; message : string }

type answer =
  | Saved of { revision : string; undo : undo option; warnings : string list }
  | Refused of refusal list
  | Revision_conflict

let ( let* ) = Result.bind

let token_of ~field of_token token =
  match of_token token with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: unknown value %S" field token)

let place json =
  let* order = optional_string_field json "order" in
  let* step = optional_int_field json "step" in
  Ok { owner = Option.map (fun order -> In_order order) order; step }

let named json =
  let* kind = required_string_field json "kind" in
  match kind with
  | "order" -> Ok Order_name
  | "account" -> Ok Account_name
  | "model" ->
      let* service = required_string_field json "service" in
      Ok (Model_name { service })
  | other -> Error (Printf.sprintf "kind: unknown value %S" other)

let refusal json =
  let* code = required_string_field json "code" in
  match code with
  | "unknown_service" ->
      let* place = place json in
      let* service = required_string_field json "service" in
      Ok (Unknown_service { place; service })
  | "unknown_window" ->
      let* place = place json in
      let* service = required_string_field json "service" in
      let* model = required_string_field json "model" in
      Ok (Unknown_window { place; service; model })
  | "effort_not_taken" ->
      let* place = place json in
      let* tokens = require_string_list json "takes" in
      let* takes =
        decode_list "takes" (token_of ~field:"takes" effort_of_token) tokens
      in
      Ok (Effort_not_taken { place; takes })
  | "window_too_small" ->
      let* place = place json in
      let* window = required_int_field json "window" in
      let* floor = required_int_field json "floor" in
      Ok (Window_too_small { place; window; floor })
  | "request_refused" ->
      let* place = place json in
      let* detail = required_string_field json "detail" in
      Ok (Request_refused { place; detail })
  | "nobody_answers" ->
      let* place = place json in
      Ok (Nobody_answers { place })
  | "accounts_undecided" ->
      let* service = required_string_field json "service" in
      let* accounts = require_string_list json "accounts" in
      Ok (Accounts_undecided { service; accounts })
  | "order_in_use" ->
      let* order = required_string_field json "order" in
      let* keepers = require_string_list json "keepers" in
      let* default = required_bool_field json "default" in
      let* spare = required_bool_field json "spare" in
      let* fusion_seats = require_string_list json "fusion_seats" in
      Ok (Order_in_use { order; keepers; default; spare; fusion_seats })
  | "order_exists" ->
      let* order = required_string_field json "order" in
      Ok (Order_exists { order })
  | "order_absent" ->
      let* order = required_string_field json "order" in
      Ok (Order_absent { order })
  | "model_in_use" ->
      let* service = required_string_field json "service" in
      let* model = required_string_field json "model" in
      let* orders = require_string_list json "orders" in
      Ok (Model_in_use { service; model; orders })
  | "differs_only_in_case" ->
      let* named = named json in
      let* name = required_string_field json "name" in
      let* known = required_string_field json "known" in
      Ok (Differs_only_in_case { named; name; known })
  | "invalid" ->
      let* path = required_string_field json "path" in
      let* message = required_string_field json "message" in
      Ok (Invalid { path; message })
  | other -> Error (Printf.sprintf "refusals: unknown code %S" other)

let renumber number refusal =
  let now place =
    match place with
    | { owner = Some owner; step = Some step } ->
        { owner = Some owner; step = Some (number owner step) }
    | { owner = None; _ } | { step = None; _ } -> place
  in
  match refusal with
  | Unknown_service it -> Unknown_service { it with place = now it.place }
  | Unknown_window it -> Unknown_window { it with place = now it.place }
  | Effort_not_taken it -> Effort_not_taken { it with place = now it.place }
  | Window_too_small it -> Window_too_small { it with place = now it.place }
  | Request_refused it -> Request_refused { it with place = now it.place }
  | Nobody_answers { place } -> Nobody_answers { place = now place }
  | ( Accounts_undecided _ | Order_in_use _ | Order_exists _ | Order_absent _
    | Model_in_use _ | Differs_only_in_case _ | Invalid _ ) as refusal ->
      refusal

let undo json =
  let* stated = required_member json "undo" in
  match stated with
  | `Null -> Ok None
  | _ ->
      let* changes = required_list_field json "undo" in
      Ok (Some (undo_of_answer changes))

let decode_saved json =
  let* revision = required_string_field json "revision" in
  let* undo = undo json in
  let* warnings = require_string_list json "warnings" in
  Ok (Saved { revision; undo; warnings })

let decode_declined json =
  let* code = required_string_field json "code" in
  match code with
  | "revision_conflict" -> Ok Revision_conflict
  | "model_settings_refused" ->
      let* items = required_list_field json "refusals" in
      let* refusals = decode_list "refusals" refusal items in
      Ok (Refused refusals)
  | other -> Error (Printf.sprintf "code: unknown value %S" other)
