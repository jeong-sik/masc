(* Group check runs with their record: the verdict a command prints, the
   record's rows, and the service that runs checks in the background on the
   stub box of {!Check_box_fixture}. *)

open Alcotest
open Masc
open Check_box_fixture
module Verdict = Keeper_check_verdict
module Record = Keeper_check_run_record
module Service = Keeper_check_run_service

let steps = [ "schema"; "render"; "text-overlap" ]

let verdict_text = function
  | Ok Verdict.Passed -> "passed"
  | Ok (Verdict.Failed failed) -> "failed " ^ String.concat "," failed
  | Ok (Verdict.Stopped reason) -> "stopped " ^ reason
  | Error (_ : string) -> "not a verdict"
;;

let test_the_last_line_is_the_verdict () =
  let read stdout = verdict_text (Verdict.of_output ~steps stdout) in
  check string "passed" "passed" (read "{\"result\":\"passed\"}\n");
  check string "only the last line counts" "passed"
    (read "log line\n{\"result\":\"failed\",\"steps\":[\"render\"]} is not last\n{\"result\":\"passed\"}");
  check string "failed steps keep their order" "failed text-overlap,render"
    (read "{\"result\":\"failed\",\"steps\":[\"text-overlap\",\"render\"]}\n");
  check string "stopped with a reason" "stopped key in page"
    (read "{\"result\":\"stopped\",\"reason\":\"key in page\"}");
  List.iter
    (fun (why, stdout) -> check string why "not a verdict" (read stdout))
    [ "no output", ""
    ; "a blank last line", "{\"result\":\"passed\"}\n\n"
    ; "not JSON", "all good\n"
    ; "not an object", "[\"passed\"]\n"
    ; "an unknown result", "{\"result\":\"skipped\"}\n"
    ; "no failed step", "{\"result\":\"failed\",\"steps\":[]}\n"
    ; "a step named twice", "{\"result\":\"failed\",\"steps\":[\"render\",\"render\"]}\n"
    ; "a step the check does not have", "{\"result\":\"failed\",\"steps\":[\"spelling\"]}\n"
    ; "stopped without a reason", "{\"result\":\"stopped\"}\n"
    ; "a blank reason", "{\"result\":\"stopped\",\"reason\":\"  \"}\n"
    ; "a field the result does not take", "{\"result\":\"passed\",\"steps\":[\"render\"]}\n"
    ; "a field given twice", "{\"result\":\"passed\",\"result\":\"passed\"}\n"
    ]
;;

let definition ?(name = "page") ?(runner = Some "web-checker") ?harness_sha256
      ?(timeout_sec = Some 10) ?(steps = steps) argv
  =
  let harness_sha256 =
    match harness_sha256 with
    | Some value -> value
    | None -> Some (String.make 64 'a')
  in
  match Keeper_group_check.make ~name ~runner ~harness_sha256 ~timeout_sec ~argv ~steps with
  | Ok definition -> definition
  | Error error -> fail error
;;

let runnable_of definition =
  match Service.runnable definition with
  | Ok runnable -> runnable
  | Error unset -> fail (Service.unset_to_string unset)
;;

let test_a_definition_runs_only_with_its_three_operator_fields () =
  let unset definition =
    match Service.runnable definition with
    | Ok (_ : Service.runnable) -> "runnable"
    | Error unset -> Service.unset_to_string unset
  in
  check string "no runner" (Service.unset_to_string Runner_unset)
    (unset (definition ~runner:None [ "true" ]));
  check string "no harness" (Service.unset_to_string Harness_unset)
    (unset (definition ~harness_sha256:None [ "true" ]));
  check string "no time limit" (Service.unset_to_string Timeout_unset)
    (unset (definition ~timeout_sec:None [ "true" ]));
  let digest definition = (runnable_of definition).definition_sha256 in
  check string "the name is not part of the digest"
    (digest (definition ~name:"page" [ "sh"; "check.sh" ]))
    (digest (definition ~name:"page-again" [ "sh"; "check.sh" ]));
  check bool "the command is" false
    (String.equal
       (digest (definition [ "sh"; "check.sh" ]))
       (digest (definition [ "sh"; "check-v2.sh" ])))
