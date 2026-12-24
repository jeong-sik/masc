open Agent_core
module Attribution = Provider_failure_attribution
module Http_error = Llm_provider.Http_error
module PC = Llm_provider.Provider_config

let check_bool label expected actual = Alcotest.(check bool) label expected actual
let check_string label expected actual = Alcotest.(check string) label expected actual

let require_identity = function
  | Ok identity -> identity
  | Error detail -> Alcotest.fail detail
;;

let require_redacted_snapshot = function
  | Ok snapshot -> snapshot
  | Error detail -> Alcotest.fail detail
;;

let config
      ?(base_url = "https://example.test/api")
      ?(request_path = "/v1/messages")
      ?(api_key = "")
      ()
  =
  PC.make ~kind:PC.OpenAI_compat ~model_id:"model-a" ~base_url ~request_path ~api_key ()
;;

let identity ?base_url ?request_path ?api_key () =
  Binding_identity.of_provider_config
    ~transport:Binding_identity.Http
    (config ?base_url ?request_path ?api_key ())
  |> require_identity
;;

let test_identity_is_structural () =
  let key_a = "credential-a" in
  let key_b = "credential-b" in
  let first = identity ~api_key:key_a () in
  let equivalent = identity ~base_url:"https://EXAMPLE.test:443/api" ~api_key:key_a () in
  let other_path = identity ~request_path:"/v1/responses" ~api_key:key_a () in
  let other_credential = identity ~api_key:key_b () in
  let other_transport =
    Binding_identity.of_provider_config
      ~transport:Binding_identity.Injected
      (config ~api_key:key_a ())
    |> require_identity
  in
  check_bool "RFC canonical configs equal" true (Binding_identity.equal first equivalent);
  Alcotest.(check int)
    "equal identities hash equally"
    (Binding_identity.hash first)
    (Binding_identity.hash equivalent);
  check_bool "request path participates" false (Binding_identity.equal first other_path);
  check_bool
    "opaque credential participates"
    false
    (Binding_identity.equal first other_credential);
  check_bool "transport participates" false (Binding_identity.equal first other_transport)
;;

let identity_catalog ~auth ~scope =
  let json = `Assoc
    [ "schema_version", `Int 1
    ; "providers", `List [`Assoc
        [ "id", `String "captured-identity"
        ; "aliases", `List [`String "captured-identity-alias"]
        ; "kind", `String "openai_compat"
        ; "base_url", `String "https://identity.example.invalid"
        ; "request_path", `String "/v1/chat/completions"
        ; "auth", auth
        ; "default_model", `String "identity-model"
        ; "capabilities_base", `String "openai_chat"
        ; "credential_scope", `String scope
        ]]
    ] in
  match Llm_provider.Provider_catalog.of_json json with
  | Ok catalog -> catalog
  | Error detail -> Alcotest.fail detail
;;

let with_identity_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    f
;;

let test_selected_identity_retains_auth_scope ~replace_before_construction () =
  with_identity_catalog (fun () ->
    let original = identity_catalog
      ~auth:(`Assoc ["type",`String "setup_token_env";"env",`String "CAPTURED_IDENTITY_TOKEN"])
      ~scope:"original-account" in
    let replacement = identity_catalog
      ~auth:(`Assoc ["type",`String "none"]) ~scope:"replacement-account" in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(Some (original))));
    let binding = match Provider_runtime_binding.find "captured-identity-alias" with
      | Some binding -> binding
      | None -> Alcotest.fail "original binding is absent" in
    if replace_before_construction then (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(Some (replacement))));
    let config = match Provider_runtime_binding.to_provider_config binding with
      | Ok config -> config
      | Error error -> Alcotest.fail (Error.to_string error) in
    let config = {config with api_key=Llm_provider.Secret.of_string "fixture-identity-token"} in
    let identity () = Binding_identity.of_provider_config
      ~transport:Binding_identity.Http config |> require_identity in
    let first = identity () in
    let json = Binding_identity.to_redacted_yojson first in
    check_string "selected authentication is retained" "setup_token"
      (Yojson.Safe.Util.member "auth_scheme" json |> Yojson.Safe.Util.to_string);
    check_string "selected credential scope is retained" "original-account"
      (Yojson.Safe.Util.member "credential_scope" json |> Yojson.Safe.Util.to_string);
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(Some (replacement))));
    let replaced = identity () in
    check_bool "catalog replacement cannot change failure ownership" true
      (Binding_identity.equal first replaced);
    Alcotest.(check int) "stable identity retains its hash"
      (Binding_identity.hash first) (Binding_identity.hash replaced);
    let next_binding = match Provider_runtime_binding.find "captured-identity" with
      | Some binding -> binding | None -> Alcotest.fail "replacement binding is absent" in
    let next_config = match Provider_runtime_binding.to_provider_config next_binding with
      | Ok selected -> {selected with api_key=config.api_key}
      | Error error -> Alcotest.fail (Error.to_string error) in
    let next_identity = Binding_identity.of_provider_config
      ~transport:Binding_identity.Http next_config |> require_identity in
    check_bool "a fresh selection observes the changed account scope" false
      (Binding_identity.equal first next_identity);
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(None)));
    check_bool "removing declarations cannot change failure ownership" true
      (Binding_identity.equal first (identity ()));
    let altered_provider = {config with provider_id=Some "different-explicit-provider"} in
    let altered_wire = {config with kind=PC.Anthropic} in
    List.iter (fun altered ->
      check_bool "changing provider identity invalidates selection-owned attribution" true
        (Option.is_none (PC.selected_provider_identity altered)))
      [altered_provider;altered_wire];
    let moved_endpoint = {config with base_url="https://override.example.invalid"} in
    check_bool "an endpoint override retains the selected account scope" true
      (PC.selected_provider_identity moved_endpoint = PC.selected_provider_identity config);
    let next_model = {config with model_id="next-model"} |> PC.freeze_for_request in
    check_bool "request policy refresh preserves unchanged provider identity" true
      (PC.selected_provider_identity next_model = PC.selected_provider_identity config))
