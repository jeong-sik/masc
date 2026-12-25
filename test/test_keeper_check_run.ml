(* Group check runs with their record: the verdict a command prints, the
   record's rows, and the service that runs checks in the background on the
   stub box of {!Check_box_fixture}. *)

open Alcotest
open Masc
open Check_box_fixture
module Verdict = Keeper_check_verdict
module Ending = Keeper_check_ending
module FC = Patchbay_first_class
module Chain = Keeper_check_chain
module Record = Keeper_check_run_record
module Service = Keeper_check_run_service
module Wake = Keeper_check_run_wake

let steps = [ "schema"; "render"; "text-overlap" ]

let failed_at step rest : Ending.failed_steps = Failure_progress_laws.Items (step, rest)
let names failed = String.concat "," (Ending.step_names failed)

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error error -> fail error
;;

let verdict_text = function
  | Ok Verdict.Passed -> "passed"
  | Ok (Verdict.Failed failed) -> "failed " ^ names failed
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
    ];
  (match Verdict.of_output ~steps "{\"result\":\"통과\"}\n" with
   | Error reason ->
     check string "the check's own words stay readable" "result \"통과\" is not a verdict" reason
   | Ok (_ : Verdict.t) -> fail "an unknown result was read as a verdict");
  (* The record and the judge's request keep the line's words whole. *)
  let stopped_in bytes =
    let line reason = Printf.sprintf "{\"result\":\"stopped\",\"reason\":\"%s\"}" reason in
    line (String.make (bytes - String.length (line "")) 'x')
  in
  check bool "the longest line a verdict may have" true
    (Result.is_ok (Verdict.of_output ~steps (stopped_in Verdict.line_max_bytes)));
  check string "a line one byte longer" "not a verdict"
    (read (stopped_in (Verdict.line_max_bytes + 1)))
;;

let definition ?(name = "page") ?(runner = Some "web-checker") ?harness_sha256
      ?(timeout_sec = Some 10) ?(steps = steps) argv
  =
  let harness_sha256 =
    match harness_sha256 with
    | Some value -> value
    | None -> Some (Agent_core_sha256.digest_string "harness")
  in
  match
    Keeper_group_check.make ~name ~runner
      ~harness_sha256:(Option.map Agent_core_sha256.to_hex harness_sha256)
      ~timeout_sec ~argv ~steps
  with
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
  check bool "the name is not part of the digest" true
    (Agent_core_sha256.equal
       (digest (definition ~name:"page" [ "sh"; "check.sh" ]))
       (digest (definition ~name:"page-again" [ "sh"; "check.sh" ])));
  check bool "the command is" false
    (Agent_core_sha256.equal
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
  ; group = slug "pages"
  ; check = slug "page"
  ; definition_sha256 = Agent_core_sha256.digest_string "definition"
  ; runner = "web-checker"
  ; place =
      { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/masc/run" }
  ; timeout_sec = 10
  ; task = "task-1"
  ; artifacts = [ "index.html" ]
  ; deliverable_sha256 = Agent_core_sha256.digest_string "deliverable"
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

let recorded_text : Ending.verdict -> string = function
  | Passed -> "passed"
  | Failed { steps; progress } ->
    Printf.sprintf "failed %s, %s" (names steps)
      (match progress with
       | First -> "first"
       | Shrunk -> "shrunk"
       | Unread -> "unread")
  | Stopped (By_check reason) -> "stopped by the check: " ^ reason
  | Stopped (Not_shrinking { previous; current }) ->
    Printf.sprintf "stopped, %s after %s" (names current) (names previous)
;;

let outcome_text : Record.outcome -> string = function
  | Judged { verdict; status } ->
    Printf.sprintf "judged %s (%s)" (recorded_text verdict)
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
  | Ended { ended_at = _; outcome; cleanup; notice = _; signal = _ } ->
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
      , Judged
          { verdict = Failed { steps = failed_at "render" [ "schema" ]; progress = First }
          ; status = Unix.WEXITED 1
          }
      , Removed )
    ; ( "run-failed-at-fewer"
      , Judged
          { verdict = Failed { steps = failed_at "render" []; progress = Shrunk }
          ; status = Unix.WEXITED 1
          }
      , Removed )
    ; ( "run-failed-uncompared"
      , Judged
          { verdict = Failed { steps = failed_at "render" []; progress = Unread }
          ; status = Unix.WEXITED 1
          }
      , Removed )
    ; ( "run-stopped"
      , Judged { verdict = Stopped (By_check "key in page"); status = Unix.WSIGNALED 9 }
      , Left "box gone" )
    ; ( "run-not-shrinking"
      , Judged
          { verdict =
              Stopped
                (Not_shrinking
                   { previous = failed_at "render" []; current = failed_at "schema" [ "render" ] })
          ; status = Unix.WEXITED 1
          }
      , Removed )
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
            { ended_at = 2.; outcome; cleanup; notice = Owed; signal = Unrouted })))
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
         ; status = Ended { ended_at = 2.; outcome; cleanup; notice = Owed; signal = Unrouted }
         }
       in
       check bool ("read back: " ^ id) true (Record.find again ~run_id:id = Some expected))
    outcomes;
  check string "a run left running"
    "interrupted; awaiting sweep" (run_status again "run-left-running");
  check int "every row reads" 0 (Record.unreadable_rows again);
  save path
    (String_util.replace_substring ~needle:{|"text":"key in page"|} ~by:{|"text":" "|}
       (read_file path));
  check int "a stop with a blank reason does not read" 1
    (Record.unreadable_rows (Record.replay path));
  save path
    (String_util.replace_substring ~needle:{|,"signal":"unrouted"|} ~by:"" (read_file path));
  check int "an end that does not say whether it was routed does not read"
    (List.length outcomes)
    (Record.unreadable_rows (Record.replay path))
