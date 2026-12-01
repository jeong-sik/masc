let trim_trailing_slashes = Masc_network_defaults.trim_trailing_slashes
let normalize_advertised_host = Masc_network_defaults.normalize_advertised_host

(* Rebuild through [Uri] even when the host is unchanged. [Uri.of_string]
   reads the leading dotted quad of "127.0.0.1.example.com" as an IPv4 literal
   and pushes the rest into the path, so returning the original text here left
   [host] naming 127.0.0.1 while every URL built from [base_url] still went to
   example.com. Serializing what was parsed makes the two agree: the caller
   gets a URL whose authority is the host the check ran on (#29806). *)
let normalize_loopback_base_url base_url =
  let trimmed = trim_trailing_slashes base_url in
  let uri = Uri.of_string trimmed in
  match Uri.host uri with
  | Some host ->
    Uri.with_host uri (Some (normalize_advertised_host host))
    |> Uri.to_string
    |> trim_trailing_slashes
  | None -> trimmed
;;

let protocol_json protocol = `String (Transport.protocol_to_string protocol)

let agent_card_transports_json ~host ~port =
  let sessions = `Int (Sse.client_count ()) in
  let sse = protocol_json Transport.Sse in
  `Assoc
    [ "host", `String host
    ; "port", `Int port
    ; "active_transports", `List [ `Assoc [ "protocol", sse; "name", sse; "sessions", sessions ] ]
    ; "total_sessions", sessions
    ]
;;

let transport_status_json ~base_url =
  let base_url = normalize_loopback_base_url base_url in
  let streamable_auth_policy_present =
    Env_config.Transport.http_auth_strict_env_enabled ()
  in
  `Assoc
    [ ( "http"
      , `Assoc
          [ "enabled", `Bool true
          ; "auth_policy_present", `Bool streamable_auth_policy_present
          ; "base_url", `String base_url
          ; "mcp_url", `String (base_url ^ "/mcp")
          ; "sse_url", `String (base_url ^ "/mcp?sse_kind=observer")
          ] )
    ; "total_sessions", `Int (Sse.client_count ())
    ; "enabled_protocols", `List [protocol_json Transport.JsonRpc; protocol_json Transport.Sse]
    ]
;;
