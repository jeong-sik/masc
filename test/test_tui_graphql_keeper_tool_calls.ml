(** TUI GraphQL [Query.keeperToolCalls] and [Query.keeperToolCallsByExecutionIds]
    contract test.

    Decodes answers shaped as the server's schema gives them through
    [Masc_tui_protocol.Wire_keeper_tool_calls], and checks that the enum names the
    two ATD files read are the names [schema.graphql] declares. A call's result
    is one enum; the TUI never reads a disposition string. *)

module Graphql_api = Masc.Graphql_api
module Wire_keeper_tool_calls = Masc_tui_protocol.Wire_keeper_tool_calls
module Calls_t = Masc_tui_protocol.Keeper_tool_calls_graphql_t
module Calls_j = Masc_tui_protocol.Keeper_tool_calls_graphql_j
module Lookup_t = Masc_tui_protocol.Keeper_tool_call_lookup_graphql_t
module Lookup_j = Masc_tui_protocol.Keeper_tool_call_lookup_graphql_j

let contains ~sub s =
  let n = String.length sub
  and m = String.length s in
  let rec at i = i + n <= m && (String.equal (String.sub s i n) sub || at (i + 1)) in
  at 0
;;

(* A call as the server answers it: every selected key is present, null where
   the call has no value. *)
let call ?(execution_id = `Null) ?(outcome = "SUCCEEDED") ?(failure_class = `Null)
    ?(execution_mode = `Null) ?(input_json = "{}") ?(file_target = `Null) ~ts ~tool
    () : Yojson.Safe.t =
  `Assoc
    [ "ts", `Float ts
    ; "tool", `String tool
    ; "executionId", execution_id
    ; "toolUseId", `Null
    ; "turnKind", `Null
    ; "durationMs", `Null
    ; "outcome", `String outcome
    ; "failureClass", failure_class
    ; "executionMode", execution_mode
    ; "batchIndex", `Null
    ; "batchSize", `Null
    ; "definitionSource", `Null
    ; "inputJson", `String input_json
    ; "output", `String ""
    ; "resultBytes", `Null
    ; "truncatedTo", `Null
    ; "fileTarget", file_target
    ]
;;

let page_answer calls : Yojson.Safe.t =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "keeperToolCalls"
            , `Assoc
                [ "keeper", `String "alpha"
                ; "count", `Int (List.length calls)
                ; "health", `String "healthy"
                ; "staleReason", `Null
                ; "calls", `List calls
                ] )
          ] )
    ]
;;