;;

let test_unselected_identity_does_not_acquire_catalog_facts () =
  with_identity_catalog (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(None)));
    let config = PC.make ~kind:PC.OpenAI_compat
      ~provider_id:"captured-identity-alias" ~model_id:"identity-model"
      ~base_url:"https://identity.example.invalid" () |> PC.freeze_for_request in
    let identity () = Binding_identity.of_provider_config
      ~transport:Binding_identity.Http config |> require_identity in
    let original = identity () in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) ~providers:(Some ((identity_catalog
      ~auth:(`Assoc ["type",`String "none"]) ~scope:"later-account")))));
    check_bool "an unselected config cannot acquire later declaration ownership" true
      (Binding_identity.equal original (identity ()));
    check_string "provider observation keeps the explicit identity"
      "captured-identity-alias"
      (Provider_runtime_binding.provider_id_of_provider_config config))
;;

let test_identity_observation_is_redacted () =
  let raw_key = "raw-api-secret" in
  let identity =
    config
      ~base_url:"https://user:password@example.test/api?secret-query-key=base-secret"
      ~request_path:"/v1/messages?key=path-secret"
      ~api_key:raw_key
      ()
    |> Binding_identity.of_provider_config ~transport:Binding_identity.Http
    |> require_identity
  in
  let rendered = Binding_identity.to_redacted_yojson identity |> Yojson.Safe.to_string in
  List.iter
    (fun secret ->
       check_bool
         ("redacts " ^ secret)
         false
         (Util.string_contains ~needle:secret rendered))
    [ raw_key; "password"; "secret-query-key"; "base-secret"; "path-secret" ];
  check_bool
    "query values visibly redacted"
    true
    (Util.string_contains ~needle:"redacted" rendered)
;;

let test_redacted_snapshot_closed_codec () =
  let first = identity ~api_key:"credential-a" () in
  let snapshot = Binding_identity.redacted_snapshot first in
  let json = Binding_identity.Redacted_snapshot.to_yojson snapshot in
  let decoded =
    Binding_identity.Redacted_snapshot.of_yojson json |> require_redacted_snapshot
  in
  check_bool
    "redacted snapshot roundtrips"
    true
    (Binding_identity.Redacted_snapshot.equal snapshot decoded);
  Alcotest.(check string)
    "convenience observation API is the snapshot codec"
    (Yojson.Safe.to_string json)
    (Binding_identity.to_redacted_yojson first |> Yojson.Safe.to_string);
  let other = identity ~api_key:"credential-b" () |> Binding_identity.redacted_snapshot in
  check_bool
    "snapshot observes a different credential fingerprint"
    false
    (Binding_identity.Redacted_snapshot.equal snapshot other)
