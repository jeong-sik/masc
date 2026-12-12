open Alcotest
module V = Masc.Runtime_probe_view

let provider ~runtime_id ~status : V.provider =
  { runtime_id
  ; provider_id = "p-" ^ runtime_id
  ; provider_display_name = "Provider"
  ; model_id = "m"
  ; model_api_name = "m-api"
  ; protocol = "openai"
  ; runtime_kind = "http"
  ; transport = V.Http
  ; auth_kind = "env"
  ; credential_required = true
  ; auth_present = true
  ; status
  ; http_status = None
  ; latency_ms = Some 12.5
  ; model_count = None
  ; content_type = None
  ; downloaded_bytes = None
  ; endpoint_url = None
  ; probe_url = None
  ; error = None
  ; checked_at = "t"
  }
;;

let probe providers =
  V.probe_of_providers ~source:"runtime.toml" ~checked_at:"t" ~default_runtime_id:None providers
;;

let ok id = provider ~runtime_id:id ~status:V.Reachable
let down id = provider ~runtime_id:id ~status:V.Network_error
let skipped id = provider ~runtime_id:id ~status:V.Skipped_cli
let status_of providers = V.probe_status_to_string (probe providers).status

(* The dashboard reads these keys in this order from the REST body. *)
let provider_keys =
  [ "runtime_id"; "provider_id"; "provider_display_name"; "model_id"; "model_api_name"
  ; "protocol"; "runtime_kind"; "transport"; "auth_kind"; "credential_required"
  ; "auth_present"; "status"; "reachable"; "http_status"; "latency_ms"; "model_count"
  ; "content_type"; "downloaded_bytes"; "endpoint_url"; "probe_url"; "error"
  ; "checked_at"
  ]
;;

let keys = function
  | `Assoc fields -> List.map fst fields
  | _ -> fail "an object was expected"
;;

let test_the_overall_status_ladder () =
  check string "all answered" "ok" (status_of [ ok "a"; ok "b" ]);
  check string "none asked" "idle" (status_of [ skipped "a" ]);
  check string "no providers" "idle" (status_of []);
  check string "some failed" "degraded" (status_of [ ok "a"; down "b" ]);
  check string "all failed" "unavailable" (status_of [ down "a"; down "b" ]);
  check string "a skip beside a failure is not an answer" "unavailable"
    (status_of [ skipped "a"; down "b" ])
;;

(* The three statuses the probe did not ask the provider for read reachable
   null and count as skipped; every other status but Reachable is a failure. *)
let test_a_stated_skip_is_not_a_failure () =
  List.iter
    (fun status ->
       let p = provider ~runtime_id:"a" ~status in
       check bool "reachable is null" true (V.provider_reachable p = None);
       check int "counted as skipped" 1 (probe [ p ]).summary.skipped;
       check bool "and does not clear probe_ok" true (probe [ p ]).probe_ok)
    [ V.Skipped_cli; V.Skipped_native_auth; V.Refused ];
  List.iter
    (fun status ->
       let p = provider ~runtime_id:"a" ~status in
       check bool "reachable is false" true (V.provider_reachable p = Some false);
       check int "counted as failed" 1 (probe [ p ]).summary.failed)
    [ V.Auth_failed
    ; V.Endpoint_not_found
    ; V.Server_error
    ; V.Http_error
    ; V.Invalid_execution_transport
    ; V.Invalid_endpoint
    ; V.Missing_auth
    ; V.Network_error
    ];
  check bool "an answer is reachable true" true
    (V.provider_reachable (ok "a") = Some true)
;;

let test_the_summary_and_errors () =
  let p = probe [ ok "a"; down "b"; skipped "c" ] in
  check int "runtimes" 3 p.summary.runtimes;
  check int "probed" 2 p.summary.probed;
  check int "reachable" 1 p.summary.reachable;
  check int "failed" 1 p.summary.failed;
  check int "skipped" 1 p.summary.skipped;
  check bool "a failure clears probe_ok" false p.probe_ok;
  check (list string) "one error per failed provider" [ "b: network_error" ] p.errors;
  check bool "no failure keeps probe_ok" true (probe [ ok "a"; skipped "c" ]).probe_ok
;;

let test_the_provider_json_keeps_its_keys () =
  check (list string) "key order" provider_keys (keys (V.provider_to_json (ok "a")));
  match V.provider_to_json (skipped "a") with
  | `Assoc fields ->
    check bool "a skip writes reachable as null" true
      (List.assoc "reachable" fields = `Null);
    check bool "status is spelled" true
      (List.assoc "status" fields = `String "skipped_cli")
  | _ -> fail "an object was expected"