;;

(* The command's own end and its time limit ring a jack. Every other end is
   masc's or a person's. *)
let test_which_ends_ring_a_jack () =
  let status = Unix.WEXITED 0 in
  let failed = Ending.Failed { steps = failed_at "render" []; progress = First } in
  let stopped = Ending.Stopped (By_check "key in page") in
  List.iter
    (fun (what, (outcome : Record.outcome), (expected : Ending.t option)) ->
       check bool what true (Record.ending (registration ()) outcome = expected))
    [ "a pass", Judged { verdict = Passed; status }, Some (Judged Passed)
    ; "a failure", Judged { verdict = failed; status }, Some (Judged failed)
    ; "a stop", Judged { verdict = stopped; status }, Some (Judged stopped)
    ; ( "no verdict"
      , Not_judged { reason = "not JSON"; status }
      , Some (Not_judged "not JSON") )
    ; "its time limit", Timed_out, Some (Timed_out { limit_sec = 10 })
    ; "a failed box", Box_failed { step = Upload_harness; reason = "disk full" }, None
    ; "a lost result", Command_unreached "lane down", None
    ; "its Keeper's cancel", Cancelled By_keeper, None
    ; "the operator's cancel", Cancelled By_operator, None
    ; "a restart", Interrupted, None
    ; "a masc failure", Run_raised "Failure", None
    ]
;;

(* The event's pointers name the run and how it ended. What masc does with
   the run afterwards does not change them. *)
let test_the_digest_is_of_how_the_run_ended () =
  let ended : Record.completion =
    { ended_at = 2.; outcome = Timed_out; cleanup = Removed; notice = Owed; signal = Unrouted }
  in
  let digest ?(run_id = "run-1") completion =
    Record.ending_digest ~run_id (registration ()) completion
  in
  List.iter
    (fun (what, completion) -> check string what (digest ended) (digest completion))
    [ "its Keeper was told", { ended with notice = Queued }
    ; "its event was routed", { ended with signal = Routed }
    ; "its folder was left", { ended with cleanup = Left "box gone" }
    ];
  List.iter
    (fun (what, other) -> check bool what false (String.equal (digest ended) other))
    [ "another end", digest { ended with outcome = Interrupted }
    ; "another time", digest { ended with ended_at = 3. }
    ; "another run", digest ~run_id:"run-2" ended
    ]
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
         (Wake.sentence run
            { ended_at = 2.; outcome; cleanup = Removed; notice = Owed; signal = Unrouted }))
    [ Judged { verdict = Passed; status = exit_0 }, "passed"
    ; ( Judged
          { verdict = Failed { steps = failed_at "render" [ "schema" ]; progress = First }
          ; status = Unix.WEXITED 1
          }
      , "failed at render, schema" )
    ; ( Judged
          { verdict = Failed { steps = failed_at "render" []; progress = Shrunk }
          ; status = Unix.WEXITED 1
          }
      , "failed at render, only some of the steps of its last recorded failure" )
    ; ( Judged
          { verdict = Failed { steps = failed_at "render" []; progress = Unread }
          ; status = Unix.WEXITED 1
          }
      , "failed at render; the record of check runs did not read whole, so masc could not compare that with earlier failures"
      )
    ; ( Judged { verdict = Stopped (By_check "key in page"); status = exit_0 }
      , "stopped, for a reason that fixing the work will not mend: key in page" )
    ; ( Judged { verdict = Stopped (By_check "the key is in the page."); status = exit_0 }
      , "stopped, for a reason that fixing the work will not mend: the key is in the page" )
    ; ( Judged
          { verdict =
              Stopped
                (Not_shrinking
                   { previous = failed_at "render" []; current = failed_at "schema" [ "render" ] })
          ; status = Unix.WEXITED 1
          }
      , "stopped, because the steps it fails at did not shrink: they were render, and now they are schema, render"
      )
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

(* Register a run, judge it from the record as the service does, and write
   its end. *)
let judge ?(registration = registration ()) ?(started_at = 1.) record id verdict =
  ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at registration);
  let recorded = Chain.verdict (Chain.of_registration registration) ~record verdict in
  ok_or_fail
    (Record.complete record ~run_id:id (fun (_ : Record.completion option) ->
       { ended_at = started_at +. 1.
       ; outcome = Judged { verdict = recorded; status = Unix.WEXITED 0 }
       ; cleanup = Removed
       ; notice = Queued
       ; signal = Routed
       }));
  recorded_text recorded
;;

let ended_otherwise record id outcome =
  ok_or_fail (Record.register record ~run_id:(run_id id) ~started_at:1. (registration ()));
  ok_or_fail
    (Record.complete record ~run_id:id (fun (_ : Record.completion option) ->
       { ended_at = 2.; outcome; cleanup = Removed; notice = Queued; signal = Routed }))
;;

