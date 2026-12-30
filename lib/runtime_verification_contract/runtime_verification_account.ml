module Contract = Runtime_verification_contract
module Wire = Runtime_verification_wire

type request =
  { provider_account_id : string
  ; model : string
  ; effort : string option
  ; thinking : bool option
  }

type recorded = Made | Existing [@@deriving enumerate]

type outcome =
  | Recorded of recorded
  | Refused of { code : Runtime_verification_contract.code; message : string }

type t =
  { runtime_id : string
  ; selected_model : string
  ; observed_model : string option
  ; response : bool
  ; tool_called : bool
  ; tool_roundtrip : bool
  ; outcome : outcome
  }

let path = "/api/v1/setup/accounts/verify"

(* Retain the dashboard's allowance for setup and teardown. A transport
   timeout leaves the outcome unknown. It is never a provider verdict. *)
let reply_timeout_s = Contract.default_timeout_s +. 30.

let recorded_name = function Made -> "made" | Existing -> "existing"

let recorded_json ~runtime_id record =
  `Assoc [ "runtime_id", `String runtime_id; "record", `String (recorded_name record) ]
;;

let status_name receipt =
  let code = match receipt.outcome with
    | Recorded _ -> None
    | Refused { code; _ } -> Some code
  in
  Contract.status_name (Contract.status code)
;;

let code_name = Contract.code_name
open Result.Syntax

let request_json { provider_account_id; model; effort; thinking } =
  let or_null json = Option.fold ~none:`Null ~some:json in
  `Assoc
    [ "provider_account_id", `String provider_account_id
    ; "model", `String model
    ; "effort", or_null (fun effort -> `String effort) effort
    ; "thinking", or_null (fun switch -> `Bool switch) thinking
    ]
;;

let request_of_json json =
  let open Json_decode_fields in
  let* _ =
    object_fields
      ~context:"account check"
      ~required:[ "provider_account_id"; "model"; "effort"; "thinking" ]
      json
  in
  let* provider_account_id = required_string_field json "provider_account_id" in
  let* model = required_string_field json "model" in
  let* effort = required_nullable_string_field json "effort" in
  let* thinking = required_nullable_bool_field json "thinking" in
  Ok { provider_account_id; model; effort; thinking }
;;

let answer_json request ~verification ~runtime =
  `Assoc ["request", request_json request; "verification", verification; "runtime", runtime]
;;

let of_json ~expected json =
  let open Json_decode_fields in
  let* _ = object_fields ~context:"account check" ~required:["request"; "verification"; "runtime"] json in
  let* checked = required_member json "request" in
  let* checked = request_of_json checked in
  let* () =
    if String.equal checked.provider_account_id expected.provider_account_id
       && String.equal checked.model expected.model
       && Option.equal String.equal checked.effort expected.effort
       && Option.equal Bool.equal checked.thinking expected.thinking
    then Ok ()
    else Error "account check was for a different account or model selection"
  in
  let* verification = required_member json "verification" in
  let* report = Wire.member_of_json verification in
  let* runtime = required_member json "runtime" in
  let* outcome =
    match report.failure, runtime with
    | Some { code; message; detail = _ }, `Null -> Ok (Refused { code; message })
    | Some _, _ -> Error "a failed account check cannot record a runtime"
    | None, runtime ->
      let* _ = object_fields ~context:"recorded runtime" ~required:["runtime_id"; "record"] runtime in
      let* id = required_string_field runtime "runtime_id" in
      let* name = required_string_field runtime "record" in
      if not (String.equal id report.runtime_id)
      then Error "the recorded runtime differs from the verified runtime"
      else
        match List.find_opt (fun item -> String.equal (recorded_name item) name) all_of_recorded with
        | Some record -> Ok (Recorded record)
        | None -> Error "unknown runtime record outcome"
  in
  Ok { runtime_id = report.runtime_id
     ; selected_model = report.selected_model
     ; observed_model = report.observed_model
     ; response = report.response
     ; tool_called = report.tool_called
     ; tool_roundtrip = report.tool_roundtrip
     ; outcome }
;;
