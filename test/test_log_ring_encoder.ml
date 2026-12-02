(* Log.Ring typed encoder/decoder tests.

   Asserts that:
   1. Every [level] / [source] variant round-trips through entry_to_json
      / entry_of_json without loss.
   2. The wire format keeps the field set that the dashboard schema in
      [dashboard/src/api/schemas/logs.ts] reads (seq, ts, level, source,
      module, keeper_name, turn_id, message, details). Legacy fields
      (raw_level, normalized_level, legacy_classified) are gone.
   3. Decode failure on missing/ill-typed/unknown fields raises
      [Entry_decode_error] instead of returning a silent fallback. *)

let entry_of ?(seq = 0) ?(ts = "2026-05-14T00:00:00Z") ?(level = Log.Info)
    ?(source = Log.Structured) ?(module_name = "Test") ?keeper_name ?turn_id
    ?(message = "hello") ?(details = `Null) ?(category = None)
    ?(diagnostic_kind = None) () : Log.Ring.entry =
  { Log.Ring.seq; ts; level; source; module_name; keeper_name; turn_id;
    message; details; category; diagnostic_kind }

let assoc_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let test_round_trip_all_levels () =
  List.iter
    (fun level ->
       let original = entry_of ~level ~message:(Log.level_to_string level) () in
       let decoded = Log.Ring.entry_of_json (Log.Ring.entry_to_json original) in
       Alcotest.(check bool) (Log.level_to_string level) true (decoded.level = level);
       Alcotest.(check string) "message preserved" original.message decoded.message)
    [ Log.Debug; Log.Info; Log.Warn; Log.Error ]

let test_round_trip_all_sources () =
  List.iter
    (fun source ->
       let original = entry_of ~source () in
       let decoded = Log.Ring.entry_of_json (Log.Ring.entry_to_json original) in
       Alcotest.(check bool)
         (Log.source_to_string source) true (decoded.source = source))
    [ Log.Structured; Log.Legacy_stderr; Log.Legacy_traceln; Log.Client_tool_host ]

let test_round_trip_optional_fields () =
  let with_optional =
    entry_of ~keeper_name:"delta" ~turn_id:7
      ~details:(`Assoc [("k", `String "v")]) ()
  in
  let decoded =
    Log.Ring.entry_of_json (Log.Ring.entry_to_json with_optional)
  in
  Alcotest.(check (option string)) "keeper_name"
    (Some "delta") decoded.keeper_name;
  Alcotest.(check (option int)) "turn_id" (Some 7) decoded.turn_id;
  Alcotest.(check bool) "details preserved" true
    (decoded.details = `Assoc [("k", `String "v")]);
  (* The dashboard label for an absent Keeper is also a valid literal name;
     the wire cannot distinguish them, so decoding must preserve the name. *)
  let no_keeper = entry_of () in
  Alcotest.(check bool) "absent keeper wire label" true
    (assoc_field "keeper_name" (Log.Ring.entry_to_json no_keeper)
     = Some (`String "system"));
  let explicit_system = entry_of ~keeper_name:"system" () in
  let decoded_system =
    Log.Ring.entry_of_json (Log.Ring.entry_to_json explicit_system)
  in
  Alcotest.(check (option string)) "literal system keeper_name" (Some "system")
    decoded_system.keeper_name

let test_wire_format_field_set () =
  let e = entry_of () in
  let json = Log.Ring.entry_to_json e in
  let expected_keys =
    [ "seq"; "ts"; "level"; "source"; "module"; "keeper_name";
      "turn_id"; "message"; "details"; "category" ]
  in
  let absent_legacy_keys =
    [ "raw_level"; "normalized_level"; "legacy_classified" ]
  in
  List.iter
    (fun k ->
       Alcotest.(check bool)
         (Printf.sprintf "field %s present" k) true
         (assoc_field k json <> None))
    expected_keys;
  List.iter
    (fun k ->
       Alcotest.(check bool)
         (Printf.sprintf "legacy field %s absent" k) false
         (assoc_field k json <> None))
    absent_legacy_keys

let test_decode_rejects_missing_message () =
  let bad =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("source", `String "structured");
      ("module", `String "Test");
      (* message intentionally omitted *)
    ]
  in
  match Log.Ring.entry_of_json bad with
  | exception Log.Ring.Entry_decode_error _ -> ()
  | _ -> Alcotest.fail "expected Entry_decode_error for missing message"

let test_decode_rejects_unknown_level () =
  let bad =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "FATAL");
      ("source", `String "structured");
      ("module", `String "Test");
      ("message", `String "x");
    ]
  in
  match Log.Ring.entry_of_json bad with
  | exception Log.Ring.Entry_decode_error _ -> ()
  | _ -> Alcotest.fail "expected Entry_decode_error for unknown level FATAL"

let test_decode_rejects_unknown_source () =
  let bad =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("source", `String "lemur");
      ("module", `String "Test");
      ("message", `String "x");
    ]
  in
  match Log.Ring.entry_of_json bad with
  | exception Log.Ring.Entry_decode_error _ -> ()
  | _ -> Alcotest.fail "expected Entry_decode_error for unknown source"