;;

let test_redacted_snapshot_rejects_noncanonical_input () =
  let snapshot =
    identity ~api_key:"credential-a" () |> Binding_identity.redacted_snapshot
  in
  let json = Binding_identity.Redacted_snapshot.to_yojson snapshot in
  let fields =
    match json with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "redacted snapshot encoder did not return an object"
  in
  let replace name value = `Assoc ((name, value) :: List.remove_assoc name fields) in
  let reject label json =
    match Binding_identity.Redacted_snapshot.of_yojson json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (label ^ " was accepted")
  in
  reject "unknown field" (`Assoc (("legacy", `Bool true) :: fields));
  reject "duplicate field" (`Assoc (("model", `String "other") :: fields));
  reject "missing field" (`Assoc (List.remove_assoc "model" fields));
  reject "unknown transport" (replace "transport" (`String "HTTP"));
  reject "unknown auth scheme" (replace "auth_scheme" (`String "bearer"));
  reject "padded model" (replace "model" (`String " model-a "));
  reject
    "unredacted endpoint query"
    (replace "endpoint" (`String "https://example.test/api?secret=value"));
  reject
    "endpoint userinfo"
    (replace "endpoint" (`String "https://user:password@example.test/api"));
  reject
    "ambiguous provider shape"
    (replace
       "provider"
       (`Assoc
           [ "registration", `String "unregistered"
           ; "kind", `String "openai_compat"
           ; "id", `String "also-registered"
           ]));
  reject "blank credential fingerprint" (replace "credential_fingerprint" (`String " "));
  reject
    "raw credential fingerprint"
    (replace "credential_fingerprint" (`String "credential-a"));
  reject
    "full digest fingerprint"
    (replace "credential_fingerprint" (`String (String.make 64 'a')));
  reject "uppercase fingerprint" (replace "credential_fingerprint" (`String "ABCDEF01"));
  reject "short fingerprint" (replace "credential_fingerprint" (`String "abcdef0"))
;;

let test_binding_identity_rejects_invalid_model_identity () =
  let invalid = { (config ()) with model_id = "  " } in
  match Binding_identity.of_provider_config ~transport:Binding_identity.Http invalid with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "blank model identity was accepted"
;;

let ownership binding error =
  match Attribution.of_http_error ~binding error with
  | { provider_failure = Some attribution; _ } -> attribution.ownership
  | { provider_failure = None; _ } -> Alcotest.fail "missing provider attribution"
;;

let ownership_testable =
  Alcotest.testable
    (fun fmt ownership ->
       Format.pp_print_string fmt (Attribution.failure_ownership_to_string ownership))
    ( = )
;;

let check_ownership label expected binding error =
  Alcotest.check ownership_testable label expected (ownership binding error)
;;

let check_detailed_ownership label expected detailed =
  match detailed.Attribution.provider_failure with
  | Some attribution ->
    Alcotest.check ownership_testable label expected attribution.ownership
  | None -> Alcotest.fail (label ^ ": missing provider attribution")
;;

let check_retains_binding label expected_binding error =
  match Attribution.of_http_error ~binding:expected_binding error with
  | { provider_failure = Some { binding = Some actual_binding; _ }; _ } ->
    check_bool label true (Binding_identity.equal expected_binding actual_binding)
  | { provider_failure = Some { binding = None; _ } | None; _ } ->
    Alcotest.fail (label ^ ": missing attempted binding")
;;

let test_closed_ownership_matrix () =
  let with_credential = identity ~api_key:"credential-a" () in
  let without_credential = identity () in
  check_ownership
    "401 with identity is credential pool"
    Attribution.Credential_pool
    with_credential
    (Http_error.HttpError { code = 401; body = Http_error.Received "auth"; retry_after_header = None });
  check_ownership
    "401 without identity fails local"
    Attribution.Unclassified
    without_credential
    (Http_error.HttpError { code = 401; body = Http_error.Received "auth"; retry_after_header = None });
  check_ownership
    "402 with identity is credential pool"
    Attribution.Credential_pool
    with_credential
    (Http_error.HttpError { code = 402; body = Http_error.Received "payment"; retry_after_header = None });
  check_ownership
    "402 without identity fails local"
    Attribution.Unclassified
    without_credential
    (Http_error.HttpError { code = 402; body = Http_error.Received "payment"; retry_after_header = None });
  (* 429 is handled by its own dedicated test below (test_429_capacity_evidence):
     it is no longer part of the generic "ambiguous" catch-all — it now routes
     through the typed capacity vocabulary instead of [Http_status]. *)
  List.iter
    (fun code ->
       check_ownership
         (Printf.sprintf "ambiguous HTTP %d" code)
         Attribution.Unclassified
         with_credential
         (Http_error.HttpError { code; body = Http_error.Received "ambiguous"; retry_after_header = None }))
    [ 403 ];
  check_ownership
    "binding HTTP 404"
    Attribution.Runtime_binding
    with_credential
    (Http_error.HttpError { code = 404; body = Http_error.Received "binding"; retry_after_header = None });
  List.iter
    (fun code ->
       check_ownership
         (Printf.sprintf "ambiguous server HTTP %d" code)
         Attribution.Unclassified
         with_credential
         (Http_error.HttpError
            { code; body = Http_error.Received "ambiguous server failure"; retry_after_header = None }))
    [ 500; 503 ];
  List.iter
    (fun kind ->
       check_ownership
         "endpoint network evidence"
         Attribution.Endpoint
         with_credential
         (Http_error.NetworkError { message = "network detail"; kind }))
    [ Http_error.Connection_refused
    ; Http_error.Dns_failure
    ; Http_error.Tls_error
    ; Http_error.Connection_reset
    ; Http_error.End_of_file
    ];
  check_ownership
    "local resource exhaustion is attempt local"
    Attribution.Attempt_local
    with_credential
    (Http_error.NetworkError
       { message = "local resource detail"; kind = Http_error.Local_resource_exhaustion });
  (* No route names neither this host's network nor the endpoint's path. *)
  check_ownership
    "no route to the network or host is unclassified"
    Attribution.Unclassified
    with_credential
    (Http_error.NetworkError { message = "no route detail"; kind = Http_error.Unreachable });
  check_ownership
    "provider first-token timeout is not widened"
    Attribution.Unclassified
    with_credential
    (Http_error.TimeoutError { message = "first token"; phase = Http_error.First_token });
  let capacity scope =
    Http_error.ProviderFailure
      { kind = Http_error.Capacity_exhausted { scope; retry_after = None; model = None }
      ; message = "capacity"
      }
  in
  check_ownership
    "model capacity"
    Attribution.Runtime_binding
    with_credential
    (capacity Http_error.Failure_scope_model);
  check_ownership
    "account capacity"
    Attribution.Credential_pool
    with_credential
    (capacity Http_error.Failure_scope_account);
  check_ownership
    "account capacity without identity fails local"
    Attribution.Unclassified
    without_credential
    (capacity Http_error.Failure_scope_account);
  check_ownership
    "region capacity"
    Attribution.Provider_region
    with_credential
    (capacity Http_error.Failure_scope_region);
  check_ownership
    "provider capacity"
    Attribution.Provider
    with_credential
    (capacity Http_error.Failure_scope_provider);
  check_ownership
    "parse is attempt local"
    Attribution.Attempt_local
    with_credential
    (Http_error.ProviderFailure
       { kind = Http_error.Provider_parse_error { parser = Some "fixture" }
       ; message = "parse detail"
       });
  check_ownership
    "provider-reported envelope is not attributed locally"
    Attribution.Unclassified
    with_credential
    (Http_error.ProviderFailure
       { kind = Http_error.Provider_reported_error { error_type = Some "rate_limit_exceeded" }
       ; message = "provider-reported detail"
       });
  check_ownership
    "terminal is session local"
    Attribution.Session_local
    with_credential
    (Http_error.ProviderTerminal { kind = Http_error.Session_conflict; message = "session detail" });
  check_ownership
    "typed CLI startup auth"
    Attribution.Credential_pool
    with_credential
    (Http_error.ProviderFailure
       { kind = Http_error.Cli_startup_failed { reason = Http_error.Authentication_unavailable }
       ; message = "startup detail"
       });
  check_detailed_ownership
    "request validation is attempt local"
    Attribution.Attempt_local
    (Attribution.of_request_validation_error
       ~binding:with_credential
       (Error.Api
          (Llm_provider.Retry.InvalidRequest
             { message = "invalid request"
             ; reason = Llm_provider.Retry.Unknown_invalid_request
             })));
  check_detailed_ownership
    "response parse is not attempt owned"
    Attribution.Unclassified
    (Attribution.of_response_parse_error
       ~binding:with_credential
       (Error.Provider (Llm_provider.Error.ParseError { detail = "parse detail" })));
  check_retains_binding
    "session conflict retains attempted binding"
    with_credential
    (Http_error.ProviderTerminal { kind = Http_error.Session_conflict; message = "session detail" });
  check_retains_binding
    "CLI startup retains attempted binding"
    with_credential
    (Http_error.ProviderFailure
       { kind = Http_error.Cli_startup_failed { reason = Http_error.Authentication_unavailable }
       ; message = "startup detail"
       })
;;

(* agent_core 429 typed completion (2026-07): a raw HTTP 429 used to fall into the
   generic [Http_status] evidence via [ownership_of_http_status]'s [_ ->
   Unclassified] catch-all, discarding any retry_after evidence. It must
   now route through the typed capacity vocabulary — [Provider_failure
   (Capacity_exhausted { scope = Failure_scope_unknown; retry_after; _ })]
   — carrying retry_after and staying distinguishable from the [Http_status]
   evidence produced for genuinely unclassifiable statuses (e.g. 403). The
   ownership is still [Unclassified] (honest: a raw 429 carries no
   provider-specific evidence of which lane is exhausted), but it is now
   reached deliberately through [ownership_of_capacity ~scope:Failure_scope_unknown]
   instead of the blind catch-all. *)
let test_429_capacity_evidence () =
  let with_credential = identity ~api_key:"credential-a" () in
  let body_only =
    Http_error.HttpError
      { code = 429
      ; body = Http_error.Received {|{"error":{"retry_after":7.0,"message":"slow down"}}|}
      ; retry_after_header = None
      }
  in
  (match Attribution.of_http_error ~binding:with_credential body_only with
   | { provider_failure =
         Some
           { ownership = Attribution.Unclassified
           ; evidence =
               Attribution.Provider_failure
                 (Http_error.Capacity_exhausted
                    { scope = Http_error.Failure_scope_unknown
                    ; retry_after = Some ra
                    ; model = None
                    })
           ; _
           }
     ; _
     } -> check_bool "body retry_after carried" true (Float.equal ra 7.0)
   | _ -> Alcotest.fail "expected typed capacity evidence with body retry_after");
  let header_fallback =
    Http_error.HttpError
      { code = 429
      ; body = Http_error.Received {|{"error":"too many concurrent requests"}|}
      ; retry_after_header = Some 15.0
      }
  in
  match Attribution.of_http_error ~binding:with_credential header_fallback with
  | { provider_failure =
        Some
          { ownership = Attribution.Unclassified
          ; evidence =
              Attribution.Provider_failure
                (Http_error.Capacity_exhausted
                   { scope = Http_error.Failure_scope_unknown
                   ; retry_after = Some ra
                   ; model = None
                   })
          ; _
          }
    ; _
    } ->
    check_bool "header retry_after carried when body has none" true (Float.equal ra 15.0)
  | _ -> Alcotest.fail "expected typed capacity evidence with header retry_after"
;;

let test_coarse_sdk_provider_errors_fail_closed () =
  let errors =
    [ Error.Provider
        (Llm_provider.Error.ProviderUnavailable
           { provider = "coarse"; detail = "unavailable detail" })
    ; Error.Provider (Llm_provider.Error.ParseError { detail = "parse detail" })
    ]
  in
  List.iter
    (fun error ->
       match Attribution.of_core_error error with
       | { provider_failure = Some attribution; _ } ->
         Alcotest.check
           ownership_testable
           "coarse provider error is never widened"
           Attribution.Unclassified
           attribution.ownership;
         check_bool
           "coarse error has no invented binding"
           true
           (Option.is_none attribution.binding);
         (match attribution.evidence with
          | Attribution.Coarse_provider_error -> ()
          | _ -> Alcotest.fail "expected coarse provider evidence")
       | { provider_failure = None; _ } ->
         Alcotest.fail "coarse provider error must remain explicit")
    errors
;;

let provider_config () =
  Provider_mock.local_provider_config
    ~base_url:"https://provider.test"
    ~model_id:"model-a"
    ~request_path:"/v1/chat/completions"
    ()
;;

let transport_error : Http_error.http_error =
  Http_error.NetworkError { message = "dns fixture"; kind = Http_error.Dns_failure }
;;

let failing_transport error : Llm_provider.Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { response = Error error; latency_ms = None })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Error error)
  })
