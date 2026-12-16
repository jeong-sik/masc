(* Group check runs with their record: the verdict a command prints, the
   record's rows, and the service that runs checks in the background on the
   stub box of {!Check_box_fixture}. *)

open Alcotest
open Masc
open Check_box_fixture
module Verdict = Keeper_check_verdict
module Record = Keeper_check_run_record
module Service = Keeper_check_run_service
module Wake = Keeper_check_run_wake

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

let channel =
  match Keeper_continuation_channel.dashboard ~thread_id:"thread-1" with
  | Ok channel -> channel
  | Error error -> fail error
;;

let registration ?(keeper = "keeper-a") () : Record.registration =
  { keeper
  ; group = "pages"
  ; check = "page"
  ; definition_sha256 = String.make 64 'b'
  ; runner = "web-checker"
  ; place =
      { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/masc/run" }
  ; timeout_sec = 10
  ; task = "task-1"
  ; artifacts = [ "index.html" ]
  ; deliverable_sha256 = String.make 64 'c'
  ; channel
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
  | Ended { ended_at = _; outcome; cleanup; notice = _ } ->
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
            { ended_at = 2.; outcome; cleanup; notice = Owed })))
    outcomes;
  ok_or_fail
    (Record.register record ~run_id:(run_id "run-left-running") ~started_at:3.
       (registration ()));
  let again = Record.replay path in
  List.iter
    (fun (id, outcome, cleanup) ->
       let expected : Record.run =
         { run_id = id
         ; started_at = 1.
         ; registration = registration ()
         ; status = Ended { ended_at = 2.; outcome; cleanup; notice = Owed }
         }
       in
       check bool ("read back: " ^ id) true (Record.find again ~run_id:id = Some expected))
    outcomes;
  check string "a run left running"
    "interrupted; awaiting sweep" (run_status again "run-left-running");
  check int "every row reads" 0 (Record.unreadable_rows again)
;;

(* Each way a run ends reads as one sentence that names the check, the Task
   and the run. *)
let test_each_ending_is_one_sentence () =
  let run : Record.run =
    { run_id = "run-1"; started_at = 1.; registration = registration (); status = Running }
  in
  let exit_0 = Unix.WEXITED 0 in
  List.iter
    (fun ((outcome : Record.outcome), ending) ->
       check string ending
         ("Check page of group pages on task-1 (run run-1) " ^ ending ^ ".")
         (Wake.sentence run { ended_at = 2.; outcome; cleanup = Removed; notice = Owed }))
    [ Judged { verdict = Passed; status = exit_0 }, "passed"
    ; ( Judged { verdict = Failed [ "render"; "schema" ]; status = Unix.WEXITED 1 }
      , "failed at render, schema" )
    ; ( Judged { verdict = Stopped "key in page"; status = exit_0 }
      , "stopped, for a reason that fixing the work will not mend: key in page" )
    ; ( Not_judged { reason = "the last line is not JSON:\n\xff"; status = exit_0 }
      , "ended without a verdict: the last line is not JSON: \u{FFFD}" )
    ; Timed_out, "ended without a verdict: it ran past its limit of 10 seconds"
    ; ( Box_failed { step = Upload_harness; reason = "disk full" }
      , "ended without a verdict: its box failed while sending the harness: disk full" )
    ; ( Command_unreached "lane down"
      , "ended without a verdict: the command's result did not come back from the box: lane down" )
    ; Cancelled By_keeper, "was cancelled by the Keeper that started it"
    ; Cancelled By_operator, "was cancelled by the operator"
    ; ( Interrupted
      , "ended without a verdict: it was cut off or its result was lost, and it can be started again" )
    ; Run_raised "Failure", "ended without a verdict: masc failed while running it: Failure"
    ]
;;

let pending ~base_path keeper =
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name:keeper with
  | Ok selections ->
    List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source) selections
  | Error detail -> fail detail
