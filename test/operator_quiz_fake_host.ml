(* A fake Lane host for the operator quiz's flow tests, after the FakeHost
   of the Python worker's flow tests at 8b99be90f7c. It answers each
   listed request the way the host does: Board, wiki, pull request and
   repository pages oldest first with a cursor, files at a commit, results
   too large for the frame in pieces, the exact outputs from the test, and
   an ask only once the test answers it. *)

module Q = Operator_quiz
module Flow = Q.Flow
module Session = Q.Session
module Json = Addon_records.Json

let message = Addon_records.Errors.message
let one what = function [ only ] -> only | values -> Alcotest.failf "%s: %d, not one" what (List.length values)
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let with_dir test () =
  let dir = Filename.temp_dir "operator-quiz-flow" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> test dir)

let read_file path = In_channel.with_open_bin path In_channel.input_all
let write_file path text = Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)

(* -- JSON. -- *)

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> `Null

let str value = match value with `String text -> text | other -> Alcotest.failf "not a string: %s" (Yojson.Safe.to_string other)
let items value = match value with `List items -> items | other -> Alcotest.failf "not an array: %s" (Yojson.Safe.to_string other)
let strings values = `List (List.map (fun text -> `String text) values)

(* Python's [value | overrides]: overrides replace keys in place, new keys come last. *)
let merge value overrides = match value with
  | `Assoc fields ->
    `Assoc (List.map (fun (key, old) -> (key, Option.value (List.assoc_opt key overrides) ~default:old)) fields
            @ List.filter (fun (key, _) -> not (List.mem_assoc key fields)) overrides)
  | other -> other

let without key = function `Assoc fields -> `Assoc (List.remove_assoc key fields) | other -> other

(* json.dumps(value) with the default separators, which the fixtures' host
   digests are taken over. *)
let dumps value = match Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:true value with
  | Ok text -> text
  | Error problem -> Alcotest.fail (Json.describe problem)

let sha256 text = Digestif.SHA256.(to_hex (digest_string text))
let sha value = sha256 (dumps value)
let hex40 n = Printf.sprintf "%040x" n
let head = String.make 40 'f'

(* -- Fixtures. -- *)

let board = `Assoc [ "source_id", `String "board"; "kind", `String "board"; "visibilities", strings [ "public" ] ]
let repo = `Assoc [ "source_id", `String "masc"; "kind", `String "repository"; "repository_id", `String "masc";
                    "paths", strings [ "changelog.d/" ] ]
let wiki = `Assoc [ "source_id", `String "wiki"; "kind", `String "wiki" ]
let prs = `Assoc [ "source_id", `String "prs"; "kind", `String "github_pulls"; "repository_id", `String "masc" ]
let binding_of records = [ "records", `List records; "language", `String "ko" ]
let binding = binding_of [ board ]
let record_scopes binding = ok "record grants" (Addon_records.Grant.scopes_of_binding binding)
let prompts = { Flow.notes = "notes prompt"; author = "author prompt"; grade = "grade prompt" }

let post n body =
  `Assoc [ "kind", `String "post"; "id", `String (Printf.sprintf "p-%d" n); "author", `String "operator";
           "created_at", `Float (float_of_int n); "updated_at", `Float (float_of_int n);
           "visibility", `String "public"; "title", `String (Printf.sprintf "post %d" n); "body", `String body ]

let commit n paths =
  `Assoc [ "kind", `String "commit"; "sha", `String (hex40 n); "author", `String "operator"; "committed_at", `Int n;
           "subject", `String (Printf.sprintf "commit %d" n); "body", `String ""; "paths", strings paths ]

let wiki_page name revision body =
  `Assoc [ "kind", `String "page"; "name", `String name; "revision", `Int revision;
           "title", `String ("Title of " ^ name); "summary", `String "One line"; "author", `String "operator";
           "body", `String body ]

let pull number body reviews =
  `Assoc [ "kind", `String "pull_request"; "number", `Int number; "title", `String (Printf.sprintf "PR %d" number);
           "body", `String body; "merge_commit", `String (hex40 number); "merged_at", `String "2026-10-20T10:00:00Z";
           "author", `String "codex"; "reviews", `List reviews ]

let review id body comments =
  `Assoc [ "id", `Int id; "author", `String "be-sleepers"; "submitted_at", `String "2026-10-20T09:30:00Z";
           "state", `String "APPROVED"; "body", `String body; "comments", `List comments ]

let review_comment id body =
  `Assoc [ "id", `Int id; "author", `String "pangyo-preachers"; "created_at", `String "2026-10-20T09:00:00Z";
           "path", `String "lib/x.ml"; "line", `Int 3; "body", `String body ]

let exact_payload request =
  match get "messages" request with
  | `List [ `Assoc [ ("role", `String "user"); ("text", `String text) ] ] -> Yojson.Safe.from_string text
  | other -> Alcotest.failf "not the Exact Output user/text contract: %s" (Yojson.Safe.to_string other)

(* -- The host. -- *)

type host = {
  mutable scopes : Q.Parts.Study.scopes;
  mutable board : Yojson.Safe.t list;
  mutable commits : Yojson.Safe.t list;
  mutable wiki : Yojson.Safe.t list;
  mutable pulls : Yojson.Safe.t list;
  mutable files : ((string * string) * string) list;
  page_size : int;
  frame : int option;
  mutable cursor : int -> string;
  mutable author : Yojson.Safe.t -> Yojson.Safe.t option;  (* None leaves the request waiting *)
  mutable grade : Yojson.Safe.t -> Yojson.Safe.t option;
  answers : (string, Yojson.Safe.t) Hashtbl.t;
  retained : (string, string) Hashtbl.t;
  mutable listed : Yojson.Safe.t list;  (* every request listed, in order *)
  mutable produce : Yojson.Safe.t -> Yojson.Safe.t option;
}

let at_of record = match get "created_at" record, get "committed_at" record with
  | `Float at, _ -> at
  | `Int at, _ -> float_of_int at
  | _, `Int at -> float_of_int at
  | _, `Float at -> at
  | _, _ -> 0.

let page host request records head =
  let after = get "after" request and since = get "since" request in
  let cursors = List.mapi (fun index _ -> host.cursor index) records in
  let count = List.length records in
  let start = match since, after with
    | (`Float _ | `Int _), _ ->
      let since = match since with `Float s -> s | `Int s -> float_of_int s | _ -> 0. in
      let rec first index = function
        | [] -> count
        | record :: rest -> if at_of record >= since then index else first (index + 1) rest in
      first 0 records
    | _, `String cursor ->
      let rec find index = function
        | [] -> Alcotest.failf "unknown cursor %s" cursor
        | other :: rest -> if String.equal other cursor then index + 1 else find (index + 1) rest in
      find 0 cursors
    | _, _ -> 0 in
  let taken = List.filteri (fun index _ -> index >= start && index < start + host.page_size) records in
  let next = List.length taken in
  let base = [ "status", `String "records"; "source_id", get "source_id" request ]
             @ (match head with Some head -> [ "head", `String head ] | None -> []) in
  `Assoc (base @ [ "records", `List taken;
                   "next_cursor", (if next = 0 then after else `String (List.nth cursors (start + next - 1)));
                   "complete", `Bool (start + next = count); "sha256", `String (sha (`List taken)) ])

let framed host request result =
  let encoded = dumps result in
  match host.frame with
  | Some frame when String.length encoded > frame ->
    let request_id = str (get "request_id" request) in
    Hashtbl.replace host.retained request_id encoded;
    Some (`Assoc [ "status", `String "result_exceeds_frame"; "original_request_id", `String request_id;
                   "source_id", get "source_id" request; "retained_sha256", `String (sha256 encoded);
                   "bytes", `Int (String.length encoded); "encoding", `String "json-utf8"; "complete", `Bool false ])
  | Some _ | None -> Some result

let default_produce host request =
  match str (get "kind" request) with
  | "read_records" ->
    let result = match str (get "source_id" request) with
      | "board" -> page host request host.board None
      | "wiki" -> page host request host.wiki None
      | "prs" -> page host request host.pulls (Some head)
      | _ -> page host request host.commits (Some head) in
    framed host request result
  | "read_file" ->
    let commit = str (get "commit" request) and path = str (get "path" request) in
    (match List.assoc_opt (commit, path) host.files with
     | None -> Some (`Assoc [ "status", `String "not_allowed";
                              "reason", `String (Printf.sprintf "path %s is not a file at that commit" path) ])
     | Some content ->
       framed host request
         (`Assoc [ "status", `String "file"; "source_id", get "source_id" request; "commit", `String commit;
                   "path", `String path; "encoding", `String "utf-8"; "content", `String content;
                   "bytes", `Int (String.length content); "sha256", `String (sha256 content) ]))
  | "read_result" ->
    let original = str (get "original_request_id" request) in
    let data = Hashtbl.find host.retained original in
    let offset = match get "offset" request with `Int offset -> offset | _ -> Alcotest.fail "offset" in
    let frame = Option.get host.frame in
    let length = min frame (String.length data - offset) in
    let piece = String.sub data offset length in
    Some (`Assoc [ "status", `String "result_chunk"; "original_request_id", `String original;
                   "source_id", get "source_id" request; "sha256", get "sha256" request;
                   "bytes", `Int (String.length data); "offset", `Int offset; "next_offset", `Int (offset + length);
                   "eof", `Bool (offset + length = String.length data); "encoding", `String "base64";
                   "content", `String (Base64.encode_string piece) ])
  | "exact_output" ->
    let answer = if String.equal (str (get "output" request)) "author" then host.author else host.grade in
    answer (exact_payload request)
  | "ask" -> Hashtbl.find_opt host.answers (str (get "request_id" request))
  | other -> Alcotest.failf "the package listed %s" other

let fake_host ?(page_size = 2) ?frame () =
  let host = { scopes = record_scopes binding; board = []; commits = []; wiki = []; pulls = []; files = []; page_size; frame;
               cursor = (fun index -> Printf.sprintf "%06d" index); author = (fun _ -> None); grade = (fun _ -> None);
               answers = Hashtbl.create 4; retained = Hashtbl.create 4; listed = []; produce = (fun _ -> None) } in
  host.produce <- default_produce host;
  host

(* Delivers one result per listing until only waiting requests are left.
   Every listed request is produced each time, as the Python host did. *)
let run host flow =
  let rec go remaining =
    if remaining = 0 then Alcotest.fail "the package kept listing new requests";
    let listing = ok "listing" (Flow.listing ~scopes:host.scopes flow) in
    host.listed <- host.listed @ listing;
    let produced = List.map (fun request -> (request, host.produce request)) listing in
    match List.find_map (fun (request, result) -> Option.map (fun result -> (request, result)) result) produced with
    | None -> ()
    | Some (request, result) ->
      let request_id = str (get "request_id" request) in
      if not (ok "deliver" (Flow.deliver ~scopes:host.scopes flow ~request_id result)) then
        Alcotest.failf "%s was listed and then refused" request_id;
      go (remaining - 1) in
  go 500

(* -- Drafts and authors. -- *)

let choice id label = `Assoc [ "choice_id", `String id; "label", `String label ]

let draft ?(key = [ "a" ]) ?(mode = "single") ?(reask = []) ?(topic = "ledger") ?(rubric = []) record quote =
  `Assoc [ "topic", `String topic; "header", `String "Ledger"; "prompt", `String "What does it hold?";
           "explanation", `String ("The record says: " ^ quote);
           "mode", `String mode; "choices", `List [ choice "a" "Facts"; choice "b" "Plans"; choice "c" "Both" ];
           "key", strings key; "rubric", strings rubric; "reask_of", strings reask;
           "sources", `List [ `Assoc [ "kind", get "kind" record; "source_id", get "source_id" record;
                                       "pin", get "pin" record; "quote", `String quote ] ] ]

let text_draft ?(points = [ "the ledger records facts" ]) record quote =
  merge (draft ~mode:"text" ~key:[] ~rubric:points record quote) [ "choices", `List [] ]

let material payload n = List.nth (items (get "material" payload)) n

let author_result ~notes ~questions =
  `Assoc [ "status", `String "answered"; "output", `Assoc [ "notes", `List notes; "questions", `List questions ];
           "slot", `String "s" ]

let note_from ~summary candidate =
  `Assoc [ "topic", get "topic" candidate; "summary", `String summary;
           "sources", get "sources" candidate; "reask_of", get "reask_of" candidate ]

let question_from ~note_id candidate =
  let body = candidate |> without "topic" |> without "sources" |> without "reask_of" in
  merge body [ "note_id", `String note_id ]

(* A scenario describes the evidence and question together. Send the
   proposed notes first, then only the questions for the notes kept. *)
let answering makers =
  let questions = ref [] in
  fun payload -> match get "phase" payload with
  | `String "prepare_notes" ->
    let candidates = List.map (fun make -> make payload) makers in
    questions := List.mapi (fun index candidate ->
        let note_id = Printf.sprintf "n%d" (index + 1) in
        note_id, question_from ~note_id candidate) candidates;
    let notes = List.map (note_from ~summary:"The ledger separates facts from plans.") candidates in
    Some (author_result ~notes ~questions:[])
  | `String "write_questions" ->
    let select note = List.assoc (str (get "note_id" note)) !questions in
    Some (author_result ~notes:[] ~questions:(List.map select (items (get "notes" payload))))
  | _ -> Alcotest.fail "the author has no phase"

let first_quote payload =
  let record = material payload 0 in
  draft record (String.sub (str (get "text" record)) 0 8)

let judging ?(rationale = "names the point") verdict _payload =
  Some (`Assoc [ "status", `String "answered"; "slot", `String "s";
                 "output", `Assoc [ "verdict", `String verdict; "rationale", `String rationale ] ])

let status text _payload = Some (`Assoc [ "status", `String text; "detail", `String "x" ])

(* -- One quiz. -- *)

type quiz = { state : string; mutable flow : Flow.t; host : host }

let all_fit _ = true

let quiz ?(fits = all_fit) ?host state =
  let host = match host with
    | Some host -> host
    | None ->
      let host = fake_host () in
      host.board <- [ post 1 "the ledger records facts"; post 2 "keepers choose their next step";
                      post 3 "an open question never expires" ];
      host in
  { state; flow = Flow.create ~state ~prompts ~fits; host }

let sessions quiz = ok "sessions" (Flow.sessions quiz.flow)

let compose ?mode ?(action = "act-1") ?(questions = 1) ?(binding = binding) ?opened_at quiz =
  let opened_at = match opened_at with Some at -> at | None -> float_of_int (List.length (sessions quiz)) in
  (* Like lane_observe, the current installation supplies the grants even
     when the next listing also contains requests from earlier sessions. *)
  quiz.host.scopes <- record_scopes binding;
  match Flow.compose ?mode quiz.flow ~action_request_id:action ~questions ~binding ~opened_at with
  | Ok (Flow.Writing id | Flow.Reviewing id) -> id
  | Ok Flow.Nothing_due -> Alcotest.fail "no review questions available"
  | Error (`Review_refused reason) -> Alcotest.fail reason
  | Error (#Addon_records.Errors.t as error) -> Alcotest.fail (message error)

let session quiz session_id =
  match List.find_opt (fun (session : Session.t) -> String.equal session.session_id session_id) (sessions quiz) with
  | Some session -> session
  | None -> Alcotest.failf "no session %s" session_id

let state_of quiz session_id = Session.state_name (session quiz session_id).state

let ask_id quiz session_id = match Session.ask_id (session quiz session_id) with
  | Some ask_id -> ask_id
  | None -> Alcotest.failf "%s posed nothing" session_id

let responder = `Assoc [ "surface", `String "dashboard"; "actor_id", `Null; "display_name", `Null ]

let answered ?(at = 10.) quiz session_id responses =
  let posed = (session quiz session_id).posed in
  `Assoc [ "status", `String "answered"; "responder", responder; "answered_at", `Float at;
           "answers", `List (List.map2 (fun (posed : Q.Event.Posed.t) response ->
               `Assoc [ "question_id", `String posed.question_id; "response", Q.Parts.Response.to_json response ])
               posed responses) ]

let answer ?at quiz session_id responses =
  Hashtbl.replace quiz.host.answers (ask_id quiz session_id) (answered ?at quiz session_id responses);
  run quiz.host quiz.flow

let listing_result quiz = Flow.listing ~scopes:quiz.host.scopes quiz.flow
let listing quiz = ok "listing" (listing_result quiz)

let restarted_listing quiz =
  listing { quiz with flow = Flow.create ~state:quiz.state ~prompts ~fits:all_fit }

let dispute quiz ~action ~ask_id ?(question_id = "q1") note =
  Flow.dispute ~scopes:quiz.host.scopes quiz.flow ~action_request_id:action ~ask_id ~question_id ~note

let disputed quiz ~action ~ask_id ?question_id note =
  match dispute quiz ~action ~ask_id ?question_id note with
  | Ok request_id -> request_id
  | Error (`Dispute_refused reason) -> Alcotest.failf "dispute refused: %s" reason
  | Error (#Addon_records.Errors.t as error) -> Alcotest.failf "dispute: %s" (message error)

let failure quiz session_id = match Session.failure (session quiz session_id) with
  | Some failure -> Yojson.Safe.to_string (Q.Parts.Failure.to_json failure)
  | None -> "none"

let failure_json kind fields = Yojson.Safe.to_string (`Assoc (("kind", `String kind) :: fields))

let log_events quiz = List.length (ok "log" (Q.Log.read (Q.Log.create quiz.state)))
let log_path quiz = Flow.log_path quiz.flow

let starts_with text prefix =
  String.length text >= String.length prefix && String.equal (String.sub text 0 (String.length prefix)) prefix

let reads_of quiz session_id =
  List.filter (fun request ->
    String.equal (str (get "kind" request)) "read_records" && starts_with (str (get "request_id" request)) session_id)
    quiz.host.listed

(* The session's first listed request, which a compose lists at once. *)
let first_of quiz session_id =
  match List.filter (fun request -> starts_with (str (get "request_id" request)) session_id) (listing quiz) with
  | [ request ] -> request
  | requests -> Alcotest.failf "%d requests of %s listed" (List.length requests) session_id

let after request = match get "after" request with `String cursor -> cursor | `Null -> "none" | other -> Yojson.Safe.to_string other

let kept_pages quiz =
  let directory = Addon_records.Blobs.directory (Q.Log.blobs quiz.state Q.Log.Pages) in
  if Sys.file_exists directory then List.sort compare (Array.to_list (Sys.readdir directory)) else []

let deliver_to quiz request_id result = Flow.deliver ~scopes:quiz.host.scopes quiz.flow ~request_id result
let deliver quiz request result = deliver_to quiz (str (get "request_id" request)) result
let deliver_answer quiz session_id result = deliver_to quiz (ask_id quiz session_id) result

let produced quiz request = match quiz.host.produce request with
  | Some result -> result
  | None -> Alcotest.failf "the host has no result for %s" (str (get "request_id" request))

let refused_with what = function
  | Error (`Invalid_result text) -> text
  | Ok _ -> Alcotest.failf "%s: accepted" what
  | Error error -> Alcotest.failf "%s: %s" what (message error)

let pins_of payload = List.map (fun record -> str (get "pin" record)) (items (get "material" payload))

let seen_by quiz reply =
  let seen = ref [] in
  quiz.host.author <- (fun payload -> seen := !seen @ [ payload ]; reply payload);
  seen

let asked ?(action = "act-1") ?(questions = 1) ?binding quiz makers =
  let session_id = compose ~action ~questions ?binding quiz in
  quiz.host.author <- answering makers;
  run quiz.host quiz.flow;
  session_id

let refuse_reads quiz ~when_ reason =
  let produce = quiz.host.produce in
  quiz.host.produce <- (fun request ->
      if String.equal (str (get "kind" request)) "read_records" && when_ request then
        Some (`Assoc [ "status", `String "not_allowed"; "reason", `String reason ])
      else produce request)