let fresh_record () = Record.replay (Filename.concat (temp_dir ()) Record.storage_filename)

(* A chain fails for as long as its failed steps shrink. A failure at any
   other steps is a stop, and what it is compared with stays. *)
let test_a_chain_fails_only_while_its_steps_shrink () =
  let record = fresh_record () in
  let judged what expected id verdict = check string what expected (judge record id verdict) in
  judged "the first failure" "failed schema,render, first" "run-1"
    (Failed (failed_at "schema" [ "render" ]));
  ended_otherwise record "run-2" Timed_out;
  ended_otherwise record "run-3" (Cancelled By_keeper);
  judged "fewer steps, with no verdict in between" "failed render, shrunk" "run-4"
    (Failed (failed_at "render" []));
  judged "the same step again" "stopped, render after render" "run-5"
    (Failed (failed_at "render" []));
  judged "another step" "stopped, text-overlap after render" "run-6"
    (Failed (failed_at "text-overlap" []));
  judged "the check stops it" "stopped by the check: key in page" "run-7"
    (Stopped "key in page");
  judged "a stop is nothing to compare with" "stopped, schema,render after render" "run-8"
    (Failed (failed_at "schema" [ "render" ]));
  judged "a pass" "passed" "run-9" Passed;
  judged "the first failure after a pass" "failed render,text-overlap, first" "run-10"
    (Failed (failed_at "render" [ "text-overlap" ]))
;;

(* Who starts a check, from which group and by which name does not matter. *)
let test_a_chain_is_a_task_a_definition_and_its_files () =
  let record = fresh_record () in
  let base = registration () in
  let failure = Verdict.Failed (failed_at "render" []) in
  check string "the first run" "failed render, first" (judge record "run-1" failure);
  List.iteri
    (fun index (what, registration, expected) ->
       check string what expected
         (judge ~registration record (Printf.sprintf "run-other-%d" index) failure))
    [ "another Task", { base with task = "task-2" }, "failed render, first"
    ; ( "another definition"
      , { base with definition_sha256 = Agent_core_sha256.digest_string "another definition" }
      , "failed render, first" )
    ; ( "another set of files"
      , { base with artifacts = [ "a.css"; "index.html" ] }
      , "failed render, first" )
    ; ( "the same definition under another name"
      , { base with keeper = "keeper-b"; group = slug "posts"; check = slug "page-again" }
      , "stopped, render after render" )
    ; ( "other bytes in the same files"
      , { base with deliverable_sha256 = Agent_core_sha256.digest_string "other bytes" }
      , "stopped, render after render" )
    ]
;;

(* The clock is set back between two runs. The second run's failure is still
   the newer one, also for the next server. *)
let test_a_chain_goes_by_start_order_not_by_the_clock () =
  let path = Filename.concat (temp_dir ()) Record.storage_filename in
  let record = Record.replay path in
  check string "before" "failed schema,render, first"
    (judge ~started_at:100. record "run-1" (Failed (failed_at "schema" [ "render" ])));
  check string "after the clock is set back" "failed render, shrunk"
    (judge ~started_at:50. record "run-2" (Failed (failed_at "render" [])));
  check string "compared with the newer one" "stopped, schema after render"
    (judge ~started_at:60. record "run-3" (Failed (failed_at "schema" [])));
  check string "and after a restart" "stopped, schema after render"
    (judge ~started_at:70. (Record.replay path) "run-4" (Failed (failed_at "schema" [])))
;;

(* A row that does not read may be the failure to compare with, or the pass
   that clears it. A failure judged then is a failure, and no later one is
   compared with it. *)
let test_a_failure_is_not_compared_when_the_record_did_not_read () =
  let path = Filename.concat (temp_dir ()) Record.storage_filename in
  let record = Record.replay path in
  check string "a failure that reads" "failed schema,render, first"
    (judge record "run-1" (Failed (failed_at "schema" [ "render" ])));
  let whole = read_file path in
  save path (whole ^ "not a row\n");
  let damaged = Record.replay path in
  check int "one row does not read" 1 (Record.unreadable_rows damaged);
  check string "a failure" "failed render, unread"
    (judge damaged "run-2" (Failed (failed_at "render" [])));
  check string "the same failure again" "failed render, unread"
    (judge damaged "run-3" (Failed (failed_at "render" [])));
  check string "a stop of the check's own" "stopped by the check: key in page"
    (judge damaged "run-4" (Stopped "key in page"));
  let after_the_damage =
    let written = read_file path in
    let from = String.length whole + String.length "not a row\n" in
    String.sub written from (String.length written - from)
  in
  save path (whole ^ after_the_damage);
  check string "the bad row taken out: compared with the failure that counted"
    "failed render, shrunk"
    (judge (Record.replay path) "run-5" (Failed (failed_at "render" [])));
  save path (String.sub whole 0 (String.length whole - 1));
  let cut_short = Record.replay path in
  check int "a last row cut short is not counted" 0 (Record.unreadable_rows cut_short);
  check string "its failure is not compared either" "failed render, unread"
    (recorded_text
       (Chain.verdict (Chain.of_registration (registration ())) ~record:cut_short
          (Failed (failed_at "render" []))))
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

let signal_text record id =
  match Record.find record ~run_id:id with
  | Some { status = Ended { signal = Unrouted; _ }; _ } -> "unrouted"
  | Some { status = Ended { signal = Routed; _ }; _ } -> "routed"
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