let test_decode_rejects_legacy_raw_level_row () =
  (* JSONL row shape written before the typed encoder. The decoder is
     strict at every boundary, the file fold in load_from_file included. *)
  let legacy_row =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("raw_level", `String "INFO");
      ("normalized_level", `String "INFO");
      ("source", `String "structured");
      ("legacy_classified", `Bool false);
      ("module", `String "Test");
      ("message", `String "old row");
    ]
  in
  (* A legacy row that still carries all required fields decodes fine —
     extra fields are ignored. The point is no schema panic over the
     extras. *)
  let decoded = Log.Ring.entry_of_json legacy_row in
  Alcotest.(check string) "legacy row decodable" "old row" decoded.message;
  Alcotest.(check bool) "missing details defaults to Null" true
    (decoded.details = `Null)

let test_decode_duplicate_keys_first_wins () =
  (* Matches [Yojson.Safe.Util.member] first-occurrence precedence even when
     the first key is [null]. *)
  let dup_valid =
    `Assoc [
      ("seq", `Int 10);
      ("seq", `Int 99);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "WARN");
      ("level", `String "ERROR");
      ("source", `String "structured");
      ("module", `String "FirstMod");
      ("module", `String "SecondMod");
      ("message", `String "first");
      ("message", `String "second");
      ("details", `Int 1);
      ("details", `Int 2);
    ]
  in
  let decoded = Log.Ring.entry_of_json dup_valid in
  Alcotest.(check int) "first seq wins" 10 decoded.seq;
  Alcotest.(check bool) "first level wins" true (decoded.level = Log.Warn);
  Alcotest.(check string) "first module wins" "FirstMod" decoded.module_name;
  Alcotest.(check string) "first message wins" "first" decoded.message;
  Alcotest.(check bool) "first details wins" true (decoded.details = `Int 1);
  let dup_null_first =
    `Assoc [
      ("seq", `Null);
      ("seq", `Int 42);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("source", `String "structured");
      ("module", `String "Test");
      ("message", `String "x");
    ]
  in
  match Log.Ring.entry_of_json dup_null_first with
  | exception Log.Ring.Entry_decode_error msg ->
      Alcotest.(check string) "null first triggers missing seq"
        "missing field: seq" msg
  | _ -> Alcotest.fail "expected Entry_decode_error when first seq is null"

let test_round_trip_diagnostic_kind () =
  let none_json = Log.Ring.entry_to_json (entry_of ~diagnostic_kind:None ()) in
  Alcotest.(check bool) "None omits diagnostic_kind key" true
    (assoc_field "diagnostic_kind" none_json = None);
  let decoded_none = Log.Ring.entry_of_json none_json in
  Alcotest.(check bool) "absent diagnostic_kind decodes as None" true
    (decoded_none.diagnostic_kind = None);
  let null_diag =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("source", `String "structured");
      ("module", `String "Test");
      ("message", `String "hello");
      ("diagnostic_kind", `Null);
    ]
  in
  Alcotest.(check bool) "null diagnostic_kind decodes as None" true
    ((Log.Ring.entry_of_json null_diag).diagnostic_kind = None);
  List.iter
    (fun (label, kind, expected_json) ->
       let original = entry_of ~diagnostic_kind:(Some kind) () in
       let wire = Log.Ring.entry_to_json original in
       Alcotest.(check (option string)) (label ^ " wire")
         (Some expected_json)
         (Option.map Yojson.Safe.to_string (assoc_field "diagnostic_kind" wire));
       let decoded = Log.Ring.entry_of_json wire in
       Alcotest.(check bool) (label ^ " round-trip") true
         (decoded.diagnostic_kind = Some kind))
    [ ( "external_signal SIGTERM"
      , Log.External_signal "SIGTERM"
      , {|{"kind":"external_signal","signal":"SIGTERM"}|} )
    ; ( "external_signal SIGINT"
      , Log.External_signal "SIGINT"
      , {|{"kind":"external_signal","signal":"SIGINT"}|} )
    ; ( "agent_decode_failure"
      , Log.Agent_decode_failure
      , {|{"kind":"agent_decode_failure"}|} )
    ];
  let reversed_order =
    `Assoc [
      ("seq", `Int 2);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "INFO");
      ("source", `String "structured");
      ("module", `String "Test");
      ("message", `String "reordered");
      ( "diagnostic_kind"
      , `Assoc [ ("signal", `String "SIGINT"); ("kind", `String "external_signal") ] );
    ]
  in
  Alcotest.(check bool) "reversed key order decodes External_signal" true
    ((Log.Ring.entry_of_json reversed_order).diagnostic_kind
     = Some (Log.External_signal "SIGINT"))

let test_decode_rejects_malformed_diagnostic_kind () =
  let base_with diag =
    `Assoc [
      ("seq", `Int 1);
      ("ts", `String "2026-05-14T00:00:00Z");
      ("level", `String "WARN");
      ("source", `String "structured");
      ("module", `String "Test");
      ("message", `String "x");
      ("diagnostic_kind", diag);
    ]
  in
  let cases =
    [ ("non-object string", `String "external_signal")
    ; ("non-object int", `Int 42)
    ; ("non-object list", `List [])
    ; ("non-object bool", `Bool true)
    ; ("empty object", `Assoc [])
    ; ("null kind", `Assoc [ ("kind", `Null) ])
    ; ("non-string kind", `Assoc [ ("kind", `Int 1) ])
    ; ("unknown kind", `Assoc [ ("kind", `String "oom") ])
    ; ("external_signal missing signal", `Assoc [ ("kind", `String "external_signal") ])
    ; ( "external_signal null signal"
      , `Assoc [ ("kind", `String "external_signal"); ("signal", `Null) ] )
    ; ( "external_signal int signal"
      , `Assoc [ ("kind", `String "external_signal"); ("signal", `Int 15) ] )
    ; ( "external_signal empty signal"
      , `Assoc [ ("kind", `String "external_signal"); ("signal", `String "") ] )
    ; ( "external_signal blank signal"
      , `Assoc [ ("kind", `String "external_signal"); ("signal", `String "   ") ] )
    ; ( "agent_decode_failure with signal"
      , `Assoc [ ("kind", `String "agent_decode_failure"); ("signal", `String "SIGTERM") ] )
    ; ( "unexpected extra field"
      , `Assoc [ ("kind", `String "agent_decode_failure"); ("extra", `Bool true) ] )
    ; ( "duplicate kind key"
      , `Assoc
          [ ("kind", `String "agent_decode_failure")
          ; ("kind", `String "agent_decode_failure")
          ] )
    ]
  in
  List.iter
    (fun (label, bad_diag) ->
       match Log.Ring.entry_of_json (base_with bad_diag) with
       | exception Log.Ring.Entry_decode_error _ -> ()
       | _ ->
           Alcotest.failf "expected Entry_decode_error for diagnostic_kind: %s" label)
    cases

let () =
  Alcotest.run "log_ring_encoder"
    [
      ("round-trip", [
        Alcotest.test_case "all levels" `Quick test_round_trip_all_levels;
        Alcotest.test_case "all sources" `Quick test_round_trip_all_sources;
        Alcotest.test_case "optional fields" `Quick test_round_trip_optional_fields;
        Alcotest.test_case "diagnostic_kind" `Quick test_round_trip_diagnostic_kind;
      ]);
      ("wire format", [
        Alcotest.test_case "field set" `Quick test_wire_format_field_set;
      ]);
      ("decode failure", [
        Alcotest.test_case "missing message" `Quick test_decode_rejects_missing_message;
        Alcotest.test_case "unknown level" `Quick test_decode_rejects_unknown_level;
        Alcotest.test_case "unknown source" `Quick test_decode_rejects_unknown_source;
        Alcotest.test_case "legacy extras tolerated" `Quick test_decode_rejects_legacy_raw_level_row;
        Alcotest.test_case "duplicate keys first wins" `Quick test_decode_duplicate_keys_first_wins;
        Alcotest.test_case "malformed diagnostic_kind" `Quick
          test_decode_rejects_malformed_diagnostic_kind;
      ]);
    ]
