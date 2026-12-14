(* The guard on attempts at publishing the execution surface. An attempt
   publishes a failure only while it has published no answer, and attempts
   that run at once under one generation are ordered by when they began: the
   outcome of an attempt that began earlier never replaces the outcome of one
   that began later.

   The attempt publishes what it computed, then refreshes the light body from
   it, and the whole attempt runs under a window. Both the refresh and the
   window can produce a failure for an attempt that already published, and
   that failure used to land on the answer.

   These cases cover the guard, not its wiring. Driving
   [dashboard_execution_http_response] into either failure is not reachable
   from a test: its window is [Env_config_runtime.Dashboard.execution_timeout_sec],
   which has a 5s floor and is read once at module load, and the light-body
   refresh it calls takes no injectable failure. That both failure paths go
   through the guard is read at the call site, not run here. *)
open Masc

let execution_test_owner = Server_dashboard_http_execution_surfaces.For_testing.create_owner ()
module Execution = Server_dashboard_http_execution_surfaces
module Attempt = Server_dashboard_http_execution_surfaces.For_testing

let with_execution_surface f =
  let invalidate () = Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner in
  invalidate ();
  Fun.protect ~finally:invalidate f
;;

(* A failure that ends an attempt. Only its string form reaches the surface. *)
let a_failure_that_ends_an_attempt () = Failure "the attempt's compute failed"
;;

let surface () = Server_dashboard_http_cache.snapshot (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner)

let published_marker () =
  match Server_dashboard_http_cache.cached_surface_json (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner) with
  | `Assoc fields -> (match List.assoc_opt "marker" fields with Some (`String m) -> Some m | _ -> None)
  | _ -> None
;;

let test_a_published_answer_survives_its_attempts_own_failure () =
  with_execution_surface
  @@ fun () ->
  let attempt = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the attempt published its answer"
    true
    (Attempt.publish_execution_attempt_success
       attempt
       (`Assoc [ "marker", `String "answered" ]));
  Alcotest.(check bool)
    "the attempt's own later failure is not published over it"
    false
    (Attempt.publish_execution_attempt_failure attempt (a_failure_that_ends_an_attempt ()));
  let surface = surface () in
  Alcotest.(check bool)
    "the answer is still the surface's"
    true
    (Option.is_some surface.last_success_unix);
  Alcotest.(check (option string)) "no error was recorded" None surface.last_error
;;

let test_an_attempt_that_answered_nothing_publishes_its_failure () =
  with_execution_surface
  @@ fun () ->
  let attempt = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the attempt publishes what ended it"
    true
    (Attempt.publish_execution_attempt_failure attempt (a_failure_that_ends_an_attempt ()));
  Alcotest.(check bool)
    "the failure is the surface's"
    true
    (Option.is_some (surface ()).last_error)
;;

(* Two forced refreshes admitted without an invalidation between them share
   one generation. The one that began later answered; the one that began
   earlier then fails. Its failure describes an older read and must not mark
   the later success as an error. *)
let test_an_older_attempts_failure_does_not_replace_a_newer_attempts_answer () =
  with_execution_surface
  @@ fun () ->
  let older = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  let newer = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the newer attempt publishes its answer"
    true
    (Attempt.publish_execution_attempt_success newer (`Assoc [ "marker", `String "newer" ]));
  Alcotest.(check bool)
    "the older attempt's failure is not published over it"
    false
    (Attempt.publish_execution_attempt_failure older (a_failure_that_ends_an_attempt ()));
  let surface = surface () in
  Alcotest.(check (option string)) "no error was recorded" None surface.last_error;
  Alcotest.(check (option string)) "the newer answer stands" (Some "newer") (published_marker ())
;;

