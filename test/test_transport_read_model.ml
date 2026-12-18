open Alcotest

module TRM = Masc.Transport_read_model

let with_env name value_opt f =
  let original = Sys.getenv_opt name in
  let restore () =
    match original with
    | Some value -> Unix.putenv name value
    | None -> Unix.putenv name ""
  in
  Fun.protect
    ~finally:restore
    (fun () ->
      (match value_opt with
      | Some value -> Unix.putenv name value
      | None -> Unix.putenv name "");
      f ())

let test_transport_status_reports_observer_and_mcp () =
  let json = TRM.transport_status_json ~base_url:"http://127.0.0.1:8935" in
  check string "observer URL"
    "http://127.0.0.1:8935/mcp?sse_kind=observer"
    Yojson.Safe.Util.(json |> member "http" |> member "sse_url" |> to_string);
  check (list string) "MCP messages and event streams" ["json-rpc"; "sse"]
    Yojson.Safe.Util.(json |> member "enabled_protocols" |> to_list |> List.map to_string)

let test_advertised_base_url_uses_typed_trusted_scheme () =
  let headers =
    Httpun.Headers.of_list
      [ "host", "masc.example.com"; "x-forwarded-proto", "http" ]
  in
  let request = Httpun.Request.create ~headers `GET "/" in
  let request_authority =
    let trust_policy =
      match
        Server_request_authority.make_trust_policy
          ~bind_host:"0.0.0.0"
          ~bind_port:8935 ~https_port:None
          ~explicit_base_url:(Some "https://masc.example.com")
      with
      | Ok policy -> policy
      | Error error ->
        fail (Server_request_authority.trust_policy_error_to_string error)
    in
    match
      Server_request_authority.classify_http1_request ~trust_policy request
    with
    | Server_request_authority.Single authority -> authority
    | ( Server_request_authority.Missing
      | Server_request_authority.Multiple
      | Server_request_authority.Malformed
      | Server_request_authority.Untrusted ) ->
      fail "expected valid authority"
  in
  check string "trusted HTTPS base" "https://masc.example.com"
    (Server_routes_http_runtime.advertised_base_url
       ~request_authority
       request);
  with_env "MASC_HTTP_PORT" (Some "9000") (fun () ->
      let host, port =
        Server_routes_http_runtime.advertised_host_port ~request_authority
      in
      check string "typed authority host" "masc.example.com" host;
      check int "typed HTTPS default port" 443 port)

let test_explicit_base_url_opt_never_derives_from_bind_env () =
  Masc_test_deps.with_http_base_url None (fun () ->
      with_env "MASC_HOST" (Some "0.0.0.0") (fun () ->
          with_env "MASC_HTTP_PORT" (Some "9000") (fun () ->
              check
                (option string)
                "listener env is not an explicit public identity"
                None
                (Env_config_core.masc_http_base_url_opt ()))))

let test_explicit_base_url_opt_normalizes_only_explicit_value () =
  Masc_test_deps.with_http_base_url
    (Some "  https://example.com/root///  ")
    (fun () ->
       check
         (option string)
         "explicit public identity is normalized"
         (Some "https://example.com/root")
         (Env_config_core.masc_http_base_url_opt ()))

let test_transport_status_derives_the_mcp_url_from_the_folded_base () =
  let json = TRM.transport_status_json ~base_url:"http://0.0.0.0:8935/" in
  let mcp =
    Yojson.Safe.Util.(json |> member "http" |> member "mcp_url" |> to_string)
  in
  check string "the advertised MCP URL is one a client can dial"
    "http://127.0.0.1:8935/mcp" mcp

let test_normalize_advertised_host_canonicalizes_localhost () =
  check string "localhost normalizes to loopback" "127.0.0.1"
    (TRM.normalize_advertised_host "localhost")

let test_normalize_advertised_host_canonicalizes_ipv6_loopback () =
  check string "::1 normalizes to IPv4 loopback" "127.0.0.1"
    (TRM.normalize_advertised_host "::1")

let test_normalize_advertised_host_preserves_noncanonical_127_alias () =
  check string "127.0.1.1 stays explicit" "127.0.1.1"
    (TRM.normalize_advertised_host "127.0.1.1")

let () =
  run "Transport_read_model"
    [
      ( "json",
        [
           test_case "transport status advertises the observer and MCP" `Quick
             test_transport_status_reports_observer_and_mcp;
           test_case "typed trusted base URL" `Quick
             test_advertised_base_url_uses_typed_trusted_scheme;
         ] );
      ( "env",
        [
          test_case "explicit base URL does not derive bind env" `Quick
            test_explicit_base_url_opt_never_derives_from_bind_env;
          test_case "explicit base URL normalizes explicit value" `Quick
            test_explicit_base_url_opt_normalizes_only_explicit_value;
          test_case "mcp url comes from the folded base" `Quick
            test_transport_status_derives_the_mcp_url_from_the_folded_base;
          test_case "normalize localhost" `Quick
            test_normalize_advertised_host_canonicalizes_localhost;
          test_case "normalize ipv6 loopback" `Quick
            test_normalize_advertised_host_canonicalizes_ipv6_loopback;
          test_case "preserve noncanonical 127 alias" `Quick
            test_normalize_advertised_host_preserves_noncanonical_127_alias;
        ] );
    ]