;;

let registration ?(keeper = "keeper-a") () : Record.registration =
  { keeper
  ; group = "pages"
  ; check = "page"
  ; definition_sha256 = String.make 64 'b'
  ; runner = "web-checker"
  ; timeout_sec = 10
  ; task = "task-1"
  ; artifacts = [ "index.html" ]
  ; deliverable_sha256 = String.make 64 'c'
  }
;;

let run_id value =
  match Keeper_check_box_run.run_id_of_string value with
  | Ok id -> id
  | Error error -> fail error
;;

let ok_or_fail = function
  | Ok () -> ()
  | Error error -> fail error
;;

let outcome_text : Record.outcome -> string = function
  | Judged { verdict; status } ->
    Printf.sprintf "judged %s (%s)"
      (Yojson.Safe.to_string (Verdict.to_yojson verdict))
      (match status with
       | Unix.WEXITED code -> "exit " ^ string_of_int code
       | Unix.WSIGNALED signal -> "signal " ^ string_of_int signal
       | Unix.WSTOPPED signal -> "stopped " ^ string_of_int signal)
  | Not_judged { reason = _; status = _ } -> "not judged"
  | Timed_out -> "timed out"
  | Box_failed { step = _; reason } -> "box failed: " ^ reason
  | Command_unreached reason -> "unreached: " ^ reason
  | Cancelled By_keeper -> "cancelled by the keeper"
  | Cancelled By_operator -> "cancelled by the operator"
  | Interrupted -> "interrupted"
  | Run_raised reason -> "raised: " ^ reason
;;

let cleanup_text : Record.cleanup -> string = function
  | Removed -> "removed"
  | Nothing_made -> "nothing made"
  | Left reason -> "left: " ^ reason
  | Awaiting_sweep -> "awaiting sweep"
;;

let status_text : Record.status -> string = function
  | Running -> "running"
  | Ended { ended_at = _; outcome; cleanup } ->
    outcome_text outcome ^ "; " ^ cleanup_text cleanup
;;

let run_status record id =
  match Record.find record ~run_id:id with
  | Some run -> status_text run.status
  | None -> "absent"
;;

(* Every outcome is written and read back as it was, and a run the server
   left running is read back as interrupted, its folder awaiting the sweep. *)
let test_the_record_reads_back_what_it_wrote () =
  let base_path = temp_dir () in
  let path = Filename.concat base_path Record.storage_filename in
  let record = Record.replay path in
  let outcomes : (string * Record.outcome * Record.cleanup) list =
    [ ( "run-passed"
      , Judged { verdict = Passed; status = Unix.WEXITED 0 }
      , Removed )
    ; ( "run-failed"
      , Judged { verdict = Failed [ "render" ]; status = Unix.WEXITED 1 }
      , Removed )
    ; ( "run-stopped"
      , Judged { verdict = Stopped "key in page"; status = Unix.WSIGNALED 9 }
      , Left "box gone" )
    ; "run-not-judged", Not_judged { reason = "not JSON"; status = Unix.WEXITED 0 }, Removed
    ; "run-timed-out", Timed_out, Removed
    ; "run-box-failed", Box_failed { step = Upload_harness; reason = "disk full" }, Removed
    ; "run-unreached", Command_unreached "lane down", Nothing_made
    ; "run-by-keeper", Cancelled By_keeper, Removed
    ; "run-by-operator", Cancelled By_operator, Removed
    ; "run-raised", Run_raised "Failure", Removed
    ]
  in
  List.iter
    (fun (id, outcome, cleanup) ->
       ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at:1. (registration ()));
       ok_or_fail
         (Record.complete record ~run_id:id (fun previous ->
            check bool "a running run has no completion" true (Option.is_none previous);
            { ended_at = 2.; outcome; cleanup })))
    outcomes;
  ok_or_fail
    (Record.register record ~run_id:(run_id "run-left-running") ~started_at:3.
       (registration ()));
  let expected = List.map (fun (id, _, _) -> id, run_status record id) outcomes in
  let again = Record.replay path in
  List.iter
    (fun (id, status) -> check string ("read back: " ^ id) status (run_status again id))
    expected;
  check string "a run left running"
    "interrupted; awaiting sweep" (run_status again "run-left-running");
  (match Record.find again ~run_id:"run-passed" with
   | Some run ->
     check (list string) "the submitted paths" [ "index.html" ] run.registration.artifacts
   | None -> fail "run-passed is gone")