;;

(* What waits in the Keeper's queue, as the queue writes it. *)
let check_queued what ~base_path keeper expected =
  check (list string) what
    (List.map
       (fun (run_id, sentence) ->
          Yojson.Safe.to_string
            (`Assoc
               [ "kind", `String "check_run_finished"
               ; "run_id", `String run_id
               ; "sentence", `String sentence
               ; "channel", Keeper_continuation_channel.to_yojson channel
               ]))
       expected)
    (List.map
       (fun stimulus ->
          Keeper_event_queue.stimulus_to_yojson stimulus
          |> Yojson.Safe.Util.member "payload"
          |> Yojson.Safe.to_string)
       (pending ~base_path keeper))
;;

let notice_text record id =
  match Record.find record ~run_id:id with
  | Some { status = Ended { notice = Owed; _ }; _ } -> "owed"
  | Some { status = Ended { notice = Queued; _ }; _ } -> "queued"
  | Some { status = Running; _ } -> "running"
  | None -> "absent"
;;

let record_path ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename
;;

let put_harness ~base_path harness =
  match
    Keeper_check_harness_store.put
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
      harness
  with
  | Ok sha256 -> sha256
  | Error error -> fail (Keeper_check_harness_store.put_error_to_string error)
;;

let service_fixture ?(on_change = ignore) () =
  let base_path, box_root, ssh_bin = fixture () in
  let harness_sha256 = put_harness ~base_path "HARNESS-BYTES" in
  let record = Record.replay (record_path ~base_path) in
  let service = Service.create ~ssh_bin ~base_path ~record ~on_change () in
  base_path, box_root, harness_sha256, service
;;

let request ?(keeper = "keeper-a") ~harness_sha256 argv : Service.request =
  { keeper
  ; group = "pages"
  ; definition = definition ~harness_sha256:(Some harness_sha256) argv
  ; task = "task-1"
  ; artifacts = [ "site/index.html"; "site/a.css"; "site/index.html" ]
  ; deliverable = "DELIVERABLE-BYTES"
  ; channel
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

let until env condition =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
    while not (condition ()) do
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.05
    done)
;;

let until_file env path =
  until env (fun () -> Sys.file_exists path)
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
  until_file env started;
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

(* The operator stops a run whichever Keeper started it. *)
let test_the_operator_cancels_any_run () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, harness_sha256, service = service_fixture () in
  let started = Filename.concat base_path "command-started" in
  let id =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ])
  in
  until_file env started;
  check string "the operator" "stop requested"
    (match Service.cancel service ~run_id:id Operator_cancel with
     | Stop_requested -> "stop requested"
     | Already_ended -> "already ended"
     | Not_callers_run -> "not the caller's run"
     | Unknown_run -> "unknown run");
  check string "the record" "cancelled by the operator; removed" (until_ended env service id)
;;

(* An operator reads the runs of a group that are running and the last
   ended run of each check, newest first. Each start, first stop request and
   written end is announced once. *)
