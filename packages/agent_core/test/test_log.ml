(** Tests for Log module — structured logging. *)

open Agent_core

(* ── Helpers ──────────────────────────────────────────────────── *)

let log = Log.create ~module_name:"test" ()

let setup () =
  Log.clear_sinks ();
  Log.set_global_level Debug
;;

let wait_until predicate =
  while not (predicate ()) do
    Domain.cpu_relax ()
  done
;;

(* ── Tests ────────────────────────────────────────────────────── *)

let test_collector_sink () =
  setup ();
  let sink, get = Log.collector_sink () in
  Log.add_sink sink;
  Log.info log "hello" [ Log.S ("key", "val") ];
  let records = get () in
  Alcotest.(check int) "one record" 1 (List.length records);
  let r = List.hd records in
  Alcotest.(check string) "message" "hello" r.message;
  Alcotest.(check string) "module" "test" r.module_name
;;

let test_level_filtering () =
  setup ();
  Log.set_global_level Warn;
  let sink, get = Log.collector_sink () in
  Log.add_sink sink;
  Log.debug log "skipped" [];
  Log.info log "skipped" [];
  Log.warn log "included" [];
  Log.error log "included" [];
  let records = get () in
  Alcotest.(check int) "two records" 2 (List.length records)
;;

let test_field_to_json () =
  let cases =
    [ Log.S ("name", "alice"), ("name", `String "alice")
    ; Log.I ("count", 42), ("count", `Int 42)
    ; Log.F ("ratio", 0.5), ("ratio", `Float 0.5)
    ; Log.B ("ok", true), ("ok", `Bool true)
    ; Log.J ("data", `List [ `Int 1 ]), ("data", `List [ `Int 1 ])
    ]
  in
  List.iter
    (fun (field, (ek, ev)) ->
       let k, v = Log.field_to_json field in
       Alcotest.(check string) "key" ek k;
       Alcotest.(check string)
         "value"
         (Yojson.Safe.to_string ev)
         (Yojson.Safe.to_string v))
    cases
;;

let test_explicit_env_secret_field_is_redacted () =
  let getenv name =
    if String.equal name "AGENT_CORE_TEST_EXPLICIT_SECRET" then Some "opaque-env-value" else None
  in
  match Llm_provider.Secret.of_env ~getenv "AGENT_CORE_TEST_EXPLICIT_SECRET" with
  | None -> Alcotest.fail "expected the injected environment value"
  | Some secret ->
    let key, value = Log.field_to_json (Log.Secret ("credential", secret)) in
    Alcotest.(check string) "key" "credential" key;
    Alcotest.(check string) "typed secret" {|"<redacted>"|} (Yojson.Safe.to_string value)
;;

let test_multiple_sinks () =
  setup ();
  let sink1, get1 = Log.collector_sink () in
  let sink2, get2 = Log.collector_sink () in
  Log.add_sink sink1;
  Log.add_sink sink2;
  Log.info log "fanout" [];
  Alcotest.(check int) "sink1" 1 (List.length (get1 ()));
  Alcotest.(check int) "sink2" 1 (List.length (get2 ()))
;;

let test_concurrent_add_sink_keeps_all_registrations () =
  setup ();
  let domain_count = max 2 (min 8 (Domain.recommended_domain_count ())) in
  let rounds = 32 in
  for round = 1 to rounds do
    Log.clear_sinks ();
    let ready = Atomic.make 0 in
    let go = Atomic.make false in
    let counters = Array.init domain_count (fun _ -> Atomic.make 0) in
    let domains =
      List.init domain_count (fun i ->
        Domain.spawn (fun () ->
          ignore (Atomic.fetch_and_add ready 1);
          wait_until (fun () -> Atomic.get go);
          let sink (_record : Log.record) =
            ignore (Atomic.fetch_and_add counters.(i) 1)
          in
          Log.add_sink sink))
    in
    wait_until (fun () -> Atomic.get ready = domain_count);
    Atomic.set go true;
    List.iter Domain.join domains;
    Log.info log "fanout-concurrent" [ Log.I ("round", round) ];
    Array.iteri
      (fun i counter ->
         Alcotest.(check int)
           (Printf.sprintf "round %d sink %d invoked once" round i)
           1
           (Atomic.get counter))
      counters
  done