let lookup_answer calls : Yojson.Safe.t =
  `Assoc [ "data", `Assoc [ "keeperToolCallsByExecutionIds", `List calls ] ]
;;

let ok = function
  | Ok v -> v
  | Error e -> Alcotest.failf "decode refused: %s" e
;;

let refused = function
  | Ok _ -> Alcotest.fail "decoded; a refusal was expected"
  | Error e -> e
;;

let outcome_name = Wire_keeper_tool_calls.tool_call_outcome_label

let test_a_page_decodes_typed_and_newest_first () =
  let page =
    ok
      (Wire_keeper_tool_calls.decode_keeper_tool_calls
         (page_answer
            [ call ~ts:1.0 ~tool:"older" ()
            ; call ~ts:2.0 ~tool:"newer" ~execution_id:(`String "e2")
                ~outcome:"FAILED" ~failure_class:(`String "POLICY_REJECTION")
                ~execution_mode:(`String "SERIAL") ~input_json:{|{"a":1}|}
                ~file_target:
                  (`Assoc
                    [ "path", `String "lib/a.ml"
                    ; "lines", `Assoc [ "startLine", `Int 12; "endLine", `Int 40 ]
                    ])
                ()
            ]))
  in
  Alcotest.(check string) "keeper" "alpha" page.keeper;
  Alcotest.(check int) "count" 2 page.count;
  Alcotest.(check (option string)) "health" (Some "healthy") page.health;
  Alcotest.(check (option string)) "stale reason" None page.stale_reason;
  Alcotest.(check (list string)) "newest first" [ "newer"; "older" ]
    (List.map (fun (e : Wire_keeper_tool_calls.tool_call_entry) -> e.tool) page.entries);
  match page.entries with
  | [ newer; older ] ->
    Alcotest.(check string) "outcome" "failed" (outcome_name newer.outcome);
    Alcotest.(check (option string)) "failure class" (Some "policy_rejection")
      (Option.map Wire_keeper_tool_calls.tool_failure_class_label newer.failure_class);
    Alcotest.(check (option string)) "execution mode" (Some "serial")
      (Option.map Wire_keeper_tool_calls.tool_execution_mode_label newer.execution_mode);
    Alcotest.(check (option string)) "execution id" (Some "e2") newer.execution_id;
    Alcotest.(check string) "input parsed back to JSON" {|{"a":1}|}
      (Yojson.Safe.to_string newer.input);
    (match newer.file_target with
     | Some { path = "lib/a.ml"; lines = Some (12, 40) } -> ()
     | Some _ | None -> Alcotest.fail "file target was not read");
    Alcotest.(check string) "an older call defaults to succeeded" "completed"
      (outcome_name older.outcome);
    Alcotest.(check bool) "no failure class" true (Option.is_none older.failure_class)
  | _ -> Alcotest.fail "expected two entries"
;;

let test_every_outcome_reads_its_own_variant () =
  List.iter
    (fun (wire, label) ->
      let page =
        ok
          (Wire_keeper_tool_calls.decode_keeper_tool_calls
             (page_answer [ call ~ts:1.0 ~tool:"t" ~outcome:wire () ]))
      in
      match page.entries with
      | [ e ] -> Alcotest.(check string) wire label (outcome_name e.outcome)
      | _ -> Alcotest.fail "expected one entry")
    [ "SUCCEEDED", "completed"
    ; "DEFERRED", "deferred"
    ; "FAILED", "failed"
    ; "UNSETTLED", "unsettled"
    ; "MALFORMED", "malformed"
    ]
;;

let test_a_lookup_carries_no_health () =
  let page =
    ok
      (Wire_keeper_tool_calls.decode_keeper_tool_call_lookup ~keeper:"alpha"
         (lookup_answer [ call ~ts:1.0 ~tool:"t" ~execution_id:(`String "e1") () ]))
  in
  Alcotest.(check string) "keeper is the one asked" "alpha" page.keeper;
  Alcotest.(check int) "count" 1 page.count;
  Alcotest.(check (option string)) "no health" None page.health;
  Alcotest.(check (option string)) "no stale reason" None page.stale_reason
;;