;;

let blob_store ~base_path harness =
  let blobs = Tool_blob_store.create ~base_path in
  let stored = Tool_blob_store.put_durable blobs ~bytes:harness ~mime:"application/x-tar" in
  blobs, stored.sha256
;;

let service_fixture () =
  let base_path, box_root, ssh_bin = fixture () in
  let blobs, harness_sha256 = blob_store ~base_path "HARNESS-BYTES" in
  let record =
    Record.replay
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename)
  in
  let service = Service.create ~ssh_bin ~base_path ~record ~blobs () in
  base_path, box_root, harness_sha256, service
;;

let request ?(keeper = "keeper-a") ~harness_sha256 argv : Service.request =
  { keeper
  ; group = "pages"
  ; definition = definition ~harness_sha256:(Some harness_sha256) argv
  ; task = "task-1"
  ; artifacts = [ "site/index.html"; "site/a.css"; "site/index.html" ]
  ; deliverable = "DELIVERABLE-BYTES"
  }
;;

let start service ~sw request =
  match Service.start service ~sw request with
  | Ok id -> Keeper_check_box_run.run_id_to_string id
  | Error refusal -> fail (Service.start_refusal_to_string refusal)
;;

let until_ended env service id =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
    let rec poll () =
      match Record.find (Service.record service) ~run_id:id with
      | Some { status = Ended _; _ } -> run_status (Service.record service) id
      | Some { status = Running; _ } | None ->
        Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
        poll ()
    in
    poll ())
;;

let test_a_run_records_its_verdict () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let _, box_root, harness_sha256, service = service_fixture () in
  let passed_request =
    request ~harness_sha256
      [ "sh"; "-c"; "cat harness.tar deliverable.tar; echo; echo '{\"result\":\"passed\"}'" ]
  in
  let passed = start service ~sw passed_request in
  check string "the command's verdict" "judged {\"result\":\"passed\"} (exit 0); removed"
    (until_ended env service passed);
  check bool "the run's folder is removed" false
    (Sys.file_exists (run_folder ~box_root passed));
  (match Record.find (Service.record service) ~run_id:passed with
   | Some run ->
     check (list string) "the submitted paths, sorted, each once"
       [ "site/a.css"; "site/index.html" ] run.registration.artifacts;
     check string "the deliverable's address"
       (Agent_core_sha256.(digest_string "DELIVERABLE-BYTES" |> to_hex))
       run.registration.deliverable_sha256;
     check string "the definition's digest"
       (runnable_of passed_request.definition).definition_sha256
       run.registration.definition_sha256
   | None -> fail "the run is not in the record");
  let failed =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; "echo '{\"result\":\"failed\",\"steps\":[\"spelling\"]}'; exit 1" ])
  in
  check string "a step the check does not have is not a verdict"
    "not judged; removed" (until_ended env service failed)
;;

(* Only the Keeper that called a run may cancel it; the cancelled run still
   removes its folder, and its completion says who cut it. *)
let test_the_caller_cancels_its_run () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, box_root, harness_sha256, service = service_fixture () in
  let started = Filename.concat base_path "command-started" in
  let id =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ])
  in
  let rec until_started () =
    if not (Sys.file_exists started)
    then (
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
      until_started ())
  in
  until_started ();
  let cancel request =
    match Service.cancel service ~run_id:id request with
    | Stop_requested -> "stop requested"
    | Already_ended -> "already ended"
    | Not_callers_run -> "not the caller's run"
    | Unknown_run -> "unknown run"
  in
  check string "another Keeper" "not the caller's run" (cancel (Keeper_cancel "keeper-b"));
  check string "the caller" "stop requested" (cancel (Keeper_cancel "keeper-a"));
  check string "the record" "cancelled by the keeper; removed" (until_ended env service id);
  check bool "the run's folder is removed" false (Sys.file_exists (run_folder ~box_root id));
  check string "a second cancel" "already ended" (cancel Operator_cancel);
  check string "a run no one started" "unknown run"
    (match Service.cancel service ~run_id:"no-such-run" Operator_cancel with
     | Unknown_run -> "unknown run"
     | Stop_requested | Already_ended | Not_callers_run -> "found")