;;

let empty_response : Types.api_response =
  { id = "empty"
  ; model = "model-a"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = []
  ; usage = None
  ; telemetry = None
  }
;;

let empty_transport : Llm_provider.Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { response = Ok empty_response; latency_ms = None })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Ok empty_response)
  })
;;

let make_agent ~net ~transport name =
  let options =
    { Agent.default_options with
      provider_config = Some (provider_config ())
    ; transport = Some transport
    }
  in
  Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
    ~net
    ~config:{ (Types.default_config ~model:"test-model") with name; model = "model-a" }
    ~options
    ()
;;

let require_detailed_error (result : ('response, Agent.detailed_error) result) =
  match result with
  | Error detailed ->
    (match detailed.provider_failure with
     | Some attribution -> detailed, attribution
     | None -> Alcotest.fail "missing detailed attribution")
  | Ok _ -> Alcotest.fail "expected detailed failure"
;;

let require_legacy_error = function
  | Error error -> error
  | Ok _ -> Alcotest.fail "expected legacy failure"
;;

let test_agent_sync_stream_and_legacy_projection () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let sync_detailed, sync_attribution =
    make_agent ~net ~transport:(failing_transport transport_error) "sync-detailed"
    |> fun agent -> Agent.run_detailed ~sw agent "ping" |> require_detailed_error
  in
  let stream_detailed, stream_attribution =
    make_agent ~net ~transport:(failing_transport transport_error) "stream-detailed"
    |> fun agent ->
    Agent.run_stream_detailed ~sw ~on_event:(fun _ -> ()) agent "ping"
    |> require_detailed_error
  in
  Alcotest.check
    ownership_testable
    "sync ownership"
    Attribution.Endpoint
    sync_attribution.ownership;
  Alcotest.check
    ownership_testable
    "stream ownership"
    Attribution.Endpoint
    stream_attribution.ownership;
  let sync_binding = Option.get sync_attribution.binding in
  let stream_binding = Option.get stream_attribution.binding in
  check_bool
    "sync and stream binding identity equal"
    true
    (Binding_identity.equal sync_binding stream_binding);
  let sync_legacy =
    make_agent ~net ~transport:(failing_transport transport_error) "sync-legacy"
    |> fun agent -> Agent.run ~sw agent "ping" |> require_legacy_error
  in
  let stream_legacy =
    make_agent ~net ~transport:(failing_transport transport_error) "stream-legacy"
    |> fun agent ->
    Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "ping" |> require_legacy_error
  in
  check_bool "sync exact legacy projection" true (sync_legacy = sync_detailed.error);
  check_bool "stream exact legacy projection" true (stream_legacy = stream_detailed.error)
;;

let test_empty_completion_overflow_types_as_context_overflow () =
  match
    Attribution.core_error_of_http_error
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason = Types.ContextWindowExceeded }
         ; message = "provider returned an empty assistant turn"
         })
  with
  | Error.Api (Llm_provider.Retry.ContextOverflow { limit = None; _ }) -> ()
  | other -> Alcotest.failf "expected Api ContextOverflow, got %s" (Error.to_string other)
