open Test_graphql_api_fixture

module Log = Masc.Keeper_tool_call_log
module Json = Yojson.Safe.Util

let keeper = "editor"

(* A workspace whose tool call ledger is the one the server writes. [append]
   puts one row at the ledger's end. *)
let with_ledger f =
  with_workspace @@ fun ~base_path ~config ->
  Log.init ~base_path ();
  let ledger_dir = Log.store_dir () in
  Fun.protect
    ~finally:(fun () ->
      Option.iter (fun ledger_dir -> Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        ledger_dir;
      Log.reset_for_testing ())
  @@ fun () ->
  let path =
    match Log.current_log_path () with
    | Some path -> path
    | None -> Alcotest.fail "no tool call ledger"
  in
  mkdir_p (Filename.dirname path);
  let append row = Test_file_fixture.append_bytes path (Yojson.Safe.to_string (`Assoc row) ^ "\n") in
  f ~config ~append

let row ?(keeper = keeper) ?(output = `String "done") ?(extra = []) ~ts id =
  [ "record_kind", `String "tool_call"; "wire_outcome", `String "ok"; "duration_ms", `Float 3.
  ; "keeper", `String keeper; "execution_id", `String id; "ts", `Float ts; "tool", `String "Edit"
  ; "input", `Assoc [ "path", `String "story.md" ]; "output", output ]
  |> List.filter (fun (key, _) -> not (List.mem_assoc key extra))
  |> List.append extra

let of_turn trace_id turn = [ "trace_id", `String trace_id; "keeper_turn_id", `Int turn ]

let ask ~config ?variables_json query =
  exec_ok ~config ~reads_keeper:(String.equal keeper) ?variables_json query

let data field json =
  match Json.member "errors" json with
  | `Null -> json |> Json.member "data" |> Json.member field
  | errors -> Alcotest.failf "%s refused: %s" field (Yojson.Safe.to_string errors)

let refused json = Json.member "errors" json <> `Null
let ids calls = calls |> Json.to_list |> List.map (fun call -> Json.(member "executionId" call |> to_string))
let calls json = Json.member "calls" json

let window_query field ?limit ~from ~until () =
  Printf.sprintf
    "{ %s(keeper: \"%s\", from: %f, until: %f%s) { keeper from until truncated ledgerFrom health \
     staleReason calls { executionId } } }"
    field keeper from until
    (Option.fold ~none:"" ~some:(Printf.sprintf ", limit: %d") limit)

let turn_query ?(limit = 50) turn_ref =
  Printf.sprintf
    "{ keeperTurnToolCalls(keeper: \"%s\", turnRef: \"%s\", limit: %d) { turnRef clockReversed \
     window { from until truncated ledgerFrom calls { executionId turnRef tool surfacePost { \
     __typename ... on KeeperSurfacePostSent { service hasReceipt approvalRef } \
     ... on KeeperSurfacePostFailed { effect } } } } } }"
    keeper turn_ref limit

let string_list = Alcotest.(list string)

let test_exact_ids_reach_past_the_recent_calls () =
  with_ledger @@ fun ~config ~append ->
  let opaque = "old execution/+?&= 한글" in
  append (row ~ts:1. ~output:(`String "original") opaque);
  append (row ~keeper:"peer" ~ts:2. ~output:(`String "foreign") opaque);
  append (row ~ts:3. "twice");
  append (row ~ts:3. "twice");
  for i = 1 to 250 do append (row ~ts:(float_of_int (i + 3)) (Printf.sprintf "new-%d" i)) done;
  let recent =
    ask ~config "{ keeperToolCalls(keeper: \"editor\", limit: 200) { calls { executionId } } }"
    |> data "keeperToolCalls" |> calls |> ids
  in
  Alcotest.(check bool) "the old call is outside the recent ones" false (List.mem opaque recent);
  let exact requested =
    ask ~config
      ~variables_json:(`Assoc [ "ids", `List (List.map (fun id -> `String id) requested) ])
      "query($ids: [String!]!) { keeperToolCallsByExecutionIds(keeper: \"editor\", executionIds: \
       $ids) { executionId inputJson output } }"
  in
  let found = exact [ "twice"; opaque; "not-kept" ] |> data "keeperToolCallsByExecutionIds" in
  Alcotest.(check string_list) "both rows of one ID are said, and none is made up"
    (List.sort String.compare [ opaque; "twice"; "twice" ])
    (List.sort String.compare (ids found));
  let old = List.find (fun call -> Json.member "executionId" call = `String opaque) (Json.to_list found) in
  Alcotest.(check string) "the row is this Keeper's" "original" Json.(member "output" old |> to_string);
  Alcotest.(check string) "its input is kept" {|{"path":"story.md"}|}
    Json.(member "inputJson" old |> to_string);
  List.iter
    (fun (label, requested) -> Alcotest.(check bool) label true (refused (exact requested)))
    [ "a blank ID is refused", [ " " ]; "a repeated ID is refused", [ "x"; "x" ] ]

(* A gap says a call was made whose row is not in the ledger. Only the row of
   that same execution closes it. *)
let test_health_follows_the_missing_execution () =
  with_ledger @@ fun ~config ~append ->
  let now = Time_compat.now () in
  let gap keeper_name execution_id row_ts =
    Telemetry_coverage_gap.record ~masc_root:(Workspace.masc_dir config) ~source:"tool_call_io"
      ~producer:"keeper" ~durable_store:"tool_calls" ~dashboard_surface:"/graphql"
      ~stale_reason:"missing_row" ~keeper_name ~trace_id:"chosen" ~execution_id ~row_ts ()
  in
  let add trace_id id ts = append (row ~ts ~extra:[ "trace_id", `String trace_id ] id) in
  let check label health stale_reason =
    let page =
      ask ~config "{ keeperToolCalls(keeper: \"editor\", limit: 1) { health staleReason } }"
      |> data "keeperToolCalls"
    in
    Alcotest.(check (pair string (option string))) label (health, stale_reason)
      Json.(member "health" page |> to_string, member "staleReason" page |> to_string_option)
  in
  add "chosen" "different" now;
  gap "another" "lost" (now -. 5.);
  check "another Keeper's gap is not this one's" "ok" None;
  gap keeper "found" (now -. 3.);
  check "another execution does not close a gap" "coverage_gap" (Some "missing_row");
  add "chosen" "found" (now -. 3.);
  check "the row itself does" "ok" None;
  gap keeper "lost" (now -. 5.);
  add "wrong-trace" "lost" (now -. 5.);
  check "the same ID in another trace does not" "coverage_gap" (Some "missing_row")

let test_a_period_reads_its_calls () =
  with_ledger @@ fun ~config ~append ->
  List.iter
    (fun (keeper, id, ts) -> append (row ~keeper ~ts id))
    [ keeper, "before", 4.; keeper, "start", 5.; keeper, "inside", 7.; "peer", "peer", 7.
    ; keeper, "end", 10. ];
  let read ?limit from until =
    ask ~config (window_query "keeperToolCallsBetween" ?limit ~from ~until ())
  in
  let window json = data "keeperToolCallsBetween" json in
  let truncated window = Json.(member "truncated" window |> to_bool) in
  let period = window (read 5. 10.) in
  (* The start is in, the end is out, and another Keeper's call is not here. *)
  Alcotest.(check string_list) "calls of the period, oldest first" [ "start"; "inside" ]
    (ids (calls period));
  Alcotest.(check bool) "nothing left out" false (truncated period);
  Alcotest.(check (float 0.)) "the ledger's oldest call" 4.
    Json.(member "ledgerFrom" period |> to_number);
  let cut = window (read ~limit:1 0. 11.) in
  Alcotest.(check string_list) "the newest call is kept" [ "end" ] (ids (calls cut));
  Alcotest.(check bool) "the cut is said" true (truncated cut);
  (* A gap logged now lost no call of the period [5, 10); a period that holds
     it still answers the gap. *)
  Telemetry_coverage_gap.record ~masc_root:(Workspace.masc_dir config) ~source:"tool_call_io"
    ~producer:"period-test" ~durable_store:"tool-calls" ~dashboard_surface:"/graphql"
    ~stale_reason:"test-gap" ~keeper_name:keeper ();
  let health window = Json.(member "health" window |> to_string) in
  Alcotest.(check bool) "a later gap is not the period's" true
    (health (window (read 5. 10.)) <> "coverage_gap");
  Alcotest.(check string) "a gap in the period stands" "coverage_gap"
    (health (window (read 5. (Unix.gettimeofday () +. 60.))));
  Alcotest.(check bool) "a period that ends before it starts" true (refused (read 10. 5.))

(* The server answers requests before it opens the ledger it writes to. *)
let test_a_ledger_not_opened_yet_is_read () =
  with_ledger @@ fun ~config ~append ->
  append (row ~ts:7. "kept");
  Log.reset_for_testing ();
  List.iter
    (fun (field, query) ->
      Alcotest.(check string_list) (field ^ " reads the ledger itself") [ "kept" ]
        (ask ~config query |> data field |> calls |> ids))
    [ ( "keeperToolCalls"
      , "{ keeperToolCalls(keeper: \"editor\") { calls { executionId } } }" )
    ; "keeperToolCallsBetween", window_query "keeperToolCallsBetween" ~from:5. ~until:10. ()
    ]

let test_an_unreadable_row_costs_no_other () =
  with_ledger @@ fun ~config ~append ->
  append (row ~ts:6. "good");
  append (row ~ts:7. ~extra:[ "failure_class", `String "from-another-version" ] "bad");
  let recent =
    ask ~config
      "{ keeperToolCalls(keeper: \"editor\") { count health staleReason calls { executionId } } }"
    |> data "keeperToolCalls"
  in
  let between from until =
    ask ~config (window_query "keeperToolCallsBetween" ~from ~until ())
    |> data "keeperToolCallsBetween"
  in
  let health answer = Json.(member "health" answer |> to_string) in
  List.iter
    (fun (label, answer) ->
      Alcotest.(check string_list) (label ^ " keeps the readable call") [ "good" ] (ids (calls answer));
      Alcotest.(check string) (label ^ " says it has a hole") "coverage_gap" (health answer);
      Alcotest.(check bool) (label ^ " names the row") true
        (String_util.contains_substring Json.(member "staleReason" answer |> to_string)
           "execution_id bad"))
    [ "the newest calls", recent; "a period", between 5. 10. ];
  Alcotest.(check int) "both rows were looked at" 2 Json.(member "count" recent |> to_int);
  Alcotest.(check bool) "a period without that row has no hole" true
    (health (between 5. 7.) <> "coverage_gap")

(* Attaches a shipped service by the catalog of tools it answered, and gives
   the name one of them is called by. *)
let attach_service ~(config : Workspace.config) remote_name =
  let provider_id = "github" in
  let provider =
    match Keeper_oauth_declarations.find provider_id with
    | Some (Keeper_oauth_declarations.Declared provider) -> provider
    | Some (Keeper_oauth_declarations.Unreadable _) | None ->
      Alcotest.failf "%s is not declared" provider_id
  in
  let path =
    Masc.Keeper_identity_tools.catalog_path ~base_path:config.base_path ~keeper_name:keeper
      ~provider_id ~account:Keeper_oauth_account.default
  in
  mkdir_p (Filename.dirname path);
  write_raw path
    (Yojson.Safe.to_string
       (`Assoc
           [ "provider_id", `String provider_id; "provider_label", `String "GitHub"
           ; "discovered_at", `Float 1.
           ; ( "tools"
             , `List
                 [ `Assoc
                     [ "name", `String remote_name; "description", `String "reads one"
                     ; "input_schema", `Assoc [ "type", `String "object" ] ] ] ) ]));
  Masc.Keeper_identity_tools.model_tool_name ~provider ~remote_name

(* A failed call of a tool no attached service owns is not a connector's. *)
let test_connector_failures_leave_out_other_failures () =
  with_ledger @@ fun ~config ~append ->
  let service_tool = "tool", `String (attach_service ~config "get_issue") in
  let failed = "wire_outcome", `String "error" in
  append (row ~ts:6. ~extra:[ service_tool; failed ] "service-failed");
  append (row ~ts:7. ~extra:[ service_tool ] "service-answered");
  append (row ~ts:7. ~extra:[ failed ] "own-tool-failed");
  let read from until =
    ask ~config (window_query "keeperConnectorFailures" ~from ~until ())
  in
  let window = data "keeperConnectorFailures" (read 5. 10.) in
  Alcotest.(check string_list) "only the service's failed call" [ "service-failed" ]
    (ids (calls window));
  Alcotest.(check (pair (float 0.) (float 0.))) "the period it read" (5., 10.)
    Json.(member "from" window |> to_number, member "until" window |> to_number);
  Alcotest.(check bool) "a period that ends before it starts" true (refused (read 10. 5.));
  let all = ask ~config (window_query "keeperConnectorCalls" ~from:5. ~until:10. ()) in
  Alcotest.(check string_list) "every call of the service, and no other"
    [ "service-failed"; "service-answered" ] (ids (calls (data "keeperConnectorCalls" all)))

let finished_turn config =
  Masc_test_deps.write_closed_turn_log ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_name:keeper ~trace_id:"trace-a" [ 1 ]
  |> ignore

let test_a_turn_keeps_its_own_calls () =
  with_ledger @@ fun ~config ~append ->
  finished_turn config;
  append (row ~ts:1.5 ~extra:(of_turn "trace-a" 1) "wanted");
  append (row ~ts:1.5 ~extra:(of_turn "trace-a" 2) "next");
  append (row ~ts:1.5 ~extra:(of_turn "trace-b" 1) "recreated");
  let turn = ask ~config (turn_query ~limit:1 "trace-a#1") |> data "keeperTurnToolCalls" in
  Alcotest.(check string) "the turn that was asked" "trace-a#1" Json.(member "turnRef" turn |> to_string);
  Alcotest.(check bool) "its clock ran forwards" false Json.(member "clockReversed" turn |> to_bool);
  let window = Json.member "window" turn in
  Alcotest.(check (float 0.)) "the turn can report a gap before the first retained call" 1.5
    Json.(member "ledgerFrom" window |> to_number);
  Alcotest.(check bool) "other turns' calls take no room" false
    Json.(member "truncated" window |> to_bool);
  Alcotest.(check string_list) "only its own call" [ "wanted" ] (ids (calls window));
  Alcotest.(check string_list) "which names the turn" [ "trace-a#1" ]
    Json.(calls window |> to_list |> List.map (fun call -> member "turnRef" call |> to_string));
  Alcotest.(check bool) "a turn that never ended has no answer" true
    (ask ~config (turn_query "missing#1") |> data "keeperTurnToolCalls" = `Null);
  Alcotest.(check bool) "a reference that names no turn is refused" true
    (refused (ask ~config (turn_query "oops")))

(* What [surfacePost] tells of a post leaves out the service's own message
   identifier. The call's [output] still holds it. *)
let test_a_post_says_what_it_left_behind () =
  with_ledger @@ fun ~config ~append ->
  finished_turn config;
  let approval = Agent_core_sha256.hex "one-shot" in
  let post ?(extra = []) id =
    row ~ts:1.5
      ~output:(`String (Masc.Keeper_surface_post.ok_json ~surface:"slack" ~message_id:"private-receipt" ()))
      ~extra:(extra @ (("tool", `String "keeper_surface_post") :: of_turn "trace-a" 1))
      id
  in
  append (post ~extra:[ "disposition", `String "completed"; "post_approval_ref", `String approval ] "sent");
  append
    (post
       ~extra:
         [ "disposition", `String "failed"; "wire_outcome", `String "error"
         ; "post_failure_effect", `String "proven_pre_effect" ]
       "failed");
  append (row ~ts:1.5 ~extra:(of_turn "trace-a" 1) "edit");
  let body = ask ~config (turn_query "trace-a#1") in
  let posts =
    data "keeperTurnToolCalls" body |> Json.member "window" |> calls |> Json.to_list
    |> List.map (fun call -> Json.(member "executionId" call |> to_string, member "surfacePost" call))
  in
  let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
  let check label id expected = Alcotest.check json label expected (List.assoc id posts) in
  check "a post that went out" "sent"
    (`Assoc
       [ "__typename", `String "KeeperSurfacePostSent"; "service", `String "SLACK"
       ; "hasReceipt", `Bool true; "approvalRef", `String approval ]);
  check "a post that did not" "failed"
    (`Assoc [ "__typename", `String "KeeperSurfacePostFailed"; "effect", `String "PROVEN_PRE_EFFECT" ]);
  check "a call that is no post" "edit" `Null;
  Alcotest.(check bool) "surfacePost does not hold the service's identifier" false
    (String_util.contains_substring (Yojson.Safe.to_string body) "private-receipt")

(* A result kept elsewhere is told apart from a tool that printed the same
   text itself. *)
let test_a_stored_result_is_a_reference () =
  with_ledger @@ fun ~config ~append ->
  let sha256 = String.make 64 'a' in
  let reference =
    `Assoc
      [ ( "_blob"
        , `Assoc
            [ "sha256", `String sha256; "bytes", `Int 123; "mime", `String "text/plain"
            ; "preview", `String "first line" ] ) ]
  in
  append (row ~ts:1. ~output:reference "stored");
  append (row ~ts:2. ~output:(`String (Yojson.Safe.to_string reference)) "printed");
  let stored =
    ask ~config
      "{ keeperToolCalls(keeper: \"editor\") { calls { executionId storedOutput { sha256 bytes mime \
       preview } } } }"
    |> data "keeperToolCalls" |> calls |> Json.to_list
    |> List.map (fun call -> Json.(member "executionId" call |> to_string, member "storedOutput" call))
  in
  Alcotest.(check bool) "the reference is read" true
    (List.assoc "stored" stored
     = `Assoc
         [ "sha256", `String sha256; "bytes", `Int 123; "mime", `String "text/plain"
         ; "preview", `String "first line" ]);
  Alcotest.(check bool) "printed text is not one" true (List.assoc "printed" stored = `Null)

let test_an_unreadable_ledger_is_an_error () =
  with_ledger @@ fun ~config ~append:_ ->
  let ledger =
    match Log.store_dir () with
    | Some dir -> dir
    | None -> Alcotest.fail "no tool call ledger"
  in
  Fs_compat.remove_tree ledger;
  write_raw ledger "not a ledger directory";
  finished_turn config;
  List.iter
    (fun (field, query) ->
      Alcotest.(check bool) (field ^ " is not an empty success") true (refused (ask ~config query)))
    [ "keeperToolCalls", "{ keeperToolCalls(keeper: \"editor\") { count } }"
    ; "keeperToolCallsBetween", window_query "keeperToolCallsBetween" ~from:0. ~until:5. ()
    ; "keeperConnectorCalls", window_query "keeperConnectorCalls" ~from:0. ~until:5. ()
    ; ( "keeperConnectorFailures"
      , window_query "keeperConnectorFailures" ~from:0. ~until:5. () )
    ; "keeperTurnToolCalls", turn_query "trace-a#1"
    ; ( "keeperToolCallsByExecutionIds"
      , "{ keeperToolCallsByExecutionIds(keeper: \"editor\", executionIds: [\"x\"]) { tool } }" )
    ]

let suites =
  let open Alcotest in
  [ ( "keeperToolCalls"
    , [ test_case "an execution ID reaches a call outside the recent ones" `Quick
          test_exact_ids_reach_past_the_recent_calls
      ; test_case "health follows the execution whose row is missing" `Quick
          test_health_follows_the_missing_execution
      ; test_case "a stored result is a reference, printed text is not" `Quick
          test_a_stored_result_is_a_reference
      ; test_case "an unreadable ledger is an error" `Quick test_an_unreadable_ledger_is_an_error
      ; test_case "a ledger the server has not opened yet is read" `Quick
          test_a_ledger_not_opened_yet_is_read
      ; test_case "an unreadable row is told and costs no other" `Quick
          test_an_unreadable_row_costs_no_other
      ] )
  ; ( "keeperToolCallWindow"
    , [ test_case "a period reads its calls" `Quick test_a_period_reads_its_calls
      ; test_case "connector failures leave out other failures" `Quick
          test_connector_failures_leave_out_other_failures
      ; test_case "a turn keeps its own calls" `Quick test_a_turn_keeps_its_own_calls
      ; test_case "a post says what it left behind" `Quick test_a_post_says_what_it_left_behind
      ] )
  ]
