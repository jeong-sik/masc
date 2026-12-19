(* masc.operator_quiz_worker, the OCaml form of addons/operator-quiz/server.py
   (test_operator_quiz_worker.py): the four tools as the host calls them,
   their refusals, the reply frame, and state that outlives the worker. The
   calls go through Operator_quiz_worker.call, the handler the stdio server
   runs. *)

open Operator_quiz_fake_host
module Worker = Operator_quiz_worker
module State = Worker.State

let check_string = Alcotest.(check string)
let check_strings = Alcotest.(check (list string))
let check_int = Alcotest.(check int)

let context = `Assoc [ "instance_id", `String "operator-quiz-1"; "incarnation", `String "operator-quiz-1" ]
let board_grant = `Assoc [ "source_id", `String "board"; "kind", `String "board"; "visibilities", `List [ `String "public" ] ]
let binding_json = [ "sources", `List []; "language", `String "ko"; "timezone", `String "Asia/Seoul";
                     "records", `List [ board_grant ] ]
let opened_at = 1000.

let manifest ?(max_reply_bytes = 4194304) () =
  let files = [ "lane.toml", Printf.sprintf "revision = \"0.6.6\"\n[resources]\nmax_reply_bytes = %d\n" max_reply_bytes;
                "prompts/author.md", "author prompt"; "prompts/grade.md", "grade prompt" ] in
  match Worker.Manifest.of_files (fun path -> List.assoc_opt path files) with
  | Ok manifest -> manifest
  | Error problem -> Alcotest.fail problem

let start ?max_reply_bytes state = State.create ~state (manifest ?max_reply_bytes ()) ~now:(fun () -> opened_at)

let text (result : Mcp_protocol.Mcp_types.tool_result) =
  match result.content with
  | [ Mcp_protocol.Mcp_types.TextContent { text; _ } ] -> text
  | _ -> Alcotest.fail "one text content"

let call worker name arguments = Worker.call worker name (Some arguments)

let ok worker name arguments =
  let result = call worker name arguments in
  match result.is_error, result.structured_content with
  | Some false, Some output -> output
  | _ -> Alcotest.failf "%s refused: %s" name (text result)

let refused worker name arguments =
  let result = call worker name arguments in
  match result.is_error with
  | Some true -> text result
  | Some false | None -> Alcotest.failf "%s answered" name

let observe ?(binding = binding_json) worker =
  ok worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding; "sources", `List [] ])

let act worker request_id action =
  ok worker "lane_act" (`Assoc [ "context", context; "request_id", `String request_id; "action", `Assoc action ])

let compose worker request_id = act worker request_id [ "kind", `String "compose"; "questions", `Int 1 ]
let requests worker = items (get "requests" (ok worker "lane_host_requests" (`Assoc [])))

(* The host cycle: list, deliver one ready result, list again. *)
let run_host worker host =
  let rec go remaining =
    if remaining = 0 then Alcotest.fail "the worker kept listing new requests";
    match List.find_map (fun request -> Option.map (fun result -> (request, result)) (host.produce request))
            (requests worker) with
    | None -> ()
    | Some (request, result) ->
      let output = ok worker "lane_host_result" (`Assoc [ "request_id", get "request_id" request; "result", result ]) in
      check_string "accepted" {|{"accepted":true}|} (Yojson.Safe.to_string output);
      go (remaining - 1) in
  go 100

let host_with_posts () =
  let host = fake_host () in
  host.board <- [ post 2001 "the ledger records facts"; post 2002 "keepers choose their next step" ];
  host

let rows output lane = List.filter (fun row -> str (get "lane_id" row) = lane) (items (get "rows" output))
let one what = function [ only ] -> only | values -> Alcotest.failf "%s: %d, not one" what (List.length values)

let asked worker host =
  ignore (observe worker);
  ignore (compose worker "act-1");
  host.author <- answering [ first_quote ];
  run_host worker host;
  one "ask" (requests worker)

let answer_ask host ask response =
  Hashtbl.replace host.answers (str (get "request_id" ask)) (`Assoc [
      "status", `String "answered";
      "responder", `Assoc [ "surface", `String "dashboard"; "actor_id", `Null; "display_name", `Null ];
      "answered_at", `Float 1_800_000_000.;
      "answers", `List [ `Assoc [ "question_id", `String "q1"; "response", response ] ] ])

(* -- The tools. -- *)

