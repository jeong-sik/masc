(* masc.addon_records, the OCaml form of addons/records.py: where reading
   starts again (test_records_last_cursor.py), the log's durability rules,
   pins, the order of reads, and digests and files byte for byte as the
   Python worker wrote them. *)

module R = Addon_records
module Grant = R.Grant
module Json = R.Json
module Pin = R.Pin
module Read = R.Read
module Read_result = R.Read_result
module Request = R.Request

let ( let* ) = Result.bind
let message error = R.Errors.message error

let ok what = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %s" what (message error)

let refused what = function
  | Ok _ -> Alcotest.failf "%s: accepted" what
  | Error error -> message error

let contains text sub = Json.contains text ~sub

let rec remove_tree path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  end
  else Sys.remove path

let with_dir test () =
  let dir = Filename.temp_dir "addon-records" "" in
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> test dir)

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

(* -- last_cursor (test_records_last_cursor.py) ----------------------------- *)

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

let a_refused_cursor_is_skipped () =
  let refusal after =
    { Read.request = Request.Read_records { request_id = "r"; source_id = "board"; position = Request.After after };
      delivery = Read.Whole { answer = Read_result.Refused { reason = "gone" }; digest = "d" } } in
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

(* Each outcome is what records.py gives for the same text, from python3. *)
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

let () =
  Alcotest.run "addon_records"
    [ ( "last_cursor",
        [ Alcotest.test_case "reads are made from the last session back" `Quick reads_made_from_the_last_session_back;
          Alcotest.test_case "a list of reads still works" `Quick a_list_of_reads_still_works;
          Alcotest.test_case "a refused cursor is skipped" `Quick a_refused_cursor_is_skipped;
          Alcotest.test_case "only record pages are parsed" `Quick (with_dir only_record_pages_are_parsed);
          Alcotest.test_case "peek reads the request from the head" `Quick (with_dir peek_reads_the_request_from_the_head);
          Alcotest.test_case "kinds filter reads whole only wanted bodies" `Quick
            (with_dir kinds_filter_reads_whole_only_the_wanted_bodies) ] );
      ( "log",
        [ Alcotest.test_case "a torn last line is skipped and cut" `Quick (with_dir a_torn_last_line_is_skipped_and_cut);
          Alcotest.test_case "an undecodable line refuses reads and writes" `Quick
            (with_dir an_undecodable_line_refuses_reads_and_writes);
          Alcotest.test_case "an event that would not read back is refused" `Quick
            (with_dir an_event_that_would_not_read_back_is_refused);
          Alcotest.test_case "the log reads only what json.loads reads" `Quick
            (with_dir the_log_reads_only_what_json_loads_reads);
          Alcotest.test_case "nesting is capped" `Quick nesting_is_capped ] );
      ( "pins",
        [ Alcotest.test_case "pin text round-trips" `Quick pins_round_trip;
          Alcotest.test_case "malformed pins are refused" `Quick malformed_pins_are_refused ] );
      ("next_read", [ Alcotest.test_case "pieces, then pages, then files" `Quick next_read_order ]);
      ("bindings", [ Alcotest.test_case "bindings read as Python reads them" `Quick bindings_read_as_python_reads_them ]);
      ( "results",
        [ Alcotest.test_case "a result the log cannot keep is refused" `Quick a_result_the_log_cannot_keep_is_refused ] );
      ( "python bytes",
        [ Alcotest.test_case "digest equals Python's" `Quick digest_equals_python;
          Alcotest.test_case "a body file is what Python writes" `Quick (with_dir a_body_file_is_what_python_writes);
          Alcotest.test_case "a large body is written whole" `Quick (with_dir a_large_body_is_written_whole) ] ) ]
