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

let admitted_request ?explicit_base_url ~bind_host headers =
  let request =
    Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `GET "/"
  in
  let trust_policy =
    match
      Server_request_authority.make_trust_policy
        ~bind_host
        ~bind_port:8935 ~https_port:None
        ~explicit_base_url:
          (Option.map
             (fun url -> Result.get_ok (Public_base_url.parse url))
             explicit_base_url)
    with
    | Ok policy -> policy
    | Error error ->
      fail (Server_request_authority.trust_policy_error_to_string error)
  in
  match
    Server_request_authority.classify_http1_request ~trust_policy request
  with
  | Server_request_authority.Single authority -> request, authority
  | ( Server_request_authority.Missing
    | Server_request_authority.Multiple
    | Server_request_authority.Malformed
    | Server_request_authority.Untrusted ) ->
    fail "expected valid authority"

let test_transport_status_reports_observer_and_mcp () =
  let json = TRM.transport_status_json ~base_url:"http://127.0.0.1:8935" in
  check string "observer URL"
    "http://127.0.0.1:8935/mcp?sse_kind=observer"
    Yojson.Safe.Util.(json |> member "http" |> member "sse_url" |> to_string);
  check (list string) "MCP messages and event streams" ["json-rpc"; "sse"]
    Yojson.Safe.Util.(json |> member "enabled_protocols" |> to_list |> List.map to_string)

let test_advertised_base_url_uses_typed_trusted_scheme () =
  let request, request_authority =
    admitted_request
      ~explicit_base_url:"https://masc.example.com"
      ~bind_host:"0.0.0.0"
      [ "host", "masc.example.com"; "x-forwarded-proto", "http" ]
  in
  with_env "MASC_HTTP_PORT" (Some "9000") (fun () ->
      check string "trusted HTTPS base" "https://masc.example.com"
        (Server_routes_http_runtime.advertised_base_url
           ~request_authority
           request))

let configured_text () =
  Option.map
    (fun (base : Public_base_url.t) -> base.text)
    (Env_config_core.masc_http_base_url_opt ())

let test_explicit_base_url_opt_never_derives_from_bind_env () =
  Masc_test_deps.with_http_base_url None (fun () ->
      with_env "MASC_HOST" (Some "0.0.0.0") (fun () ->
          with_env "MASC_HTTP_PORT" (Some "9000") (fun () ->
              check
                (option string)
                "listener env is not an explicit public identity"
                None
                (configured_text ()))))

let test_explicit_base_url_opt_normalizes_only_explicit_value () =
  Masc_test_deps.with_http_base_url
    (Some "  https://example.com///  ")
    (fun () ->
       check
         (option string)
         "explicit public identity is normalized"
         (Some "https://example.com")
         (configured_text ()))

let advertised_mcp_url (request, request_authority) =
  Server_routes_http_runtime.transport_json ~request_authority request
  |> Yojson.Safe.Util.(fun json -> json |> member "http" |> member "mcp_url" |> to_string)

let test_transport_status_names_an_address_a_client_can_dial () =
  check string "the advertised MCP URL is one a client can dial"
    "http://127.0.0.1:8935/mcp"
    (advertised_mcp_url
       (admitted_request ~bind_host:"127.0.0.1" [ "host", "localhost:8935" ]))

let test_transport_status_keeps_a_name_that_begins_with_an_address () =
  check string "the whole name is the host"
    "https://10.1.2.3.example.com/mcp"
    (advertised_mcp_url
       (admitted_request
          ~explicit_base_url:"https://10.1.2.3.example.com"
          ~bind_host:"127.0.0.1"
          [ "host", "10.1.2.3.example.com" ]))

let () =
  run "Transport_read_model"
    [
      ( "json",
        [
           test_case "transport status advertises the observer and MCP" `Quick
             test_transport_status_reports_observer_and_mcp;
           test_case "typed trusted base URL" `Quick
             test_advertised_base_url_uses_typed_trusted_scheme;
           test_case "a request to localhost is told of 127.0.0.1" `Quick
             test_transport_status_names_an_address_a_client_can_dial;
           test_case "a public name that begins with an address" `Quick
             test_transport_status_keeps_a_name_that_begins_with_an_address;
         ] );
      ( "env",
        [
          test_case "explicit base URL does not derive bind env" `Quick
            test_explicit_base_url_opt_never_derives_from_bind_env;
          test_case "explicit base URL normalizes explicit value" `Quick
            test_explicit_base_url_opt_normalizes_only_explicit_value;
        ] );
    ]