let the_worker_advertises_its_four_tools_in_server_py_order () =
  check_strings "names" [ "lane_observe"; "lane_act"; "lane_host_requests"; "lane_host_result" ]
    (List.map (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name) Worker.Tools.all);
  let json tool = Yojson.Safe.to_string (Mcp_protocol.Mcp_types.tool_to_yojson tool) in
  let contains tool sub = Alcotest.(check bool) sub true (Addon_records.Json.contains (json tool) ~sub) in
  contains Worker.Tools.host_requests {|"inputSchema":{"type":"object","additionalProperties":false,"properties":{}}|};
  contains Worker.Tools.host_requests {|"readOnlyHint":true|};
  contains Worker.Tools.act {|"oneOf":[{"type":"object","title":"Compose"|};
  contains Worker.Tools.act {|"required":["kind","ask_id","question_id","note"]|};
  contains Worker.Tools.observe {|"outputSchema"|}

let the_manifest_must_carry_revision_frame_and_prompts () =
  let refusal files = match Worker.Manifest.of_files (fun path -> List.assoc_opt path files) with
    | Ok _ -> "taken"
    | Error problem -> problem in
  let prompts = [ "prompts/author.md", "a"; "prompts/grade.md", "g" ] in
  check_strings "refusals"
    [ "the worker carries no lane.toml"; "lane.toml names no revision";
      "lane.toml names no positive [resources] max_reply_bytes"; "the worker carries no prompts/grade.md" ]
    [ refusal prompts;
      refusal (("lane.toml", "[resources]\nmax_reply_bytes = 10\n") :: prompts);
      refusal (("lane.toml", "revision = \"1\"\n") :: prompts);
      refusal [ "lane.toml", "revision = \"1\"\n[resources]\nmax_reply_bytes = 10\n"; "prompts/author.md", "a" ] ];
  match Worker.Manifest.load () with
  | Ok manifest -> Alcotest.(check bool) "carried" true (manifest.max_reply_bytes > 0)
  | Error problem -> Alcotest.fail problem

(* -- Refusals. -- *)

let a_compose_before_the_first_observation_fails_before_effect state =
  let worker = start state in
  let answer = compose worker "act-1" in
  check_string "refused"
    {|{"status":"failed_before_effect","result":{"reason":"no observation has given this worker its binding yet","request_id":"act-1"},"output":{"rows":[],"coverage":[]}}|}
    (Yojson.Safe.to_string answer);
  check_int "nothing listed" 0 (List.length (requests worker))

let a_compose_without_a_count_or_a_binding_without_a_time_zone_is_refused state =
  let worker = start state in
  check_string "zone" "binding.timezone must name an IANA time zone, such as Asia/Seoul"
    (refused worker "lane_observe" (`Assoc [ "context", context; "sources", `List [];
                                             "binding", merge (`Assoc binding_json) [ "timezone", `String "Mars/Base" ] ]));
  ignore (observe worker);
  let answer = act worker "act-1" [ "kind", `String "compose" ] in
  check_strings "refused" [ "failed_before_effect"; "compose names how many questions to write" ]
    [ str (get "status" answer); str (get "reason" (get "result" answer)) ];
  check_int "nothing listed" 0 (List.length (requests worker))

let arguments_are_refused_in_server_py_words state =
  let worker = start state in
  check_strings "refusals"
    [ "observe arguments fields must be exactly ['binding', 'context', 'sources']";
      "binding.sources must be empty: this package reads binding.records and follows no lesson";
      "lane_host_requests arguments fields must be exactly []";
      "request_id must be a string";
      "unknown tool" ]
    [ refused worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding_json ]);
      refused worker "lane_observe" (`Assoc [ "context", context; "sources", `List [];
                                              "binding", merge (`Assoc binding_json) [ "sources", `List [ board_grant ] ] ]);
      refused worker "lane_host_requests" (`Assoc [ "x", `Int 1 ]);
      refused worker "lane_host_result" (`Assoc [ "request_id", `Int 1; "result", `Assoc [] ]);
      refused worker "lane_elsewhere" (`Assoc []) ];
  ignore (observe worker);
  let other = `Assoc [ "instance_id", `String "operator-quiz-1"; "incarnation", `String "operator-quiz-2" ] in
  check_string "incarnation" "request targets a different worker incarnation"
    (refused worker "lane_observe" (`Assoc [ "context", other; "binding", `Assoc binding_json; "sources", `List [] ]));
  let answer = act worker "act-1" [ "kind", `String "teach" ] in
  check_string "kind" "'teach' is not an action of this package" (str (get "reason" (get "result" answer)))

(* -- Through the worker. -- *)

let state_survives_a_worker_restart_on_the_same_volume state =
  let host = host_with_posts () in
  let ask = asked (start state) host in
  check_string "kind" "ask" (str (get "kind" ask));
  let second = start state in
  ignore (observe second);
  check_strings "same ask" [ Yojson.Safe.to_string ask ] (List.map Yojson.Safe.to_string (requests second));
  answer_ask host ask (`Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "a" ] ]);
  run_host second host;
  let output = observe second in
  let reveal = one "reveal" (rows output "quiz/questions") in
  check_strings "reveal" [ {|"correct"|}; {|{"kind":"choices","choice_ids":["a"]}|} ]
    (List.map (fun key -> Yojson.Safe.to_string (get key (get "fields" reveal))) [ "verdict"; "key" ]);
  check_string "session" {|"answered"|}
    (Yojson.Safe.to_string (get "state" (get "fields" (one "session" (rows output "quiz/sessions")))))

let a_written_answer_is_graded_through_the_worker state =
  let worker = start state in
  let host = host_with_posts () in
  let ask = asked worker host in
  answer_ask host ask (`Assoc [ "kind", `String "wrote"; "text", `String "facts" ]);
  host.grade <- judging ~rationale:"names facts" "correct";
  run_host worker host;
  let reveal = one "reveal" (rows (observe worker) "quiz/questions") in
  check_strings "judged" [ {|"correct"|}; {|"judgment"|} ]
    (List.map (fun key -> Yojson.Safe.to_string (get key (get "fields" reveal))) [ "verdict"; "by" ]);
  check_int "nothing listed" 0 (List.length (requests worker))

let a_dispute_through_the_worker_lists_a_grade_request state =
  let worker = start state in
  let host = host_with_posts () in
  let ask = asked worker host in
  answer_ask host ask (`Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "a" ] ]);
  run_host worker host;
  let ask_id = get "request_id" ask in
  let refused = act worker "d-0" [ "kind", `String "dispute"; "ask_id", ask_id; "question_id", `String "q1" ] in
  check_string "refused" "dispute names exactly ask_id, question_id and note" (str (get "reason" (get "result" refused)));
  let disputed = act worker "d-1" [ "kind", `String "dispute"; "ask_id", ask_id; "question_id", `String "q1";
                                     "note", `String "the post says plans too" ] in
  check_string "confirmed" "confirmed" (str (get "status" disputed));
  check_string "listed" (str (get "grade_request_id" (get "result" disputed)))
    (str (get "request_id" (one "grade request" (requests worker))));
  check_string "disputes" {|[{"note":"the post says plans too","action_request_id":"d-1"}]|}
    (Yojson.Safe.to_string (get "disputes" (get "fields" (one "reveal" (rows (get "output" disputed) "quiz/questions")))))

let a_result_for_no_listed_request_is_not_accepted_and_a_malformed_one_is_an_error state =
  let worker = start state in
  ignore (observe worker);
  ignore (compose worker "act-1");
  check_string "not accepted" {|{"accepted":false}|}
    (Yojson.Safe.to_string (ok worker "lane_host_result" (`Assoc [ "request_id", `String "elsewhere";
                                                                    "result", `Assoc [ "status", `String "x" ] ])));
  check_string "summary" {|{"accepted": false}|}
    (text (call worker "lane_host_result" (`Assoc [ "request_id", `String "elsewhere"; "result", `Assoc [ "status", `String "x" ] ])));
  let request = one "read" (requests worker) in
  ignore (refused worker "lane_host_result" (`Assoc [ "request_id", get "request_id" request;
                                                     "result", `Assoc [ "status", `String "answered" ] ]));
  check_strings "listed again" [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string (requests worker))

let no_key_is_published_before_the_answer state =
  let worker = start state in
  ignore (asked worker (host_with_posts ()));
  let output = observe worker in
  check_int "no reveal" 0 (List.length (rows output "quiz/questions"));
  let published = Yojson.Safe.to_string output in
  List.iter (fun sub -> Alcotest.(check bool) sub false (Addon_records.Json.contains published ~sub))
    [ {|"key"|}; "the ledg"; "lane-evidence:" ]

let export_returns_the_whole_log_as_a_retained_artifact state =
  let worker = start state in
  ignore (observe worker);
  ignore (compose worker "act-1");
  let exported = act worker "export-1" [ "kind", `String "export" ] in
  let data = read_file (Filename.concat (Filename.concat state "operator-quiz") "log.jsonl") in
  check_string "result" (Printf.sprintf {|{"sha256":"%s","bytes":%d}|} (sha256 data) (String.length data))
    (Yojson.Safe.to_string (get "result" exported));
  let artifact = one "artifact" (items (get "artifacts" (get "output" exported))) in
  check_string "data" data (Base64.decode_exn (str (get "data_base64" artifact)));
  check_string "evidence" (Printf.sprintf {|[{"artifact_id":"%s"}]|} (str (get "id" artifact)))
    (Yojson.Safe.to_string (get "evidence" (one "measures" (rows (get "output" exported) "quiz/measures"))))

let an_unreadable_log_refuses_a_compose state =
  let worker = start state in
  ignore (observe worker);
  ignore (compose worker "act-1");
  let log = Filename.concat (Filename.concat state "operator-quiz") "log.jsonl" in
  write_file log (read_file log ^ "not json\n");
  check_string "refused" "failed_before_effect" (str (get "status" (compose worker "act-2")));
  let refusal = refused worker "lane_host_requests" (`Assoc []) in
  Alcotest.(check bool) refusal true (Addon_records.Json.contains refusal ~sub:"the quiz log cannot be read: ")

(* -- The reply frame. -- *)

let author_delivery_records_an_ask_that_cannot_fit_the_listing state =
  let frame = 2048 in
  let worker = start ~max_reply_bytes:frame state in
  ignore (observe worker);
  let session_id = str (get "session_id" (get "result" (compose worker "compose"))) in
  let host = host_with_posts () in
  host.board <- [ post 2001 "the ledger records facts" ];
  let long = String.concat "" (List.init frame (fun _ -> "질")) in
  host.author <- answering [ (fun payload -> merge (first_quote payload) [ "prompt", `String long ]) ];
  List.iter (fun kind ->
    let request = one kind (requests worker) in
    check_string "kind" kind (str (get "kind" request));
    check_string "accepted" {|{"accepted":true}|}
      (Yojson.Safe.to_string (ok worker "lane_host_result" (`Assoc [ "request_id", get "request_id" request;
                                                                      "result", Option.get (host.produce request) ]))))
    [ "read_records"; "exact_output" ];
  let restarted = start ~max_reply_bytes:frame state in
  check_int "nothing listed" 0 (List.length (requests restarted));
  let session = one "session" (rows (observe restarted) "quiz/sessions") in
  check_string "failure" (Printf.sprintf {|{"kind":"ask_request_exceeds_frame","request_id":"%s-ask"}|} session_id)
    (Yojson.Safe.to_string (get "failure" (get "fields" session)))

(* Three sessions each wait on an ask. The first two do not fit one reply
   together; the second is left for a later listing and the third, small
   enough, is listed after the first. *)
let a_request_that_does_not_fit_with_the_ones_before_is_skipped_not_a_stop state =
  let frame = 4096 in
  let worker = start ~max_reply_bytes:frame state in
  ignore (observe worker);
  let host = host_with_posts () in
  let ask_with prompt request_id =
    ignore (compose worker request_id);
    host.author <- answering [ (fun payload -> merge (first_quote payload) [ "prompt", `String prompt ]) ];
    run_host worker host;
    host.board <- host.board @ [ post (2003 + List.length host.board) "a later decision on the board" ] in
  let wide = String.make 2200 'x' in
  ask_with wide "act-1";
  ask_with wide "act-2";
  ask_with "short" "act-3";
  let sessions = rows (observe worker) "quiz/sessions" in
  check_strings "asked" [ {|"asked"|}; {|"asked"|}; {|"asked"|} ]
    (List.map (fun row -> Yojson.Safe.to_string (get "state" (get "fields" row))) sessions);
  let listed = requests worker in
  check_strings "prompts" [ wide; "short" ]
    (List.map (fun ask -> str (get "prompt" (one "question" (items (get "questions" ask))))) listed);
  Alcotest.(check bool) "fits" true (State.listing_bytes listed <= frame)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_worker" [
    "tools", [
      Alcotest.test_case "four tools in server.py order" `Quick the_worker_advertises_its_four_tools_in_server_py_order;
      Alcotest.test_case "the manifest is carried whole" `Quick the_manifest_must_carry_revision_frame_and_prompts;
    ];
    "refusals", [
      case "a compose before the first observation" a_compose_before_the_first_observation_fails_before_effect;
      case "a compose without a count or a bad time zone"
        a_compose_without_a_count_or_a_binding_without_a_time_zone_is_refused;
      case "arguments are refused in server.py words" arguments_are_refused_in_server_py_words;
    ];
    "worker", [
      case "state survives a restart" state_survives_a_worker_restart_on_the_same_volume;
      case "a written answer is graded" a_written_answer_is_graded_through_the_worker;
      case "a dispute lists a grade request" a_dispute_through_the_worker_lists_a_grade_request;
      case "an unlisted or malformed result"
        a_result_for_no_listed_request_is_not_accepted_and_a_malformed_one_is_an_error;
      case "no key before the answer" no_key_is_published_before_the_answer;
      case "export returns the whole log" export_returns_the_whole_log_as_a_retained_artifact;
      case "an unreadable log refuses a compose" an_unreadable_log_refuses_a_compose;
    ];
    "frame", [
      case "an ask that cannot fit is recorded" author_delivery_records_an_ask_that_cannot_fit_the_listing;
      case "a request that does not fit is skipped, not a stop"
        a_request_that_does_not_fit_with_the_ones_before_is_skipped_not_a_stop;
    ];
  ]