let test_an_older_attempts_answer_does_not_replace_a_newer_attempts_answer () =
  with_execution_surface
  @@ fun () ->
  let older = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  let newer = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the newer attempt publishes its answer"
    true
    (Attempt.publish_execution_attempt_success newer (`Assoc [ "marker", `String "newer" ]));
  Alcotest.(check bool)
    "the older attempt's answer is not published over it"
    false
    (Attempt.publish_execution_attempt_success older (`Assoc [ "marker", `String "older" ]));
  Alcotest.(check (option string)) "the newer answer stands" (Some "newer") (published_marker ())
;;

(* The order is by when an attempt began, not by who finishes first: an older
   attempt that finishes first publishes, and the newer attempt's outcome,
   success or failure, is published over it. *)
let test_a_newer_attempts_outcome_follows_an_older_attempts_answer () =
  with_execution_surface
  @@ fun () ->
  let older = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  let newer = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the older attempt publishes while nothing newer has"
    true
    (Attempt.publish_execution_attempt_success older (`Assoc [ "marker", `String "older" ]));
  Alcotest.(check bool)
    "the newer attempt's failure is published over it"
    true
    (Attempt.publish_execution_attempt_failure newer (a_failure_that_ends_an_attempt ()));
  Alcotest.(check bool)
    "the failure is the surface's"
    true
    (Option.is_some (surface ()).last_error)
;;

(* An invalidation ends every attempt that began before it, whatever the
   attempt would publish. *)
let test_an_attempt_begun_before_an_invalidation_publishes_nothing () =
  with_execution_surface
  @@ fun () ->
  let before = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner;
  Alcotest.(check bool)
    "its failure is not published"
    false
    (Attempt.publish_execution_attempt_failure before (Failure "before"));
  Alcotest.(check bool)
    "its answer is not published"
    false
    (Attempt.publish_execution_attempt_success before (`Assoc [ "marker", `String "before" ]));
  let surface = surface () in
  Alcotest.(check (option string)) "no error was recorded" None surface.last_error;
  Alcotest.(check bool) "no answer was recorded" true (Option.is_none surface.last_success_unix);
  let after = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "an attempt begun after the invalidation publishes"
    true
    (Attempt.publish_execution_attempt_success after (`Assoc [ "marker", `String "after" ]))
;;

(* A newer attempt that failed has said the surface has no answer; the outcome
   of an older read, answer or failure, does not take that back. *)
let test_an_older_attempts_outcome_does_not_replace_a_newer_attempts_failure () =
  with_execution_surface
  @@ fun () ->
  let older = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  let newer = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the newer attempt publishes its failure"
    true
    (Attempt.publish_execution_attempt_failure newer (Failure "newer"));
  Alcotest.(check bool)
    "the older attempt's answer is not published over it"
    false
    (Attempt.publish_execution_attempt_success older (`Assoc [ "marker", `String "older" ]));
  Alcotest.(check bool)
    "the older attempt's failure is not published over it"
    false
    (Attempt.publish_execution_attempt_failure older (Failure "older"));
  let surface = surface () in
  Alcotest.(check (option string))
    "the newer failure stands"
    (Some (Printexc.to_string (Failure "newer")))
    surface.last_error;
  Alcotest.(check bool) "no answer was recorded" true (Option.is_none surface.last_success_unix)
;;

(* The refresh loop publishes an attempt's exception from the attempt and the
   message of the window that ran out from [on_failure], both under one
   attempt. *)
let test_an_attempts_failure_message_follows_its_failure () =
  with_execution_surface
  @@ fun () ->
  let attempt = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
  Alcotest.(check bool)
    "the attempt publishes its failure"
    true
    (Attempt.publish_execution_attempt_failure attempt (Failure "the attempt"));
  Alcotest.(check bool)
    "the attempt publishes the message of its window"
    true
    (Attempt.publish_execution_attempt_failure_message attempt "the window ran out");
  Alcotest.(check (option string))
    "the message is the surface's"
    (Some "the window ran out")
    (surface ()).last_error
;;

