type http_context =
  { base_url : string
  ; host : string
  ; include_configured : bool
  }

let trim_trailing_slashes = Masc_network_defaults.trim_trailing_slashes
;;

;;

(* The fold itself lives beside the predicates it asks -- [is_unspecified_host]
   is in [Masc_network_defaults], and this module carried a second copy of the
   same rule until #30383. [Transport.Rest.generate_openapi_document] needs it
   too and cannot reach this module (Transport_read_model already depends on
   Transport), which is what made the duplicate visible. *)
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

let make_http_context
      ?(include_configured = false)
      ~base_url
      ~host
      ()
  =
  { base_url = normalize_loopback_base_url base_url
  ; host = normalize_advertised_host host
  ; include_configured
  }
;;

let maybe_configured_fields ~include_configured enabled =
  if include_configured then [ "configured", `Bool enabled ] else []
;;

let enabled_protocols_json () =
  let protocols =
    List.fold_left
      (fun acc protocol -> if List.mem protocol acc then acc else acc @ [ protocol ])
      [ Transport.JsonRpc ]
      (Transport_bridge.enabled_protocols ())
  in
  `List
    (List.map (fun protocol -> `String (Transport.protocol_to_string protocol)) protocols)
;;

let transport_status_json (ctx : http_context) =
  let streamable_auth_policy_present =
    Env_config.Transport.http_auth_strict_env_enabled ()
  in
  `Assoc
    [ "streamable_http_default", `Bool true
    ; ( "http"
      , `Assoc
          (maybe_configured_fields ~include_configured:ctx.include_configured true
           @ [ "enabled", `Bool true
             ; "protocol_capable", `Bool true
             ; "auth_policy_present", `Bool streamable_auth_policy_present
             ; "base_url", `String ctx.base_url
             ; "mcp_url", `String (ctx.base_url ^ "/mcp")
             ; "sse_url", `String (ctx.base_url ^ "/mcp?sse_kind=observer")
             ]) )
    ; "total_sessions", `Int (Transport_bridge.total_session_count ())
    ; "enabled_protocols", enabled_protocols_json ()
    ]
;;