let test_an_operator_reads_a_groups_runs () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let changes = Atomic.make 0 in
  let base_path, _, harness_sha256, service =
    service_fixture ~on_change:(fun () -> Atomic.incr changes) ()
  in
  let ended ~group ~check started_at =
    let id = Keeper_check_box_run.(run_id_to_string (fresh_run_id ())) in
    let record = Service.record service in
    ok_or_fail
      (Record.register record ~run_id:(run_id id) ~started_at
         { (registration ()) with group; check });
    ok_or_fail
      (Record.complete record ~run_id:id (fun _ ->
         { ended_at = started_at +. 1.; outcome = Timed_out; cleanup = Removed; notice = Queued }));
    id
  in
  let (_ : string) = ended ~group:"pages" ~check:"page" 1. in
  let last_page = ended ~group:"pages" ~check:"page" 2. in
  let links = ended ~group:"pages" ~check:"links" 1.5 in
  let (_ : string) = ended ~group:"posts" ~check:"page" 3. in
  let ids ?(checks = [ "page"; "links" ]) () =
    List.map (fun (run : Record.run) -> run.run_id) (Service.group_runs service ~group:"pages" ~checks)
  in
  check (list string) "the last ended run of each check" [ last_page; links ] (ids ());
  check (list string) "a check the group no longer defines" [ last_page ] (ids ~checks:[ "page" ] ());
  let started = Filename.concat base_path "command-started" in
  let live =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ])
  in
  check int "a start is announced" 1 (Atomic.get changes);
  check (list string) "a running run comes first" [ live; last_page; links ] (ids ());
  check (list string) "a running run is listed whatever its check is called now" [ live ]
    (ids ~checks:[] ());
  until_file env started;
  let asked () =
    match Service.stop_requested service ~run_id:live with
    | None -> "no one"
    | Some By_keeper -> "the keeper"
    | Some By_operator -> "the operator"
  in
  check string "no stop asked yet" "no one" (asked ());
  check bool "the operator asks it to stop" true
    (match Service.cancel service ~run_id:live Operator_cancel with
     | Stop_requested -> true
     | Already_ended | Not_callers_run | Unknown_run -> false);
  check string "the stop is asked" "the operator" (asked ());
  check int "the stop request is announced" 2 (Atomic.get changes);
  check bool "a second stop request while it runs" true
    (match Service.cancel service ~run_id:live Operator_cancel with
     | Stop_requested -> true
     | Already_ended | Not_callers_run | Unknown_run -> false);
  check int "is not announced again" 2 (Atomic.get changes);
  check string "the record" "cancelled by the operator; removed" (until_ended env service live);
  check int "the written end is announced" 3 (Atomic.get changes);
  check string "an ended run holds no stop" "no one" (asked ());
  check (list string) "the ended run is now its check's last" [ live; links ] (ids ());
  check bool "a cancel of an ended run" true
    (match Service.cancel service ~run_id:live Operator_cancel with
     | Already_ended -> true
     | Stop_requested | Not_callers_run | Unknown_run -> false);
  check int "is not announced" 3 (Atomic.get changes)
;;

(* The Keeper that called the run reads its end once: neither the next pulse
   nor the next server puts a second row in the queue. *)