(* The patches take every end. A test that asks what they were given says so
   itself ({!hear}). *)
let routed : Service.publish_end =
  fun ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) -> Ok ()
;;

(* The ends the patches were given, oldest first, each with when it happened.
   [answer] is what they say to each. *)
let hear ?(answer = Ok ()) () =
  let heard = ref [] in
  let publish_end ~happened_at (finish : Patchbay_producer.check_finish) =
    heard := (happened_at, finish) :: !heard;
    answer
  in
  (fun () -> List.rev !heard), publish_end
;;

let service_fixture ?(on_change = ignore) ?(publish_end = routed) () =
  let base_path, box_root, ssh_bin = fixture () in
  let harness_sha256 = put_harness ~base_path "HARNESS-BYTES" in
  let record = Record.replay (record_path ~base_path) in
  let service = Service.create ~ssh_bin ~base_path ~record ~on_change ~publish_end () in
  base_path, box_root, harness_sha256, service
;;

let request ?(keeper = "keeper-a") ~harness_sha256 argv : Service.request =
  { keeper
  ; group = slug "pages"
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

(* Another run's end is being written while [f] runs, so nothing else is
   written to the record. *)
let while_the_record_is_taken ~sw record f =
  let writing = "run-being-written" in
  ok_or_fail
    (Record.register record ~run_id:(run_id writing) ~started_at:1. (registration ()));
  let taken, take = Eio.Promise.create () in
  let let_go, release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    ok_or_fail
      (Record.complete record ~run_id:writing (fun (_ : Record.completion option) ->
         Eio.Promise.resolve take ();
         Eio.Promise.await let_go;
         { ended_at = 2.
         ; outcome = Timed_out
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         })));
  Eio.Promise.await taken;
  Fun.protect ~finally:(Eio.Promise.resolve release) f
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
  check string "the command's verdict" "judged passed (exit 0); removed"
    (until_ended env service passed);
  check bool "the run's folder is removed" false
    (Sys.file_exists (run_folder ~box_root passed));
  (match Record.find (Service.record service) ~run_id:passed with
   | Some run ->
     check (list string) "the submitted paths, sorted, each once"
       [ "site/a.css"; "site/index.html" ] run.registration.artifacts;
     check bool "the deliverable's address" true
       (Agent_core_sha256.equal
          (Agent_core_sha256.digest_string "DELIVERABLE-BYTES")
          run.registration.deliverable_sha256);
     check bool "the definition's digest" true
       (Agent_core_sha256.equal
          (runnable_of passed_request.definition).definition_sha256
          run.registration.definition_sha256)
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

(* A cancelled run holds its chain until its end is written: its box may
   still be running the command. *)
let test_a_cancelled_run_holds_its_chain () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, box_root, harness_sha256, service = service_fixture () in
  let started = Filename.concat base_path "command-started" in
  let request =
    request ~harness_sha256
      [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ]
  in
  let id = start service ~sw request in
  until_file env started;
  while_the_record_is_taken ~sw (Service.record service) (fun () ->
    check bool "the run is asked to stop" true
      (match Service.cancel service ~run_id:id (Keeper_cancel "keeper-a") with
       | Stop_requested -> true
       | Already_ended | Not_callers_run | Unknown_run -> false);
    until env (fun () -> not (Sys.file_exists (run_folder ~box_root id)));
    match
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Service.start service ~sw request)
    with
    | Error (Check_running { run_id; keeper = (_ : string) }) ->
      check string "the run in the way" id run_id
    | Error refusal -> fail (Service.start_refusal_to_string refusal)
    | Ok (_ : Keeper_check_box_run.run_id) -> fail "a second run of the chain started");
  check string "the record" "cancelled by the keeper; removed" (until_ended env service id)
;;

(* Two starts of one chain meet while the record is taken: one waits to write
   its row, and the other is refused. Its turn is then cancelled. No run came
   of it, so the chain is free. *)
