open Wire_models
open Wire_models_write
open Json_decode_fields

type place = { owner : owner option; step : int option }
type named = Order_name | Account_name | Model_name of { service : string }
type places = { orders : string list; jobs : string list; seats : media_seat list }

let owners { orders; jobs; seats } =
  List.concat
    [
      List.map (fun name -> In_order name) orders;
      List.map (fun name -> In_job name) jobs;
      List.map (fun seat -> In_seat seat) seats;
    ]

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
      decisions : string list;
      default : bool;
      spare : bool;
    }
  | Order_exists of { order : string }
  | Order_absent of { order : string }
  | Model_in_use of { service : string; model : string; places : places }
  | Differs_only_in_case of { named : named; name : string; known : string }
  | Already_connected of { account : string }
  | Login_not_finished
  | Not_on_this_computer of { missing : string }
  | Not_a_key
  | Key_refused
  | Not_a_model_server of { detail : string }
  | Invalid of { message : string }

type connected = { account : string; places : places }

type answer =
  | Saved of {
      revision : string;
      undo : undo option;
      keys_left : string list;
      warnings : string list;
      connected : connected option;
    }
  | Refused of refusal list
  | Revision_conflict

open Result.Syntax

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

let places json =
  let* orders = require_string_list json "orders" in
  let* jobs = require_string_list json "jobs" in
  let* tokens = require_string_list json "seats" in
  let* seats = decode_list "seats" (token_of ~field:"seats" seat_of_token) tokens in
  Ok { orders; jobs; seats }

let efforts json key =
  let* tokens = require_string_list json key in
  decode_list key (token_of ~field:key effort_of_token) tokens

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
      let* takes = efforts json "takes" in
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
      let* decisions = require_string_list json "decisions" in
      Ok (Order_in_use { order; keepers; decisions; default; spare })
  | "order_exists" ->
      let* order = required_string_field json "order" in
      Ok (Order_exists { order })
  | "order_absent" ->
      let* order = required_string_field json "order" in
      Ok (Order_absent { order })
  | "model_in_use" ->
      let* service = required_string_field json "service" in
      let* model = required_string_field json "model" in
      let* places = places json in
      Ok (Model_in_use { service; model; places })
  | "differs_only_in_case" ->
      let* named = named json in
      let* name = required_string_field json "name" in
      let* known = required_string_field json "known" in
      Ok (Differs_only_in_case { named; name; known })
  | "already_connected" ->
      let* account = required_string_field json "account" in
      Ok (Already_connected { account })
  | "login_not_finished" -> Ok Login_not_finished
  | "not_on_this_computer" ->
      let* missing = required_string_field json "missing" in
      Ok (Not_on_this_computer { missing })
  | "not_a_key" -> Ok Not_a_key
  | "key_refused" -> Ok Key_refused
  | "not_a_model_server" ->
      let* detail = required_string_field json "detail" in
      Ok (Not_a_model_server { detail })
  | "invalid" ->
      let* message = required_string_field json "message" in
      Ok (Invalid { message })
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
    | Order_absent _ | Model_in_use _ | Differs_only_in_case _ | Already_connected _
    | Login_not_finished | Not_on_this_computer _ | Not_a_key | Key_refused
    | Not_a_model_server _ | Invalid _ ) as refusal ->
      refusal

let undo json =
  let* stated = required_member json "undo" in
  match stated with
  | `Null -> Ok None
  | _ ->
      let* changes = required_list_field json "undo" in
      Ok (Some (undo_of_answer changes))

let identifier json key =
  let* value = required_nonempty_string_field json key in
  if String.equal value (String.trim value) then Ok value
  else Error (key ^ ": expected a nonblank identifier without surrounding spaces")

let account json =
  let* account = identifier json "account" in
  let* places = places json in
  Ok { account; places }

let connected changes json =
  match changes with
  | Edit _ | Undo _ -> Ok None
  | Connect { along = []; _ } -> Result.map Option.some (account json)
  | Connect { along = _ :: _; _ } -> (
      let* items = required_list_field json "accounts" in
      let* accounts = decode_list "accounts" account items in
      match accounts with
      | [ account ] -> Ok (Some account)
      | [] | _ :: _ :: _ ->
          Error (Printf.sprintf "accounts: %d instead of one" (List.length accounts)))

let confirm { expected_revision; changes; connection_id } json revision =
  let has key = match json with `Assoc fields -> List.mem_assoc key fields | _ -> false in
  let* ok = required_bool_field json "ok" in
  if not ok || has "error" || has "code" then Error "the server did not confirm the save"
  else
    match changes, connection_id with
    | (Edit _ | Undo _), None ->
        if List.exists has [ "connection_id"; "account"; "accounts" ] then
          Error "unexpected connection receipt"
        else Ok ()
    | Connect { along; _ }, Some id ->
        let* received = identifier json "connection_id" in
        let* source = identifier json "expected_revision" in
        if not (String.equal received id && String.equal source expected_revision) then
          Error "the connection receipt belongs to another request or file"
        else if String.equal source revision then Error "the new account did not change the file"
        else if (if List.is_empty along then has "accounts"
                 else List.exists has [ "account"; "orders"; "jobs"; "seats" ]) then
          Error "unexpected connection receipt shape"
        else Ok ()
    | Connect _, None | (Edit _ | Undo _), Some _ -> Error "missing or unexpected connection id"

let decode_saved ({ changes; _ } as submission : submission) ~status json =
  let* () = if status = 200 then Ok () else Error "unexpected model save status" in
  let* revision = identifier json "revision" in
  let* () = confirm submission json revision in
  let* undo = undo json in
  let* keys_left = require_string_list json "keys_left" in
  let* warnings = require_string_list json "warnings" in
  let* connected = connected changes json in
  Ok (Saved { revision; undo; keys_left; warnings; connected })

(* A revision conflict can cause a new write. Only a definite refusal of this
   request may enter that path. The server omits [ok] on a refusal. *)
let decode_declined ~status json =
  let* code = required_string_field json "code" in
  let* message = required_string_field json "error" in
  let refusal_fields extra =
    let* fields =
      object_fields ~context:"model settings refusal" ~required:("code" :: "error" :: extra)
        ~optional:[ "ok" ] json
    in
    let refused = match List.assoc_opt "ok" fields with None | Some (`Bool false) -> true | _ -> false in
    if refused && String.trim message <> "" then Ok () else Error "inconsistent model refusal"
  in
  match status, code with
  | 409, "revision_conflict" ->
      let* () = refusal_fields [] in
      Ok Revision_conflict
  | 400, "model_settings_refused" ->
      let* () = refusal_fields [ "refusals" ] in
      let* items = required_list_field json "refusals" in
      let* refusals = decode_list "refusals" refusal items in
      if List.is_empty refusals then Error "missing model refusal" else Ok (Refused refusals)
  | _ -> Error "unexpected status or code for a model refusal"
