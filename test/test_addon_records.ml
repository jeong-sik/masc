(* masc.addon_records: where reading starts again, the log's durability
   rules, pins, the order of reads, and digests and files byte for byte as
   the 0.6.x Python quiz worker wrote them. Values said to come from
   records.py come from addons/records.py at 8b99be90f7c. *)

module R = Addon_records
module Grant = R.Grant
module Json = R.Json
module Pin = R.Pin
module Read = R.Read
module Read_result = R.Read_result
module Request = R.Request

open Result.Syntax
let message error = R.Errors.message error

let ok what = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %s" what (message error)

let refused what = function
  | Ok _ -> Alcotest.failf "%s: accepted" what
  | Error error -> message error

let contains text sub = Json.contains text ~sub

let with_dir test () =
  let dir = Filename.temp_dir "addon-records" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> test dir)

let read_file path = In_channel.with_open_bin path In_channel.input_all
let write_file path text = Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)

let append_file path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)

let sha = String.make 40 'a'

let grant source_id kind paths =
  ok "grant" (Grant.of_json (`Assoc [ "source_id", `String source_id; "kind", `String kind;
                                      "paths", `List (List.map (fun path -> `String path) paths) ]))

let board = grant "board" "board" []

let page_read ?(source_id = "board") ?(complete = false) ?(commits = []) after next =
  { Read.request = Request.Read_records { request_id = "r"; source_id; position = Request.After after };
    delivery = Read.Whole { answer = Read_result.Page { sha256 = String.make 64 '0'; next_cursor = Some next;
                                                        complete; commits };
                            digest = "d" } }

(* -- last_cursor ----------------------------------------------------------- *)

let reads_made_from_the_last_session_back () =
  let made = ref [] in
  let session n moves reads = (moves, fun () -> made := n :: !made; Ok reads) in
  let earlier = [ session 0 true [ page_read None "c0" ]; session 1 true [ page_read (Some "c0") "c1" ];
                  session 2 false [ page_read (Some "c1") "c2" ] ] in
  Alcotest.(check (result (option string) string)) "cursor" (Ok (Some "c1")) (Read.last_cursor board earlier);
  Alcotest.(check (list int)) "session 0 is never made" [ 2; 1 ] (List.rev !made)

let a_list_of_reads_still_works () =
  let earlier = [ (true, fun () -> Ok [ page_read None "c0" ]); (true, fun () -> Ok [ page_read (Some "c0") "c1" ]) ] in
  Alcotest.(check (result (option string) string)) "cursor" (Ok (Some "c1")) (Read.last_cursor board earlier)

let refusal after =
  { Read.request = Request.Read_records { request_id = "r"; source_id = "board"; position = Request.After after };
    delivery = Read.Whole { answer = Read_result.Refused { reason = "gone" }; digest = "d" } }

let a_refused_cursor_is_skipped () =
  let earlier = [ (true, fun () -> Ok [ page_read None "c0" ]); (true, fun () -> Ok [ page_read (Some "c0") "c1" ]);
                  (true, fun () -> Ok [ refusal (Some "c1") ]) ] in
  Alcotest.(check (result (option string) string)) "the cursor before it" (Ok (Some "c0"))
    (Read.last_cursor board earlier)

(* Bodies of one session: a file read and its piece, a record page, and a
   second file read. The file reads name a source the session does not
   grant, so parsing one fails: only a summary that never parses them
   succeeds. *)
let keep_session blobs =
  let keep request result =
    let entry = `Assoc [ "request", Request.to_json request; "result", result ] in
    let digest = ok "digest" (Result.map_error (fun problem -> `Log_error (Json.describe problem)) (Json.digest entry)) in
    ok "write" (R.Blobs.write blobs digest entry);
    digest in
  let file id = Request.Read_file { request_id = id; source_id = "repo"; commit = sha; path = "a.md" } in
  let a = keep (file "f1") (`Assoc [ "status", `String "file" ]) in
  let b = keep (Request.Read_result { request_id = "p1"; original_request_id = "f1"; source_id = Some "repo";
                                      sha256 = String.make 64 '1'; offset = 0 }) (`Assoc []) in
  let c = keep (Request.Read_records { request_id = "r1"; source_id = "board"; position = Request.After None })
      (`Assoc [ "status", `String "records"; "source_id", `String "board"; "sha256", `String (String.make 64 '0');
                "records", `List []; "next_cursor", `String "c9"; "complete", `Bool false ]) in
  let d = keep (file "f2") (`Assoc [ "status", `String "file" ]) in
  [ a; b; c; d ]

(* #52417, as records.py at 8b99be90f7c gives it: a refusal counts against
   the sessions before it only. *)
let a_refusal_counts_against_earlier_sessions_only () =
  Alcotest.(check (result (option string) string)) "its own session's cursor stands" (Ok (Some "c1"))
    (Read.last_cursor board [ (true, fun () -> Ok [ page_read None "c1"; refusal (Some "c1") ]) ]);
  Alcotest.(check (result (option string) string)) "a later session read to it again" (Ok (Some "c1"))
    (Read.last_cursor board [ (true, fun () -> Ok [ page_read None "c1" ]); (true, fun () -> Ok [ refusal (Some "c1") ]);
                              (true, fun () -> Ok [ page_read None "c1" ]) ])

let only_record_pages_are_parsed dir =
  let pages = R.Pages.create (R.Blobs.create dir) in
  let digests = keep_session (R.Blobs.create dir) in
  let only = ok "cursor reads" (R.Pages.summaries ~kinds:Read.cursor_reads pages digests [ board ]) in
  Alcotest.(check (list string)) "record pages only" [ "r1" ]
    (List.map (fun (read : Read.t) -> Request.request_id read.request) only);
  let every = refused "every read" (R.Pages.summaries pages digests [ board ]) in
  Alcotest.(check bool) "a file read parses only without kinds" true (contains every "does not parse");
  let every = ok "the page alone" (R.Pages.summaries pages [ List.nth digests 2 ] [ board ]) in
  Alcotest.(check (result (option string) string)) "the same cursor"
    (Read.last_cursor board [ (true, fun () -> Ok every) ])
    (Read.last_cursor board [ (true, fun () -> Ok only) ])

let peek_reads_the_request_from_the_head dir =
  let blobs = R.Blobs.create dir in
  let request = `Assoc [ "kind", `String "read_file"; "request_id", `String "f1"; "source_id", `String "repo" ] in
  let entry = `Assoc [ "request", request;
                       "result", `Assoc [ "status", `String "file"; "bytes", `String (String.make 200_000 'x') ] ] in
  let digest = ok "digest" (Result.map_error (fun _ -> `Log_error "digest") (Json.digest entry)) in
  ok "write" (R.Blobs.write blobs digest entry);
  Alcotest.(check bool) "the request" true (ok "peek" (R.Blobs.peek_request blobs digest) = Some request);
  let file = ok "file" (R.Blobs.path blobs digest) in
  let saved = read_file file in
  Fun.protect ~finally:(fun () -> write_file file saved) (fun () ->
    write_file file {|{"result":{"request":{"kind":"read_file"}}}|};
    Alcotest.(check bool) "nested key cannot select a route" true
      (ok "no leading request" (R.Blobs.peek_request blobs digest) = None);
    write_file file ({|{"request": |} ^ Yojson.Safe.to_string request ^ {|, "result":"|} ^ "\234");
    Alcotest.(check bool) "truncated result does not hide the request" true
      (ok "UTF-8 boundary" (R.Blobs.peek_request blobs digest) = Some request));
  Alcotest.(check bool) "not in ten bytes" true (ok "peek" (R.Blobs.peek_request ~limit:10 blobs digest) = None);
  Alcotest.(check bool) "a limit past the file reads what is there" true
    (ok "peek" (R.Blobs.peek_request ~limit:max_int blobs digest) = Some request);
  Alcotest.(check bool) "an unkept digest" true
    (contains (refused "unkept" (R.Blobs.peek_request blobs (String.make 64 'f'))) "is not kept")

(* A file read whose body is JSON only as far as its request: making it
   whole would fail, so the kinds filter must not. *)
let kinds_filter_reads_whole_only_the_wanted_bodies dir =
  let blobs = R.Blobs.create dir in
  let file = String.make 64 'b' in
  write_file (Filename.concat dir (file ^ ".json"))
    ({|{"request": {"commit": "|} ^ sha ^ {|", "kind": "read_file", "path": "a.md", "request_id": "f1", "source_id": "repo"}, "result": {"bytes": "xx|});
  let record = List.nth (keep_session blobs) 2 in
  let pages = R.Pages.create blobs in
  let reads = ok "cursor reads" (R.Pages.summaries ~kinds:Read.cursor_reads pages [ file; record ] [ board ]) in
  Alcotest.(check bool) "an unrelated log reference cannot claim a verified page" true
    (Result.is_error (R.Pages.recorded pages [ "other", record ] [ board ]));
  Alcotest.(check (list string)) "the page" [ "r1" ]
    (List.map (fun (read : Read.t) -> Request.request_id read.request) reads);
  Alcotest.(check bool) "whole, the file read is not JSON" true
    (contains (refused "every read" (R.Pages.summaries pages [ file; record ] [ board ])) "is not JSON")

(* -- The log ---------------------------------------------------------------- *)

module Event = struct
  type t = { name : string; at : float }

  let name _ = "Noted"
  let to_json event = `Assoc [ "event", `String "noted"; "name", `String event.name; "at", `Float event.at ]

  let of_json value =
    let* fields = R.Field.exact value [ "event"; "name"; "at" ] "noted" in
    let* name = R.Field.text (R.Field.get fields "name") "name" in
    let* at = R.Field.number (R.Field.get fields "at") "at" in
    Ok { name; at }

  let equal = ( = )
end

module Log = R.Log.Make (Event)

let first = { Event.name = "한국어 \"q\"\n\001"; at = 1734567890.123 }
let second = { Event.name = "second"; at = 2. }
let third = { Event.name = "third"; at = 1e16 }

(* json.dumps(event, ensure_ascii=False, allow_nan=False, separators=(",", ":")), from python3. *)
let first_line = {|{"event":"noted","name":"한국어 \"q\"\n\u0001","at":1734567890.123}|} ^ "\n"
let second_line = {|{"event":"noted","name":"second","at":2.0}|} ^ "\n"
let third_line = {|{"event":"noted","name":"third","at":1e+16}|} ^ "\n"
let events = Alcotest.testable (fun format events -> Format.fprintf format "%d events" (List.length events)) ( = )

let a_torn_last_line_is_skipped_and_cut dir =
  let log = Log.create (Filename.concat dir "quiz") in
  ok "append" (Log.append log [ first; second ]);
  Alcotest.(check string) "the lines Python writes" (first_line ^ second_line) (read_file (Log.path log));
  append_file (Log.path log) {|{"event":"noted","na|};
  Alcotest.check events "the torn line is skipped" [ first; second ] (ok "read" (Log.read log));
  ok "append" (Log.append log [ third ]);
  Alcotest.(check string) "cut before the next line" (first_line ^ second_line ^ third_line) (read_file (Log.path log));
  Alcotest.check events "read again" [ first; second; third ] (ok "read" (Log.read log));
  Alcotest.check events "a fresh reader" [ first; second; third ] (ok "read" (Log.read (Log.create (Log.directory log))))

(* A worker that stopped after it made a folder may not have synced the entry
   of that folder, and the next worker cannot tell. *)
let a_restarted_worker_syncs_every_folder dir =
  let log () = Log.create_in ~state:dir [ "table"; "campaigns"; "1" ] in
  ok "append" (Log.append (log ()) [ first ]);
  let file (stat : Unix.stats) = stat.st_dev, stat.st_ino in
  let synced = ref [] in
  let fsync descriptor = synced := file (Unix.fstat descriptor) :: !synced; Unix.fsync descriptor in
  ok "confirm" (snd (Addon_records.Writes.observe ~fsync (fun writes -> Log.confirm ~writes (log ()))));
  List.iter (fun path ->
      Alcotest.(check bool) path true (List.mem (file (Unix.stat (Filename.concat dir path))) !synced))
    [ "table/campaigns/1/log.jsonl"; "table/campaigns/1"; "table/campaigns"; "table"; "." ]

let an_undecodable_line_refuses_reads_and_writes dir =
  let log = Log.create dir in
  let text = first_line ^ "not json\n" ^ second_line ^ {|{"torn|} in
  write_file (Log.path log) text;
  Alcotest.(check bool) "the line is named" true (contains (refused "read" (Log.read log)) "line 2 of");
  Alcotest.(check bool) "a write is refused" true (contains (refused "append" (Log.append log [ third ])) "line 2 of");
  Alcotest.(check string) "nothing was written" text (read_file (Log.path log));
  write_file (Log.path log) (first_line ^ {|{"event":"noted","name":"x","at":1.0,"extra":1}|} ^ "\n");
  let problem = refused "read" (Log.read (Log.create dir)) in
  Alcotest.(check bool) "an unknown field is named with its line" true
    (contains problem "line 2 of" && contains problem "noted has unknown field extra")

(* The reader keeps what it decoded and reads on from there; a file whose
   last decoded line changed under it is read again, as records.py does. *)
let a_log_changed_under_its_cache_is_read_again dir =
  let log = Log.create dir in
  ok "append" (Log.append log [ first; second ]);
  Alcotest.check events "decoded" [ first; second ] (ok "read" (Log.read log));
  let other = Filename.concat dir "replacement" in
  let changed = { first with name = String.map (function 'q' -> 'z' | c -> c) first.name } in
  write_file other (String.map (function 'q' -> 'z' | c -> c) first_line ^ second_line);
  Unix.rename other (Log.path log);
  Alcotest.check events "a different file with the same last line" [ changed; second ] (ok "read" (Log.read log));
  write_file (Log.path log) (first_line ^ String.map (fun c -> if c = 'c' then 'k' else c) second_line);
  Alcotest.check events "the same length, another last line" [ first; { second with name = "sekond" } ]
    (ok "read" (Log.read log));
  write_file (Log.path log) first_line;
  Alcotest.check events "a shorter file" [ first ] (ok "read" (Log.read log))

(* json.loads refuses each of these lines; Yojson alone took them. *)
let the_log_reads_only_what_json_loads_reads dir =
  List.iter (fun (what, line) ->
    let log = Log.create (Filename.concat dir what) in
    Sys.mkdir (Log.directory log) 0o700;
    write_file (Log.path log) (line ^ "\n");
    Alcotest.(check bool) what true (contains (refused what (Log.read log)) "line 1 of"))
    [ "tab", "{\"event\":\"noted\",\"name\":\"a\tb\",\"at\":1.0}";
      "comment", "{\"event\":\"noted\",\"name\":\"a\",\"at\":1.0} // note";
      "bare key", "{event:\"noted\",\"name\":\"a\",\"at\":1.0}";
      "NaN", "{\"event\":\"noted\",\"name\":\"a\",\"at\":NaN}" ];
  let log = Log.create dir in
  write_file (Log.path log) "{\"event\":\"noted\",\"name\":\"a\\tb\",\"at\":Infinity}\n";
  Alcotest.check events "an escaped tab and Infinity read, as in Python" [ { Event.name = "a\tb"; at = Float.infinity } ]
    (ok "read" (Log.read log))

let nesting_is_capped () =
  let nested depth = String.make depth '[' ^ String.make depth ']' in
  Alcotest.(check bool) "512 deep" true (Result.is_ok (Json.of_string (nested Json.max_depth)));
  Alcotest.(check bool) "513 deep" true (Result.is_error (Json.of_string (nested (Json.max_depth + 1))));
  Alcotest.(check bool) "trailing text" true (Result.is_error (Json.of_string "[1] x"));
  Alcotest.(check bool) "a value then the rest" true
    (Json.prefix_of_string {|"request": {"a": [1]}, "result": {|} 10 = Ok (`Assoc [ "a", `List [ `Int 1 ] ]))

let an_event_that_would_not_read_back_is_refused dir =
  let log = Log.create dir in
  Alcotest.(check (option string)) "NaN" (Some "Out of range float values are not JSON compliant: nan")
    (Log.unreadable { Event.name = "x"; at = Float.nan });
  Alcotest.(check (option string)) "not UTF-8" (Some "Noted holds text UTF-8 cannot encode")
    (Log.unreadable { Event.name = "\xed\xa0\x80"; at = 1. });
  Alcotest.(check (option string)) "blank" (Some "name must be a non-blank string")
    (Log.unreadable { Event.name = "\u{3000}"; at = 1. });
  ignore (refused "append" (Log.append log [ first; { Event.name = " "; at = 1. } ]));
  Alcotest.(check bool) "no file" false (Sys.file_exists (Log.path log))

(* -- Pins ------------------------------------------------------------------- *)

let pins_round_trip () =
  List.iter (fun (kind, text) ->
    let pin = ok text (Pin.parse kind text) in
    Alcotest.(check string) "text" text (Pin.to_text pin);
    Alcotest.(check string) "kind" (Pin.Kind.to_string kind) (Pin.Kind.to_string (Pin.kind pin));
    Alcotest.(check bool) "by name" true (ok text (Pin.parse_named (Pin.Kind.to_string kind) text) = pin))
    [ Pin.Kind.Board_post, "p-1f"; Pin.Kind.Board_comment, "p-1f/c-2e";
      Pin.Kind.Repo_file, sha ^ ":docs/rfc/RFC-x.md"; Pin.Kind.Repo_file, sha ^ ":a:b";
      Pin.Kind.Commit, sha; Pin.Kind.Commit, String.make 64 'b'; Pin.Kind.Wiki_page, "wiki-home@6";
      Pin.Kind.Artifact, "artifact-" ^ String.make 32 'e' ^ "@2";
      Pin.Kind.Task, "task-12@" ^ String.make 64 'b';
      Pin.Kind.Goal, "ship@home@" ^ String.make 64 'c';
      Pin.Kind.World_fact, "wf-example@" ^ String.make 64 'd';
      Pin.Kind.Pr, "44484@" ^ sha; Pin.Kind.Pr_comment, "44484/r12"; Pin.Kind.Pr_comment, "44484/c9" ]

let malformed_pins_are_refused () =
  List.iter (fun (kind, text) ->
    Alcotest.(check string) text
      (Json.repr_string text ^ " is not a " ^ Pin.Kind.to_string kind ^ " pin")
      (refused text (Pin.parse kind text)))
    [ Pin.Kind.Board_post, "p-"; Pin.Kind.Board_post, "p-1F"; Pin.Kind.Board_post, "q-1f";
      Pin.Kind.Board_comment, "p-1f"; Pin.Kind.Board_comment, "p-1f/2e"; Pin.Kind.Board_comment, "p-1f/c-2e/c-3";
      Pin.Kind.Repo_file, sha ^ ":/etc/passwd"; Pin.Kind.Repo_file, sha ^ ":a/../b"; Pin.Kind.Repo_file, sha ^ ":";
      Pin.Kind.Repo_file, "abc:x"; Pin.Kind.Commit, String.make 40 'A'; Pin.Kind.Commit, String.make 41 'a';
      Pin.Kind.Wiki_page, "Wiki@6"; Pin.Kind.Wiki_page, "-wiki@6"; Pin.Kind.Wiki_page, "wiki@06";
      Pin.Kind.Artifact, "draft-00@1"; Pin.Kind.Artifact, "artifact-" ^ String.make 32 'e' ^ "@0";
      Pin.Kind.Artifact, "artifact-" ^ String.make 31 'e' ^ "@1";
      Pin.Kind.World_fact, "wf-example@1"; Pin.Kind.World_fact, "@" ^ String.make 64 'a';
      Pin.Kind.Task, "task-12@" ^ String.make 63 'e'; Pin.Kind.Goal, "@" ^ String.make 64 'a';
      Pin.Kind.Wiki_page, "wiki@0"; Pin.Kind.Wiki_page, "wiki6"; Pin.Kind.Pr, "044484@" ^ sha;
      Pin.Kind.Pr, "44484@" ^ String.make 39 'a'; Pin.Kind.Pr, "\u{0661}\u{0662}@" ^ sha;
      Pin.Kind.Pr, "99999999999999999999@" ^ sha; Pin.Kind.Pr_comment, "44484/x12";
      Pin.Kind.Pr_comment, "44484/r"; Pin.Kind.Pr_comment, "44484/r012"; Pin.Kind.Pr_comment, "0/r1" ];
  Alcotest.(check string) "a kind no package cites" "source.kind tweet is not a kind this package cites"
    (refused "tweet" (Pin.parse_named "tweet" "p-1f"));
  let source = `Assoc [ "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-1f";
                        "quote", `String "words"; "sha256", `String "abc" ] in
  Alcotest.(check bool) "a source round-trips" true
    (R.Source.to_json (ok "source" (R.Source.of_json source)) = source);
  Alcotest.(check string) "a quote of white space" "source.quote must hold more than whitespace"
    (refused "quote" (R.Source.of_json (`Assoc [ "kind", `String "board_post"; "source_id", `String "board";
                                                 "pin", `String "p-1f"; "quote", `String " \u{3000}\n";
                                                 "sha256", `String "abc" ])))

(* -- next_read ---------------------------------------------------------------- *)

(* A file read counts for the grant it was read through only, as in
   records.py at 8b99be90f7c: two repositories may change the same path at
   one commit. *)
let file_reads_are_matched_by_source () =
  let repo source_id = grant source_id "repository" [ "docs/" ] in
  let page source_id =
    { Read.request = Request.Read_records { request_id = "r"; source_id; position = Request.After None };
      delivery = Read.Whole { answer = Read_result.Page { sha256 = String.make 64 '0'; next_cursor = Some "c";
                                                           complete = true; commits = [ (sha, [ "docs/a.md" ]) ] };
                              digest = "d" } } in
  let read =
    { Read.request = Request.Read_file { request_id = "f"; source_id = "repo"; commit = sha; path = "docs/a.md" };
      delivery = Read.Whole { answer = Read_result.File { sha256 = "f" }; digest = "f" } } in
  let next = ok "next" (Read.next_read ~request_id:"n" [ repo "repo"; repo "repo2" ] [ page "repo"; page "repo2"; read ]
                          ~start:(fun _ -> Ok (Request.After None))) in
  Alcotest.(check (option string)) "the other repository's file" (Some "repo2")
    (Option.bind next (function
       | Request.Read_file { source_id; _ } -> Some source_id
       | Request.Read_records _ | Request.Read_result _ -> None))

let next_read_order () =
  let repo = grant "repo" "repository" [ "docs/" ] in
  let grants = [ board; repo ] in
  let started = ref [] in
  let start (grant : Grant.t) = started := grant.source_id :: !started; Ok (Request.Since 100.) in
  let next reads = ok "next" (Read.next_read ~request_id:"s-read-1" grants reads ~start) in
  let text = Option.map (fun request -> Yojson.Safe.to_string (Request.to_json request)) in
  let expect what want reads = Alcotest.(check (option string)) what (text want) (text (next reads)) in
  let in_pieces =
    { Read.request = Request.Read_file { request_id = "f1"; source_id = "repo"; commit = sha; path = "docs/a.md" };
      delivery = Read.In_pieces { retained = { Read_result.source_id = Some "repo"; sha256 = "beef"; size = 10 };
                                  marker = "x"; pieces = [ ("y", { Read_result.offset = 0; next_offset = 4; eof = false }) ];
                                  result = None } } in
  expect "the next piece first"
    (Some (Request.Read_result { request_id = "s-read-1"; original_request_id = "f1"; source_id = Some "repo";
                                 sha256 = "beef"; offset = 4 })) [ in_pieces ];
  Alcotest.(check (list string)) "no start while a piece is due" [] !started;
  expect "the first page" (Some (Request.Read_records { request_id = "s-read-1"; source_id = "board";
                                                         position = Request.Since 100. })) [];
  Alcotest.(check (list string)) "started board" [ "board" ] !started;
  expect "the next page" (Some (Request.Read_records { request_id = "s-read-1"; source_id = "board";
                                                        position = Request.After (Some "c1") }))
    [ page_read None "c1" ];
  let board_done = page_read ~complete:true None "c1" in
  expect "then the next grant" (Some (Request.Read_records { request_id = "s-read-1"; source_id = "repo";
                                                               position = Request.Since 100. })) [ board_done ];
  let repo_done = page_read ~source_id:"repo" ~complete:true ~commits:[ (sha, [ "docs/a.md"; "docs/b.md" ]) ] None "c2" in
  let file_read path =
    { Read.request = Request.Read_file { request_id = "f"; source_id = "repo"; commit = sha; path };
      delivery = Read.Whole { answer = Read_result.File { sha256 = "f" }; digest = "f" } } in
  expect "then each file" (Some (Request.Read_file { request_id = "s-read-1"; source_id = "repo"; commit = sha;
                                                     path = "docs/b.md" }))
    [ board_done; repo_done; file_read "docs/a.md" ];
  expect "everything read" None [ board_done; repo_done; file_read "docs/a.md"; file_read "docs/b.md" ]

(* -- Bytes as Python writes them ---------------------------------------------- *)

let v2 = `Assoc [ "at", `Float 1734567890.123; "small", `Float 1.5e-05; "big", `Float 1e16; "neg", `Float (-0.0);
                  "int", `Int 1734567890; "whole", `Float 100.0; "tiny", `Float 5e-324; "third", `Float (0.1 +. 0.2) ]

(* hashlib.sha256(json.dumps(v, ensure_ascii=False, allow_nan=False, sort_keys=True,
   separators=(",", ":")).encode()).hexdigest(), from python3. *)
let digest_equals_python () =
  List.iter (fun (value, want) ->
    Alcotest.(check (result string string)) want (Ok want)
      (Result.map_error Json.describe (Json.digest value)))
    [ `Assoc [ "b", `Int 1; "a", `List [ `Bool true; `Null; `String "x" ];
               "é", `String "한국어\n\t\"\\\001\127\u{2028}"; "Z", `Assoc [] ],
      "6e704c5e0ca21d37966f9b6712424f77da38ea6e791f23f3da9935a251b2efbc";
      v2, "99082c61ff2b21a0b5349482e8a2f35b61cd5e910ce76f809bf4464fd2863c8f";
      `String "plain", "945603a8f587786b463c3f94fce115c0fae88fac2728cc96ddf5981cf7f61741";
      `List [ `List []; `Assoc [] ], "5eed25f9aa1c68139fe47d7ea93769c16d4ddd46c01693921e0b40d9aaa39beb" ];
  Alcotest.(check (list string)) "float repr"
    [ "1734567890.123"; "1e+16"; "1.5e-05"; "100.0"; "-0.0"; "0.30000000000000004"; "5e-324"; "1e+22"; "0.0001";
      "123456789.0" ]
    (List.map Json.float_repr [ 1734567890.123; 1e16; 1.5e-05; 100.0; -0.0; 0.1 +. 0.2; 5e-324; 1e22; 0.0001;
                                123456789.0 ]);
  Alcotest.(check bool) "NaN is refused" true
    (match Json.digest (`List [ `Float Float.nan ]) with Error (Json.Not_finite _) -> true | _ -> false)

let a_body_file_is_what_python_writes dir =
  let blobs = R.Blobs.create (Filename.concat dir "pages") in
  let digest = ok "digest" (Result.map_error (fun _ -> `Log_error "digest") (Json.digest v2)) in
  ok "write" (R.Blobs.write blobs digest v2);
  (* json.dumps(v2, ensure_ascii=False, allow_nan=False, sort_keys=True), from python3. *)
  Alcotest.(check string) "the file"
    {|{"at": 1734567890.123, "big": 1e+16, "int": 1734567890, "neg": -0.0, "small": 1.5e-05, "third": 0.30000000000000004, "tiny": 5e-324, "whole": 100.0}|}
    (read_file (ok "path" (R.Blobs.path blobs digest)));
  Alcotest.(check (result string string)) "read back, keys sorted" (Ok digest)
    (Result.map_error Json.describe (Json.digest (ok "read" (R.Blobs.read blobs digest))));
  Alcotest.(check string) "a digest is hex" "'../x' is not a digest" (refused "path" (R.Blobs.path blobs "../x"))

let another_serialization_of_a_body_is_reused dir =
  let blobs = R.Blobs.create dir in
  let body = `Assoc [ "a", `Int 1; "b", `String "two" ] in
  let digest = ok "digest" (Result.map_error (fun _ -> `Log_error "digest") (Json.digest body)) in
  let file = ok "path" (R.Blobs.path blobs digest) in
  let other = {|{"b":"two","a":1}|} in
  Out_channel.with_open_bin file (fun channel -> output_string channel other);
  ok "reuses the same value" (R.Blobs.write blobs digest body);
  Alcotest.(check string) "preserved the bytes" other (read_file file);
  Alcotest.(check bool) "different value is refused" true
    (Result.is_error (R.Blobs.write blobs digest (`Assoc [])));
  Alcotest.(check string) "preserved after refusal" other (read_file file)

(* A body over the 64 KiB one write call takes goes out whole, through its
   temporary file, which the rename leaves behind no trace of. *)
let a_large_body_is_written_whole dir =
  let blobs = R.Blobs.create dir in
  let body = `Assoc [ "text", `String (String.init 300_000 (fun at -> Char.chr (0x61 + (at mod 26)))); "n", `Int 1 ] in
  let digest = ok "digest" (Result.map_error (fun _ -> `Log_error "digest") (Json.digest body)) in
  ok "write" (R.Blobs.write blobs digest body);
  let text = ok "dumps" (Result.map_error (fun problem -> `Log_error (Json.describe problem))
                           (Json.dumps ~sort_keys:true ~separators:Json.Spaced ~allow_nan:false body)) in
  Alcotest.(check bool) "the file is the body" true (String.equal text (read_file (ok "path" (R.Blobs.path blobs digest))));
  Alcotest.(check (list string)) "no temporary file" [ digest ^ ".json" ] (Array.to_list (Sys.readdir dir))

(* -- Bindings (grants_of_binding, since_of_binding) -------------------------- *)

let binding text =
  match Json.of_string text with
  | Ok (`Assoc fields) -> fields
  | Ok _ | Error _ -> Alcotest.failf "not a binding: %s" text

let outcome show = function
  | Ok value -> "ok " ^ show value
  | Error error -> "refused " ^ message error

let show_grants grants =
  String.concat ";" (List.map (fun (grant : Grant.t) ->
    Printf.sprintf "%s:%s:%s" grant.source_id (Grant.kind_name grant.kind) (String.concat "," (Grant.paths grant))) grants)

let grant_scopes () =
  let scope text =
    match ok "scope" (Grant.scopes_of_binding (binding text)) with
    | [ "feed", digest ] -> digest
    | _ -> Alcotest.fail "wrong source" in
  let a = scope {|{"records":[{"kind":"artifacts","source_id":"feed","visibilities":["shared","private"]}]}|} in
  let b = scope {|{"records":[{"source_id":"feed","visibilities":["private","shared"],"kind":"artifacts"}]}|} in
  let c = scope {|{"records":[{"kind":"artifacts","source_id":"feed","visibilities":["shared"]}]}|} in
  Alcotest.(check string) "same grant" a b;
  Alcotest.(check bool) "narrower grant" false (String.equal a c);
  let repo id paths =
    scope (Printf.sprintf
      {|{"records":[{"kind":"repository","source_id":"feed","repository_id":"%s","paths":%s}]}|} id paths) in
  let first = repo "product" {|["docs/","src/"]|} in
  Alcotest.(check string) "same paths" first (repo "product" {|["src/","docs/"]|});
  Alcotest.(check bool) "different repository" false
    (String.equal first (repo "other" {|["docs/","src/"]|}));
  Alcotest.(check bool) "different paths" false
    (String.equal first (repo "product" {|["docs/"]|}));
  List.iter (fun kind ->
    let value = grant "feed" kind [] in
    let logged = ok "logged" (Grant.of_json (Grant.to_json value)) in
    Alcotest.(check bool) "logged kind" true (value = logged))
    [ "artifacts"; "tasks"; "goals"; "world_memory" ]

(* Each outcome is what records.py at 8b99be90f7c gives for the same text. *)
let bindings_read_as_python_reads_them () =
  List.iter (fun (text, want) ->
    Alcotest.(check string) text want (outcome show_grants (Grant.of_binding (binding text))))
    [
      {|{"records":[{"source_id":"b","kind":"board"},|}
      ^ {|{"source_id":"r","kind":"repository","paths":["docs/","a.md"]},|}
      ^ {|{"source_id":"w","kind":"wiki"},{"source_id":"g","kind":"github_pulls","paths":[1]}]}|},
      {|ok b:board:;r:repository:docs/,a.md;w:wiki:;g:github_pulls:|};
      {|{}|}, {|refused binding.records must name at least one grant|};
      {|{"records":[]}|}, {|refused binding.records must name at least one grant|};
      {|{"records":{}}|}, {|refused binding.records must name at least one grant|};
      {|{"records":["b"]}|}, {|refused each binding.records entry needs a source_id|};
      {|{"records":[{"kind":"board"}]}|}, {|refused each binding.records entry needs a source_id|};
      {|{"records":[{"source_id":1,"kind":"board"}]}|},
      {|refused each binding.records entry needs a source_id|};
      {|{"records":[{"source_id":"r","kind":"repository"}]}|}, {|refused repository grant r needs paths|};
      {|{"records":[{"source_id":"r","kind":"repository","paths":[]}]}|},
      {|refused repository grant r needs paths|};
      {|{"records":[{"source_id":"r","kind":"repository","paths":["a",""]}]}|},
      {|refused repository grant r needs paths|};
      {|{"records":[{"source_id":"r","kind":"repository","paths":["a",2]}]}|},
      {|refused repository grant r needs paths|};
      {|{"records":[{"source_id":"x","kind":"mail"}]}|},
      {|refused grant kind 'mail' is not one this package reads|};
      {|{"records":[{"source_id":"x"}]}|}, {|refused grant kind None is not one this package reads|};
      {|{"records":[{"source_id":"x","kind":1.5}]}|},
      {|refused grant kind 1.5 is not one this package reads|};
      {|{"records":[{"source_id":"b","kind":"board"},{"source_id":"b","kind":"wiki"}]}|},
      {|refused binding.records names a source twice|};
      {|{"records":[{"source_id":"","kind":"board"}]}|}, {|ok :board:|};
      {|{"records":[{"source_id":"b","kind":"board","kind":"wiki"}]}|},
      "refused a binding.records entry names kind twice";
      {|{"records":[{"source_id":"b","kind":"board"}],"records":[]}|},
      "refused binding names records twice" ];
  List.iter (fun (text, want) ->
    Alcotest.(check string) text want (outcome Json.float_repr (Grant.since_of_binding (binding text))))
    [
      {|{"since":0}|}, {|ok 0.0|};
      {|{"since":1734567890.5}|}, {|ok 1734567890.5|};
      {|{"since":-1}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":-0.5}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":-0.0}|}, {|ok -0.0|};
      {|{"since":true}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":"1"}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":null}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":Infinity}|},
      {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":NaN}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":1e400}|}, {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":1|} ^ String.make 400 '0' ^ "}", {|refused binding.since must be a finite, non-negative Unix timestamp in seconds|};
      {|{"since":12345678901234567890}|}, {|ok 1.2345678901234567e+19|};
      {|{"since":1,"since":2}|}, "refused binding names since twice" ]

(* -- Results as records.py at 8b99be90f7c parsed them ------------------------- *)

(* Each case with what records.py at 8b99be90f7c gives for it: the answer, the
   kind and pin of each record it holds, and the first 16 hex digits of the
   digest of those records. A refusal shows its words up to the first ": ";
   after it come the decoder's own words, which differ. *)
let parse_cases = [
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"board","sha256":"555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|5","records":[{"kind":"post","id":"p-1f","author":"kim","created_at":1734567890.123,"title":"T","body":"|}
      ^ {|B"},{"kind":"comment","post_id":"p-1f","id":"c-2e","author":"lee","created_at":1734567891,"body":"C"}],"|}
      ^ {|next_cursor":"c1","complete":false}}|},
    {|page c1 false | board_post:p-1f board_comment:p-1f/c-2e | aae8258b59aca995|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"board","sha256":"555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|5","records":[{"kind":"post","id":"p-1f","author":"kim","created_at":1734567890.123,"title":"T","body":"|}
      ^ {|B"}],"next_cursor":null,"complete":true}}|},
    {|page - true | board_post:p-1f | 163820081e0be830|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"pulls","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"pulls","sha256":"555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|5","records":[{"kind":"pull_request","number":44484,"merge_commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|}
      ^ {|aaaa","author":null,"merged_at":"2026-01-01T00:00:00Z","title":"PR","body":"body","reviews":[{"id":12,"a|}
      ^ {|uthor":"a","submitted_at":null,"body":" \n","comments":[{"id":9,"author":null,"created_at":"t","body":"c|}
      ^ {|9"}]},{"id":13,"author":"b","submitted_at":"t2","body":"looks good","comments":[{"id":10,"author":"z","c|}
      ^ {|reated_at":"t3","body":"c10"}]}]}],"next_cursor":"c1","complete":false}}|},
    {|page c1 false | pr:44484@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa pr_comment:44484/r13 pr_comment:44484/|}
      ^ {|c9 pr_comment:44484/c10 | 13ba757b846fe838|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"repo","after":null},"result":{"status":|}
      ^ {|"records","source_id":"repo","sha256":"5555555555555555555555555555555555555555555555555555555555555555"|}
      ^ {|,"records":[{"kind":"commit","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","author":"x","committed_at|}
      ^ {|":1700000000,"subject":"s","body":"b","paths":["docs/a.md","src/x.ml","README.md","README.md.bak"]}],"ne|}
      ^ {|xt_cursor":"c1","complete":false}}|},
    {|page c1 false aaaaaaa:docs/a.md,README.md | commit:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa | b74ff363f5|}
      ^ {|f0191a|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"wiki","after":null},"result":{"status":|}
      ^ {|"records","source_id":"wiki","sha256":"5555555555555555555555555555555555555555555555555555555555555555"|}
      ^ {|,"records":[{"kind":"page","name":"wiki-home","revision":6,"author":"w","title":"Home","body":"wb"}],"ne|}
      ^ {|xt_cursor":"c1","complete":false}}|},
    {|page c1 false | wiki_page:wiki-home@6 | 959685525eaee5a1|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"board","sha256":"555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|5","records":[{"kind":"post","id":"P-1","author":"kim","created_at":1734567890.123,"title":"T","body":"B|}
      ^ {|"}],"next_cursor":"c1","complete":false}}|},
    {|error the host named a record this package cannot cite|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"board","sha256":"555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|5","records":[{"kind":"tweet","id":"p-1f","author":"kim","created_at":1734567890.123,"title":"T","body":|}
      ^ {|"B"}],"next_cursor":"c1","complete":false}}|},
    {|error a board page holds a record of kind 'tweet'|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"records","source_id":"wiki","sha256":"5555555555555555555555555555555555555555555555555555555555555555|}
      ^ {|","records":[{"kind":"post","id":"p-1f","author":"kim","created_at":1734567890.123,"title":"T","body":"B|}
      ^ {|"}],"next_cursor":"c1","complete":false}}|},
    {|error the page names a different source than its request|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"result_exceeds_frame","source_id":"board","retained_sha256":"h","bytes":10}}|},
    {|retained board h 10 |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"result_exceeds_frame","source_id":null,"retained_sha256":"h","bytes":10}}|},
    {|retained - h 10 |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"not_allowed","reason":"no"}}|},
    {|refused no |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"result":{"status"|}
      ^ {|:"file"}}|},
    {|error read_records cannot end as file|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"nope","after":null},"result":{"status":|}
      ^ {|"records"}}|},
    {|error a read of nope, which the session does not grant|};
    {|{"request":{"kind":"read_file","request_id":"f1","source_id":"repo","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaa|}
      ^ {|aaaaaaaaaaaaaa","path":"docs/a.md"},"result":{"status":"file","source_id":"repo","sha256":"fffffffffffff|}
      ^ {|fffffffffffffffffffffffffffffffffffffffffffffffffff","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"|}
      ^ {|,"path":"docs/a.md","content":"hello","encoding":"utf-8"}}|},
    {|file ffffffff | repo_file:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:docs/a.md | 883c94d2b268475b|};
    {|{"request":{"kind":"read_file","request_id":"f1","source_id":"repo","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaa|}
      ^ {|aaaaaaaaaaaaaa","path":"docs/a.md"},"result":{"status":"file","source_id":"repo","sha256":"fffffffffffff|}
      ^ {|fffffffffffffffffffffffffffffffffffffffffffffffffff","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"|}
      ^ {|,"path":"docs/a.md","content":"AAAA","encoding":"base64"}}|},
    {|file ffffffff |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_file","request_id":"f1","source_id":"repo","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaa|}
      ^ {|aaaaaaaaaaaaaa","path":"docs/a.md"},"result":{"status":"file","source_id":"repo","sha256":"fffffffffffff|}
      ^ {|fffffffffffffffffffffffffffffffffffffffffffffffffff","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"|}
      ^ {|,"path":"docs/a.md","content":"x","encoding":"latin-1"}}|},
    {|error a file is encoded as 'latin-1'|};
    {|{"request":{"kind":"read_file","request_id":"f1","source_id":"repo","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaa|}
      ^ {|aaaaaaaaaaaaaa","path":"docs/a.md"},"result":{"status":"records","source_id":"repo","sha256":"5555555555|}
      ^ {|555555555555555555555555555555555555555555555555555555","records":[{"kind":"commit","sha":"aaaaaaaaaaaaa|}
      ^ {|aaaaaaaaaaaaaaaaaaaaaaaaaaa","author":"x","committed_at":1700000000,"subject":"s","body":"b","paths":["d|}
      ^ {|ocs/a.md","src/x.ml","README.md","README.md.bak"]}],"next_cursor":"c1","complete":false}}|},
    {|error read_file cannot end as records|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"base64","content":"YWJjZA==","offset":4,|}
      ^ {|"next_offset":8,"eof":true}}|},
    {|piece 4 8 true |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"base64","content":"QQ==","offset":0,"nex|}
      ^ {|t_offset":2,"eof":true}}|},
    {|error a result piece does not end at its next_offset|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"base64","content":"QQ=","offset":0,"next|}
      ^ {|_offset":1,"eof":true}}|},
    {|error a result piece is not base64|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"base64","content":"Q===","offset":0,"nex|}
      ^ {|t_offset":0,"eof":true}}|},
    {|error a result piece is not base64|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"base64","content":"QR==","offset":0,"nex|}
      ^ {|t_offset":1,"eof":false}}|},
    {|piece 0 1 false |  | 4f53cda18c2baa0c|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"result_chunk","encoding":"hex","content":"QR==","offset":0,"next_o|}
      ^ {|ffset":1,"eof":false}}|},
    {|error a result piece is not base64|};
    {|{"request":{"kind":"read_result","request_id":"p1","original_request_id":"f1","source_id":"repo","sha256|}
      ^ {|":"x","offset":0},"result":{"status":"records","source_id":"board","sha256":"555555555555555555555555555|}
      ^ {|5555555555555555555555555555555555555","records":[],"next_cursor":"c1","complete":false}}|},
    {|error read_result cannot end as records|};
  ]

let whole_cases = [
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"8e73a364566abb922ef5cc548cc17837026907535b151df0da072f1fae1dec44","size":390},"p|}
      ^ {|ieces":[{"status":"result_chunk","encoding":"base64","content":"eyJjb21wbGV0ZSI6IGZhbHNlLCAibmV4dF9jdXJz|}
      ^ {|","offset":0,"next_offset":30,"eof":false},{"status":"result_chunk","encoding":"base64","content":"b3IiO|}
      ^ {|iAiYzEiLCAicmVjb3JkcyI6IFt7ImF1dGhvciI6ICJraW0iLCAiYm9keSI6ICJCIiwgImNyZWF0ZWRfYXQiOiAxNzM0NTY3ODkwLjEyM|}
      ^ {|ywgImlkIjogInAtMWYiLCAia2luZCI6ICJwb3N0IiwgInRpdGxlIjogIlQifSwgeyJhdXRob3IiOiAibGVlIiwgImJvZHkiOiAiQyIsI|}
      ^ {|CJjcmVhdGVkX2F0IjogMTczNDU2Nzg5MSwgImlkIjogImMtMmUiLCAia2luZCI6ICJjb21tZW50IiwgInBvc3RfaWQiOiAicC0xZiJ9X|}
      ^ {|SwgInNoYTI1NiI6ICI1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1I|}
      ^ {|iwgInNvdXJjZV9pZCI6ICJib2FyZCIsICJzdGF0dXMiOiAicmVjb3JkcyJ9","offset":30,"next_offset":390,"eof":true}]}|},
    {|page c1 false | board_post:p-1f board_comment:p-1f/c-2e | aae8258b59aca995|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"8e73a364566abb922ef5cc548cc17837026907535b151df0da072f1fae1dec44","size":389},"p|}
      ^ {|ieces":[{"status":"result_chunk","encoding":"base64","content":"eyJjb21wbGV0ZSI6IGZhbHNlLCAibmV4dF9jdXJz|}
      ^ {|","offset":0,"next_offset":30,"eof":false},{"status":"result_chunk","encoding":"base64","content":"b3IiO|}
      ^ {|iAiYzEiLCAicmVjb3JkcyI6IFt7ImF1dGhvciI6ICJraW0iLCAiYm9keSI6ICJCIiwgImNyZWF0ZWRfYXQiOiAxNzM0NTY3ODkwLjEyM|}
      ^ {|ywgImlkIjogInAtMWYiLCAia2luZCI6ICJwb3N0IiwgInRpdGxlIjogIlQifSwgeyJhdXRob3IiOiAibGVlIiwgImJvZHkiOiAiQyIsI|}
      ^ {|CJjcmVhdGVkX2F0IjogMTczNDU2Nzg5MSwgImlkIjogImMtMmUiLCAia2luZCI6ICJjb21tZW50IiwgInBvc3RfaWQiOiAicC0xZiJ9X|}
      ^ {|SwgInNoYTI1NiI6ICI1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1I|}
      ^ {|iwgInNvdXJjZV9pZCI6ICJib2FyZCIsICJzdGF0dXMiOiAicmVjb3JkcyJ9","offset":30,"next_offset":390,"eof":true}]}|},
    {|error the result put together does not match its digest|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"b46c25098540c62124a84c5c4eea0d116c4294f2a082d0686fbde6379cfa5cf2","size":390},"p|}
      ^ {|ieces":[{"status":"result_chunk","encoding":"base64","content":"eyJjb21wbGV0ZSI6IGZhbHNlLCAibmV4dF9jdXJz|}
      ^ {|","offset":0,"next_offset":30,"eof":false},{"status":"result_chunk","encoding":"base64","content":"b3IiO|}
      ^ {|iAiYzEiLCAicmVjb3JkcyI6IFt7ImF1dGhvciI6ICJraW0iLCAiYm9keSI6ICJCIiwgImNyZWF0ZWRfYXQiOiAxNzM0NTY3ODkwLjEyM|}
      ^ {|ywgImlkIjogInAtMWYiLCAia2luZCI6ICJwb3N0IiwgInRpdGxlIjogIlQifSwgeyJhdXRob3IiOiAibGVlIiwgImJvZHkiOiAiQyIsI|}
      ^ {|CJjcmVhdGVkX2F0IjogMTczNDU2Nzg5MSwgImlkIjogImMtMmUiLCAia2luZCI6ICJjb21tZW50IiwgInBvc3RfaWQiOiAicC0xZiJ9X|}
      ^ {|SwgInNoYTI1NiI6ICI1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1I|}
      ^ {|iwgInNvdXJjZV9pZCI6ICJib2FyZCIsICJzdGF0dXMiOiAicmVjb3JkcyJ9","offset":30,"next_offset":390,"eof":true}]}|},
    {|error the result put together does not match its digest|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"8e73a364566abb922ef5cc548cc17837026907535b151df0da072f1fae1dec44","size":390},"p|}
      ^ {|ieces":[{"status":"result_chunk","encoding":"base64","content":"b3IiOiAiYzEiLCAicmVjb3JkcyI6IFt7ImF1dGhv|}
      ^ {|ciI6ICJraW0iLCAiYm9keSI6ICJCIiwgImNyZWF0ZWRfYXQiOiAxNzM0NTY3ODkwLjEyMywgImlkIjogInAtMWYiLCAia2luZCI6ICJw|}
      ^ {|b3N0IiwgInRpdGxlIjogIlQifSwgeyJhdXRob3IiOiAibGVlIiwgImJvZHkiOiAiQyIsICJjcmVhdGVkX2F0IjogMTczNDU2Nzg5MSwg|}
      ^ {|ImlkIjogImMtMmUiLCAia2luZCI6ICJjb21tZW50IiwgInBvc3RfaWQiOiAicC0xZiJ9XSwgInNoYTI1NiI6ICI1NTU1NTU1NTU1NTU1|}
      ^ {|NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1IiwgInNvdXJjZV9pZCI6ICJib2FyZCIsICJz|}
      ^ {|dGF0dXMiOiAicmVjb3JkcyJ9","offset":30,"next_offset":390,"eof":true}]}|},
    {|error result pieces do not follow each other|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"8e73a364566abb922ef5cc548cc17837026907535b151df0da072f1fae1dec44","size":390},"p|}
      ^ {|ieces":[{"status":"result_chunk","encoding":"base64","content":"eyJjb21wbGV0ZSI6IGZhbHNlLCAibmV4dF9jdXJz|}
      ^ {|","offset":0,"next_offset":30,"eof":false},{"status":"result_chunk","encoding":"base64","content":"b3IiO|}
      ^ {|iAiYzEiLCAicmVjb3JkcyI6IFt7ImF1dGhvciI6ICJraW0iLCAiYm9keSI6ICJCIiwgImNyZWF0ZWRfYXQiOiAxNzM0NTY3ODkwLjEyM|}
      ^ {|ywgImlkIjogInAtMWYiLCAia2luZCI6ICJwb3N0IiwgInRpdGxlIjogIlQifSwgeyJhdXRob3IiOiAibGVlIiwgImJvZHkiOiAiQyIsI|}
      ^ {|CJjcmVhdGVkX2F0IjogMTczNDU2Nzg5MSwgImlkIjogImMtMmUiLCAia2luZCI6ICJjb21tZW50IiwgInBvc3RfaWQiOiAicC0xZiJ9X|}
      ^ {|SwgInNoYTI1NiI6ICI1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1I|}
      ^ {|iwgInNvdXJjZV9pZCI6ICJib2FyZCIsICJzdGF0dXMiOiAicmVjb3JkcyJ9","offset":31,"next_offset":391,"eof":true}]}|},
    {|error result pieces do not follow each other|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"ae3f7f8999efa6872ec000c99c2dfdd98e85cc6f1ac85f106fa29a6df21171da","size":93},"pi|}
      ^ {|eces":[{"status":"result_chunk","encoding":"base64","content":"eyJzdGF0dXMiOiAicmVzdWx0X2V4Y2VlZHNfZnJhb|}
      ^ {|WUiLCAic291cmNlX2lkIjogImJvYXJkIiwgInJldGFpbmVkX3NoYTI1NiI6ICJoIiwgImJ5dGVzIjogMTB9","offset":0,"next_of|}
      ^ {|fset":93,"eof":true}]}|},
    {|error the result put together is not an answer to its read|};
    {|{"request":{"kind":"read_records","request_id":"r1","source_id":"board","after":null},"retained":{"sourc|}
      ^ {|e_id":"board","sha256":"926fce9f5b9d8dde66f34d6a52db47179d4fcfafe813e43724b51bfb9602e75f","size":6},"pie|}
      ^ {|ces":[{"status":"result_chunk","encoding":"base64","content":"e25vcGV9","offset":0,"next_offset":6,"eof"|}
      ^ {|:true}]}|},
    {|error the result put together is not JSON|};
  ]

let grants_json =
  {|[{"source_id":"board","kind":"board","paths":[]},{"source_id":"repo","kind":"repository","paths":["docs/|}
  ^ {|","README.md"]},{"source_id":"wiki","kind":"wiki","paths":[]},{"source_id":"pulls","kind":"github_pulls"|}
  ^ {|,"paths":[]}]|}

let grants =
  match Json.of_string grants_json with
  | Ok (`List values) -> List.map (fun value -> ok "grant" (Grant.of_json value)) values
  | Ok _ | Error _ -> Alcotest.fail "grants"

let before_colon text =
  let rec find at =
    if at + 1 >= String.length text then text
    else if text.[at] = ':' && text.[at + 1] = ' ' then String.sub text 0 at
    else find (at + 1) in
  find 0

let show_answer = function
  | Read_result.Page { next_cursor; complete; commits; _ } ->
    let commits = List.map (fun (commit, paths) -> String.sub commit 0 7 ^ ":" ^ String.concat "," paths) commits in
    String.concat " " ([ "page"; Option.value next_cursor ~default:"-"; string_of_bool complete ]
                       @ (match commits with [] -> [] | _ :: _ -> [ String.concat ";" commits ]))
  | Read_result.File { sha256 } -> "file " ^ String.sub sha256 0 8
  | Read_result.Refused { reason } -> "refused " ^ reason

let show_result = function
  | Read_result.Answer answer -> show_answer answer
  | Read_result.Retained { source_id; sha256; size } ->
    Printf.sprintf "retained %s %s %d" (Option.value source_id ~default:"-") sha256 size
  | Read_result.Piece { offset; next_offset; eof } -> Printf.sprintf "piece %d %d %b" offset next_offset eof

let show_material material =
  let digest = ok "digest" (Result.map_error (fun problem -> `Log_error (Json.describe problem))
                              (Json.digest (`List (List.map R.Material.to_json material)))) in
  String.concat " " (List.map (fun (record : R.Material.t) ->
    Pin.Kind.to_string (R.Material.kind record) ^ ":" ^ Pin.to_text record.pin) material)
  ^ " | " ^ String.sub digest 0 16

let shown show = function
  | Ok (value, material) -> show value ^ " | " ^ show_material material
  | Error error -> "error " ^ before_colon (message error)

let case text =
  match Json.of_string text with
  | Ok (`Assoc fields) -> fun key -> Option.value (List.assoc_opt key fields) ~default:`Null
  | Ok _ | Error _ -> Alcotest.failf "not a case: %s" text

let results_parse_as_in_python () =
  List.iter (fun (text, want) ->
    let field = case text in
    let request = ok "request" (Request.of_json (field "request")) in
    Alcotest.(check string) text want (shown show_result (Read_result.parse request (field "result") grants)))
    parse_cases

let file_stays_with_its_request () =
  let read source_id path =
    let request = Request.Read_file { request_id = "f"; source_id; commit = sha; path } in
    let delivered = `Assoc [ "status", `String "file"; "source_id", `String source_id; "commit", `String sha;
                             "path", `String "docs/a.md"; "encoding", `String "utf-8";
                             "content", `String "body"; "sha256", `String (String.make 64 'b') ] in
    Read_result.parse request delivered
      [ grant "reports" "artifacts" []; grant "repo" "repository" [ "docs/" ] ] in
  ignore (ok "requested file" (read "repo" "docs/a.md"));
  ignore (refused "different requested file" (read "repo" "docs/b.md"));
  ignore (refused "file delivered to a report grant" (read "reports" "docs/a.md"))

let pieces_put_together_as_in_python () =
  List.iter (fun (text, want) ->
    let field = case text in
    let request = ok "request" (Request.of_json (field "request")) in
    let retained = match field "retained" with
      | `Assoc [ ("source_id", `String source_id); ("sha256", `String sha256); ("size", `Int size) ] ->
        { Read_result.source_id = Some source_id; sha256; size }
      | _ -> Alcotest.fail "retained" in
    let pieces = match field "pieces" with `List pieces -> pieces | _ -> Alcotest.fail "pieces" in
    Alcotest.(check string) text want (shown show_answer (Read_result.whole request retained pieces grants)))
    whole_cases

(* The marker of a read too large for the frame, then its pieces, kept as
   the worker keeps them; summaries puts them together once the last came. *)
let pieces_are_assembled_by_summaries dir =
  let blobs = R.Blobs.create dir in
  let keep request result =
    let entry = `Assoc [ "request", Request.to_json request; "result", result ] in
    let digest = ok "digest" (Result.map_error (fun problem -> `Log_error (Json.describe problem)) (Json.digest entry)) in
    ok "write" (R.Blobs.write blobs digest entry);
    digest in
  let field = case (fst (List.hd whole_cases)) in
  let original = ok "request" (Request.of_json (field "request")) in
  let retained = match field "retained" with `Assoc fields -> fields | _ -> Alcotest.fail "retained" in
  let sha256 = match List.assoc "sha256" retained with `String sha256 -> sha256 | _ -> Alcotest.fail "sha256" in
  let marker = keep original (`Assoc [ "status", `String "result_exceeds_frame"; "source_id", `String "board";
                                       "retained_sha256", `String sha256; "bytes", List.assoc "size" retained ]) in
  let piece n result =
    keep (Request.Read_result { request_id = "p" ^ string_of_int n; original_request_id = "r1"; source_id = Some "board";
                                sha256; offset = 0 }) result in
  let pieces = match field "pieces" with `List pieces -> List.mapi piece pieces | _ -> Alcotest.fail "pieces" in
  let summaries digests = R.Pages.summaries (R.Pages.create blobs) digests [ board ] in
  let missing = ok "the first piece" (summaries [ marker; List.hd pieces ]) in
  Alcotest.(check (option string)) "a piece is missing" None
    (Option.map show_answer (Read.answer (List.hd missing)));
  Alcotest.(check bool) "the next piece is asked for" true
    (match ok "next" (Read.next_read ~request_id:"n" [ board ] missing ~start:(fun _ -> Ok (Request.After None))) with
     | Some (Request.Read_result { offset = 30; original_request_id = "r1"; _ }) -> true
     | Some _ | None -> false);
  let pages = R.Pages.create blobs in
  let every = ok "every piece" (R.Pages.summaries pages (marker :: pieces) [ board ]) in
  Alcotest.(check (list string)) "one read, whole" [ "page c1 false" ]
    (List.map (fun read -> Option.fold ~none:"-" ~some:show_answer (Read.answer read)) every);
  Alcotest.(check string) "its records, as records.py gives them"
    "board_post:p-1f board_comment:p-1f/c-2e | aae8258b59aca995"
    (show_material (ok "material" (R.Pages.material pages (List.hd every) [ board ])));
  let held = List.hd every in
  let current () = R.Pages.summaries pages (marker :: pieces) [ board ] in
  let cursor () = R.Pages.summaries ~kinds:Read.cursor_reads pages (marker :: pieces) [ board ] in
  List.iter (fun digest ->
    let file = ok "body path" (R.Blobs.path blobs digest) in
    let before = read_file file in
    let changed = match Yojson.Safe.from_string before with
      | `Assoc fields -> `Assoc (("extra", `Bool true) :: fields)
      | _ -> Alcotest.fail "expected a page object" in
    write_file file (Yojson.Safe.to_string changed);
    Fun.protect ~finally:(fun () -> write_file file before) (fun () ->
      Alcotest.(check bool) "changed piece or marker" true (Result.is_error (cursor ()));
      Alcotest.(check bool) "do not reopen changed material" true
        (Result.is_error (R.Pages.material pages held [ board ])));
    Alcotest.(check bool) "whole restored" true (every = ok "restored" (current ()));
    Alcotest.(check bool) "cursor verifies the restored bytes" true (every = ok "cursor" (cursor ())))
    (marker :: pieces);
  Alcotest.(check bool) "a piece of a read never in pieces" true
    (contains (refused "piece alone" (summaries pieces)) "a piece of r1, which was not read in pieces")

(* -- What a result may hold ------------------------------------------------- *)

let board_page records =
  `Assoc [ "status", `String "records"; "source_id", `String "board"; "sha256", `String (String.make 64 '0');
           "records", `List records; "next_cursor", `Null; "complete", `Bool true ]

let post fields =
  `Assoc ([ "kind", `String "post"; "id", `String "p-1f"; "author", `String "kim"; "title", `String "T";
            "body", `String "B" ] @ fields)

let records_request = Request.Read_records { request_id = "r1"; source_id = "board"; position = Request.After None }

let a_result_the_log_cannot_keep_is_refused () =
  Alcotest.(check bool) "a float post time is kept" true
    (Result.is_ok (Read_result.parse records_request (board_page [ post [ "created_at", `Float 1.5 ] ]) [ board ]));
  List.iter (fun (what, result) ->
    Alcotest.(check bool) what true
      (contains (refused what (Read_result.parse records_request result [ board ])) "a result the log cannot keep"))
    [ "NaN", board_page [ post [ "created_at", `Float Float.nan ] ];
      "not UTF-8", board_page [ post [ "created_at", `Int 1; "extra", `String "\xff\xfe" ] ];
      "a repeated key where no field is read",
      board_page [ post [ "created_at", `Int 1; "extra", `Assoc [ "a", `Int 1; "a", `Int 2 ] ] ] ]

let a_body_directory_is_owner_only dir =
  let nested = Filename.concat dir "private-blobs" in
  let blobs = R.Blobs.create nested in
  let entry = `Assoc [ "ok", `Bool true ] in
  let digest =
    ok "digest" (Result.map_error (fun problem -> `Log_error (Json.describe problem)) (Json.digest entry))
  in
  ok "write" (R.Blobs.write blobs digest entry);
  let blob_path = ok "path" (R.Blobs.path blobs digest) in
  Alcotest.(check int) "created blob directory is owner-only" 0o700
    ((Unix.stat nested).Unix.st_perm land 0o777);
  Alcotest.(check int) "created blob file is owner-only" 0o600
    ((Unix.stat blob_path).Unix.st_perm land 0o777)

let () =
  Alcotest.run "addon_records"
    [ ( "last_cursor",
        [ Alcotest.test_case "reads are made from the last session back" `Quick reads_made_from_the_last_session_back;
          Alcotest.test_case "a list of reads still works" `Quick a_list_of_reads_still_works;
          Alcotest.test_case "a refused cursor is skipped" `Quick a_refused_cursor_is_skipped;
          Alcotest.test_case "a refusal counts against earlier sessions only" `Quick
            a_refusal_counts_against_earlier_sessions_only;
          Alcotest.test_case "only record pages are parsed" `Quick (with_dir only_record_pages_are_parsed);
          Alcotest.test_case "peek reads the request from the head" `Quick (with_dir peek_reads_the_request_from_the_head);
          Alcotest.test_case "kinds filter reads whole only wanted bodies" `Quick
            (with_dir kinds_filter_reads_whole_only_the_wanted_bodies) ] );
      ( "log",
        [ Alcotest.test_case "a torn last line is skipped and cut" `Quick (with_dir a_torn_last_line_is_skipped_and_cut);
          Alcotest.test_case "a restarted worker syncs every folder" `Quick (with_dir a_restarted_worker_syncs_every_folder);
          Alcotest.test_case "an undecodable line refuses reads and writes" `Quick
            (with_dir an_undecodable_line_refuses_reads_and_writes);
          Alcotest.test_case "an event that would not read back is refused" `Quick
            (with_dir an_event_that_would_not_read_back_is_refused);
          Alcotest.test_case "a log changed under its cache is read again" `Quick
            (with_dir a_log_changed_under_its_cache_is_read_again);
          Alcotest.test_case "the log reads only what json.loads reads" `Quick
            (with_dir the_log_reads_only_what_json_loads_reads);
          Alcotest.test_case "nesting is capped" `Quick nesting_is_capped ] );
      ( "pins",
        [ Alcotest.test_case "pin text round-trips" `Quick pins_round_trip;
          Alcotest.test_case "malformed pins are refused" `Quick malformed_pins_are_refused ] );
      ( "next_read",
        [ Alcotest.test_case "pieces, then pages, then files" `Quick next_read_order;
          Alcotest.test_case "file reads are matched by source" `Quick file_reads_are_matched_by_source ] );
      ("bindings", [ Alcotest.test_case "bindings read as Python reads them" `Quick bindings_read_as_python_reads_them;
                     Alcotest.test_case "a grant change gives a new scope" `Quick grant_scopes ]);
      ( "results",
        [ Alcotest.test_case "a result the log cannot keep is refused" `Quick a_result_the_log_cannot_keep_is_refused;
          Alcotest.test_case "a file belongs to the request and grant that authorized it" `Quick file_stays_with_its_request;
          Alcotest.test_case "results parse as in Python" `Quick results_parse_as_in_python;
          Alcotest.test_case "pieces put together as in Python" `Quick pieces_put_together_as_in_python;
          Alcotest.test_case "pieces are assembled by summaries" `Quick (with_dir pieces_are_assembled_by_summaries) ] );
      ( "python bytes",
        [ Alcotest.test_case "digest equals Python's" `Quick digest_equals_python;
          Alcotest.test_case "body reuse checks its canonical value" `Quick
            (with_dir another_serialization_of_a_body_is_reused);
          Alcotest.test_case "a body file is what Python writes" `Quick (with_dir a_body_file_is_what_python_writes);
          Alcotest.test_case "a large body is written whole" `Quick (with_dir a_large_body_is_written_whole);
          Alcotest.test_case "a body directory is owner-only" `Quick (with_dir a_body_directory_is_owner_only) ] ) ]
