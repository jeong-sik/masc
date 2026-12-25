type t =
  | Empty_audio
  | Invalid_hints of string
  | Not_set_up of string
  | Services_failed of string

let of_transcription_error (error : Voice_bridge.transcription_error) =
  let reason = Voice_bridge.transcription_error_to_string error in
  match error with
  | Configuration_invalid _ | Not_configured | Stt_not_configured | No_enabled_endpoints ->
    Not_set_up reason
  | Endpoints_failed _ -> Services_failed reason
;;

let empty_audio_code = "empty_audio"
let invalid_hints_code = "invalid_hints"
let not_set_up_code = "not_set_up"
let services_failed_code = "services_failed"

let code = function
  | Empty_audio -> empty_audio_code
  | Invalid_hints _ -> invalid_hints_code
  | Not_set_up _ -> not_set_up_code
  | Services_failed _ -> services_failed_code
;;

let message = function
  | Empty_audio -> "empty audio body"
  | Invalid_hints reason | Not_set_up reason | Services_failed reason -> reason
;;

let to_json failure =
  `Assoc [ "error", `String (message failure); "code", `String (code failure) ]
;;

let of_json json =
  let open Option.Syntax in
  let* code = Json_util.get_string json "code" in
  let* reason = Json_util.get_string json "error" in
  if String.equal code empty_audio_code then Some Empty_audio
  else if String.equal code invalid_hints_code then Some (Invalid_hints reason)
  else if String.equal code not_set_up_code then Some (Not_set_up reason)
  else if String.equal code services_failed_code then Some (Services_failed reason)
  else None
;;
