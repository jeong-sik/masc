(* masc.operator_quiz_worker: the four tools as the host calls them, their
   refusals, and state that outlives the worker. The cases are those of the
   Python worker's tests at 8b99be90f7c. The calls go through
   Operator_quiz_worker.call, the handler the stdio server runs; the reply
   frame is test_operator_quiz_worker_frame.ml. *)

open Operator_quiz_worker_harness

(* -- The tools. -- *)

(* tools/list as the server sends it, run over an in-memory transport. *)
let tools_list state =
  let module Memory = Mcp_protocol_eio.Memory_transport in
  let module Jsonrpc = Mcp_protocol.Jsonrpc in
  let module Server = Worker.Server (Memory) in
  Eio_main.run @@ fun _env ->
  let client, server = Memory.create_pair () in
  let listed = ref `Null in
  Eio.Fiber.both
    (fun () -> Server.run (start state) (manifest ()) ~transport:server)
    (fun () ->
      (match Memory.write client (Jsonrpc.Request { jsonrpc = "2.0"; id = Jsonrpc.Int 1; method_ = "tools/list"; params = None }) with
       | Ok () -> ()
       | Error problem -> Alcotest.fail problem);
      (match Memory.read client with
       | Some (Ok (Jsonrpc.Response { result; _ })) -> listed := result
       | Some (Ok _ | Error _) | None -> Alcotest.fail "tools/list was not answered");
      Memory.close client);
  items (get "tools" !listed)

(* The digests are those of the Python worker at 8b99be90f7c: the digest of
   each field of its tool entries. lane_observe's description drops that
   worker's sentence about lessons, which this package does not follow. An
   input schema is compared without its titles and descriptions: they are the
   words of the form an operator fills, and this package's own. *)
let rec without_words = function
  | `Assoc fields ->
    `Assoc (List.filter_map (fun (key, value) ->
        match key with "title" | "description" -> None | _ -> Some (key, without_words value)) fields)
  | `List items -> `List (List.map without_words items)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value -> value

let tools_list_sends_the_four_tools_with_server_py_schemas_and_annotations state =
  let digest value = match Addon_records.Json.digest value with Ok digest -> digest | Error _ -> Alcotest.fail "digest" in
  let field tool key = match get key tool with `Null -> "-" | value -> digest value in
  let tools = tools_list state in
  let seen = List.map (fun tool ->
      String.concat " " (str (get "name" tool)
                         :: List.sort String.compare (match tool with `Assoc fields -> List.map fst fields | _ -> [])
                         @ (digest (without_words (get "inputSchema" tool))
                            :: List.map (field tool) [ "outputSchema"; "annotations" ])))
      tools in
  let other_writes = "73a3e8d549eea999d3de31ff52b0e27d51638d6060a922263264427c67a8cbb4" in
  check_strings "tools"
    [ "lane_act annotations description inputSchema name "
      ^ "6d59ca87d0928de794dd4b3effffb341425dbbf74e71e80535e9ee501e1f4fd4 - " ^ other_writes;
      "lane_host_requests annotations description inputSchema name "
      ^ "99334726611ccf58a148b0814696bfa6fe08c1b2d027e946beccf5a74331c9aa - "
      ^ "ae78503371695cf7d7b89784165a967b2135219ecf6527f06a2c1c73d05c6ae6";
      "lane_host_result annotations description inputSchema name "
      ^ "6df6575fad8c55ac3c5ad778e78fd34cded0f3b9570f6be455145e7217679dd3 - " ^ other_writes;
      "lane_observe annotations description inputSchema name outputSchema "
      ^ "2e629d3937e213c80179c9aef44dc1d449deaf36513940e71a8e23437b27b403 "
      ^ "2b2fc952222b38cf50ff898e0d9a980b0037bcf585388558cd7e584ae1ca9cdd " ^ other_writes ]
    (List.sort String.compare seen);
  check_strings "descriptions"
    [ "compose: start a quiz session; dispute: grade one answered question again with a note; export: return the whole log.";
      "The host requests this package waits for.";
      "Consume one delivered host request result.";
      "Publish the quiz sessions, reveals, topics, items and measures." ]
    (List.map (fun name ->
         str (get "description" (List.find (fun tool -> String.equal (str (get "name" tool)) name) tools)))
        [ "lane_act"; "lane_host_requests"; "lane_host_result"; "lane_observe" ])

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
  List.iter (fun (request_id, action) ->
    let answer = act worker request_id action in
    check_strings request_id [ "failed_before_effect"; "compose names how many questions to write" ]
      [ str (get "status" answer); str (get "reason" (get "result" answer)) ])
    [ "act-1", [ "kind", `String "compose" ];
      "act-2", [ "kind", `String "compose"; "questions", `Int 0 ];
      "act-3", [ "kind", `String "compose"; "questions", `Bool true ] ];
  check_int "nothing listed" 0 (List.length (requests worker))

let arguments_are_refused_in_server_py_words state =
  let worker = start state in
  check_strings "refusals"
    [ "observe arguments fields must be exactly ['binding', 'context', 'sources']";
      "sources must be an array";
      "binding.sources must be empty: this package reads binding.records and follows no lesson";
      "lane_host_requests arguments fields must be exactly []";
      "request_id must be a string";
      "unknown tool" ]
    [ refused worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding_json ]);
      refused worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding_json; "sources", `Assoc [] ]);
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

(* json.loads keeps the last value of a key named twice, at the place the
   key first came; the 0.6.x Python worker read the arguments so. *)
let a_key_named_twice_in_a_result_takes_its_last_value state =
  let worker = start state in
  let host = host_with_posts () in
  ignore (observe worker);
  ignore (compose worker "act-1");
  let request = one "read" (requests worker) in
  check_string "accepted" {|{"accepted":true}|}
    (Yojson.Safe.to_string (ok worker "lane_host_result" (`Assoc [
         "request_id", `String "elsewhere"; "result", `Assoc [ "status", `String "x" ];
         "request_id", get "request_id" request; "result", Option.get (host.produce request) ])))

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

let an_unreadable_log_refuses_a_compose_and_an_export state =
  let worker = start state in
  ignore (observe worker);
  ignore (compose worker "act-1");
  let log = Filename.concat (Filename.concat state "operator-quiz") "log.jsonl" in
  write_file log (read_file log ^ "not json\n");
  check_string "refused" "failed_before_effect" (str (get "status" (compose worker "act-2")));
  let unreadable text = Alcotest.(check bool) text true (Addon_records.Json.contains text ~sub:"the quiz log cannot be read: ") in
  unreadable (refused worker "lane_host_requests" (`Assoc []));
  let exported = act worker "export-1" [ "kind", `String "export" ] in
  check_string "export" "failed_before_effect" (str (get "status" exported));
  unreadable (str (get "reason" (get "result" exported)))

(* An answer given at a time no Python datetime holds is kept, but no
   observation can show it. A dispute is written all the same, so it is
   confirmed with no rows (the 0.6.x Python worker answered
   failed_before_effect there).
   An export writes nothing and its artifact rides on the observation, so
   it is refused, not confirmed without the artifact. *)
let an_observation_that_cannot_be_read_confirms_a_dispute_and_refuses_an_export state =
  let worker = start state in
  let host = host_with_posts () in
  let ask = asked worker host in
  let ask_id = get "request_id" ask in
  Hashtbl.replace host.answers (str ask_id) (`Assoc [
      "status", `String "answered";
      "responder", `Assoc [ "surface", `String "dashboard"; "actor_id", `Null; "display_name", `Null ];
      "answered_at", `Float 1e20;
      "answers", `List [ `Assoc [ "question_id", `String "q1";
                                  "response", `Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "a" ] ] ] ] ]);
  run_host worker host;
  let unreadable = "the quiz log cannot be read: time 1e+20 is outside the dates a Python datetime holds" in
  check_string "observe" unreadable
    (refused worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding_json; "sources", `List [] ]));
  let disputed = act worker "d-1" [ "kind", `String "dispute"; "ask_id", ask_id; "question_id", `String "q1";
                                     "note", `String "the post says plans too" ] in
  let grade = one "grade request" (requests worker) in
  check_string "dispute"
    (Printf.sprintf {|{"status":"confirmed","result":{"grade_request_id":%s},"output":{"rows":[],"coverage":[]}}|}
       (Yojson.Safe.to_string (get "request_id" grade)))
    (Yojson.Safe.to_string disputed);
  let exported = act worker "export-1" [ "kind", `String "export" ] in
  check_string "export"
    (Printf.sprintf {|{"status":"failed_before_effect","result":{"reason":"%s","request_id":"export-1"},"output":{"rows":[],"coverage":[]}}|}
       unreadable)
    (Yojson.Safe.to_string exported)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_worker" [
    "tools", [
      case "tools/list sends server.py's schemas and annotations"
        tools_list_sends_the_four_tools_with_server_py_schemas_and_annotations;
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
      case "an unreadable log refuses a compose and an export" an_unreadable_log_refuses_a_compose_and_an_export;
      case "an observation that cannot be read after an action"
        an_observation_that_cannot_be_read_confirms_a_dispute_and_refuses_an_export;
      case "a key named twice takes its last value" a_key_named_twice_in_a_result_takes_its_last_value;
    ];
  ]