;;

let test_a_refused_start_writes_nothing () =
  with_eio_env
  @@ fun _ ->
  Eio.Switch.run
  @@ fun sw ->
  let _, _, harness_sha256, service = service_fixture () in
  let refused (request : Service.request) =
    match Service.start service ~sw request with
    | Ok (_ : Keeper_check_box_run.run_id) -> "started"
    | Error (Definition_unset unset) -> Service.unset_to_string unset
    | Error (Harness_missing (_ : string)) -> "harness missing"
    | Error (Harness_unreadable detail) -> "harness unreadable: " ^ detail
    | Error (Box_refused refusal) -> Keeper_check_box_run.refusal_to_string refusal
    | Error (Record_unwritten detail) -> "record unwritten: " ^ detail
  in
  let base = request ~harness_sha256 [ "true" ] in
  check string "no runner" (Service.unset_to_string Runner_unset)
    (refused { base with definition = definition ~runner:None [ "true" ] });
  check string "a harness the blob store does not hold" "harness missing"
    (refused
       { base with
         definition = definition ~harness_sha256:(Some (String.make 64 'd')) [ "true" ]
       });
  check string "a box open to Keepers"
    (Keeper_check_box_run.refusal_to_string
       (Box_refused (Keeper_sandbox_ssh.Runner_open_to_keepers "open-box")))
    (refused
       { base with
         definition =
           definition ~runner:(Some "open-box") ~harness_sha256:(Some harness_sha256)
             [ "true" ]
       });
  check int "no row was written" 0 (List.length (Record.runs (Service.record service)))
;;

(* The server stopped while a run ran: the next server reads it back as
   interrupted, and the sweep removes the folder it left on the box. *)
let test_the_sweep_removes_an_interrupted_runs_folder () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path =
    Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename
  in
  let id = "run-cut-by-restart" in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. (registration ()));
  let checks = Filename.concat box_root Keeper_check_box_run.checks_dir in
  Unix.mkdir checks 0o700;
  Unix.mkdir (run_folder ~box_root id) 0o700;
  save (Filename.concat (run_folder ~box_root id) "harness.tar") "left behind";
  let service =
    Service.create ~ssh_bin ~base_path ~record:(Record.replay path)
      ~blobs:(Tool_blob_store.create ~base_path) ()
  in
  check string "read back after the restart" "interrupted; awaiting sweep"
    (run_status (Service.record service) id);
  Service.sweep service;
  check bool "the folder is removed" false (Sys.file_exists (run_folder ~box_root id));
  check string "the record" "interrupted; removed" (run_status (Service.record service) id);
  check string "the next restart reads the removal back" "interrupted; removed"
    (run_status (Record.replay path) id)
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--box-stub"
  then box_stub_main ()
  else
    run "keeper_check_run"
      [ ( "verdict"
        , [ test_case "the last line is the verdict" `Quick
              test_the_last_line_is_the_verdict
          ; test_case "a definition runs only with its three operator fields" `Quick
              test_a_definition_runs_only_with_its_three_operator_fields
          ] )
      ; ( "record"
        , [ test_case "the record reads back what it wrote" `Quick
              test_the_record_reads_back_what_it_wrote
          ] )
      ; ( "service"
        , [ test_case "a run records its verdict" `Quick test_a_run_records_its_verdict
          ; test_case "the caller cancels its run" `Quick test_the_caller_cancels_its_run
          ; test_case "a refused start writes nothing" `Quick
              test_a_refused_start_writes_nothing
          ; test_case "the sweep removes an interrupted run's folder" `Quick
              test_the_sweep_removes_an_interrupted_runs_folder
          ] )
      ]
;;