let test_partial_observation_preserves_rows_and_hard_fences () =
  with_execution_surface (fun () ->
    let partial : Dashboard_execution.observation = {
      json = `Assoc ["marker", `String "readable partial rows"];
      next_deadline_unix = None;
      completeness = Dashboard_projection_read.Partial "actual unread Keeper"} in
    let attempt = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
    Alcotest.(check bool) "the rich actual partial observation is admitted" true
      (Attempt.publish_execution_observation attempt partial);
    Alcotest.(check (option string)) "actual partial rows replace the old body"
      (Some "readable partial rows") (published_marker ());
    Alcotest.(check (option (float 0.0))) "partial does not stamp a complete success" None
      (surface ()).last_success_unix;
    Alcotest.(check (option string)) "partial retains its original storage failure"
      (Some "actual unread Keeper") (surface ()).last_error;
    let older = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
    let complete = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
    Alcotest.(check bool) "a later full read recovers" true
      (Attempt.publish_execution_attempt_success complete (`Assoc ["marker", `String "recovered"]));
    Alcotest.(check bool) "an old partial cannot replace a newer success" false
      (Attempt.publish_execution_observation older partial);
    Alcotest.(check bool) "the same complete result cannot be degraded to partial" false
      (Attempt.publish_execution_observation complete partial);
    let retired = Attempt.begin_execution_attempt ~owner:execution_test_owner () in
    Attempt.invalidate execution_test_owner;
    Alcotest.(check bool) "explicit invalidation rejects old partial results" false
      (Attempt.publish_execution_observation retired partial))
;;