let test_a_cancelled_start_frees_its_chain () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let _, _, harness_sha256, service = service_fixture () in
  let request =
    request ~harness_sha256 [ "sh"; "-c"; "echo '{\"result\":\"passed\"}'" ]
  in
  while_the_record_is_taken ~sw (Service.record service) (fun () ->
    let refused, refuse = Eio.Promise.create () in
    let start_or_be_refused () =
      match Service.start service ~sw request with
      | Error (Check_running { run_id = (_ : string); keeper = (_ : string) }) ->
        Eio.Promise.resolve refuse ()
      | Error refusal -> fail (Service.start_refusal_to_string refusal)
      | Ok (_ : Keeper_check_box_run.run_id) -> fail "the start did not wait for the record"
    in
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
      Eio.Fiber.first
        (fun () -> Eio.Fiber.both start_or_be_refused start_or_be_refused)
        (fun () -> Eio.Promise.await refused)));
  check string "the next start of the chain runs" "judged passed (exit 0); removed"
    (until_ended env service (start service ~sw request))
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
   ended run of each check, the newest start first whatever the clock said.
   Each start, first stop request and written end is announced once. *)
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
         { (registration ()) with group = slug group; check = slug check });
    ok_or_fail
      (Record.complete record ~run_id:id (fun _ ->
         { ended_at = started_at +. 1.
         ; outcome = Timed_out
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
    id
  in
  let (_ : string) = ended ~group:"pages" ~check:"page" 1. in
  let last_page = ended ~group:"pages" ~check:"page" 2. in
  let links = ended ~group:"pages" ~check:"links" 1.5 in
  let (_ : string) = ended ~group:"posts" ~check:"page" 3. in
  let ids ?(checks = [ "page"; "links" ]) () =
    List.map
      (fun (run : Record.run) -> run.run_id)
      (Service.group_runs service ~group:(slug "pages") ~checks:(List.map slug checks))
  in
  check (list string) "the last ended run of each check" [ links; last_page ] (ids ());
  check (list string) "a check the group no longer defines" [ last_page ] (ids ~checks:[ "page" ] ());
  let started = Filename.concat base_path "command-started" in
  let live =
    start service ~sw
      (request ~harness_sha256
         [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ])
  in
  check int "a start is announced" 1 (Atomic.get changes);
  check (list string) "a running run comes first" [ live; links; last_page ] (ids ());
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
  until env (fun () -> String.equal (signal_text (Service.record service) id) "routed");
  check string "its Keeper was told first" "queued" (notice_text (Service.record service) id);
  let told =
    [ id, Printf.sprintf "Check page of group pages on task-1 (run %s) failed at render." id ]
  in
  check_queued "the caller's queue" ~base_path "keeper-a" told;
  let written = read_file (record_path ~base_path) in
  Service.settle_owed service;
  Service.settle_owed
    (Service.create ~base_path ~record:(Record.replay (record_path ~base_path))
       ~on_change:ignore ~publish_end:routed ());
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
              ; received = None
              ; wake = Keeper_stimulus_wake_policy.Now
              })
     | Ok None -> fail "the row shows the turn nothing"
     | Error _ -> fail "the row was read as a Board post")
  | [] | _ :: _ :: _ -> fail "expected one row"
;;

(* A run whose command ended, or ran past its limit, gives the patches one
   event: the check, who started it, for which Task and how it ended. A run
   its Keeper cancelled gives none. *)
let test_an_end_that_rings_is_given_to_the_patches_once () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let heard, publish_end = hear () in
  let base_path, _, harness_sha256, service = service_fixture ~publish_end () in
  let record = Service.record service in
  let run ?(timeout_sec = 10) task script =
    let argv = [ "sh"; "-c"; script ] in
    start service ~sw
      { (request ~harness_sha256 argv) with
        task
      ; definition =
          definition ~harness_sha256:(Some harness_sha256) ~timeout_sec:(Some timeout_sec) argv
      }
  in
  let until_routed id =
    until env (fun () -> String.equal (signal_text record id) "routed")
  in
  let failed = run "task-1" "echo '{\"result\":\"failed\",\"steps\":[\"render\"]}'; exit 1" in
  until_routed failed;
  let silent = run "task-2" "echo done" in
  until_routed silent;
  let late = run ~timeout_sec:2 "task-3" "exec sleep 10" in
  until_routed late;
  let started = Filename.concat base_path "command-started" in
  let cancelled =
    run "task-4" (Printf.sprintf "touch %s; exec sleep 10" (shell_quote started))
  in
  until_file env started;
  check bool "the Keeper cancels the last run" true
    (match Service.cancel service ~run_id:cancelled (Keeper_cancel "keeper-a") with
     | Stop_requested -> true
     | Already_ended | Not_callers_run | Unknown_run -> false);
  check string "and it ends" "cancelled by the keeper; removed"
    (until_ended env service cancelled);
  Service.settle_owed service;
  let expected id task_id ending =
    match Record.find record ~run_id:id with
    | Some { status = Ended completion; registration; _ } ->
      ( completion.ended_at
      , { Patchbay_producer.run_id = id
        ; group = slug "pages"
        ; check = slug "page"
        ; keeper_name = "keeper-a"
        ; task_id
        ; ending
        ; revision_digest = Record.ending_digest ~run_id:id registration completion
        } )
    | Some { status = Running; _ } | None -> fail "the run has no end"
  in
  check (list string) "which runs the patches heard of, in order" [ failed; silent; late ]
    (List.map
       (fun ((_ : float), (finish : Patchbay_producer.check_finish)) -> finish.run_id)
       (heard ()));
  check bool "each with its check, Keeper, Task, end and time" true
    (heard ()
     = [ expected failed "task-1"
           (Judged (Failed { steps = failed_at "render" []; progress = First }))
       ; expected silent "task-2"
           (match Verdict.of_output ~steps "done\n" with
            | Error reason -> Not_judged reason
            | Ok (_ : Verdict.t) -> fail "\"done\" is no verdict")
       ; expected late "task-3" (Timed_out { limit_sec = 2 })
       ])
;;

(* The patches cannot take the event now. The next pass gives it again as it
   was, and so does the next server. Once they took it, no one gives it
   again. *)
