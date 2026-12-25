(* A check run as evidence of a Task submission: which runs it may name, what
   its copy says, and masc's own answer to whether the files the run saw are
   submitted as it saw them. *)

open Alcotest
open Masc
open Check_box_fixture
module Deliverable = Keeper_check_deliverable
module Evidence = Verification_check_evidence
module Record = Keeper_check_run_record
module Store = Workspace_verification_store

let or_fail = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let slug raw = or_fail (Patchbay_first_class.validate_slug raw)

(* Texts a record keeps whole, one that goes to the blob store, and two
   formats whose bytes are filed beside the request. *)
let site =
  [ "site/index.html", "<h1>hi</h1>"
  ; "site/a.css", "body{}\n"
  ; "site/long.txt", String.make (Store.verification_evidence_max_bytes + 1) 'x'
  ; "site/photo.png", "\x89PNG\r\n\x1a\n\xff\xfe"
  ; "site/type.woff2", "wOF2\xff\xfe"
  ]
;;

let address files =
  match Deliverable.pack files with
  | Ok archive -> Agent_core_sha256.digest_string archive
  | Error error -> fail (Deliverable.error_to_string error)
;;

let fresh_record () = Record.replay (Filename.concat (temp_dir ()) Record.storage_filename)

let start ?(keeper = "keeper-a") ?(task = "task-1") record id files =
  or_fail
    (Record.register record
       ~run_id:(or_fail (Keeper_check_box_run.run_id_of_string id))
       ~started_at:1.
       { keeper
       ; group = slug "pages"
       ; check = slug "page"
       ; definition_sha256 = Agent_core_sha256.digest_string "definition"
       ; runner = "web-checker"
       ; place =
           { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/masc/run" }
       ; timeout_sec = 10
       ; task
       ; artifacts = List.sort String.compare (List.map fst files)
       ; deliverable_sha256 = address files
       ; channel = or_fail (Keeper_continuation_channel.dashboard ~thread_id:"thread-1")
       })
;;

let finish record id outcome =
  or_fail
    (Record.complete record ~run_id:id (fun (_ : Record.completion option) ->
       { ended_at = 2.; outcome; cleanup = Removed; notice = Queued; signal = Routed }))
;;

let passed : Record.outcome = Judged { verdict = Passed; status = Unix.WEXITED 0 }

let runs record run_ids =
  match Evidence.ended_runs (Some record) ~run_ids with
  | Ok runs -> runs
  | Error refusal -> fail (Evidence.refusal_to_string refusal)
;;

(* The producer's files as a submission captures them. *)
let captured ~base_path files =
  Store.snapshot_submitted_evidence ~base_path ~worker:"keeper-a" ~request_id:"vrf-1"
    ~artifact_read:(fun ~worker:(_ : string) ~relative ->
      match List.assoc_opt relative files with
      | Some bytes -> Store.payload_of_complete_bytes ~path:relative bytes
      | None -> Error Store.Evidence_missing)
    (List.map (fun (path, (_ : string)) -> "artifact:" ^ path) files)
;;

let comparison_text : Store.checked_files -> string = function
  | Same_as_checked -> "same"
  | Partly_checked { unchecked } ->
    "same, but not " ^ String.concat "," (Store.unchecked_files unchecked)
  | Differs_from_checked -> "differs"
  | Not_compared { reference; reason } -> Printf.sprintf "unknown: %s: %s" reference reason
;;

let comparisons ~base_path ~files runs =
  List.map
    (fun (item : Store.submitted_evidence_item) ->
       match item with
       | Evidence_check { reference; run = _; files } -> reference, comparison_text files
       | Evidence_collaboration _ | Evidence_note _ | Evidence_artifact _
       | Evidence_artifact_body _ | Evidence_invalid_reference
       | Evidence_artifact_unreadable _ | Evidence_artifact_binary _ ->
         fail "a check run is captured as another kind of evidence")
    (Evidence.evidence ~base_path ~files runs)
;;

let check_comparison what expected ~base_path ~files runs =
  check (list (pair string string)) what [ "check:run-1", expected ]
    (comparisons ~base_path ~files runs)
;;

(* masc packs the copies the submission keeps as the check packed its files.
   The files the run saw are the same when every byte is, and a file it did not
   see is named. *)
let test_the_files_are_compared_with_the_ones_the_run_saw () =
  with_eio_env
  @@ fun _ ->
  let base_path = temp_dir () in
  let record = fresh_record () in
  start record "run-1" site;
  finish record "run-1" passed;
  let runs = runs record [ "run-1" ] in
  let compare what expected files =
    check_comparison what expected ~base_path ~files:(captured ~base_path files) runs
  in
  let changed =
    List.map
      (fun (path, content) ->
         if String.equal path "site/long.txt"
         then path, "y" ^ String.sub content 1 (String.length content - 1)
         else path, content)
      site
  in
  let added = "site/new.html", "new" in
  compare "the files of the run, in another order" "same" (List.rev site);
  compare "one byte of a stored text changed" "differs" changed;
  compare "a file added" "same, but not artifact:site/new.html" (added :: site);
  compare "a file left out" "differs" (List.tl site);
  compare "a file changed and another added" "differs" (added :: changed);
  compare "a file left out and another added" "differs" (added :: List.tl site);
  compare "no file at all" "differs" [];
  let copies = captured ~base_path site in
  check_comparison "a note beside them is no file" "same" ~base_path
    ~files:(Store.Evidence_note "the page" :: copies)
    runs
;;

(* A group may have several checks, each of some of the files a Task submits.
   Each run is compared with what it saw. *)
let test_each_run_is_compared_with_the_files_it_saw () =
  with_eio_env
  @@ fun _ ->
  let base_path = temp_dir () in
  let record = fresh_record () in
  let is_page (path, (_ : string)) = String.equal path "site/index.html" in
  let page, rest = List.partition is_page site in
  List.iter
    (fun (id, files) ->
       start record id files;
       finish record id passed)
    [ "run-page", page; "run-rest", rest; "run-page-again", page ];
  let runs = runs record [ "run-page"; "run-rest"; "run-page-again" ] in
  let but_not files =
    "same, but not "
    ^ String.concat "," (List.map (fun (path, (_ : string)) -> "artifact:" ^ path) files)
  in
  let compared files = comparisons ~base_path ~files:(captured ~base_path files) runs in
  check (list (pair string string)) "every file is as its check saw it"
    [ "check:run-page", but_not rest
    ; "check:run-rest", but_not page
    ; "check:run-page-again", but_not rest
    ]
    (compared site);
  check (list (pair string string)) "a changed file is told of the runs that saw it"
    [ "check:run-page", "differs"
    ; "check:run-rest", but_not page
    ; "check:run-page-again", "differs"
    ]
    (compared
       (List.map
          (fun (path, content) -> path, if is_page (path, content) then content ^ "!" else content)
          site))
;;

(* The same paths, and the submission has no bytes for one of them: masc names
   the file and does not guess. *)
let test_a_file_without_bytes_leaves_the_answer_open () =
  with_eio_env
  @@ fun _ ->
  let base_path = temp_dir () in
  let record = fresh_record () in
  let file path = [ path, List.assoc path site ] in
  List.iter
    (fun (id, files) ->
       start record id files;
       finish record id passed)
    [ "run-text", file "site/long.txt"; "run-html", file "site/index.html" ];
  let only id files = comparisons ~base_path:(temp_dir ()) ~files (runs record [ id ]) in
  check (list (pair string string)) "the stored text is gone"
    [ ( "check:run-text"
      , "unknown: artifact:site/long.txt: the stored text is no longer in the blob store" )
    ]
    (only "run-text" (captured ~base_path (file "site/long.txt")));
  check (list (pair string string)) "the producer's file was not there at submission"
    [ ( "check:run-html"
      , Printf.sprintf "unknown: artifact:site/index.html: %s"
          (Store.evidence_read_failure_code Evidence_missing) )
    ]
    (only "run-html"
       [ Evidence_artifact_unreadable
           { reference = "artifact:site/index.html"; reason = Evidence_missing }
       ]);
  check (list (pair string string)) "the file without bytes is one the run did not see"
    [ "check:run-html", "same, but not artifact:site/long.txt" ]
    (only "run-html" (captured ~base_path (file "site/index.html" @ file "site/long.txt")));
  (* No check packs this much, so no run saw it, and its bytes are not
     asked for: this one is stored nowhere. *)
  let too_large =
    match
      Tool_output.make_artifact_ref ~sha256:(String.make 64 'd')
        ~bytes:(Deliverable.max_bytes + 1) ~preview:"" ~mime:"text/plain"
    with
    | Ok blob -> blob
    | Error error -> fail (Tool_output.make_error_to_string error)
  in
  check (list (pair string string)) "more than a check packs"
    [ "check:run-html", "differs" ]
    (only "run-html"
       [ Evidence_artifact_body { reference = "artifact:site/index.html"; blob = too_large } ])
;;

(* What the run said is copied as it is: another Keeper's run, for another
   Task, with no verdict, is evidence that says so. Where its folder was and
   whom its end woke are not in the copy. *)
let test_the_copy_says_what_the_run_said () =
  with_eio_env
  @@ fun _ ->
  let record = fresh_record () in
  let files = [ "site/index.html", "<h1>hi</h1>" ] in
  let outcome : Record.outcome =
    Not_judged { reason = "the output's last line is empty"; status = Unix.WEXITED 1 }
  in
  start ~keeper:"keeper-b" ~task:"task-9" record "run-1" files;
  finish record "run-1" outcome;
  match Evidence.evidence ~base_path:(temp_dir ()) ~files:[] (runs record [ "run-1" ]) with
  | [ Evidence_check { reference = "check:run-1"; run; files = Differs_from_checked } ] ->
    check string "its members"
      (Yojson.Safe.to_string
         (`Assoc
            [ "run_id", `String "run-1"
            ; "check", `String "page"
            ; ( "definition_sha256"
              , `String (Agent_core_sha256.(digest_string "definition" |> to_hex)) )
            ; "group", `String "pages"
            ; "keeper", `String "keeper-b"
            ; "task", `String "task-9"
            ; "artifacts", `List [ `String "site/index.html" ]
            ; "deliverable_sha256", `String (Agent_core_sha256.to_hex (address files))
            ; "timeout_sec", `Int 10
            ; "started_at", `Float 1.
            ; "ended_at", `Float 2.
            ; "outcome", Record.outcome_to_yojson outcome
            ]))
      (Yojson.Safe.to_string (`Assoc run))
  | items -> failf "%d items, or not the run as it ended" (List.length items)
;;

let ended_text record run_ids =
  match Evidence.ended_runs record ~run_ids with
  | Ok runs -> Printf.sprintf "%d runs" (List.length runs)
  | Error No_check_record -> "no record"
  | Error (Unknown_run id) -> "unknown " ^ id
  | Error (Run_not_ended id) -> "not ended " ^ id
  | Error (Record_unread id) -> "record unread " ^ id
;;

let test_only_an_ended_run_is_evidence () =
  with_eio_env
  @@ fun _ ->
  let record = fresh_record () in
  let files = [ "site/index.html", "<h1>hi</h1>" ] in
  start record "run-1" files;
  finish record "run-1" passed;
  start record "run-2" files;
  List.iter
    (fun (what, expected, record, run_ids) ->
       check string what expected (ended_text record run_ids))
    [ "an ended run", "1 runs", Some record, [ "run-1" ]
    ; "a run still going", "not ended run-2", Some record, [ "run-1"; "run-2" ]
    ; "a run no one started", "unknown run-3", Some record, [ "run-3"; "run-1" ]
    ; "a server with no record", "no record", None, [ "run-1" ]
    ; "no run named, no record needed", "0 runs", None, []
    ]
;;

(* The record reads a run with no end as interrupted. When a row did not read,
   that row may be the end, and the copy would keep the wrong one. *)
let test_a_run_whose_end_may_not_have_been_read_is_no_evidence () =
  with_eio_env
  @@ fun _ ->
  let path = Filename.concat (temp_dir ()) Record.storage_filename in
  let record = Record.replay path in
  let files = [ "site/index.html", "<h1>hi</h1>" ] in
  start record "run-read" files;
  finish record "run-read" passed;
  start record "run-cut" files;
  let before_the_end = read_file path in
  finish record "run-cut" passed;
  let whole = read_file path in
  let after_reading text =
    save path text;
    Record.replay path
  in
  let expect record expected =
    List.iter
      (fun (what, id, text) -> check string what text (ended_text (Some record) [ id ]))
      expected
  in
  let damaged = after_reading (before_the_end ^ "not a row\n") in
  check int "one row does not read" 1 (Record.unreadable_rows damaged);
  expect damaged
    [ "a run whose end was read", "run-read", "1 runs"
    ; "a run whose end may be that row", "run-cut", "record unread run-cut"
    ; "a run that may be that row", "run-gone", "record unread run-gone"
    ];
  start damaged "run-since" files;
  finish damaged "run-since" passed;
  expect damaged [ "a run of after the damage", "run-since", "1 runs" ];
  let torn = after_reading (String.sub whole 0 (String.length whole - 1)) in
  check bool "the last line was cut short" false (Record.replay_reached_end torn);
  expect torn [ "a run whose end may be that line", "run-cut", "record unread run-cut" ];
  let interrupted = after_reading before_the_end in
  match Evidence.evidence ~base_path:(temp_dir ()) ~files:[] (runs interrupted [ "run-cut" ]) with
  | [ Evidence_check { run; _ } ] ->
    check bool "every row was read: the server stopped before the end" true
      (List.assoc_opt "outcome" run = Some (Record.outcome_to_yojson Interrupted))
  | items -> failf "%d items for one run" (List.length items)
;;

let evidence_item files : Store.submitted_evidence_item =
  Evidence_check { reference = "check:run-1"; run = [ "run_id", `String "run-1" ]; files }
;;

let each_comparison : Store.checked_files list =
  [ Same_as_checked
  ; Partly_checked { unchecked = Store.Unchecked ("artifact:b.txt", [ "artifact:c.txt" ]) }
  ; Differs_from_checked
  ; Not_compared { reference = "artifact:a.txt"; reason = "missing" }
  ]
;;

let test_the_stored_form_reads_back () =
  List.iter
    (fun files ->
       let item = evidence_item files in
       let read =
         Store.submitted_evidence_item_to_yojson item
         |> Yojson.Safe.to_string |> Yojson.Safe.from_string
         |> Store.submitted_evidence_item_of_yojson
       in
       check bool (comparison_text files) true (read = Ok item))
    each_comparison;
  let same = `Assoc [ "state", `String "same_as_checked" ] in
  let run = `Assoc [ "run_id", `String "run-1" ] in
  List.iter
    (fun (what, reference, rest) ->
       check bool what true
         (Result.is_error
            (Store.submitted_evidence_item_of_yojson
               (`Assoc ((("kind", `String "check") :: [ "reference", `String reference ]) @ rest)))))
    [ "a reference that names no run", "check:", [ "run", run; "submitted_files", same ]
    ; "another kind of reference", "note:x", [ "run", run; "submitted_files", same ]
    ; "a run that is no object", "check:run-1", [ "run", `String "x"; "submitted_files", same ]
    ; "no comparison", "check:run-1", [ "run", run ]
    ; ( "an unknown comparison"
      , "check:run-1"
      , [ "run", run; "submitted_files", `Assoc [ "state", `String "probably" ] ] )
    ; ( "unchecked files that are not named"
      , "check:run-1"
      , [ ( "submitted_files"
          , `Assoc [ "state", `String "partly_checked"; "unchecked", `List [] ] )
        ; "run", run
        ] )
    ; ( "an unchecked file that is no reference"
      , "check:run-1"
      , [ ( "submitted_files"
          , `Assoc [ "state", `String "partly_checked"; "unchecked", `List [ `Int 1 ] ] )
        ; "run", run
        ] )
    ; ( "a file that is not named"
      , "check:run-1"
      , [ "run", run; "submitted_files", `Assoc [ "state", `String "not_compared" ] ] )
    ; ( "a field that is not its own"
      , "check:run-1"
      , [ "run", run; "submitted_files", same; "passed", `Bool true ] )
    ]
;;

(* The judge opens nothing to read a run: the record and the comparison travel
   with the request, each comparison in words of its own. *)
let test_the_judge_is_sent_the_run_and_the_comparison () =
  let open Yojson.Safe.Util in
  let request : Store.request_header =
    { id = "vrf-1"; task_id = "task-1"; worker = "keeper-a"; created_at = 1. }
  in
  let sent =
    Store.submitted_evidence_access_transport_to_yojson
      (Evidence_available { request; items = List.map evidence_item each_comparison })
    |> member "items" |> to_list
  in
  let notes = List.map (fun item -> item |> member "submitted_files_note" |> to_string) sent in
  check int "a note for each comparison" (List.length each_comparison)
    (List.length (List.sort_uniq String.compare notes));
  List.iter2
    (fun files item ->
       check bool (comparison_text files) true
         (member "run" item = `Assoc [ "run_id", `String "run-1" ]
          && member "submitted_files" item
             = (Store.submitted_evidence_item_to_yojson (evidence_item files)
                |> member "submitted_files")))
    each_comparison sent
;;

let () =
  run "verification_check_evidence"
    [ ( "comparison"
      , [ test_case "the files are compared with the ones the run saw" `Quick
            test_the_files_are_compared_with_the_ones_the_run_saw
        ; test_case "each run is compared with the files it saw" `Quick
            test_each_run_is_compared_with_the_files_it_saw
        ; test_case "a file without bytes leaves the answer open" `Quick
            test_a_file_without_bytes_leaves_the_answer_open
        ] )
    ; ( "capture"
      , [ test_case "the copy says what the run said" `Quick test_the_copy_says_what_the_run_said
        ; test_case "only an ended run is evidence" `Quick test_only_an_ended_run_is_evidence
        ; test_case "a run whose end may not have been read is no evidence" `Quick
            test_a_run_whose_end_may_not_have_been_read_is_no_evidence
        ] )
    ; ( "stored form"
      , [ test_case "it reads back, and nothing else does" `Quick test_the_stored_form_reads_back
        ; test_case "the judge is sent the run and the comparison" `Quick
            test_the_judge_is_sent_the_run_and_the_comparison
        ] )
    ]
;;