;;

let test_clear_sinks_racing_add_sink_removes_stale_sinks () =
  setup ();
  let rounds = 64 in
  for round = 1 to rounds do
    Log.clear_sinks ();
    let old_hits = Atomic.make 0 in
    let new_hits = Atomic.make 0 in
    let old_sink (_record : Log.record) = ignore (Atomic.fetch_and_add old_hits 1) in
    let new_sink (_record : Log.record) = ignore (Atomic.fetch_and_add new_hits 1) in
    Log.add_sink old_sink;
    let ready = Atomic.make 0 in
    let go = Atomic.make false in
    let clear_domain =
      Domain.spawn (fun () ->
        ignore (Atomic.fetch_and_add ready 1);
        wait_until (fun () -> Atomic.get go);
        Log.clear_sinks ())
    in
    let add_domain =
      Domain.spawn (fun () ->
        ignore (Atomic.fetch_and_add ready 1);
        wait_until (fun () -> Atomic.get go);
        Log.add_sink new_sink)
    in
    wait_until (fun () -> Atomic.get ready = 2);
    Atomic.set go true;
    Domain.join clear_domain;
    Domain.join add_domain;
    Log.info log "clear-vs-add" [ Log.I ("round", round) ];
    Alcotest.(check int)
      (Printf.sprintf "round %d old sink should stay cleared" round)
      0
      (Atomic.get old_hits);
    Alcotest.(check bool)
      (Printf.sprintf "round %d new sink is either kept or cleared" round)
      true
      (let hits = Atomic.get new_hits in
       hits = 0 || hits = 1)
  done
;;

let test_empty_fields () =
  setup ();
  let sink, get = Log.collector_sink () in
  Log.add_sink sink;
  Log.info log "bare" [];
  let records = get () in
  let r = List.hd records in
  Alcotest.(check int) "no fields" 0 (List.length r.fields)
;;

let test_all_levels () =
  setup ();
  let sink, get = Log.collector_sink () in
  Log.add_sink sink;
  Log.debug log "d" [];
  Log.info log "i" [];
  Log.warn log "w" [];
  Log.error log "e" [];
  let records = get () in
  Alcotest.(check int) "four records" 4 (List.length records);
  let messages = List.map (fun (r : Log.record) -> r.message) records in
  Alcotest.(check (list string)) "order" [ "d"; "i"; "w"; "e" ] messages
;;

(* ── Additional coverage tests ─────────────────────────────── *)

let test_emit_below_level () =
  setup ();
  Log.set_global_level Log.Error;
  let sink, get = Log.collector_sink () in
  Log.add_sink sink;
  Log.debug log "should be skipped" [];
  Log.info log "also skipped" [];
  Log.warn log "also skipped" [];
  let records = get () in
  Alcotest.(check int) "0 below error" 0 (List.length records);
  setup () (* Reset for other tests *)
;;

(* ── Runner ───────────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "Log"
    [ ( "sink"
      , [ Alcotest.test_case "collector" `Quick test_collector_sink
        ; Alcotest.test_case "level filtering" `Quick test_level_filtering
        ; Alcotest.test_case "multiple sinks" `Quick test_multiple_sinks
        ; Alcotest.test_case
            "concurrent add_sink keeps all registrations"
            `Quick
            test_concurrent_add_sink_keeps_all_registrations
        ; Alcotest.test_case
            "clear_sinks racing add_sink removes stale sinks"
            `Quick
            test_clear_sinks_racing_add_sink_removes_stale_sinks
        ] )
    ; ( "field"
      , [ Alcotest.test_case "to_json" `Quick test_field_to_json
        ; Alcotest.test_case
            "explicit env secret is redacted"
            `Quick
            test_explicit_env_secret_field_is_redacted
        ] )
    ; ( "record"
      , [ Alcotest.test_case "empty fields" `Quick test_empty_fields
        ] )
    ; ( "integration"
      , [ Alcotest.test_case "all levels" `Quick test_all_levels
        ; Alcotest.test_case "emit below level" `Quick test_emit_below_level
        ] )
    ]
;;
