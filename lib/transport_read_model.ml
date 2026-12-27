let protocol_json protocol = `String (Transport.protocol_to_string protocol)

let transport_status_json ~base_url =
  let streamable_auth_policy_present = true in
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
