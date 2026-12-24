(* masc.candle_appraiser_worker: a request is judged once, also when the
   process stops in between, when a write ends in doubt and when a record
   cannot be read. Who may ask, and what the host's listing shows. *)

module State = Candle_appraiser_worker.State
module S = Mcp_protocol.Mcp_types

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let text = function `String text -> text | _ -> Alcotest.fail "not a text"
let items = function `List items -> items | _ -> Alcotest.fail "not a list"
let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))

let rec remove path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  end else Sys.remove path

let with_folder run () =
  let folder = Filename.temp_dir "candle-worker" "" in
  Fun.protect ~finally:(fun () -> remove folder) (fun () -> run folder)

let start ?fsync ?(max_reply_bytes = 65536) folder =
  State.create ?fsync ~state:folder ~max_reply_bytes ~now:(fun () -> 1_800_000_000.) ()

let request ?(stage = "grade") ?task ?(prompt = "How hard was this goal?") id =
  `Assoc ([ "request_id", `String id; "stage", `String stage; "prompt", `String prompt;
            "identity", `Assoc [ "goal_id", `String "goal"; "request_id", `String "payout";
                                 "verification_run_id", `String "run" ];
            "input", `Assoc [ "goal", `String "Ship it" ];
            "schema", `Assoc [ "type", `String "object" ] ]
          @ match task with Some task -> [ "task_id", `String task ] | None -> [])

let operator = `Assoc [ "kind", `String "operator" ]
let keeper = `Assoc [ "kind", `String "keeper"; "name", `String "scout" ]

let calls ?(who = operator) worker arguments =
  State.answer worker "lane_call"
    (Some (`Assoc [ "tool", `String "candle_appraise"; "arguments", `Assoc arguments; "caller", who ]))

let submit ?who worker sent = calls ?who worker [ "kind", `String "submit"; "request", sent ]
let read ?who worker id = calls ?who worker [ "kind", `String "read"; "request_id", `String id ]
let deliver worker id result =
  State.answer worker "lane_host_result" (Some (`Assoc [ "request_id", `String id; "result", result ]))
let list_after worker after =
  State.answer worker "lane_host_requests"
    (Some (`Assoc (match after with Some id -> [ "after", `String id ] | None -> [])))