;;

(* agent-core boundary: a provider-reported overflow (glm 1261) must reach the same
   typed [Api ContextOverflow] as the empty-completion overflow above — the
   consumer's compaction/shrink recovery branches on that constructor. *)
let test_provider_reported_overflow_types_as_context_overflow () =
  match
    Attribution.core_error_of_http_error
      (Http_error.ProviderFailure
         { kind = Http_error.Context_overflow { limit = None }
         ; message = "Prompt exceeds max length"
         })
  with
  | Error.Api (Llm_provider.Retry.ContextOverflow { limit = None; _ } as api) ->
    check_bool
      "overflow is not transport-retryable"
      false
      (Llm_provider.Retry.is_retryable api)
  | other -> Alcotest.failf "expected Api ContextOverflow, got %s" (Error.to_string other)
;;

let test_empty_completion_end_turn_is_its_own_variant () =
  match
    Attribution.core_error_of_http_error
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason = Types.EndTurn }
         ; message = "provider returned an empty assistant turn"
         })
  with
  | Error.Provider (Llm_provider.Error.EmptyCompletion _) -> ()
  | other -> Alcotest.failf "expected EmptyCompletion, got %s" (Error.to_string other)
;;

(* Regression guard: an empty turn whose stop_reason token agent core does not
   model must not be attributed to provider unavailability. That attribution is
   retried / rotated with the identical prompt, so an overflow reported with an
   unmodeled token would loop without ever raising an error or reaching the
   consumer's compaction path. The failure must name the token and must not be
   retryable. *)
