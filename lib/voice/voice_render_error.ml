type t =
  | Empty_message
  | No_tts_configured
  | Invalid_configuration
  | Clip_unavailable
  | Provider of Voice_bridge_transport.tts_failure

let fields = function
  | Empty_message -> "empty_message", "Voice rendering needs a message"
  | No_tts_configured -> "no_tts_configured", "No HTTP TTS endpoint with a model is configured"
  | Invalid_configuration -> "invalid_configuration", "The voice configuration could not be read"
  | Clip_unavailable -> "clip_unavailable", "The rendered clip could not be stored or read"
  | Provider (Http_rejected _) -> "provider_http", "The TTS provider refused the request"
  | Provider Timed_out -> "provider_timeout", "The TTS request timed out"
  | Provider Invalid_audio -> "invalid_audio", "The TTS provider returned invalid audio"
  | Provider Request_failed -> "provider_failed", "The TTS request failed"

let code = function
  | Provider (Http_rejected status) -> Printf.sprintf "provider_http_%d" status
  | (Empty_message | No_tts_configured | Invalid_configuration | Clip_unavailable
    | Provider (Timed_out | Invalid_audio | Request_failed)) as error ->
    fst (fields error)

let to_json error =
  let kind, message = fields error in
  let extra =
    match error with
    | Provider (Http_rejected status) -> [ "provider_status", `Int status ]
    | Empty_message | No_tts_configured | Invalid_configuration | Clip_unavailable
    | Provider (Timed_out | Invalid_audio | Request_failed) -> []
  in
  `Assoc (("code", `String kind) :: ("error", `String message) :: extra)

let of_json ~status (json : Yojson.Safe.t) =
  let open Option.Syntax in
  let* token = Json_util.get_string json "code" in
  match status, token with
  | 400, "empty_message" -> Some Empty_message
  | 503, "no_tts_configured" -> Some No_tts_configured
  | 503, "invalid_configuration" -> Some Invalid_configuration
  | 503, "clip_unavailable" -> Some Clip_unavailable
  | 503, "provider_timeout" -> Some (Provider Timed_out)
  | 503, "invalid_audio" -> Some (Provider Invalid_audio)
  | 503, "provider_failed" -> Some (Provider Request_failed)
  | 503, "provider_http" ->
    (match Json_util.get_int json "provider_status" with
     | Some status when (status >= 100 && status < 200) || (status >= 300 && status <= 599) -> Some (Provider (Http_rejected status))
     | Some _ | None -> None)
  | _ -> None