let observe worker = State.answer worker "lane_observe" (Some (`Assoc [ "binding", `Assoc []; "sources", `List [] ]))

let refused (reply : S.tool_result) = reply.is_error = Some true
let body (reply : S.tool_result) =
  if refused reply then
    Alcotest.failf "refused: %s" (Yojson.Safe.to_string (S.tool_result_to_yojson reply))
  else Option.value reply.structured_content ~default:`Null

let state reply = text (get "state" (body reply))
let listed reply = items (get "requests" (body reply))
let ids reply = List.map (fun item -> text (get "request_id" item)) (listed reply)
let refuses label reply = Alcotest.(check bool) label true (refused reply)

let judgment grade =
  `Assoc [ "status", `String "answered"; "output", `Assoc [ "grade", `String grade ]; "slot", `String "slot-1" ]
let written value = Yojson.Safe.to_string (Yojson.Safe.sort value)
let same label expected actual = check label (written expected) (written actual)

let judged_once folder =
  let asked = request "one" in
  let worker = start folder in
  check "nobody asked yet" "absent" (state (read worker "one"));
  check "it waits" "pending" (state (submit worker asked));
  let before = Yojson.Safe.to_string (body (list_after worker None)) in
  let worker = start folder in
  check "a start does not change what the host is sent" before (Yojson.Safe.to_string (body (list_after worker None)));
  same "after a start the host sees the prompt, the stage and the schema alone"
    (`List [ `Assoc [ "kind", `String "exact_output"; "request_id", `String "one"; "output", `String "grade";
                      "messages", `List [ `Assoc [ "role", `String "user"; "text", `String "How hard was this goal?" ] ];
                      "schema", `Assoc [ "type", `String "object" ] ] ])
    (`List (listed (list_after worker None)));
  refuses "the same id with another input" (submit worker (request ~prompt:"Another question" "one"));
  same "the host is told that it is kept" (`Assoc [ "accepted", `Bool true ]) (body (deliver worker "one" (judgment "high")));
  let worker = start folder in
  texts "it is not listed again" [] (ids (list_after worker None));
  same "asking again reads the judgment" (judgment "high") (get "result" (body (submit worker asked)));
  same "the host may bring it again" (`Assoc [ "accepted", `Bool true ]) (body (deliver worker "one" (judgment "high")));
  refuses "another judgment" (deliver worker "one" (judgment "low"));
  same "the first one stays" (judgment "high") (get "result" (body (read worker "one")));
  refuses "a judgment that nobody asked for" (deliver worker "two" (judgment "high"));
  let row = List.hd (items (get "rows" (body (observe worker)))) in
  same "the counts" (`Assoc [ "pending", `Int 0; "finished", `Int 1 ]) (get "fields" row)

(* Fails each sync of a folder while [broken]. *)
let in_doubt folder =
  let broken = ref false in
  let fsync descriptor =
    if !broken && (Unix.fstat descriptor).st_kind = Unix.S_DIR then
      raise (Unix.Unix_error (Unix.EIO, "fsync", ""));
    Unix.fsync descriptor in
  let worker = start ~fsync folder in
  check "one is kept" "pending" (state (submit worker (request "one")));
  broken := true;
  refuses "the write that ended in doubt" (deliver worker "one" (judgment "high"));
  broken := false;
  refuses "it says nothing of that request" (read worker "one");
  refuses "nor that another was never asked for" (read worker "two");
  refuses "it lists nothing" (list_after worker None);
  refuses "it counts nothing" (observe worker);
  let worker = start folder in
  same "a start reads what reached the disk" (judgment "high") (get "result" (body (read worker "one")))

let who_asks folder =
  let worker = start folder in
  refuses "a Keeper asks for an appraisal" (submit ~who:keeper worker (request "one"));
  texts "nothing waits" [] (ids (list_after worker None));
  check "the server asks" "pending" (state (submit worker (request "one")));
  check "a Keeper reads" "pending" (state (read ~who:keeper worker "one"));
  refuses "a relation without its task" (submit worker (request ~stage:"relation" "two"));
  refuses "a grade with a task" (submit worker (request ~task:"task-1" "two"));
  check "a relation" "pending" (state (submit worker (request ~stage:"relation" ~task:"task-1" "two")));
  List.iter (fun item ->
      texts "what the model is not told stays here" [ "kind"; "messages"; "output"; "request_id"; "schema" ]
        (match item with `Assoc fields -> List.sort String.compare (List.map fst fields) | _ -> []))
    (listed (list_after worker None))

let broken_record folder =
  check "one is kept" "pending" (state (submit (start folder) (request "one")));
  let kept = Filename.concat folder "requests" in
  Array.iter (fun name ->
      Out_channel.with_open_bin (Filename.concat kept name) (fun channel -> Out_channel.output_string channel "{"))
    (Sys.readdir kept);
  let worker = start folder in
  refuses "it does not say that nobody asked" (read worker "one");
  refuses "it does not take it again" (submit worker (request "one"));
  refuses "it does not list as if nothing waited" (list_after worker None)

let bytes = Lane_worker_reply.bytes

let pages folder =
  let sent = List.init 7 (fun at ->
      request ~prompt:(String.concat "" (List.init (1 + (at * 5 mod 7)) (fun _ -> "한 문장. "))) (Printf.sprintf "id-%d" at)) in
  let worker = start folder in
  List.iter (fun request -> check "it waits" "pending" (state (submit worker request))) (List.rev sent);
  let alone = List.map (fun item ->
      bytes { (list_after worker None) with structured_content = Some (`Assoc [ "requests", `List [ item ] ]) })
      (listed (list_after worker None)) in
  let widest = List.fold_left max 0 alone in
  let worker = start ~max_reply_bytes:widest folder in
  let rec walk after seen turns =
    if turns = 0 then Alcotest.fail "the pages do not end";
    let reply = list_after worker after in
    Alcotest.(check bool) "a page fits a reply" true (bytes reply <= widest);
    match List.rev (ids reply) with
    | [] -> seen
    | last :: _ as page -> walk (Some last) (seen @ List.rev page) (turns - 1) in
  texts "each waiting request once, in order" (List.init 7 (Printf.sprintf "id-%d")) (walk None [] 9);
  let large = request ~prompt:(String.make widest 'a') "large" in
  same "one that no page carries is refused for good"
    (`Assoc [ "status", `String "input_refused"; "kind", `String "request_body_refused" ])
    (get "result" (body (submit worker large)));
  check "and is not listed" "finished" (state (read worker "large"));
  texts "the others still are" [ "id-0" ] (List.filteri (fun at _ -> at = 0) (ids (list_after worker None)))

let smaller_replies folder =
  let worker = start folder in
  check "a large one waits" "pending" (state (submit worker (request ~prompt:(String.make 2000 'a') "a-large")));
  check "a small one waits" "pending" (state (submit worker (request "b-small")));
  let limit = 1000 in
  let worker = start ~max_reply_bytes:limit folder in
  texts "the large one does not hide the small one" [ "b-small" ] (ids (list_after worker None));
  let too_large = `Assoc [ "status", `String "input_refused"; "kind", `String "request_body_refused" ] in
  same "the large one is told that it is too large" too_large (get "result" (body (read worker "a-large")));
  let worker = start folder in
  same "that stays when replies grow again" too_large (get "result" (body (read worker "a-large")))

let () =
  Alcotest.run "candle appraisal worker"
    [ "requests",
      List.map (fun (name, run) -> Alcotest.test_case name `Quick (with_folder run))
        [ "a request is judged once", judged_once;
          "after a write in doubt the worker tells nothing", in_doubt;
          "only the server asks", who_asks;
          "a broken record is not an absent one", broken_record;
          "the pages show each waiting request once", pages;
          "a request that no longer fits hides no other", smaller_replies ] ]