let test_empty_completion_unmodeled_stop_reason_fails_loud () =
  let token = "provider_specific_overflow" in
  let detail = "provider returned an empty assistant turn" in
  match Attribution.core_error_of_http_error ~provider:"fixture"
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason = Types.Unknown token }; message = detail }) with
  | Error.Provider (Llm_provider.Error.EmptyCompletion observed as provider_error) ->
    check_string "provider retained" "fixture" observed.provider;
    check_bool "unknown token remains typed" true (observed.stop_reason = Types.Unknown token);
    check_string "diagnostic retained" detail observed.detail;
    check_bool "same-attempt retry refused" false (Llm_provider.Error.is_retryable provider_error)
  | other -> Alcotest.failf "expected typed provider empty completion, got %s" (Error.to_string other)
;;

let test_error_boundary_unmodeled_stop_reason_stays_typed () =
  let token = "provider_specific_overflow" in
  let detail = "provider returned an empty assistant turn" in
  match Llm_provider.Error.of_http_error ~provider:"fixture"
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason = Types.Unknown token }; message = detail }) with
  | Llm_provider.Error.EmptyCompletion observed ->
    check_string "provider retained" "fixture" observed.provider;
    check_bool "unknown token remains typed" true (observed.stop_reason = Types.Unknown token);
    check_string "diagnostic retained" detail observed.detail
  | other -> Alcotest.failf "expected typed empty completion, got %s" (Llm_provider.Error.to_string other)