let test_lifecycle_patch_cannot_revive_invalidated_task_rows () =
  with_execution_surface (fun () ->
    let open Alcotest in
    let open Yojson.Safe.Util in
    let owner = Attempt.create_owner () in
    let surface () = Server_dashboard_http_cache.snapshot (Attempt.cache owner) in
    let keeper = `Assoc [ "name", `String "life";
      "status", `String "idle"; "phase", `String "running";
      "keepalive_running", `Bool true ] in
    let payload status =
      `Assoc [ "keepers", `List [keeper];
        "tasks", `List [`Assoc ["id", `String "task-1"; "status", `String status]] ]
    in
    let task_status () = (surface ()).json |> member "tasks" |> index 0 |> member "status" |> to_string in
    let current_body () = Yojson.Safe.to_string (surface ()).json in
    let patch () =
      Execution.patch_keeper_dependent_caches ~keeper_name:"life"
        ~event:(Keeper_lifecycle_events.Phase_event Keeper_state_machine.Paused)
    in
    let attempt = Attempt.begin_execution_attempt ~owner () in
    check bool "old Task status came from a real read" true
      (Attempt.publish_execution_attempt_success attempt (payload "claimed"));
    check (option int) "old Task observation was announced" (Some 1)
      (Attempt.record_publication ~owner (current_body ()));
    let old_json = (surface ()).json in
    Attempt.invalidate owner;
    let invalidated = Attempt.execution_publication_generation ~owner () in
    patch ();
    check bool "the patch does not stamp or alter old Task rows" true
      ((surface ()).json = old_json);
    check bool "an in-flight read under the old lifecycle is still fenced" true
      (Attempt.execution_publication_generation ~owner () > invalidated);
    let failed = Attempt.begin_execution_attempt ~owner () in
    check bool "the refresh failure is recorded" true
      (Attempt.publish_execution_attempt_failure_message failed "cannot read Task rows");
    check (option string) "the source fault remains visible" (Some "cannot read Task rows")
      (surface ()).last_error;
    check string "the old cached row remains retained for diagnostics" "claimed" (task_status ());
    check (option int) "a failure cannot announce the invalidated Task rows" None
      (Attempt.record_publication ~owner (current_body ()));
    let recovered = Attempt.begin_execution_attempt ~owner () in
    check bool "a real partial read with changed Task rows is admitted" true
      (Attempt.publish_execution_observation recovered {
        json = payload "done"; next_deadline_unix = None;
        completeness = Dashboard_projection_read.Partial "one Keeper was unreadable" });
    patch ();
    check string "the lifecycle patch acts on the new Keeper row" "paused"
      ((surface ()).json |> member "keepers" |> index 0 |> member "phase" |> to_string);
    check string "the recovered Task row reports its new status" "done" (task_status ());
    check (option string) "the patch preserves the partial read's fault" (Some "one Keeper was unreadable")
      (surface ()).last_error;
    check (option int) "the new partial observation can be announced" (Some 2)
      (Attempt.record_publication ~owner (current_body ())))
;;

let test_invalidation_retires_an_execution_body_during_preparation () =
  with_execution_surface (fun () ->
    let open Alcotest in
    let owner = Attempt.create_owner () in
    let surface () = Server_dashboard_http_cache.snapshot (Attempt.cache owner) in
    let seed label =
      let attempt = Attempt.begin_execution_attempt ~owner () in
      check bool "source observation is admitted" true
        (Attempt.publish_execution_attempt_success attempt (`Assoc ["marker", `String label]));
      Yojson.Safe.to_string (surface ()).json
    in
    let retired_body = seed "retired" in
    let prepared = ref false in
    let prepare body =
      prepared := true;
      Attempt.invalidate owner;
      Http_response_payload.prepare body
    in
    check (option int) "retired source cannot install its encoded body" None
      (Attempt.record_publication ~prepare ~owner retired_body);
    check bool "invalidation happened inside the real preparation boundary" true !prepared;
    let current_body = seed "current" in
    check (option int) "only the current body uses a publication sequence number" (Some 1)
      (Attempt.record_publication ~owner current_body))
;;

let test_execution_task_views () =
  let open Server_execution_task_view in
  let task id assignee = `Assoc [
    "id", `String id; "title", `String id; "status", `String "claimed";
    "assignee", `String assignee; "description", `String "long task body";
    "claimed_at", `String "today";
    "handoff_context", `Null; "contract", `Assoc [];
    "unanswered_rejection", `Assoc ["delivery", `String "delivered"] ] in
  let rows = [task "old" "other"; task "first" "　핀　"; task "second" "핀"] in
  let counts = `Assoc ["shown", `Int 3; "total", `Int 20] in
  let stale = `Assoc ["cache_state", `String "stale"; "stale_reason", `String "read failed"] in
  let keeper = `Assoc ["name", `String "핀"; "meta", `Assoc ["sandbox_profile", `String "ssh"; "other", `Int 1];
                       "turn_count", `Int 0] in
  let source = `Assoc ["tasks", `List rows; "task_counts", counts; "projection_diagnostics", stale;
                       "observer_instance_id", `String "owner"; "keepers", `List [keeper];
                       "candle", `Null; "execution_queue", `List rows] in
  let check view key expected = Alcotest.(check bool) key true
      (Json_util.assoc_member_opt key (project view source) = expected) in
  let member_rows view = match Json_util.assoc_member_opt "tasks" (project view source) with
    | Some (`List rows) -> rows | _ -> Alcotest.fail "lost tasks" in
  let linked = Assigned "핀" in
  Alcotest.(check (list string)) "linked rows retain window order"
    ["first"; "second"] (List.filter_map (Json_util.assoc_string_opt "id") (member_rows linked));
  check linked "task_counts" (Some counts);
  check linked "projection_diagnostics" (Some stale);
  check linked "observer_instance_id" (Some (`String "owner"));
  check linked "keepers" None;
  check (Assigned "absent") "tasks" (Some (`List []));
  let first view = List.hd (member_rows view) in
  Alcotest.(check bool) "Work keeps the supplied handoff, including null" true
    (Json_util.assoc_member_opt "handoff_context" (first Tasks) = Some `Null);
  Alcotest.(check bool) "Work strips lifecycle timestamps now served via GraphQL Query.tasks" true
    (Json_util.assoc_member_opt "claimed_at" (first Tasks) = None);
  Alcotest.(check bool) "Work keeps the unanswered rejection" true
    (Json_util.assoc_member_opt "unanswered_rejection" (first Tasks)
     = Some (`Assoc ["delivery", `String "delivered"]));
  Alcotest.(check bool) "a linked row is not given it" true
    (Json_util.assoc_member_opt "unanswered_rejection" (first linked) = None);
  Alcotest.(check bool) "Work keeps description" true
    (Json_util.assoc_member_opt "description" (first Tasks) = Some (`String "long task body"));
  Alcotest.(check bool) "view=tasks_summary maps to Tasks_summary" true
    (of_query ~view:(Some "tasks_summary") ~assignee:None = Some Tasks_summary);
  Alcotest.(check bool) "summary strips handoff_context" true
    (Json_util.assoc_member_opt "handoff_context" (first Tasks_summary) = None);
  Alcotest.(check bool) "summary strips description" true
    (Json_util.assoc_member_opt "description" (first Tasks_summary) = None);
  Alcotest.(check bool) "summary keeps unanswered_rejection for notifications" true
    (Json_util.assoc_member_opt "unanswered_rejection" (first Tasks_summary)
     = Some (`Assoc ["delivery", `String "delivered"]));
  Alcotest.(check bool) "retired view=planning returns None" true
    (of_query ~view:(Some "planning") ~assignee:None = None);
  check Tasks "keepers" None;
  check Tasks "candle" None;
  check Tasks "execution_queue" None;
  let failure = `Assoc ["error", `String "unavailable"] in
  Alcotest.(check bool) "missing tasks is still an error" true (project linked failure == failure)
;;

let test_prepared_planning_uses_the_observed_source () =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let old = Yojson.Safe.from_string "{\"tasks\":[]}" in
  let fresh = Yojson.Safe.from_string "{\"tasks\":[]}" in
  let entered, started = Eio.Promise.create () and release, resume = Eio.Promise.create () in
  let count = ref 0 in
  let view = Server_cached_read_http.create_view (fun source ->
    incr count;
    if source == old then begin Eio.Promise.resolve started (); Eio.Promise.await release end;
    Server_execution_task_view.project Tasks source) in
  let prepare = Server_cached_read_http.prepare_view view in
  let first = Eio.Fiber.fork_promise ~sw (fun () -> prepare old) in
  Eio.Promise.await entered;
  let concurrent = Eio.Fiber.fork_promise ~sw (fun () -> prepare old) in
  Eio.Fiber.yield ();
  let replacement = prepare fresh in
  Eio.Promise.resolve resume ();
  let first = Eio.Promise.await_exn first in
  Alcotest.(check bool) "concurrent readers share the old preparation" true
    (first == Eio.Promise.await_exn concurrent);
  Alcotest.(check bool) "equal JSON from another observation gets its own bytes" false
    (first == replacement);
  Alcotest.(check bool) "old completion cannot replace the new preparation" true
    (prepare fresh == replacement);
  Alcotest.(check int) "each source prepared once" 2 !count
;;

let test_prepared_planning_recovers_after_interruption () =
  Eio_main.run @@ fun _ ->
  let source = `Assoc ["tasks", `List []] in
  let count = ref 0 and entered, started = Eio.Promise.create () in
  let interrupted = Failure "interrupted preparation" in
  let view = Server_cached_read_http.create_view (fun source ->
    incr count;
    match !count with
    | 1 -> Eio.Promise.resolve started (); Eio.Fiber.await_cancel ()
    | 2 -> raise interrupted
    | _ -> Server_execution_task_view.project Tasks source) in
  let prepare () = Server_cached_read_http.prepare_view view source in
  Eio.Fiber.first (fun () -> ignore (prepare ())) (fun () -> Eio.Promise.await entered);
  Alcotest.check_raises "a failed preparation reaches this reader" interrupted (fun () -> ignore (prepare ()));
  let prepared = prepare () in
  Alcotest.(check bool) "retry succeeds and is retained" true (prepared == prepare ());
  Alcotest.(check int) "cancel, failure and recovery" 3 !count
;;

let test_prepared_planning_from_an_occupied_worker () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 3. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Executor_pool_ref.For_testing.with_pool pool @@ fun () ->
  let occupied, entered = Eio.Promise.create () and consult, resume = Eio.Promise.create () in
  let count = Atomic.make 0 in
  let view = Server_cached_read_http.create_view (fun s ->
    ignore (Atomic.fetch_and_add count 1); Server_execution_task_view.project Tasks s) in
  let source = `Assoc ["tasks", `List []] in
  let read () = Server_cached_read_http.prepare_view view source in
  let nested = Eio.Fiber.fork_promise ~sw (fun () ->
    Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
      Eio.Promise.resolve entered (); Eio.Promise.await consult; read ())) in
  Eio.Promise.await occupied;
  let queued = Eio.Fiber.fork_promise ~sw read in
  Alcotest.(check bool) "first request waits for the occupied worker" false (Eio.Promise.is_resolved queued);
  Eio.Promise.resolve resume ();
  Alcotest.(check bool) "worker and waiting reader obtain the same preparation" true
    (Eio.Promise.await_exn nested == Eio.Promise.await_exn queued);
  Alcotest.(check int) "one projection" 1 (Atomic.get count)
;;

let () =
  Alcotest.run
    "execution publication attempt"
    [ ( "attempt"
      , [ Alcotest.test_case "task views preserve scope, row ownership and TUI state" `Quick
            test_execution_task_views
        ; Alcotest.test_case "Tasks view prepares once per observed source" `Quick
            test_prepared_planning_uses_the_observed_source
        ; Alcotest.test_case "Tasks view retries cancelled and failed preparations" `Quick
            test_prepared_planning_recovers_after_interruption
        ; Alcotest.test_case "Tasks view can be prepared by the occupied worker" `Quick
            test_prepared_planning_from_an_occupied_worker
        ; Alcotest.test_case "lifecycle patch cannot revive invalidated Task rows" `Quick
            test_lifecycle_patch_cannot_revive_invalidated_task_rows
        ; Alcotest.test_case "invalidation retires a body during preparation" `Quick
            test_invalidation_retires_an_execution_body_during_preparation
        ; Alcotest.test_case "partial observation retains rows and hard fences" `Quick
            test_partial_observation_preserves_rows_and_hard_fences
        ; Alcotest.test_case
            "a published answer survives the attempt's own failure"
            `Quick
            test_a_published_answer_survives_its_attempts_own_failure
        ; Alcotest.test_case
            "an attempt that answered nothing publishes its failure"
            `Quick
            test_an_attempt_that_answered_nothing_publishes_its_failure
        ; Alcotest.test_case
            "an older attempt's failure does not replace a newer attempt's answer"
            `Quick
            test_an_older_attempts_failure_does_not_replace_a_newer_attempts_answer
        ; Alcotest.test_case
            "an older attempt's answer does not replace a newer attempt's answer"
            `Quick
            test_an_older_attempts_answer_does_not_replace_a_newer_attempts_answer
        ; Alcotest.test_case
            "a newer attempt's outcome follows an older attempt's answer"
            `Quick
            test_a_newer_attempts_outcome_follows_an_older_attempts_answer
        ; Alcotest.test_case
            "an attempt begun before an invalidation publishes nothing"
            `Quick
            test_an_attempt_begun_before_an_invalidation_publishes_nothing
        ; Alcotest.test_case
            "an older attempt's outcome does not replace a newer attempt's failure"
            `Quick
            test_an_older_attempts_outcome_does_not_replace_a_newer_attempts_failure
        ; Alcotest.test_case
            "an attempt's failure message follows its failure"
            `Quick
            test_an_attempts_failure_message_follows_its_failure
        ] )
    ]
;;
