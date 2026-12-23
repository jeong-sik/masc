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

let test_the_overall_status_ladder () =
  let is name status providers = check bool name true ((probe providers).status = status) in
  is "all answered" V.Healthy [ ok "a"; ok "b" ];
  is "none asked" V.Idle [ skipped "a" ];
  is "no providers" V.Idle [];
  is "some failed" V.Degraded [ ok "a"; down "b" ];
  is "all failed" V.Unavailable [ down "a"; down "b" ];
  is "a skip beside a failure is not an answer" V.Unavailable [ skipped "a"; down "b" ]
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

let test_a_degraded_probe_found_nothing () =
  let warming =
    V.degraded_probe
      ~source:"runtime.toml"
      ~checked_at:"t"
      ~status:V.Warming_up
      ~error:"e"
      ~observation:"o"
      ~limitation:"l"
  in
  check bool "it keeps the status it was given" true (warming.status = V.Warming_up);
  check bool "no data is not ok" false warming.probe_ok;
  check int "and counts nothing" 0 warming.summary.runtimes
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
        ; test_case "a degraded probe found nothing" `Quick
            test_a_degraded_probe_found_nothing
        ; test_case "equality ignores check times" `Quick test_equality_ignores_when_it_looked
        ] )
    ]
;;