let test_an_answer_it_cannot_read_is_refused () =
  let decode_one c = Wire_keeper_tool_calls.decode_keeper_tool_calls (page_answer [ c ]) in
  Alcotest.(check bool) "inputJson that is not JSON names the key" true
    (contains ~sub:"inputJson" (refused (decode_one (call ~ts:1.0 ~tool:"t" ~input_json:"{" ()))));
  Alcotest.(check bool) "an outcome the schema does not have" true
    (Result.is_error (decode_one (call ~ts:1.0 ~tool:"t" ~outcome:"HALFWAY" ())));
  Alcotest.(check bool) "a line range that is not 1-based" true
    (contains ~sub:"1-based"
       (refused
          (decode_one
             (call ~ts:1.0 ~tool:"t"
                ~file_target:
                  (`Assoc
                    [ "path", `String "a.ml"
                    ; "lines", `Assoc [ "startLine", `Int 0; "endLine", `Int 3 ]
                    ])
                ()))));
  Alcotest.(check bool) "a GraphQL error is carried" true
    (contains ~sub:"denied"
       (refused
          (Wire_keeper_tool_calls.decode_keeper_tool_calls
             (`Assoc [ "errors", `List [ `Assoc [ "message", `String "denied" ] ] ]))))
;;

let test_the_lookup_ids_and_the_path_follow_one_rule () =
  Alcotest.(check (option (list string))) "trimmed, non-blank, distinct"
    (Some [ "a"; "b" ])
    (Wire_keeper_tool_calls.tool_call_lookup_ids (Some [ "a"; " a "; ""; "b" ]));
  Alcotest.(check (option (list string))) "an empty list reads the recent calls" None
    (Wire_keeper_tool_calls.tool_call_lookup_ids (Some []));
  Alcotest.(check (option (list string))) "only blanks read the recent calls" None
    (Wire_keeper_tool_calls.tool_call_lookup_ids (Some [ " "; "" ]));
  let lookup_path =
    Wire_keeper_tool_calls.keeper_tool_calls_path ~keeper:"alpha" ~execution_ids:[ "a"; "b" ] ()
  in
  Alcotest.(check bool) "ids read the lookup field" true
    (contains ~sub:"keeperToolCallsByExecutionIds" lookup_path);
  let recent_path = Wire_keeper_tool_calls.keeper_tool_calls_path ~keeper:"alpha" ~limit:9999 () in
  Alcotest.(check bool) "no ids read the page field" false
    (contains ~sub:"keeperToolCallsByExecutionIds" recent_path);
  Alcotest.(check bool) "the page field is read" true
    (contains ~sub:"keeperToolCalls" recent_path);
  Alcotest.(check bool) "the limit is clamped to 200" true
    (contains ~sub:"%22limit%22%3A200%7D" recent_path)
;;

(* The names an ATD enum reads as JSON, in declaration order. *)
let atd_names to_string values =
  List.map
    (fun v ->
      match Yojson.Safe.from_string (to_string v) with
      | `String s -> s
      | _ -> Alcotest.fail "an enum is written as a JSON string")
    values
;;

let sdl_enum_values sdl name =
  let header = "enum " ^ name ^ " {\n" in
  let n = String.length header in
  let rec find i =
    if i + n > String.length sdl then Alcotest.failf "schema.graphql has no enum %s" name
    else if String.equal (String.sub sdl i n) header then i + n
    else find (i + 1)
  in
  let start = find 0 in
  let stop = String.index_from sdl start '}' in
  String.sub sdl start (stop - start)
  |> String.split_on_char '\n'
  |> List.map String.trim
  |> List.filter (fun s -> not (String.equal s ""))
;;

let test_the_enum_names_are_the_schemas () =
  let sdl = Graphql_api.sdl () in
  let check name atd =
    Alcotest.(check (list string)) name (sdl_enum_values sdl name) atd
  in
  check "KeeperToolCallOutcome"
    (atd_names
       (fun v -> Calls_j.string_of_tool_call_outcome v)
       Calls_t.[ SUCCEEDED; DEFERRED; FAILED; UNSETTLED; MALFORMED ]);
  check "KeeperToolFailureClass"
    (atd_names
       (fun v -> Calls_j.string_of_tool_failure_class v)
       Calls_t.
         [ DEPENDENCY_UNAVAILABLE
         ; POLICY_REJECTION
         ; RUNTIME_FAILURE
         ; WORKFLOW_REJECTION
         ; OPERATOR_CANCELLED
         ]);
  check "KeeperToolExecutionMode"
    (atd_names
       (fun v -> Calls_j.string_of_tool_execution_mode v)
       Calls_t.[ CONCURRENT; SERIAL ]);
  check "KeeperToolCallOutcome"
    (atd_names
       (fun v -> Lookup_j.string_of_tool_call_outcome v)
       Lookup_t.[ SUCCEEDED; DEFERRED; FAILED; UNSETTLED; MALFORMED ]);
  check "KeeperToolFailureClass"
    (atd_names
       (fun v -> Lookup_j.string_of_tool_failure_class v)
       Lookup_t.
         [ DEPENDENCY_UNAVAILABLE
         ; POLICY_REJECTION
         ; RUNTIME_FAILURE
         ; WORKFLOW_REJECTION
         ; OPERATOR_CANCELLED
         ]);
  check "KeeperToolExecutionMode"
    (atd_names
       (fun v -> Lookup_j.string_of_tool_execution_mode v)
       Lookup_t.[ CONCURRENT; SERIAL ])
;;

let () =
  Alcotest.run "tui_graphql_keeper_tool_calls"
    [ ( "keeperToolCalls"
      , [ Alcotest.test_case "a page decodes typed, newest first" `Quick
            test_a_page_decodes_typed_and_newest_first
        ; Alcotest.test_case "every outcome reads its own variant" `Quick
            test_every_outcome_reads_its_own_variant
        ; Alcotest.test_case "a lookup carries no health" `Quick
            test_a_lookup_carries_no_health
        ; Alcotest.test_case "an answer it cannot read is refused" `Quick
            test_an_answer_it_cannot_read_is_refused
        ; Alcotest.test_case "the lookup ids and the path follow one rule" `Quick
            test_the_lookup_ids_and_the_path_follow_one_rule
        ; Alcotest.test_case "the enum names are the schema's" `Quick
            test_the_enum_names_are_the_schemas
        ] )
    ]
;;
