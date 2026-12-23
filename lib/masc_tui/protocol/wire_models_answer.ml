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
  | Count_missing of { account : string }
  | Deadline_missing of { account : string }
  | Limit_missing of { job : string }
  | Answer_form_unstated of { place : place; service : string; model : string }
  | Service_does_no_jobs of { place : place; service : string; model : string }
  | Cannot_judge of { place : place; service : string; model : string }
  | Reads_no_images of { place : place; model : string }
  | Makes_no_images of { place : place; model : string }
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
      jobs : string list;
      seats : media_seat list;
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
  let* job = optional_string_field json "job" in
  let* seat = optional_string_field json "seat" in
  let* step = optional_int_field json "step" in
  let* owner =
    match order, job, seat with
    | Some order, None, None -> Ok (Some (In_order order))
    | None, Some job, None -> Ok (Some (In_job job))
    | None, None, Some seat ->
        let* seat = token_of ~field:"seat" seat_of_token seat in
        Ok (Some (In_seat seat))
    | None, None, None -> Ok None
    | Some _, Some _, _ | Some _, None, Some _ | None, Some _, Some _ ->
        Error "a refusal names more than one of order, job and seat"
  in
  Ok { owner; step }

(* The step that is refused, and what it calls. *)
let called json =
  let* place = place json in
  let* service = required_string_field json "service" in
  let* model = required_string_field json "model" in
  Ok (place, service, model)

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
      let* place, service, model = called json in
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
  | "count_missing" ->
      let* account = required_string_field json "account" in
      Ok (Count_missing { account })
  | "deadline_missing" ->
      let* account = required_string_field json "account" in
      Ok (Deadline_missing { account })
  | "limit_missing" ->
      let* job = required_string_field json "job" in
      Ok (Limit_missing { job })
  | "answer_form_unstated" ->
      let* place, service, model = called json in
      Ok (Answer_form_unstated { place; service; model })
  | "service_does_no_jobs" ->
      let* place, service, model = called json in
      Ok (Service_does_no_jobs { place; service; model })
  | "cannot_judge" ->
      let* place, service, model = called json in
      Ok (Cannot_judge { place; service; model })
  | "reads_no_images" ->
      let* place, _, model = called json in
      Ok (Reads_no_images { place; model })
  | "makes_no_images" ->
      let* place, _, model = called json in
      Ok (Makes_no_images { place; model })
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
      let* jobs = require_string_list json "jobs" in
      let* tokens = require_string_list json "seats" in
      let* seats = decode_list "seats" (token_of ~field:"seats" seat_of_token) tokens in
      Ok (Model_in_use { service; model; orders; jobs; seats })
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
  | Answer_form_unstated it -> Answer_form_unstated { it with place = now it.place }
  | Service_does_no_jobs it -> Service_does_no_jobs { it with place = now it.place }
  | Cannot_judge it -> Cannot_judge { it with place = now it.place }
  (* A seat has one step, and no number. *)
  | ( Reads_no_images _ | Makes_no_images _ | Count_missing _ | Deadline_missing _
    | Limit_missing _ | Accounts_undecided _ | Order_in_use _ | Order_exists _
    | Order_absent _ | Model_in_use _ | Differs_only_in_case _ | Invalid _ ) as refusal ->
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