;;

let test_stream_finalization_keeps_empty_completion_evidence () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let agent = make_agent ~net:(Eio.Stdenv.net env) ~transport:empty_transport "empty" in
  let _detailed, attribution =
    Agent.run_stream_detailed ~sw ~on_event:(fun _ -> ()) agent "ping"
    |> require_detailed_error
  in
  Alcotest.check
    ownership_testable
    "empty completion is attempt local"
    Attribution.Attempt_local
    attribution.ownership;
  match attribution.evidence with
  | Attribution.Provider_failure (Http_error.Empty_completion { stop_reason = Types.EndTurn })
    -> ()
  | _ -> Alcotest.fail "expected typed empty-completion evidence"
;;

(* RFC #52028 §2.3: a connection that did not open keeps its own name at both
   boundaries. The core error is the [Retry] family's [Connect_failed], and the
   evidence JSON says [connect_failed] with the same network kind, so neither
   reads as a network failure after sending. The ownership is the one the
   network kind gives. *)
let test_connect_failed_keeps_its_name () =
  let binding = identity ~api_key:"credential-a" () in
  let error = Http_error.Connect_failed { message = "lookup detail"; kind = Http_error.Dns_failure } in
  (match Attribution.core_error_of_http_error ~provider:"fixture" error with
   | Error.Api (Llm_provider.Retry.Connect_failed { message = "lookup detail"; kind = Http_error.Dns_failure })
     -> ()
   | other ->
     Alcotest.failf "connect failure became %s" (Error.to_string other));
  check_ownership "a connection that did not open is endpoint evidence" Attribution.Endpoint
    binding error;
  let attribution = Option.get (Attribution.of_http_error ~binding error).provider_failure in
  let evidence = Yojson.Safe.Util.member "evidence" (Attribution.to_yojson attribution) in
  check_string "evidence kind" "connect_failed"
    (Yojson.Safe.Util.member "kind" evidence |> Yojson.Safe.Util.to_string);
  check_string "evidence network kind" "dns_failure"
    (Yojson.Safe.Util.member "network_kind" evidence |> Yojson.Safe.Util.to_string)
;;