let test_a_runs_end_wakes_its_keeper_once () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, harness_sha256, service = service_fixture () in
  let id =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; "echo '{\"result\":\"failed\",\"steps\":[\"render\"]}'; exit 1" ])
  in
  until env (fun () -> String.equal (notice_text (Service.record service) id) "queued");
  let told =
    [ id, Printf.sprintf "Check page of group pages on task-1 (run %s) failed at render." id ]
  in
  check_queued "the caller's queue" ~base_path "keeper-a" told;
  let written = read_file (record_path ~base_path) in
  Service.settle_owed service;
  Service.settle_owed
    (Service.create ~base_path ~record:(Record.replay (record_path ~base_path))
       ~on_change:ignore ());
  check_queued "after a pulse and a restart" ~base_path "keeper-a" told;
  check string "no row is added to the record" written (read_file (record_path ~base_path));
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String "keeper-a"; "trace_id", `String "trace-keeper-a" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  match pending ~base_path "keeper-a" with
  | [ stimulus ] ->
    (match Keeper_world_observation.pending_board_event_of_stimulus ~base_path ~meta stimulus with
     | Ok (Some event) ->
       check bool "the turn reads the sentence as work that wakes it" true
         (event.event_kind
          = Keeper_world_observation.Work_event
              { sentence = snd (List.hd told)
              ; outcome = None
              ; wake = Keeper_stimulus_wake_policy.Now
              })
     | Ok None -> fail "the row shows the turn nothing"
     | Error _ -> fail "the row was read as a Board post")
  | [] | _ :: _ :: _ -> fail "expected one row"
;;

(* The record cannot be written when the run ends. Its completion waits in the
   server, and the Keeper hears of the end once it is written. *)
let test_an_unwritten_completion_is_written_again () =
  with_eio_env
  @@ fun env ->
  let changes = Atomic.make 0 in
  let base_path, _, harness_sha256, service =
    service_fixture ~on_change:(fun () -> Atomic.incr changes) ()
  in
  let started = Filename.concat base_path "command-started" in
  let release = Filename.concat base_path "command-may-end" in
  let path = record_path ~base_path in
  let aside = path ^ ".aside" in
  (* The switch ends with the run, which could not write its completion. *)
  let id =
    Eio.Switch.run
    @@ fun sw ->
    let id =
      start service ~sw
        (request ~harness_sha256
           [ "sh"
           ; "-c"
           ; Printf.sprintf
               "touch %s; until [ -e %s ]; do sleep 0.05; done; echo '{\"result\":\"passed\"}'"
               (shell_quote started) (shell_quote release)
           ])
    in
    until_file env started;
    Sys.rename path aside;
    Unix.mkdir path 0o700;
    save release "";
    id
  in
  Service.settle_owed service;
  check string "the record still says it runs" "running"
    (run_status (Service.record service) id);
  check_queued "no one is told" ~base_path "keeper-a" [];
  let listed =
    List.map
      (fun (run : Record.run) ->
         ( run.run_id
         , match run.status with
           | Running -> "running"
           | Ended _ -> "ended" ))
      (Service.group_runs service ~group:"pages" ~checks:[ "page" ])
  in
  check (list (pair string string)) "the listing reads the end this server holds"
    [ id, "ended" ] listed;
  check int "the start and the first failed write are announced, not the retry" 2
    (Atomic.get changes);
  Unix.rmdir path;
  Sys.rename aside path;
  Service.settle_owed service;
  check int "the written end is announced" 3 (Atomic.get changes);
  let expected = "judged {\"result\":\"passed\"} (exit 0); removed" in
  check string "the record" expected (run_status (Service.record service) id);
  check string "the next server reads it" expected (run_status (Record.replay path) id);
  check_queued "the caller is told" ~base_path "keeper-a"
    [ id, Printf.sprintf "Check page of group pages on task-1 (run %s) passed." id ]
;;

(* A run has one row in its Keeper's queue however often it is delivered,
   also once a turn has taken that row. [started_at] places the run: the turn
   is filed under the clock's day when it is taken, and a run that starts two
   days later stands for a clock that was set back between the two. *)
let has_one_row ~started_at () =
  with_eio_env
  @@ fun _ ->
  let base_path, _, _ = fixture () in
  let started_at = started_at (Unix.gettimeofday ()) in
  let run : Record.run =
    { run_id = "run-once"; started_at; registration = registration (); status = Running }
  in
  let completion : Record.completion =
    { ended_at = started_at +. 60.; outcome = Timed_out; cleanup = Removed; notice = Owed }
  in
  let deliver what =
    match Wake.deliver ~base_path run completion with
    | Queued -> ()
    | Held_by_shutdown _ -> fail (what ^ ": held by a shutdown")
    | Not_queued detail -> fail (what ^ ": " ^ detail)
  in
  let rows () = List.length (pending ~base_path "keeper-a") in
  deliver "first";
  deliver "second";
  check int "two deliveries, one row" 1 (rows ());
  let selection =
    match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name:"keeper-a" with
    | Ok [ selection ] -> selection
    | Ok _ -> fail "expected one row"
    | Error detail -> fail detail
  in
  let receipt =
    match
      Keeper_event_queue_persistence.terminalize_pending_turn_completed_result ~base_path
        ~keeper_name:"keeper-a" ~applied_at:(Unix.gettimeofday ()) ~selection ()
    with
    | Ok
        (Turn_terminal_committed
           (Transition_applied receipt | Transition_already_applied receipt)) -> receipt
    | Ok (Turn_terminal_committed (Transition_committed_followup_failed { detail; _ })) ->
      fail detail
    | Ok Turn_selection_withdrawn -> fail "the row was withdrawn"
    | Error detail -> fail detail
  in
  ok_or_fail
    (Keeper_reaction_ledger.project_event_queue_transition_outbox_result ~base_path
       ~keeper_name:"keeper-a" ~expected_transition_id:receipt.transition_id);
  check int "a turn took it" 0 (rows ());
  deliver "after the turn";
  check int "not put back" 0 (rows ())
;;

let test_a_run_has_one_row = has_one_row ~started_at:(fun now -> now -. 60.)

let seconds_per_day = 86_400.

let test_a_turn_filed_before_the_start_still_counts =
  has_one_row ~started_at:(fun now -> now +. (2. *. seconds_per_day))

(* A shutdown that holds the Keeper's intake leaves the notice owed. *)
let test_a_notice_waits_for_a_shutdown () =
  with_eio_env
  @@ fun _ ->
  let base_path, _, ssh_bin = fixture () in
  let path = record_path ~base_path in
  let id = "run-ended" in
  let record = Record.replay path in
  ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at:1. (registration ()));
  ok_or_fail
    (Record.complete record ~run_id:id (fun _ ->
       { ended_at = 2.; outcome = Timed_out; cleanup = Removed; notice = Owed }));
  let service =
    Service.create ~ssh_bin ~base_path ~record ~on_change:ignore ()
  in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown ~base_path ~keeper_name:"keeper-a"
       ~operation_id
   with
   | Reserved _ -> ()
   | Already_reserved _ -> fail "a fresh Keeper is already shutdown-fenced");
  Service.settle_owed service;
  check string "owed while the shutdown holds" "owed" (notice_text record id);
  (match
     Keeper_shutdown_intake_fence.rollback_shutdown ~base_path ~keeper_name:"keeper-a"
       ~operation_id
   with
   | Rolled_back -> ()
   | Not_reserved | Reserved_by_other _ -> fail "the reservation did not roll back");
  check_queued "nothing was queued" ~base_path "keeper-a" [];
  Service.settle_owed service;
  check string "told after it" "queued" (notice_text record id);
  check_queued "the caller's queue" ~base_path "keeper-a"
    [ ( id
      , "Check page of group pages on task-1 (run run-ended) ended without a verdict: it ran past its limit of 10 seconds."
      )
    ]
;;

let test_a_refused_start_writes_nothing () =
  with_eio_env
  @@ fun _ ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, harness_sha256, service = service_fixture () in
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
  check string "a harness the config folder does not hold" "harness missing"
    (refused
       { base with
         definition = definition ~harness_sha256:(Some (String.make 64 'd')) [ "true" ]
       });
  let altered = String.make 64 'e' in
  save
    (Keeper_check_harness_store.path
       ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
       ~sha256:altered)
    "OTHER-BYTES";
  check bool "a harness whose bytes are not the ones its name says" true
    (String.starts_with ~prefix:"harness unreadable: the bundle's bytes hash to"
       (refused { base with definition = definition ~harness_sha256:(Some altered) [ "true" ] }));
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

(* A run the previous server left running, with the folder it made on the box:
   the record's file, the run's id and its registration. *)
let interrupted_run ~base_path ~box_root ~ssh_bin =
  let path = record_path ~base_path in
  let id = "run-cut-by-restart" in
  let place =
    match
      Keeper_check_box_run.admit ~ssh_bin ~base_path ~runner:"web-checker" ~run_id:(run_id id)
        ~timeout_sec:10 ()
    with
    | Ok box -> Keeper_check_box_run.place box
    | Error refusal -> fail (Keeper_check_box_run.refusal_to_string refusal)
  in
  let registration = { (registration ()) with place } in
  Unix.mkdir (Filename.concat box_root Keeper_check_box_run.checks_dir) 0o700;
  Unix.mkdir (run_folder ~box_root id) 0o700;
  save (Filename.concat (run_folder ~box_root id) "harness.tar") "left behind";
  path, id, registration
;;

let restarted ~base_path ~ssh_bin path =
  Service.create ~ssh_bin ~base_path ~record:(Record.replay path) ~on_change:ignore ()
;;

(* The server stopped while a run ran: the next server reads it back as
   interrupted, and the sweep removes the folder it left on the box. *)
let test_the_sweep_removes_an_interrupted_runs_folder () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. registration);
  let service = restarted ~base_path ~ssh_bin path in
  check string "read back after the restart" "interrupted; awaiting sweep"
    (run_status (Service.record service) id);
  Service.settle_owed service;
  check_queued "not told before the sweep" ~base_path "keeper-a" [];
  Service.sweep service;
  check_queued "told after it" ~base_path "keeper-a"
    [ ( id
      , "Check page of group pages on task-1 (run run-cut-by-restart) ended without a verdict: it was cut off or its result was lost, and it can be started again."
      )
    ];
  check bool "the folder is removed" false (Sys.file_exists (run_folder ~box_root id));
  check string "the record" "interrupted; removed" (run_status (Service.record service) id);
  check string "the next restart reads the removal back" "interrupted; removed"
    (run_status (Record.replay path) id)
;;

let test_overlapping_sweeps_settle_once () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. registration);
  let service = restarted ~base_path ~ssh_bin path in
  Eio.Fiber.both (fun () -> Service.sweep service) (fun () -> Service.sweep service);
  check int "one cleanup" 1 (List.length (requests base_path));
  check int "the registration, one completion and its notice" 3
    (String.split_on_char '\n' (read_file path) |> List.filter (fun s -> s <> "") |> List.length)
;;

(* A second restart during the sweep: the removal it cut is not written as a
   folder left for good, and the next server removes the folder. *)
let test_a_cancelled_sweep_leaves_the_run_to_the_next_server () =
  with_eio_env
  @@ fun env ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. registration);
  let reached = Filename.concat base_path "slow-box-reached" in
  let slow_ssh = Filename.concat base_path "ssh-slow" in
  save slow_ssh
    (Printf.sprintf "#!/bin/sh\ntouch %s\nexec sleep 30\n" (shell_quote reached));
  Unix.chmod slow_ssh 0o700;
  let cut =
    Eio.Fiber.first
      (fun () ->
         Service.sweep (restarted ~base_path ~ssh_bin:slow_ssh path);
         "the sweep ended")
      (fun () ->
         until_file env reached;
         "the server stopped")
  in
  check string "the sweep was cut" "the server stopped" cut;
  let next = restarted ~base_path ~ssh_bin path in
  check string "still awaiting" "interrupted; awaiting sweep"
    (run_status (Service.record next) id);
  Service.sweep next;
  check bool "the folder is removed" false (Sys.file_exists (run_folder ~box_root id));
  check string "the record" "interrupted; removed" (run_status (Service.record next) id)
;;

(* The operator gave the runner another account or root before the restart:
   the folder is not at the new place, so the sweep does not say it is gone. *)
let test_a_moved_box_is_not_swept () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  let moved = { registration with place = { registration.place with host = "old.example" } } in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. moved);
  let service = restarted ~base_path ~ssh_bin path in
  Service.sweep service;
  check (list string) "the box is not contacted" [] (requests base_path);
  check string "the record"
    "interrupted; left: check_run_box_moved: runner web-checker now names another account or root than when the run started"
    (run_status (Service.record service) id)
;;

(* The reader counts only newline-terminated rows. Even an otherwise valid
   final completion can be invisible when its last newline was lost. *)
let test_an_incomplete_replay_stops_the_sweep () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  let record = Record.replay path in
  ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at:1. registration);
  ok_or_fail
    (Record.complete record ~run_id:id (fun _ ->
       { ended_at = 2.
       ; outcome = Judged { verdict = Passed; status = Unix.WEXITED 0 }
       ; cleanup = Removed
       ; notice = Owed
       }));
  let written = read_file path in
  let prefix = String.sub written 0 (String.length written - 1) in
  save path prefix;
  let service = restarted ~base_path ~ssh_bin path in
  check int "no complete row failed to decode" 0
    (Record.unreadable_rows (Service.record service));
  Service.sweep service;
  check (list string) "the box is not contacted" [] (requests base_path);
  check string "the tail stays untouched" prefix (read_file path)
;;

(* A completion this build does not read may be a verdict. The sweep writes no
   later row over it. *)
let test_an_unreadable_completion_is_not_overwritten () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  let record = Record.replay path in
  ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at:1. registration);
  ok_or_fail
    (Record.complete record ~run_id:id (fun _ ->
       { ended_at = 2.
       ; outcome = Judged { verdict = Passed; status = Unix.WEXITED 0 }
       ; cleanup = Removed
       ; notice = Owed
       }));
  let with_a_later_field = function
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "completion", `Assoc completion ->
               "completion", `Assoc (("progress", `Int 1) :: completion)
             | field -> field)
           fields)
    | json -> json
  in
  let written =
    read_file path
    |> String.split_on_char '\n'
    |> List.map (fun line ->
      if String.equal line ""
      then ""
      else
        Yojson.Safe.(from_string line |> with_a_later_field |> to_string))
    |> String.concat "\n"
  in
  save path written;
  let service = restarted ~base_path ~ssh_bin path in
  check int "one row does not read" 1 (Record.unreadable_rows (Service.record service));
  Service.sweep service;
  Service.settle_owed service;
  check (list string) "the box is not contacted" [] (requests base_path);
  check_queued "no one is told" ~base_path "keeper-a" [];
  check string "the file is as it was" written (read_file path)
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
          ; test_case "each ending is one sentence" `Quick test_each_ending_is_one_sentence
          ] )
      ; ( "service"
        , [ test_case "a run records its verdict" `Quick test_a_run_records_its_verdict
          ; test_case "the caller cancels its run" `Quick test_the_caller_cancels_its_run
          ; test_case "the operator cancels any run" `Quick test_the_operator_cancels_any_run
          ; test_case "an operator reads a group's runs" `Quick
              test_an_operator_reads_a_groups_runs
          ; test_case "a run's end wakes its Keeper once" `Quick
              test_a_runs_end_wakes_its_keeper_once
          ; test_case "an unwritten completion is written again" `Quick
              test_an_unwritten_completion_is_written_again
          ; test_case "a run has one row" `Quick test_a_run_has_one_row
          ; test_case "a turn filed before the start still counts" `Quick
              test_a_turn_filed_before_the_start_still_counts
          ; test_case "a notice waits for a shutdown" `Quick
              test_a_notice_waits_for_a_shutdown
          ; test_case "a refused start writes nothing" `Quick
              test_a_refused_start_writes_nothing
          ; test_case "the sweep removes an interrupted run's folder" `Quick
              test_the_sweep_removes_an_interrupted_runs_folder
          ; test_case "overlapping sweeps settle once" `Quick
              test_overlapping_sweeps_settle_once
          ; test_case "a cancelled sweep leaves the run to the next server" `Quick
              test_a_cancelled_sweep_leaves_the_run_to_the_next_server
          ; test_case "a moved box is not swept" `Quick test_a_moved_box_is_not_swept
          ; test_case "an incomplete replay stops the sweep" `Quick
              test_an_incomplete_replay_stops_the_sweep
          ; test_case "an unreadable completion is not overwritten" `Quick
              test_an_unreadable_completion_is_not_overwritten
          ] )
      ]
;;
