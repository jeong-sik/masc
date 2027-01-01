(* The host carries a presenter's script to the patch and brings the answer. *)
module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Json = Yojson.Safe.Util
module Questions = Radio_worker.Questions
module Reply = Lane_worker_reply
module Script = Radio_store.Script
module Verdict = Radio_store.Script_verdict

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let now () = 200.
let roomy = 524_288

let in_a_folder check () =
  let folder = Filename.temp_dir "radio-questions" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> check (Filename.concat folder "state"))

let opened state act =
  let db = ok (Database.open_ ~state) in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () -> act db)

let ask db id text =
  ok (Database.transaction db (fun writer ->
    let open Result.Syntax in
    let* copy = Copy.of_string {|{"text":"Back to the studio"}|} in
    let* kept = Script.add writer ~id ~channel:"main" ~author:"rin" ~programme:"show" ~context:[] copy ~at:100. in
    Verdict.ask writer kept { text; sources = [] } ~at:101.))

let call db ?(most = roomy) tool fields = Questions.answer db ~now ~max_reply_bytes:most tool (`Assoc fields)

let read (reply : Mcp_protocol.Mcp_types.tool_result) =
  match reply.is_error, reply.structured_content with
  | (None | Some false), Some answer -> answer
  | Some true, _ | (None | Some false), None -> Alcotest.fail "the station did not answer"

let id_of request = Json.(member "request_id" request |> to_string)

(* As the host reads it: page after page until one is empty. *)
let rec pages ?(most = roomy) ?after db =
  let cursor = Option.fold ~none:[] ~some:(fun id -> [ "after", `String id ]) after in
  let reply = call db ~most List_requests cursor in
  Alcotest.(check bool) "the page is within the limit" true (Reply.bytes reply <= most);
  match Json.(member "requests" (read reply) |> to_list) with
  | [] -> []
  | requests -> requests :: pages ~most ~after:(id_of (List.nth requests (List.length requests - 1))) db

let ids = List.map (List.map id_of)
let listed = Alcotest.(check (list (list string)))
let ending db id = Option.map (fun (end_, _) -> Verdict.outcome_to_string end_) (Option.get (ok (Verdict.find db id))).outcome
let ended = Alcotest.(check (option string))

(* More bytes in the answer than in the text. *)
let words = String.concat "\n" (List.init 40 (fun n -> Printf.sprintf "%d \"막차는 여덟 시\"" n))

let every_question state =
  let asked = opened state (fun db -> List.map (fun id -> ask db id words) [ "c"; "a"; "b" ]) in
  (* Another worker has started since. *)
  opened state (fun db ->
    let all = pages db in
    listed "in the order of their ids" [ [ "a-1-1"; "b-1-1"; "c-1-1" ] ] (ids all);
    let request id = List.find_map (fun (one : Verdict.asked) ->
        if String.equal one.request_id id then one.request else None) asked in
    List.iter (fun one ->
        Alcotest.(check (option string)) "in the words that were kept"
          (Option.map Yojson.Safe.to_string (request (id_of one))) (Some (Yojson.Safe.to_string one)))
      (List.concat all);
    let first = List.hd (List.concat all) in
    let tight = Reply.bytes (call db List_requests [ "after", `String "b-1-1" ]) in
    Alcotest.(check (pair bool bool)) "the limit for one of them" (true, false)
      (Questions.carries ~max_reply_bytes:tight first, Questions.carries ~max_reply_bytes:(tight - 1) first);
    listed "one on a page" [ [ "a-1-1" ]; [ "b-1-1" ]; [ "c-1-1" ] ] (ids (pages ~most:tight db)))

let smaller_answers state =
  opened state (fun db ->
    let small = ask db "small" "Judge this" in
    let most = Reply.bytes (call db List_requests []) in
    let large = ask db "large" words in
    listed "the other one is not held up" [ [ small.request_id ] ] (ids (pages ~most db));
    ended "nobody waits for what cannot be sent" (Some "input_refused") (ending db large.request_id);
    let script = Option.get (ok (Script.find db "large")) in
    Alcotest.(check string) "its author has it back" "changes_requested"
      (Script.state_to_string script.script.sc_state);
    ended "the small one still waits" None (ending db small.request_id))

let approval =
  `Assoc
    [ "status", `String "answered";
      "output", `Assoc [ "verdict", `String "approve"; "note", `String "It says something new"; "sources", `List [] ] ]

let answers state =
  opened state (fun db ->
    let asked = ask db "script" "Judge this" in
    let bring id result = call db Take_result [ "request_id", `String id; "result", result ] in
    let accepted id result = Json.(member "accepted" (read (bring id result)) |> to_bool) in
    Alcotest.(check bool) "nobody asked this" false (accepted "unknown-1-1" approval);
    Alcotest.(check (option bool)) "no answer that the host gives" (Some true)
      (bring asked.request_id (`Assoc [ "status", `String "later" ])).is_error;
    listed "the question stays" [ [ asked.request_id ] ] (ids (pages db));
    Alcotest.(check bool) "the answer is kept" true (accepted asked.request_id approval);
    ended "as the patch gave it" (Some "approve") (ending db asked.request_id);
    listed "nothing is asked any more" [] (ids (pages db));
    Alcotest.(check bool) "the host may bring it again" true (accepted asked.request_id approval))

let () =
  Alcotest.run "radio questions"
    [ "host", [
        Alcotest.test_case "every question is listed once" `Quick (in_a_folder every_question);
        Alcotest.test_case "a question that no answer can hold" `Quick (in_a_folder smaller_answers);
        Alcotest.test_case "an answer is kept once" `Quick (in_a_folder answers) ] ]