let test_attribution_json_omits_diagnostics () =
  let binding = identity ~api_key:"credential-a" () in
  let detailed =
    Attribution.of_http_error
      ~binding
      (Http_error.NetworkError
         { message = "sensitive diagnostic body"; kind = Http_error.Dns_failure })
  in
  let attribution = Option.get detailed.provider_failure in
  let rendered = Attribution.to_yojson attribution |> Yojson.Safe.to_string in
  check_bool
    "diagnostic omitted"
    false
    (Util.string_contains ~needle:"sensitive diagnostic body" rendered);
  check_string
    "ownership serialized"
    "endpoint"
    (Yojson.Safe.Util.member "ownership" (Attribution.to_yojson attribution)
     |> Yojson.Safe.Util.to_string);
  let unknown_stop = "sensitive-provider-stop-reason" in
  let empty =
    Attribution.of_http_error
      ~binding
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason = Types.Unknown unknown_stop }
         ; message = "sensitive empty detail"
         })
  in
  let rendered =
    Option.get empty.provider_failure |> Attribution.to_yojson |> Yojson.Safe.to_string
  in
  check_bool
    "unknown wire stop reason omitted"
    false
    (Util.string_contains ~needle:unknown_stop rendered);
  check_bool
    "empty completion detail omitted"
    false
    (Util.string_contains ~needle:"sensitive empty detail" rendered)
;;

let () =
  Alcotest.run
    "provider failure attribution"
    [ ( "binding identity"
      , [ Alcotest.test_case "structural equality" `Quick test_identity_is_structural
        ; Alcotest.test_case "selected identity survives catalog replacement" `Quick
            (test_selected_identity_retains_auth_scope ~replace_before_construction:false)
        ; Alcotest.test_case "identity selection precedes config construction" `Quick
            (test_selected_identity_retains_auth_scope ~replace_before_construction:true)
        ; Alcotest.test_case "unselected identity cannot acquire later catalog facts" `Quick
            test_unselected_identity_does_not_acquire_catalog_facts
        ; Alcotest.test_case
            "redacted observation"
            `Quick
            test_identity_observation_is_redacted
        ; Alcotest.test_case
            "redacted snapshot closed codec"
            `Quick
            test_redacted_snapshot_closed_codec
        ; Alcotest.test_case
            "redacted snapshot strict boundary"
            `Quick
            test_redacted_snapshot_rejects_noncanonical_input
        ; Alcotest.test_case
            "invalid model identity"
            `Quick
            test_binding_identity_rejects_invalid_model_identity
        ] )
    ; ( "ownership"
      , [ Alcotest.test_case "closed matrix" `Quick test_closed_ownership_matrix
        ; Alcotest.test_case
            "429 typed capacity evidence"
            `Quick
            test_429_capacity_evidence
        ; Alcotest.test_case
            "coarse provider fail-closed"
            `Quick
            test_coarse_sdk_provider_errors_fail_closed
        ; Alcotest.test_case
            "redacted attribution JSON"
            `Quick
            test_attribution_json_omits_diagnostics
        ; Alcotest.test_case
            "ContextWindowExceeded types as Api ContextOverflow"
            `Quick
            test_empty_completion_overflow_types_as_context_overflow
        ; Alcotest.test_case
            "provider-reported overflow types as context overflow (agent-core boundary)"
            `Quick
            test_provider_reported_overflow_types_as_context_overflow
        ; Alcotest.test_case
            "EndTurn stays provider unavailable"
            `Quick
            test_empty_completion_end_turn_is_its_own_variant
        ; Alcotest.test_case
            "unmodeled stop_reason fails loud instead of retrying"
            `Quick
            test_empty_completion_unmodeled_stop_reason_fails_loud
        ; Alcotest.test_case
            "error boundary retains typed unmodeled stop reason"
            `Quick
            test_error_boundary_unmodeled_stop_reason_stays_typed
        ; Alcotest.test_case
            "connect failure keeps its name"
            `Quick
            test_connect_failed_keeps_its_name
        ] )
    ; ( "agent detailed API"
      , [ Alcotest.test_case
            "sync stream and legacy projection"
            `Quick
            test_agent_sync_stream_and_legacy_projection
        ; Alcotest.test_case
            "stream finalization"
            `Quick
            test_stream_finalization_keeps_empty_completion_evidence
        ] )
    ]
;;