let test_an_end_the_patches_did_not_take_is_given_again () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let heard, publish_end = hear ~answer:(Error "the patches did not read") () in
  let base_path, _, harness_sha256, service = service_fixture ~publish_end () in
  let record = Service.record service in
  let id =
    start service ~sw
      (request ~harness_sha256 [ "sh"; "-c"; "echo '{\"result\":\"passed\"}'" ])
  in
  until env (fun () -> List.length (heard ()) = 1);
  check string "its Keeper was told all the same" "queued" (notice_text record id);
  check string "the event is owed" "unrouted" (signal_text record id);
  Service.settle_owed service;
  check int "the next pass gives it again" 2 (List.length (heard ()));
  check string "and it is still owed" "unrouted" (signal_text record id);
  let next_server () =
    let heard, publish_end = hear () in
    let service =
      Service.create ~base_path ~record:(Record.replay (record_path ~base_path))
        ~on_change:ignore ~publish_end ()
    in
    Service.settle_owed service;
    Service.settle_owed service;
    heard (), signal_text (Service.record service) id
  in
  let given, signal = next_server () in
  check string "the next server writes that it was routed" "routed" signal;
  check bool "it gave the same event, once" true
    (match heard (), given with
     | [ first; second ], [ third ] -> first = second && second = third
     | _, _ -> false);
  let given, (_ : string) = next_server () in
  check int "the server after it gives nothing" 0 (List.length given)
;;

(* The patches take the event, and then the record cannot be written to say
   so. The run still owes it, and the next pass gives the same event again: a
   receiver that has it keeps the one row. *)
let test_an_end_not_written_as_routed_is_given_again () =
  with_eio_env
  @@ fun _ ->
  let heard = ref [] in
  let take_the_record_away = ref ignore in
  let publish_end ~happened_at (finish : Patchbay_producer.check_finish) =
    heard := (happened_at, finish) :: !heard;
    !take_the_record_away ();
    Ok ()
  in
  let base_path, _, harness_sha256, service = service_fixture ~publish_end () in
  let path = record_path ~base_path in
  let aside = path ^ ".aside" in
  (take_the_record_away
   := fun () ->
        Sys.rename path aside;
        Unix.mkdir path 0o700);
  (* The switch ends with the run. *)
  let id =
    Eio.Switch.run
    @@ fun sw ->
    start service ~sw
      (request ~harness_sha256 [ "sh"; "-c"; "echo '{\"result\":\"passed\"}'" ])
  in
  let signal () = signal_text (Service.record service) id in
  check int "the patches took the event" 1 (List.length !heard);
  check string "the record does not say so" "unrouted" (signal ());
  take_the_record_away := ignore;
  Unix.rmdir path;
  Sys.rename aside path;
  Service.settle_owed service;
  check string "the next pass writes it" "routed" (signal ());
  Service.settle_owed service;
  check bool "the event was given twice, the same each time" true
    (match !heard with
     | [ second; first ] -> first = second
     | _ -> false)
;;

(* The record cannot be written when the run ends. Its completion waits in the
   server. The Keeper and the patches hear of the end once it is written. *)
let test_an_unwritten_completion_is_written_again () =
  with_eio_env
  @@ fun env ->
  let changes = Atomic.make 0 in
  let heard, publish_end = hear () in
  let base_path, _, harness_sha256, service =
    service_fixture ~on_change:(fun () -> Atomic.incr changes) ~publish_end ()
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
  check int "no jack rings" 0 (List.length (heard ()));
  let listed =
    List.map
      (fun (run : Record.run) ->
         ( run.run_id
         , match run.status with
           | Running -> "running"
           | Ended _ -> "ended" ))
      (Service.group_runs service ~group:(slug "pages") ~checks:[ slug "page" ])
  in
  check (list (pair string string)) "the listing reads the end this server holds"
    [ id, "ended" ] listed;
  check int "the start and the first failed write are announced, not the retry" 2
    (Atomic.get changes);
  Unix.rmdir path;
  Sys.rename aside path;
  Service.settle_owed service;
  check int "the written end is announced" 3 (Atomic.get changes);
  let expected = "judged passed (exit 0); removed" in
  check string "the record" expected (run_status (Service.record service) id);
  check string "the next server reads it" expected (run_status (Record.replay path) id);
  check_queued "the caller is told" ~base_path "keeper-a"
    [ id, Printf.sprintf "Check page of group pages on task-1 (run %s) passed." id ];
  check int "and the patches are" 1 (List.length (heard ()))
;;

let failed_line steps =
  Yojson.Safe.to_string
    (`Assoc
       [ "result", `String "failed"
       ; "steps", `List (List.map (fun step -> `String step) steps)
       ])
;;

(* The same check on the same files for the same Task, three failures in a
   row. The third does not shrink, and its Keeper reads that the check
   stopped. *)
let test_a_failure_that_does_not_shrink_stops_the_check () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, harness_sha256, service = service_fixture () in
  let verdict = Filename.concat base_path "verdict" in
  let request = request ~harness_sha256 [ "cat"; verdict ] in
  let run failed =
    save verdict (failed_line failed);
    let id = start service ~sw request in
    until env (fun () -> String.equal (notice_text (Service.record service) id) "queued");
    id
  in
  let first = run [ "schema"; "render" ] in
  let second = run [ "render" ] in
  let third = run [ "render" ] in
  check (list string) "the record"
    [ "judged failed schema,render, first (exit 0); removed"
    ; "judged failed render, shrunk (exit 0); removed"
    ; "judged stopped, render after render (exit 0); removed"
    ]
    (List.map (run_status (Service.record service)) [ first; second; third ]);
  let told id ending =
    id, Printf.sprintf "Check page of group pages on task-1 (run %s) %s." id ending
  in
  check_queued "the caller's queue" ~base_path "keeper-a"
    [ told first "failed at schema, render"
    ; told second "failed at render, only some of the steps of its last recorded failure"
    ; told third
        "stopped, because the steps it fails at did not shrink: they were render, and now they are render"
    ]
