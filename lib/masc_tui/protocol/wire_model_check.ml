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

open Result.Syntax
let path = "/api/v1/runtime/models/check"

type request = { check_id : string; revision : string; steps : Wire_models.spec list }

let make ~revision steps = { check_id = Random_id.uuid_v7 (); revision; steps }

let body request : Yojson.Safe.t =
  `Assoc
    [
      ("check_id", `String request.check_id);
      ("expected_revision", `String request.revision);
      ("steps", Wire_models_write.steps_json request.steps);
    ]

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

module Reply = Runtime_model_check_result

let outcome (spec : Wire_models.spec) result =
  let* reply = result in
  if not (Reply.matches ~accounts:spec.accounts reply) then Error "account: outside this step"
  else
    match reply with
    | Answered { account; model; seconds } -> Ok (Answered { account; model; seconds })
    | Silent { account; code; message; detail } ->
        Ok (Silent { account; why = silence code; message; detail })
    | Refused items ->
        let+ refusals = decode_list "refusals" Wire_models_answer.refusal items in
        Cannot_be_asked refusals

let decode request ~event json =
  match event with
  | "step" ->
      let identity =
        Some { Reply.check_id = request.check_id; source_revision = request.revision }
      in
      let* { Reply.step; outcome = result } = Reply.read ~identity json in
      let* spec =
        List.nth_opt request.steps step
        |> Option.to_result ~none:"step: outside this check"
      in
      (* A bad outcome does not hide the replies for the other steps. *)
      let outcome =
        match outcome spec result with Ok value -> value | Error problem -> Unread problem
      in
      Ok { step; outcome }
  | other -> Error (Printf.sprintf "event: unknown value %S" other)
