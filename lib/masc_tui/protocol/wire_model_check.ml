open Json_decode_fields

type silence =
  | Client_missing
  | Signed_out
  | Not_allowed
  | Key_refused
  | Used_up
  | No_such_model
  | Unreachable
  | Timed_out
  | Tools_unused
  | Not_started
  | Unnamed

type outcome =
  | Answered of { account : string; model : string option; seconds : float }
  | Silent of {
      account : string;
      why : silence;
      message : string;
      detail : string option;
    }
  | Cannot_be_asked of Wire_models_answer.refusal list
  | Unread of string

type event = { step : int; outcome : outcome }

let ( let* ) = Result.bind
let path = "/api/v1/runtime/models/check"
let body steps : Yojson.Safe.t = `Assoc [ ("steps", Wire_models_write.steps_json steps) ]

(* The server's word when it could not begin to ask, so nothing was verified and
   {!Runtime_verification_contract} has no code for it. *)
let not_started = "check_not_started"

let silence said =
  match Runtime_verification_contract.find_code said with
  | Some Client_not_started -> Client_missing
  | Some Client_not_authenticated -> Signed_out
  | Some Provider_auth_refused -> Not_allowed
  | Some (Missing_credential | Invalid_credential | Key_refused) -> Key_refused
  | Some (Quota_exhausted | Rate_limited) -> Used_up
  | Some Model_not_found -> No_such_model
  | Some Provider_unreachable -> Unreachable
  | Some Timed_out -> Timed_out
  | Some (Tool_not_called | Tool_result_not_consumed) -> Tools_unused
  | Some
      ( Unsupported_runtime
      | Tools_not_declared
      | Invalid_configuration
      | Account_not_authorized
      | Provider_overloaded
      | Provider_rejected
      | Empty_response
      | Model_unreported ) ->
      Unnamed
  | None -> if String.equal said not_started then Not_started else Unnamed

let outcome json =
  let* answered = required_bool_field json "answered" in
  let* account = required_nullable_string_field json "account" in
  match answered, account with
  | true, Some account ->
      let* model = required_nullable_string_field json "model" in
      let* seconds = required_nullable_float_field json "seconds" in
      let* seconds = Option.to_result ~none:"seconds: missing for an answer" seconds in
      Ok (Answered { account; model; seconds })
  | true, None -> Error "account: missing for an answer"
  | false, Some account ->
      let* code = required_string_field json "code" in
      let* message = required_string_field json "message" in
      let* detail = required_nullable_string_field json "detail" in
      Ok (Silent { account; why = silence code; message; detail })
  | false, None ->
      let* items = required_list_field json "refusals" in
      let* refusals = decode_list "refusals" Wire_models_answer.refusal items in
      Ok (Cannot_be_asked refusals)

let decode ~event json =
  match event with
  | "step" ->
      let* step = required_nonnegative_int_field json "step" in
      (* What comes for the other steps is still told. *)
      let outcome =
        match outcome json with Ok outcome -> outcome | Error problem -> Unread problem
      in
      Ok { step; outcome }
  | other -> Error (Printf.sprintf "event: unknown value %S" other)
