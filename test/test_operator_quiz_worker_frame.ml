(* The reply frame of masc.operator_quiz_worker (the frame cases of the
   Python worker's tests at 8b99be90f7c): what a listing holds, what is
   recorded as too large, and the last check of every reply. A reply is
   measured as the line the stdio transport writes. *)

open Operator_quiz_worker_harness
module S = Mcp_protocol.Mcp_types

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
  Alcotest.(check bool) "fits" true (Worker.Reply.bytes (Worker.Reply.listing listed) <= frame)

let wire_bytes ?(id = 2) result =
  let line = Mcp_protocol.Jsonrpc.make_response_json ~id:(Mcp_protocol.Jsonrpc.Int id)
    ~result:(S.tool_result_to_yojson result) in
  String.length (Yojson.Safe.to_string line ^ "\n")

let listing_size requests = wire_bytes ~id:min_int (Worker.Reply.listing requests)

let packing_boundaries () =
  let module Reply = Worker.Reply in
  let item i =
    `Assoc [ "id", `Int i; "body", `String "가나다\n\\\"\127\000";
             "since", `Float (1_750_000_000. +. float_of_int i) ] in
  let first = item 0 in
  let result = Reply.listing [first] in
  let size = listing_size [first] in
  Alcotest.(check int) "widest integer id and newline" size (Reply.bytes result);
  Alcotest.(check int) "single request" size (Reply.listing_bytes first);
  List.iter (fun id ->
    Alcotest.(check bool) "id is covered" true (wire_bytes ~id result <= size))
    [min_int; -1; 0; 1; max_int];
  List.iter (fun count ->
    let requests = List.init count item in
    let check limit expected =
      let selected = Reply.select ~max_reply_bytes:limit requests in
      if not (List.equal Yojson.Safe.equal expected selected) then
        Alcotest.failf "wrong selection for %d items at %d bytes" count limit in
    let exact = listing_size requests in
    check exact requests;
    if count > 0 then check (exact - 1) (List.take (count - 1) requests))
    [0; 1; 2; 9; 10; 99; 100; 999; 1000]

let packing_matches_full_encoding () =
  let random = Random.State.make [| 314 |] in
  for _trial = 1 to 128 do
    let requests = List.init (1 + Random.State.int random 24) (fun index ->
      let body = String.make (Random.State.int random 128) (Char.chr (Random.State.int random 128)) in
      `Assoc ["id", `Int index; "inputs", `List [`Bool true; `Null; `String body]]) in
    let max_reply_bytes = Random.State.int random (listing_size requests + 1) in
    let expected = List.fold_left (fun kept request ->
      let candidate = kept @ [request] in
      if listing_size candidate <= max_reply_bytes then candidate else kept) [] requests in
    let actual = Worker.Reply.select ~max_reply_bytes requests in
    if not (List.equal Yojson.Safe.equal expected actual) then
      Alcotest.failf "selection differs from full encoding at %d bytes" max_reply_bytes
  done

(* One post of [count] DEL characters. Yojson writes each as \u007f, six
   bytes, where the 0.6.x Python worker's json.dumps wrote one, so a
   measure of that worker's line lets a request through that the reply
   cannot carry.
   Each size here is listed on a line that fits, or recorded as too large;
   no listing is an error reply. *)
let del_characters_near_the_frame_are_listed_within_it_or_recorded_as_too_large state =
  let frame = 4096 in
  let outcome count =
    let state = Filename.concat state (string_of_int count) in
    Sys.mkdir state 0o755;
    let worker = start ~max_reply_bytes:frame state in
    ignore (observe worker);
    let session_id = str (get "session_id" (get "result" (compose worker "act-1"))) in
    let host = fake_host () in
    host.board <- [ post 2001 (String.make count '\x7f' ^ "the ledger records facts") ];
    let rec go remaining =
      if remaining = 0 then Alcotest.fail "the worker kept listing new requests";
      let result = call worker "lane_host_requests" (`Assoc []) in
      (match result.is_error with
       | Some false -> ()
       | Some true | None -> Alcotest.failf "%d DEL: an error reply: %s" count (text result));
      Alcotest.(check bool) (Printf.sprintf "%d DEL: on the wire within the frame" count) true
        (wire_bytes result <= frame);
      match items (get "requests" (Option.get result.structured_content)) with
      | [ request ] when String.equal (str (get "kind" request)) "read_records" ->
        ignore (ok worker "lane_host_result" (`Assoc [ "request_id", get "request_id" request;
                                                       "result", Option.get (host.produce request) ]));
        go (remaining - 1)
      | [ request ] when String.equal (str (get "kind" request)) "exact_output" -> "listed"
      | [] -> Yojson.Safe.to_string (get "failure" (get "fields" (one "session" (rows (observe worker) "quiz/sessions"))))
      | requests -> Alcotest.failf "%d DEL: %d requests listed" count (List.length requests) in
    (session_id, go 10) in
  List.iter (fun count ->
    let session_id, outcome = outcome count in
    let too_large = Printf.sprintf {|{"kind":"author_request_exceeds_frame","request_id":"%s-author-0"}|} session_id in
    check_string (Printf.sprintf "%d DEL" count) (if count <= 300 then "listed" else too_large) outcome)
    [ 0; 300; 600; 1200; 2400; 3600 ]

let a_reply_over_the_frame_is_replaced_by_an_error_that_says_nothing_was_sent state =
  let worker = start ~max_reply_bytes:200 state in
  let result = call worker "lane_observe" (`Assoc [ "context", context; "binding", `Assoc binding_json; "sources", `List [] ]) in
  check_string "refusal" "the reply exceeds the declared max_reply_bytes; nothing was sent" (text result);
  Alcotest.(check (option bool)) "error" (Some true) result.is_error

let too_small_for_any_pending_request state =
  let normal = start state in
  ignore (observe normal);
  ignore (compose normal "saved");
  let pending = one "pending read" (requests normal) in
  let required = Worker.Reply.bytes (Worker.Reply.listing [ pending ]) in
  let reopened bytes = start ~max_reply_bytes:bytes state in
  Alcotest.(check bool) "cannot hide the entire backlog" true
    (Result.is_error (State.host_requests (reopened (required - 1)) (`Assoc [])));
  let listed = requests (reopened required) in
  Alcotest.(check bool) "the exact frame still lists the read" true
    (Yojson.Safe.equal pending (one "pending after reopening" listed))

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_worker_frame" [
    "frame", [
      Alcotest.test_case "id, escaping and decimal boundaries" `Quick packing_boundaries;
      Alcotest.test_case "selection matches full serialization" `Quick packing_matches_full_encoding;
      case "an ask that cannot fit is recorded" author_delivery_records_an_ask_that_cannot_fit_the_listing;
      case "a request that does not fit is skipped, not a stop"
        a_request_that_does_not_fit_with_the_ones_before_is_skipped_not_a_stop;
      case "DEL characters near the frame" del_characters_near_the_frame_are_listed_within_it_or_recorded_as_too_large;
      case "no pending request fits" too_small_for_any_pending_request;
      case "a reply over the frame is an error" a_reply_over_the_frame_is_replaced_by_an_error_that_says_nothing_was_sent;
    ];
  ]