;;

(* Such a run of failures through the patches of a workspace. The failures
   that shrink wake no one but the Keeper that ran the check. The one that
   does not wakes the Keeper the [check_stopped] cable names, and a run that
   passes the one the [check_passed] cable names. The next server wakes no
   one again. *)
let test_a_stopped_check_wakes_the_keeper_its_cable_names () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, ssh_bin = fixture () in
  let harness_sha256 = put_harness ~base_path "HARNESS-BYTES" in
  let config = Workspace.default_config base_path in
  let (_ : string) = Workspace.init config ~agent_name:None in
  List.iter
    (fun name -> Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None name)
    [ "desk-lead"; "reviewer" ];
  let cable ~port ~receiver =
    Printf.sprintf
      "[[cables]]\nid = \"c-%s\"\nfrom = \"group:pages.out.%s\"\nto = \"keeper:%s.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\nexclude_actor = false\n"
      receiver port receiver
  in
  let patches =
    Filename.concat (Config_dir_resolver.config_root_path_for_base_path ~base_path) "patches"
  in
  Fs_compat.mkdir_p patches;
  save
    (Filename.concat patches "page-ends.toml")
    (String.concat "\n"
       [ "[patch]\nname = \"Page ends\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n"
       ; cable ~port:"check_stopped" ~receiver:"desk-lead"
       ; cable ~port:"check_passed" ~receiver:"reviewer"
       ]);
  let task =
    match
      Workspace.add_task_with_result config ~title:"the page" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error error -> fail (Workspace.add_task_error_to_string error)
  in
  let publish_end = Patchbay_kept_sources.publish_check_end ~config in
  let record = Record.replay (record_path ~base_path) in
  let service = Service.create ~ssh_bin ~base_path ~record ~on_change:ignore ~publish_end () in
  let verdict = Filename.concat base_path "verdict" in
  let request = { (request ~harness_sha256 [ "cat"; verdict ]) with task } in
  let run line =
    save verdict line;
    let id = start service ~sw request in
    until env (fun () -> String.equal (signal_text record id) "routed");
    id
  in
  let check_heard what keeper_name expected =
    check (list (pair string string)) what
      (List.map
         (fun (id, ending) ->
            ( "check-end:" ^ id
            , Printf.sprintf
                "Check page on Task %s, started by keeper-a, %s. Check whether there is work for you."
                task ending ))
         expected)
      (List.map
         (fun (event_id, _, sentence) -> event_id, sentence)
         (Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name))
  in
  let shrinking =
    List.map
      (fun failed -> run (failed_line failed))
      [ [ "schema"; "render"; "text-overlap" ]; [ "schema"; "render" ]; [ "render" ] ]
  in
  check (list string) "each failure is smaller than the one before it"
    [ "judged failed schema,render,text-overlap, first (exit 0); removed"
    ; "judged failed schema,render, shrunk (exit 0); removed"
    ; "judged failed render, shrunk (exit 0); removed"
    ]
    (List.map (run_status record) shrinking);
  check_heard "they wake no one else" "desk-lead" [];
  let stopped = run (failed_line [ "render" ]) in
  let told =
    [ ( stopped
      , "stopped, because the steps it fails at did not shrink: they were render, and now they are render"
      )
    ]
  in
  check_heard "the one that is no smaller" "desk-lead" told;
  check_heard "none has passed" "reviewer" [];
  let passed = run "{\"result\":\"passed\"}" in
  check_heard "the run that passes" "reviewer" [ passed, "passed" ];
  Service.settle_owed
    (Service.create ~base_path ~record:(Record.replay (record_path ~base_path))
       ~on_change:ignore ~publish_end ());
  check_heard "after a restart" "desk-lead" told;
  check_heard "after a restart" "reviewer" [ passed, "passed" ]
;;

