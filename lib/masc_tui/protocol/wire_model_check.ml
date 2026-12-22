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

type event = { step : int; outcome : outcome }

let ( let* ) = Result.bind
let path = "/api/v1/runtime/models/check"
let body steps : Yojson.Safe.t = `Assoc [ ("steps", Wire_models_write.steps_json steps) ]

(* The server has more of these, and says each of them in its message. *)
let silence = function
  | "client_not_started" -> Client_missing
  | "client_not_authenticated" -> Signed_out
  | "provider_auth_refused" -> Not_allowed
  | "missing_credential" | "invalid_credential" | "key_refused" -> Key_refused
  | "quota_exhausted" | "rate_limited" -> Used_up
  | "model_not_found" -> No_such_model
  | "provider_unreachable" -> Unreachable
  | "timed_out" -> Timed_out
  | "tool_not_called" | "tool_result_not_consumed" -> Tools_unused
  | "check_not_started" -> Not_started
  | _ -> Unnamed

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
      let* outcome = outcome json in
      Ok { step; outcome }
  | other -> Error (Printf.sprintf "event: unknown value %S" other)
