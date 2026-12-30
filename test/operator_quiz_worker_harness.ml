(* What the worker tests share: a worker over a state directory with a
   manifest of the chosen frame, the tools called as the stdio server calls
   them, and the host cycle of listing and delivering. *)

include Operator_quiz_fake_host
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
                "prompts/notes.md", "notes prompt"; "prompts/author.md", "author prompt";
                "prompts/grade.md", "grade prompt" ] in
  match Worker.Manifest.of_files (fun path -> List.assoc_opt path files) with
  | Ok manifest -> manifest
  | Error problem -> Alcotest.fail problem

let start ?max_reply_bytes ?fsync state = State.create ?fsync ~state (manifest ?max_reply_bytes ()) ~now:(fun () -> opened_at)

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
(* A persisted 0.7.0 boundary, independent of the current encoder. *)
let former_listing_size requests =
  let old = Lane_worker_reply.text
    ~structured:(`Assoc ["requests", `List requests]) ~is_error:false
    (Printf.sprintf "%d host requests" (List.length requests)) in
  let line = `Assoc ["jsonrpc", `String "2.0"; "id", `Intlit "9007199254740992";
                    "result", Mcp_protocol.Mcp_types.tool_result_to_yojson old] in
  String.length (Yojson.Safe.to_string line) + 1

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

module Study_pages = struct
  module Call = Lane_addon_call_context

  let check = Alcotest.(check bool)
  let number = function `Int n -> n | _ -> Alcotest.fail "missing integer"
  let field name row = get name (get "fields" row)
  let measure name output = field name (one "totals" (rows output "quiz/measures"))
  let revision packet = str (get "revision" (measure "study_pages" packet))

  let read worker args =
    let result = call worker Call.operator_tool (`Assoc args) in
    check "fits in the actual frame" true (Worker.Reply.bytes result <= State.max_reply_bytes worker);
    match result.is_error, result.structured_content with
    | Some false, Some body ->
        let declared, page = Call.inspect_operator_reply body in
        check "no observation requested by page reads" true (declared = Some Call.Reads_only);
        page
    | _ -> Alcotest.fail "a private read would retire the worker"

  let arguments ?ask revision offset =
    ["kind", `String "study_page"; "revision", `String revision; "offset", `Int offset]
    @ match ask with None -> [] | Some id -> ["ask_id", `String id]

  let materialize ?ask worker rev =
    let buffer = Buffer.create 1024 in
    let rec consume total =
      let offset = Buffer.length buffer in
      let page = read worker (arguments ?ask rev offset) in
      check_string "page" "study_page" (str (get "kind" page));
      check_string "revision" rev (str (get "revision" page));
      check "only the selected ask" true
        (get "ask_id" page = Option.fold ~none:`Null ~some:(fun id -> `String id) ask);
      check_int "offset" offset (number (get "offset" page));
      let bytes = number (get "bytes" page) in
      Option.iter (fun expected -> check_int "stable length" expected bytes) total;
      let chunk = Base64.decode_exn (str (get "data_base64" page)) in
      check "progress within the declared bytes" true
        (String.length chunk > 0 && String.length chunk <= bytes - offset);
      Buffer.add_string buffer chunk;
      if Buffer.length buffer < bytes then consume (Some bytes) in
    consume None;
    let text = Buffer.contents buffer in
    check "the joined rows are UTF-8" true (String.is_valid_utf_8 text);
    `Assoc ["rows", Yojson.Safe.from_string text; "coverage", `List []]
end