(* One run of a chain goes at a time, until its end is in the record: the
   next one's failure is compared with it. *)
let test_one_run_of_a_chain_goes_at_a_time () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let base_path, _, harness_sha256, service = service_fixture () in
  let release = Filename.concat base_path "commands-may-end" in
  let argv =
    [ "sh"
    ; "-c"
    ; Printf.sprintf "until [ -e %s ]; do sleep 0.05; done; echo '{\"result\":\"passed\"}'"
        (shell_quote release)
    ]
  in
  let request = request ~harness_sha256 argv in
  let first = start service ~sw request in
  let refused what (request : Service.request) =
    match Service.start service ~sw request with
    | Error (Check_running { run_id; keeper }) ->
      check (pair string string) what (first, "keeper-a") (run_id, keeper)
    | Error refusal -> failf "%s: %s" what (Service.start_refusal_to_string refusal)
    | Ok (_ : Keeper_check_box_run.run_id) -> failf "%s: it started" what
  in
  refused "the same Keeper" request;
  refused "another Keeper, the same definition under another name"
    { request with
      keeper = "keeper-b"
    ; definition = definition ~name:"page-again" ~harness_sha256:(Some harness_sha256) argv
    };
  (* Another Task's run starts beside it. *)
  let (_ : string) = start service ~sw { request with task = "task-2" } in
  let path = record_path ~base_path in
  let aside = path ^ ".aside" in
  Sys.rename path aside;
  Unix.mkdir path 0o700;
  save release "";
  until env (fun () ->
    List.for_all
      (fun (run : Record.run) ->
         match run.status with
         | Ended _ -> true
         | Running -> false)
      (Service.group_runs service ~group:(slug "pages") ~checks:[ slug "page" ]));
  refused "its end is known and not yet written" request;
  Unix.rmdir path;
  Sys.rename aside path;
  Service.settle_owed service;
  check string "once it is written the next one runs" "judged passed (exit 0); removed"
    (until_ended env service (start service ~sw request))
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
    { ended_at = started_at +. 60.
    ; outcome = Timed_out
    ; cleanup = Removed
    ; notice = Owed
    ; signal = Unrouted
    }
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
       { ended_at = 2.
       ; outcome = Timed_out
       ; cleanup = Removed
       ; notice = Owed
       ; signal = Routed
       }));
  let service =
    Service.create ~ssh_bin ~base_path ~record ~on_change:ignore ~publish_end:routed ()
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
    | Error (Harness_missing (_ : Agent_core_sha256.t)) -> "harness missing"
    | Error (Harness_unreadable detail) -> "harness unreadable: " ^ detail
    | Error (Box_refused refusal) -> Keeper_check_box_run.refusal_to_string refusal
    | Error (Check_running { run_id; keeper = (_ : string) }) -> "running: " ^ run_id
    | Error (Record_unwritten detail) -> "record unwritten: " ^ detail
  in
  let base = request ~harness_sha256 [ "true" ] in
  check string "no runner" (Service.unset_to_string Runner_unset)
    (refused { base with definition = definition ~runner:None [ "true" ] });
  check string "a harness the config folder does not hold" "harness missing"
    (refused
       { base with
         definition =
           definition ~harness_sha256:(Some (Agent_core_sha256.digest_string "no bundle"))
             [ "true" ]
       });
  let altered = Agent_core_sha256.digest_string "HARNESS-BYTES, before" in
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

let restarted ?(publish_end = routed) ~base_path ~ssh_bin path =
  Service.create ~ssh_bin ~base_path ~record:(Record.replay path) ~on_change:ignore
    ~publish_end ()
;;

(* The server stopped while a run ran: the next server reads it back as
   interrupted, and the sweep removes the folder it left on the box. *)
let test_the_sweep_removes_an_interrupted_runs_folder () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let path, id, registration = interrupted_run ~base_path ~box_root ~ssh_bin in
  ok_or_fail (Record.register (Record.replay path) ~run_id:(run_id id) ~started_at:1. registration);
  let heard, publish_end = hear () in
  let service = restarted ~publish_end ~base_path ~ssh_bin path in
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
  Service.settle_owed service;
  check int "a restart rings no jack" 0 (List.length (heard ()));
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
       ; signal = Unrouted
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
       ; signal = Unrouted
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
          ; test_case "which ends ring a jack" `Quick test_which_ends_ring_a_jack
          ; test_case "the digest is of how the run ended" `Quick
              test_the_digest_is_of_how_the_run_ended
          ] )
      ; ( "chain"
        , [ test_case "a chain fails only while its steps shrink" `Quick
              test_a_chain_fails_only_while_its_steps_shrink
          ; test_case "a chain is a Task, a definition and its files" `Quick
              test_a_chain_is_a_task_a_definition_and_its_files
          ; test_case "a chain goes by start order, not by the clock" `Quick
              test_a_chain_goes_by_start_order_not_by_the_clock
          ; test_case "a failure is not compared when the record did not read" `Quick
              test_a_failure_is_not_compared_when_the_record_did_not_read
          ] )
      ; ( "service"
        , [ test_case "a run records its verdict" `Quick test_a_run_records_its_verdict
          ; test_case "the caller cancels its run" `Quick test_the_caller_cancels_its_run
          ; test_case "a cancelled run holds its chain" `Quick
              test_a_cancelled_run_holds_its_chain
          ; test_case "a cancelled start frees its chain" `Quick
              test_a_cancelled_start_frees_its_chain
          ; test_case "the operator cancels any run" `Quick test_the_operator_cancels_any_run
          ; test_case "an operator reads a group's runs" `Quick
              test_an_operator_reads_a_groups_runs
          ; test_case "a run's end wakes its Keeper once" `Quick
              test_a_runs_end_wakes_its_keeper_once
          ; test_case "an end that rings is given to the patches once" `Quick
              test_an_end_that_rings_is_given_to_the_patches_once
          ; test_case "an end the patches did not take is given again" `Quick
              test_an_end_the_patches_did_not_take_is_given_again
          ; test_case "an end not written as routed is given again" `Quick
              test_an_end_not_written_as_routed_is_given_again
          ; test_case "an unwritten completion is written again" `Quick
              test_an_unwritten_completion_is_written_again
          ; test_case "a failure that does not shrink stops the check" `Quick
              test_a_failure_that_does_not_shrink_stops_the_check
          ; test_case "a stopped check wakes the Keeper its cable names" `Quick
              test_a_stopped_check_wakes_the_keeper_its_cable_names
          ; test_case "one run of a chain goes at a time" `Quick
              test_one_run_of_a_chain_goes_at_a_time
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