;;

(* The REST body writes a time as a JSON float and an absent one as null. *)
let test_the_numbers_keep_their_json_type () =
  (match V.provider_to_json (ok "a") with
   | `Assoc fields ->
     check bool "latency_ms is a float" true
       (List.assoc "latency_ms" fields = `Float 12.5);
     check bool "an absent http_status is null" true
       (List.assoc "http_status" fields = `Null)
   | _ -> fail "an object was expected");
  let envelope ~refreshed_at_unix ~cache_age_sec : V.envelope =
    { generated_at = "t"
    ; refreshed_at_unix
    ; cache_ttl_sec = 30.0
    ; cache_age_sec
    ; cache_hit = true
    ; refresh_state = V.Refresh_fresh
    ; probe = probe []
    }
  in
  match
    ( V.to_json (envelope ~refreshed_at_unix:(Some 1790000000.0) ~cache_age_sec:(Some 12.5))
    , V.to_json (envelope ~refreshed_at_unix:None ~cache_age_sec:None) )
  with
  | `Assoc held, `Assoc cold ->
    check bool "cache_ttl_sec is a float" true
      (List.assoc "cache_ttl_sec" held = `Float 30.0);
    check bool "refreshed_at_unix is a float" true
      (List.assoc "refreshed_at_unix" held = `Float 1790000000.0);
    check bool "cache_age_sec is a float" true
      (List.assoc "cache_age_sec" held = `Float 12.5);
    check bool "before a probe landed refreshed_at_unix is null" true
      (List.assoc "refreshed_at_unix" cold = `Null);
    check bool "and cache_age_sec is null" true
      (List.assoc "cache_age_sec" cold = `Null)
  | _ -> fail "an object was expected"
;;

let test_the_envelope_json_keeps_its_keys () =
  let envelope : V.envelope =
    { generated_at = "t"
    ; refreshed_at_unix = None
    ; cache_ttl_sec = 30.0
    ; cache_age_sec = None
    ; cache_hit = false
    ; refresh_state = V.Refresh_warming_up
    ; probe = probe []
    }
  in
  let json = V.to_json envelope in
  check (list string) "envelope keys"
    [ "generated_at"; "refreshed_at_unix"; "cache_ttl_sec"; "cache_age_sec"; "cache_hit"
    ; "refresh_state"; "probe"
    ]
    (keys json);
  match json with
  | `Assoc fields ->
    check (list string) "probe keys"
      [ "source"; "status"; "probe_ok"; "checked_at"; "summary"; "providers"; "errors"
      ; "observations"; "limitations"
      ]
      (keys (List.assoc "probe" fields));
    check bool "refresh_state is spelled" true
      (List.assoc "refresh_state" fields = `String "warming_up")
  | _ -> fail "an object was expected"
;;

let test_the_degraded_probes_are_spelled () =
  let degraded status =
    V.degraded_probe
      ~source:"runtime.toml"
      ~checked_at:"t"
      ~status
      ~error:"e"
      ~observation:"o"
      ~limitation:"l"
  in
  check string "unreachable" "unreachable"
    (V.probe_status_to_string (degraded V.Unreachable).status);
  check string "warming_up" "warming_up"
    (V.probe_status_to_string (degraded V.Warming_up).status);
  check bool "no data is not ok" false (degraded V.Warming_up).probe_ok
;;

let test_equality_ignores_when_it_looked () =
  let a = probe [ ok "a"; down "b" ] in
  let later =
    { a with
      checked_at = "later"
    ; providers = List.map (fun (p : V.provider) -> { p with checked_at = "later" }) a.providers
    }
  in
  check bool "same findings, other times" true (V.equal_ignoring_check_times a later);
  let moved = probe [ ok "a"; ok "b" ] in
  check bool "a provider that came back" false (V.equal_ignoring_check_times a moved)
;;

let () =
  run
    "runtime_probe_view"
    [ ( "view"
      , [ test_case "overall status ladder" `Quick test_the_overall_status_ladder
        ; test_case "a stated skip is not a failure" `Quick
            test_a_stated_skip_is_not_a_failure
        ; test_case "summary and errors" `Quick test_the_summary_and_errors
        ; test_case "provider json keys" `Quick test_the_provider_json_keeps_its_keys
        ; test_case "json number types" `Quick test_the_numbers_keep_their_json_type
        ; test_case "envelope json keys" `Quick test_the_envelope_json_keeps_its_keys
        ; test_case "degraded probes" `Quick test_the_degraded_probes_are_spelled
        ; test_case "equality ignores check times" `Quick test_equality_ignores_when_it_looked
        ] )
    ]
;;
