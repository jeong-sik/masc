(** Tests for per-endpoint admission of concurrent provider requests.

    Each test uses a distinct base_url so schedulers registered by one test
    never leak into another — the admission registry is process-global by
    design and exposes no reset. *)

open Alcotest
open Llm_provider


let make_config
      ?(base_url = "http://admission.test:1")
      ?(api_key = "test-key")
      ?admission_account
      ?max_concurrent_requests
      ?admission_priority_run_limit
      ()
  =
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"admission-model"
    ~base_url
    ~request_path:"/v1/chat/completions"
    ~api_key
    ?admission_account
    ?max_concurrent_requests
    ?admission_priority_run_limit
    ()
;;

let take_first_seat first rest =
  Provider_admission.take_first_seat first (List.to_seq rest)
;;

(* The seat [source] gives without waiting: the refusal after it ends the
   search before anything queues. *)
let seat_now source =
  Provider_admission.take_first_seat_until ((), source) (Seq.return (Error ()))
  |> Result.map snd
  |> Result.to_option
;;

let test_no_declaration_runs_directly () =
  let config = make_config ~base_url:"http://undeclared.test:1" () in
  let hits = ref 0 in
  let out =
    Provider_admission.with_admission ~config (fun () ->
      incr hits;
      42)
  in
  check int "returns f's result" 42 out;
  check int "f ran exactly once" 1 !hits;
  check
    bool
    "no scheduler registered without a declaration"
    true
    (Option.is_none (Provider_admission.snapshot_for ~config))
;;

let record_max_seen ~in_flight ~max_seen =
  let now = Atomic.fetch_and_add in_flight 1 + 1 in
  let rec record () =
    let seen = Atomic.get max_seen in
    if now > seen && not (Atomic.compare_and_set max_seen seen now) then record ()
  in
  record ()
;;

let test_bounded_concurrency () =
  Eio_main.run
  @@ fun _env ->
  let config =
    make_config ~base_url:"http://bounded.test:1" ~max_concurrent_requests:2 ()
  in
  let in_flight = Atomic.make 0 in
  let max_seen = Atomic.make 0 in
  let job () =
    Provider_admission.with_admission ~config (fun () ->
      record_max_seen ~in_flight ~max_seen;
      (* Yield while holding the permit so competing fibers get their chance
         to over-admit if the bound were broken. *)
      Eio.Fiber.yield ();
      Eio.Fiber.yield ();
      Atomic.decr in_flight)
  in
  Eio.Fiber.all (List.init 8 (fun _ -> job));
  check int "every dispatch completed" 0 (Atomic.get in_flight);
  check bool "declared bound was contended" true (Atomic.get max_seen >= 2);
  check bool "declared bound was never exceeded" true (Atomic.get max_seen <= 2);
  match Provider_admission.snapshot_for ~config with
  | None -> fail "scheduler must be registered after admitted dispatches"
  | Some snap ->
    check int "all permits returned" 0 snap.Slot_scheduler.active;
    check int "no waiters left behind" 0 snap.Slot_scheduler.queue_length
;;

let test_identity_separates_api_keys () =
  Eio_main.run
  @@ fun _env ->
  let base_url = "http://identity.test:1" in
  let a = make_config ~base_url ~api_key:"key-a" ~max_concurrent_requests:1 () in
  let b = make_config ~base_url ~api_key:"key-b" ~max_concurrent_requests:1 () in
  let a_started, resolve_a_started = Eio.Promise.create () in
  let release_a, resolve_release_a = Eio.Promise.create () in
  Eio.Fiber.both
    (fun () ->
       Provider_admission.with_admission ~config:a (fun () ->
         Eio.Promise.resolve resolve_a_started ();
         Eio.Promise.await release_a))
    (fun () ->
       Eio.Promise.await a_started;
       (* If both keys shared one max=1 scheduler this would deadlock: a's
          permit is still held and nothing releases it until b completes. *)
       Provider_admission.with_admission ~config:b (fun () -> ());
       Eio.Promise.resolve resolve_release_a ())
;;

(* Neither declaration outranks the other, so keeping the one that dispatched
   first made the effective allowance a function of runtime order. It is a
   configuration error, and it is raised before the permit is taken. *)
let test_conflicting_declaration_is_rejected () =
  Eio_main.run
  @@ fun _env ->
  let base_url = "http://conflict.test:1" in
  let first = make_config ~base_url ~max_concurrent_requests:1 () in
  let second = make_config ~base_url ~max_concurrent_requests:5 () in
  Provider_admission.with_admission ~config:first (fun () -> ());
  let ran_under_conflict = ref false in
  List.iter
    (fun config ->
       match Provider_admission.with_admission ~config (fun () ->
         ran_under_conflict := true) with
       | () -> fail "every conflicting declaration must be rejected"
       | exception Invalid_argument _ -> ())
    [ second; second; make_config ~base_url ~max_concurrent_requests:3 () ];
  check bool "the body never ran" false !ran_under_conflict;
  let matching_ran = ref false in
  Provider_admission.with_admission ~config:first (fun () -> matching_ran := true);
  check bool "the matching declaration still dispatches" true !matching_ran;
  match Provider_admission.snapshot_for ~config:second with
  | None -> fail "scheduler must exist after first admitted dispatch"
  | Some snap ->
    check
      int
      "the rejected declaration did not resize the scheduler"
      1
      snap.Slot_scheduler.max_slots
;;

(* agent-core boundary: the conflict warning names the endpoint, and a custom base_url can
   carry userinfo or a `?token=`/`?password=` query credential. Assert the
   emitted diagnostic is routed through sanitize_url_for_log so no raw secret
   reaches the Diag sink, matching the sibling log sites in complete_common and
   complete_sync. *)
let test_conflict_error_sanitizes_base_url () =
  Eio_main.run
  @@ fun _env ->
  let base_url = "http://user:secret@leak.test:1/v1?token=abc" in
  let first = make_config ~base_url ~max_concurrent_requests:1 () in
  let second = make_config ~base_url ~max_concurrent_requests:5 () in
  Provider_admission.with_admission ~config:first (fun () -> ());
  let logged =
    match Provider_admission.with_admission ~config:second (fun () -> ()) with
    | () -> fail "a conflicting declaration must not be admitted"
    | exception Invalid_argument message -> message
  in
  check
    bool
    "the conflict names both declarations"
    true
    (Agent_core_strings.contains_substring ~needle:"max_concurrent_requests=1" ~haystack:logged
     && Agent_core_strings.contains_substring ~needle:"max_concurrent_requests=5" ~haystack:logged);
  check bool "sanitized host survives" true (Agent_core_strings.contains_substring ~needle:"leak.test:1" ~haystack:logged);
  check
    bool
    "userinfo credential is stripped from the message"
    false
    (Agent_core_strings.contains_substring ~needle:"secret" ~haystack:logged);
  check
    bool
    "query credential is stripped from the message"
    false
    (Agent_core_strings.contains_substring ~needle:"token=abc" ~haystack:logged)
;;

(* The priority run limit describes the endpoint as the permit count does:
   a second config that names the same endpoint with another limit is the
   same authoring error, refused before any permit is taken. *)
let test_a_different_priority_run_limit_is_a_conflict () =
  Eio_main.run
  @@ fun _env ->
  let base_url = "http://run-limit-conflict.test:1" in
  let first =
    make_config ~base_url ~max_concurrent_requests:2 ~admission_priority_run_limit:3 ()
  in
  let second = make_config ~base_url ~max_concurrent_requests:2 () in
  Provider_admission.with_admission ~config:first (fun () -> ());
  let ran = ref false in
  match Provider_admission.with_admission ~config:second (fun () -> ran := true) with
  | () -> fail "a declaration without the run limit was admitted"
  | exception Invalid_argument message ->
    check bool "the body never ran" false !ran;
    check
      bool
      "the conflict names the declared run limit"
      true
      (Agent_core_strings.contains_substring
         ~needle:"admission_priority_run_limit=3"
         ~haystack:message)
;;

let publish_agreed labelled =
  match Provider_admission.allowances_of_configs labelled with
  | Ok allowances -> Provider_admission.publish allowances
  | Error _ -> fail "the published configs should agree"
;;

(* Polls the identity's queue, bounded, until [count] requests wait on it. *)
let await_queued ~clock ~config count =
  let deadline = Eio.Time.now clock +. 10.0 in
  let rec loop () =
    match Provider_admission.snapshot_for ~config with
    | Some snapshot when snapshot.queue_length >= count -> ()
    | Some _ | None ->
      if Eio.Time.now clock > deadline
      then failf "%d requests never queued" count
      else (
        Eio.Time.sleep clock 0.001;
        loop ())
  in
  loop ()
;;

let account name =
  match Provider_config.Admission_account.of_string name with
  | Ok id -> id
  | Error detail -> fail detail
;;

let test_account_shares_ordinary_and_exact_capacity () =
  Eio_main.run @@ fun env ->
  let admitted ~pool ~url ~key =
    make_config ~admission_account:(account pool) ~base_url:url
      ~api_key:key ~max_concurrent_requests:1 ()
  in
  let old = admitted ~pool:"admission-test-team" ~url:"https://old.test" ~key:"first" in
  let rotated = admitted ~pool:"admission-test-team" ~url:"https://new.test" ~key:"rotated" in
  let other = admitted ~pool:"admission-test-independent" ~url:"https://other.test" ~key:"other" in
  let clock = Eio.Stdenv.clock env in
  publish_agreed [ "old", old; "new", rotated; "other", other ];
  let _, held = take_first_seat ((), Provider_admission.Endpoint_seats old) [] in
  Fun.protect ~finally:(fun () -> Provider_admission.release_seat held) (fun () ->
    check bool "an exact seat includes its original physical endpoint" false
      (Provider_admission.seat_is_of_endpoint held rotated);
    check bool "an exact candidate cannot take the same permit twice" true
      (Option.is_none (seat_now (Provider_admission.Endpoint_seats rotated)));
    (match seat_now (Provider_admission.Endpoint_seats other) with
     | Some other_seat -> Provider_admission.release_seat other_seat
     | None -> fail "an independent account should have a free seat");
    let ran = Atomic.make false in
    Eio.Fiber.both
      (fun () -> Provider_admission.with_admission ~config:rotated (fun () -> Atomic.set ran true))
      (fun () ->
        await_queued ~clock ~config:old 1;
        check bool "ordinary work waits behind the original key" false (Atomic.get ran);
        Provider_admission.release_seat held);
    check bool "ordinary work resumes after the seat is returned" true (Atomic.get ran))
;;

let test_legacy_holder_preserves_the_physical_ceiling () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let legacy = make_config ~base_url:"https://legacy-cap.test" ~max_concurrent_requests:1 () in
  let current = { legacy with admission_account = Some (account "physical-ceiling-test") } in
  let rotated = { current with api_key = Secret.of_string "rotated" } in
  let _, held = take_first_seat ((), Provider_admission.Endpoint_seats legacy) [] in
  Fun.protect ~finally:(fun () -> Provider_admission.release_seat held) (fun () ->
    check bool "a named exact call still respects the older endpoint holder" true
      (Option.is_none (seat_now (Provider_admission.Endpoint_seats current)));
    Eio.Fiber.both
      (fun () -> Provider_admission.with_admission ~config:current (fun () -> ()))
      (fun () ->
        await_queued ~clock ~config:legacy 1;
        (* The new account has room. Only the physical endpoint blocks
           this call. Raising before joining must leave the first waiter
           in place, and no permit or second waiter of our own. *)
        let exception Observed of Slot_scheduler.wait_snapshot in
        let on_wait = function
          | [ [ () ], snapshot ] -> raise (Observed snapshot)
          | _ -> fail "one blocked seat source"
        in
        let observe admission_class =
          let source = Provider_admission.Endpoint_seats { current with admission_class } in
          match Provider_admission.take_first_seat_until ~on_wait ((), source) Seq.empty with
          | exception Observed s ->
            check (triple int int int) "the physical holder and the existing waiter"
              (1, 1, 1) (s.usage.max_slots, s.usage.active, s.usage.queue_length);
            check (option int) "the scheduler uses strict order" None s.priority_run_limit;
            s.same_class
          | Ok (_, seat) ->
            Provider_admission.release_seat seat;
            fail "the physical endpoint was full"
          | Error _ -> fail "no refusing source"
        in
        check int "the standard line includes the existing request" 1 (observe Standard);
        check int "the background line excludes it" 0 (observe Background);
        check int "the failed observation added no waiter" 1
          (Option.get (Provider_admission.snapshot_for ~config:legacy)).queue_length;
        (match seat_now (Provider_admission.Endpoint_seats rotated) with
         | None -> fail "waiting on a physical endpoint must leave the shared account free"
         | Some seat -> Provider_admission.release_seat seat);
        Provider_admission.release_seat held));
  match Provider_admission.snapshot_for ~config:current with
  | Some snapshot -> check int "every account permit returned" 0 snapshot.active
  | None -> fail "expected an account scheduler"
;;

let test_background_turns_follow_shared_account () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let config = make_config ~base_url:"https://memory-turns.test"
      ~admission_account:(account "memory-turns") ~max_concurrent_requests:1
      ~admission_priority_run_limit:1 () in
  let memory = Slot_scheduler.create_background_flow () in
  let curator = Slot_scheduler.create_background_flow () in
  let shared = { config with admission_class = Admission_class.Background } in
  let other = { shared with api_key = Secret.of_string "another-key" } in
  let observed = ref [] in
  let offer binding = (), Provider_admission.Endpoint_seats binding in
  Eio.Switch.run (fun sw ->
    let enqueue count flow id first second =
      Eio.Fiber.fork ~sw (fun () ->
        let (), seat = Provider_admission.take_first_seat_until ~background_flow:flow
            (offer first) (Seq.return (Ok (offer second))) |> Result.get_ok in
        Fun.protect ~finally:(fun () -> Provider_admission.release_seat seat)
          (fun () -> observed := id :: !observed));
      await_queued ~clock ~config count
    in
    let foreground count id =
      Eio.Fiber.fork ~sw (fun () ->
        Provider_admission.with_admission ~config (fun () -> observed := id :: !observed));
      await_queued ~clock ~config count
    in
    Provider_admission.with_admission ~config (fun () ->
      enqueue 1 memory 1 shared other;
      enqueue 2 memory 2 other shared;
      enqueue 3 curator 3 shared other;
      foreground 4 4;
      foreground 5 5));
  check (list int) "one foreground grant per turn, one turn per producer"
    [4; 1; 5; 3; 2] (List.rev !observed);
  match Provider_admission.snapshot_for ~config:other with
  | Some usage -> check (pair int int) "no alias left behind" (0, 0) (usage.active, usage.queue_length)
  | None -> fail "expected a shared account"
;;

let test_exact_aliases_queue_once_on_their_shared_account () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let a = make_config ~base_url:"https://one-waiter.test"
      ~admission_account:(account "exact-waiter-test") ~max_concurrent_requests:1
      ~admission_priority_run_limit:3 () in
  let b = { a with api_key = Secret.of_string "another-key" } in
  let source name config = name, Provider_admission.Endpoint_seats config in
  let _, holder = take_first_seat (source "a" a) [] in
  let waits = ref [] in
  Fun.protect ~finally:(fun () -> Provider_admission.release_seat holder) (fun () ->
    Eio.Fiber.both
      (fun () ->
        let on_wait queues = waits := queues :: !waits in
        let name, seat = Provider_admission.take_first_seat_until ~on_wait
            (source "a" a) (Seq.return (Ok (source "b" b))) |> Result.get_ok in
        Fun.protect ~finally:(fun () -> Provider_admission.release_seat seat)
          (fun () -> check string "the first available candidate wins" "a" name))
      (fun () ->
        await_queued ~clock ~config:a 1;
        Eio.Fiber.yield ();
        (match Provider_admission.snapshot_for ~config:b with
         | Some snapshot -> check int "one request occupies one queue position" 1 snapshot.queue_length
         | None -> fail "expected shared queue");
        Provider_admission.release_seat holder));
  match !waits with
  | [[names, snapshot]] ->
    check (list string) "the aliases appear in one queue, in order" ["a"; "b"] names;
    check int "queue count precedes our own enqueue" 0 snapshot.usage.queue_length;
    check (option int) "the account's actual grant limit" (Some 3) snapshot.priority_run_limit
  | _ -> fail "expected one observation of the shared queue"
;;

(* Regression for the symmetric N..N+6 dual-scheduler livelock: when a legacy
   physical holder and a rotated-key account holder release in the same Eio
   wakeup batch while three grouped callers contend on the same account and
   physical endpoint, a caller that found the endpoint busy keeps it once
   granted and never returns to the account-first order, so all three callers
   make progress without spinning or emitting duplicate wait grants. *)
let test_dual_scheduler_livelock_with_admission () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let legacy =
    make_config ~base_url:"https://livelock-admission.test" ~max_concurrent_requests:1 ()
  in
  let current =
    { legacy with admission_account = Some (account "livelock-admission-account") }
  in
  let rotated = { current with api_key = Secret.of_string "rotated-key" } in
  let in_flight = Atomic.make 0 in
  let max_seen = Atomic.make 0 in
  let completed = Atomic.make 0 in
  let wait_grants = ref 0 in
  let remove_observer =
    Provider_admission.install_wait_observer (fun (wait : Provider_admission.wait) ->
      match wait.outcome with
      | Wait_granted -> incr wait_grants
      | Wait_expired -> fail "unbounded wait must not report expiration")
  in
  Fun.protect ~finally:remove_observer (fun () ->
    let _, legacy_seat =
      take_first_seat ((), Provider_admission.Endpoint_seats legacy) []
    in
    let all_done, resolve_all_done = Eio.Promise.create () in
    let run_caller () =
      Provider_admission.with_admission ~config:current (fun () ->
        record_max_seen ~in_flight ~max_seen;
        Eio.Fiber.yield ();
        Atomic.decr in_flight;
        if Atomic.fetch_and_add completed 1 + 1 = 3
        then Eio.Promise.resolve resolve_all_done ())
    in
    Eio.Switch.run @@ fun sw ->
    Eio.Switch.on_release sw (fun () -> Provider_admission.release_seat legacy_seat);
    Eio.Fiber.fork ~sw run_caller;
    Eio.Fiber.fork ~sw run_caller;
    await_queued ~clock ~config:legacy 2;
    let _, rotated_seat =
      take_first_seat ((), Provider_admission.Endpoint_seats rotated) []
    in
    Eio.Switch.on_release sw (fun () -> Provider_admission.release_seat rotated_seat);
    Eio.Fiber.fork ~sw run_caller;
    await_queued ~clock ~config:current 1;
    Provider_admission.release_seat legacy_seat;
    Provider_admission.release_seat rotated_seat;
    match Eio.Time.with_timeout clock 5.0 (fun () -> Ok (Eio.Promise.await all_done)) with
    | Ok () -> ()
    | Error `Timeout -> fail "dual-scheduler with_admission livelocked");
  check int "every caller completed" 3 (Atomic.get completed);
  check int "mutual exclusion held across callers" 1 (Atomic.get max_seen);
  check int "each queued caller reported one wait grant" 3 !wait_grants;
  (match Provider_admission.snapshot_for ~config:legacy with
   | Some snap ->
     check (pair int int) "physical scheduler drained" (0, 0) (snap.active, snap.queue_length)
   | None -> fail "expected physical scheduler");
  match Provider_admission.snapshot_for ~config:current with
  | Some snap ->
    check (pair int int) "account scheduler drained" (0, 0) (snap.active, snap.queue_length)
  | None -> fail "expected account scheduler"
;;

(* Regression for the exact Step N..N+6 state in [wait_for_first_seat]:
   [F1; F2] wait on physical [E] while [F3] waits on shared account [A], and
   legacy holder [L] and rotated holder [R] release in the same wakeup batch.
   With coordinated [E < A] completion, [F1] holds [E] while acquiring [A],
   [F3] yields [A] directly to [F1] and queues on [E], and all three callers
   complete in finite steps instead of alternating forever. *)
let test_dual_scheduler_livelock_take_first_seat () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let legacy =
    make_config ~base_url:"https://livelock-seat.test" ~max_concurrent_requests:1 ()
  in
  let current =
    { legacy with admission_account = Some (account "livelock-seat-account") }
  in
  let rotated = { current with api_key = Secret.of_string "rotated-key" } in
  let _, legacy_seat =
    take_first_seat ((), Provider_admission.Endpoint_seats legacy) []
  in
  let in_flight = Atomic.make 0 in
  let max_seen = Atomic.make 0 in
  let completed = Atomic.make 0 in
  let all_done, resolve_all_done = Eio.Promise.create () in
  let run_seat_caller () =
    let (), seat =
      take_first_seat ((), Provider_admission.Endpoint_seats current) []
    in
    Fun.protect
      ~finally:(fun () -> Provider_admission.release_seat seat)
      (fun () ->
        record_max_seen ~in_flight ~max_seen;
        Eio.Fiber.yield ();
        Atomic.decr in_flight;
        if Atomic.fetch_and_add completed 1 + 1 = 3
        then Eio.Promise.resolve resolve_all_done ())
  in
  (Eio.Switch.run @@ fun sw ->
   Eio.Switch.on_release sw (fun () -> Provider_admission.release_seat legacy_seat);
   Eio.Fiber.fork ~sw run_seat_caller;
   Eio.Fiber.fork ~sw run_seat_caller;
   await_queued ~clock ~config:legacy 2;
   let _, rotated_seat =
     take_first_seat ((), Provider_admission.Endpoint_seats rotated) []
   in
   Eio.Switch.on_release sw (fun () -> Provider_admission.release_seat rotated_seat);
   Eio.Fiber.fork ~sw run_seat_caller;
   await_queued ~clock ~config:current 1;
   Provider_admission.release_seat legacy_seat;
   Provider_admission.release_seat rotated_seat;
   match Eio.Time.with_timeout clock 5.0 (fun () -> Ok (Eio.Promise.await all_done)) with
   | Ok () -> ()
   | Error `Timeout -> fail "dual-scheduler take_first_seat livelocked");
  check int "every seat caller completed" 3 (Atomic.get completed);
  check int "mutual exclusion held across seat callers" 1 (Atomic.get max_seen);
  (match Provider_admission.snapshot_for ~config:legacy with
   | Some snap ->
     check (pair int int) "physical scheduler drained" (0, 0) (snap.active, snap.queue_length)
   | None -> fail "expected physical scheduler");
  match Provider_admission.snapshot_for ~config:current with
  | Some snap ->
    check (pair int int) "account scheduler drained" (0, 0) (snap.active, snap.queue_length)
  | None -> fail "expected account scheduler"
;;

(* Waits until [count] requests are queued on [current]'s account and on its
   physical endpoint together, wherever each of them stands. *)
let await_queued_in_pool ~clock ~current ~legacy count =
  let queued config =
    match Provider_admission.snapshot_for ~config with
    | Some (snapshot : Slot_scheduler.snapshot) -> snapshot.queue_length
    | None -> 0
  in
  let deadline = Eio.Time.now clock +. 10.0 in
  let rec loop () =
    if queued current + queued legacy < count
    then
      if Eio.Time.now clock > deadline
      then failf "%d requests never queued" count
      else (
        Eio.Time.sleep clock 0.001;
        loop ())
  in
  loop ()
;;

(* Another key holds the whole account while [max] ordinary requests and then
   a chat arrive on this key. The chat must run first: an ordinary request may
   not hold this key's endpoint while it waits for the account, which would
   keep the chat out of the account's queue. *)
let test_priority_runs_first_across_keys_of_one_account () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  List.iter
    (fun max ->
      let legacy =
        make_config
          ~base_url:(Printf.sprintf "https://priority-across-keys-%d.test" max)
          ~max_concurrent_requests:max
          ()
      in
      let current =
        { legacy with
          admission_account = Some (account (Printf.sprintf "priority-across-keys-%d" max))
        }
      in
      let rotated = { current with api_key = Secret.of_string "rotated-key" } in
      let held =
        List.init max (fun _ ->
          snd
            (take_first_seat
               ((), Provider_admission.Endpoint_seats rotated)
               []))
      in
      let release_held () = List.iter Provider_admission.release_seat held in
      let started = ref [] in
      let endpoint_free = ref false in
      let run name admission_class () =
        Provider_admission.with_admission ~config:{ current with admission_class } (fun () ->
          started := name :: !started;
          Eio.Fiber.yield ())
      in
      let ordinary = List.init max (fun i -> Printf.sprintf "standard-%d" (i + 1)) in
      (Eio.Switch.run @@ fun sw ->
       Eio.Switch.on_release sw release_held;
       List.iteri
         (fun i name ->
           Eio.Fiber.fork ~sw (run name Admission_class.Standard);
           await_queued_in_pool ~clock ~current ~legacy (i + 1))
         ordinary;
       Eio.Fiber.fork ~sw (run "chat" Admission_class.Priority);
       await_queued_in_pool ~clock ~current ~legacy (max + 1);
       (match
          seat_now (Provider_admission.Endpoint_seats legacy)
        with
        | Some seat ->
          endpoint_free := true;
          Provider_admission.release_seat seat
        | None -> ());
       release_held ());
      check
        (list string)
        (Printf.sprintf "max=%d: the chat starts first" max)
        ("chat" :: ordinary)
        (List.rev !started);
      check
        bool
        (Printf.sprintf "max=%d: waiting for the account leaves the endpoint free" max)
        true
        !endpoint_free)
    [ 1; 2; 4 ]
;;

(* [with_admission] and [take_first_seat] wait in the same account queue, so a
   [Priority] seat passes a [Background] request that arrived before it. *)
let test_priority_seat_passes_a_waiting_background_request () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let legacy =
    make_config ~base_url:"https://priority-seat.test" ~max_concurrent_requests:1 ()
  in
  let current = { legacy with admission_account = Some (account "priority-seat-account") } in
  let _, held =
    take_first_seat ((), Provider_admission.Endpoint_seats current) []
  in
  let started = ref [] in
  (Eio.Switch.run @@ fun sw ->
   Eio.Switch.on_release sw (fun () -> Provider_admission.release_seat held);
   Eio.Fiber.fork ~sw (fun () ->
     Provider_admission.with_admission
       ~config:{ current with admission_class = Admission_class.Background }
       (fun () -> started := "background" :: !started));
   await_queued_in_pool ~clock ~current ~legacy 1;
   Eio.Fiber.fork ~sw (fun () ->
     let (), seat =
       take_first_seat
         ( ()
         , Provider_admission.Endpoint_seats
             { current with admission_class = Admission_class.Priority } )
         []
     in
     started := "priority" :: !started;
     Provider_admission.release_seat seat);
   await_queued_in_pool ~clock ~current ~legacy 2;
   Provider_admission.release_seat held);
  check
    (list string)
    "the priority seat is granted first"
    [ "priority"; "background" ]
    (List.rev !started)
;;

let test_account_catalog_conflicts () =
  let first = make_config ~base_url:"https://account-check.test" ~api_key:"a"
      ~admission_account:(account "catalog-team") ~max_concurrent_requests:1 () in
  let mismatched = { first with api_key = Secret.of_string "b"; max_concurrent_requests = Some 2 } in
  (match Provider_admission.allowances_of_configs [ "first", first; "mismatched", mismatched ] with
   | Error [ { reason = Different_allowances; _ } ] -> ()
   | _ -> fail "a named account with two different allowances should be refused");
  List.iter (fun new_owner ->
    let split = { first with admission_account = new_owner } in
    match Provider_admission.allowances_of_configs [ "first", first; "split", split ] with
    | Error [ { reason = Different_account_assignments owners; _ } ] ->
      check (list string) "both conflicting bindings are reported" [ "first"; "split" ] (List.map fst owners)
    | _ -> fail "a physical credential must not split across two admission pools")
    [ None; Some (account "another-catalog-team") ]
;;

let test_configs_on_one_account_that_disagree_are_named () =
  let base_url = "http://disagreeing-allowances.test:1" in
  let four = make_config ~base_url ~max_concurrent_requests:4 () in
  let two = make_config ~base_url ~max_concurrent_requests:2 () in
  let undeclared = make_config ~base_url () in
  let other_account = make_config ~base_url ~api_key:"other-key" ~max_concurrent_requests:2 () in
  (match
     Provider_admission.allowances_of_configs
       [ "a", four; "b", undeclared; "c", other_account; "d", four ]
   with
   | Ok _ -> ()
   | Error _ -> fail "agreeing and undeclared configs should publish");
  match Provider_admission.allowances_of_configs [ "a", four; "b", two; "c", other_account ] with
  | Ok _ -> fail "two allowances on one account should be refused"
  | Error [ disagreement ] ->
    check
      (list string)
      "the disagreement names both configs"
      [ "a"; "b" ]
      (List.map fst disagreement.declarations)
  | Error disagreements -> failf "expected one disagreement, got %d" (List.length disagreements)
;;

(* Once an allowance is published, a request built from an older config on
   that account runs under the published allowance instead of raising. *)
let test_a_published_allowance_governs_requests_from_older_configs () =
  Eio_main.run
  @@ fun _env ->
  let base_url = "http://published-allowance.test:1" in
  let older = make_config ~base_url ~max_concurrent_requests:1 () in
  let published =
    make_config ~base_url ~max_concurrent_requests:3 ~admission_priority_run_limit:2 ()
  in
  Provider_admission.with_admission ~config:older (fun () -> ());
  publish_agreed [ "published", published ];
  (match Provider_admission.snapshot_for ~config:published with
   | Some snapshot -> check int "the scheduler takes the published permits" 3 snapshot.max_slots
   | None -> fail "the account's scheduler should exist");
  check
    int
    "an older config is admitted"
    7
    (Provider_admission.with_admission ~config:older (fun () -> 7))
;;

let test_raising_the_permits_admits_a_waiting_request_at_once () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let base_url = "http://raised-permits.test:1" in
  let one = make_config ~base_url ~max_concurrent_requests:1 () in
  let two = make_config ~base_url ~max_concurrent_requests:2 () in
  publish_agreed [ "one", one ];
  let release, resolve_release = Eio.Promise.create () in
  let admitted, resolve_admitted = Eio.Promise.create () in
  Eio.Fiber.all
    [ (fun () ->
        Provider_admission.with_admission ~config:one (fun () -> Eio.Promise.await release))
    ; (fun () ->
        Provider_admission.with_admission ~config:one (fun () ->
          Eio.Promise.resolve resolve_admitted ()))
    ; (fun () ->
        await_queued ~clock ~config:one 1;
        publish_agreed [ "two", two ];
        (match
           Eio.Time.with_timeout clock 5.0 (fun () -> Ok (Eio.Promise.await admitted))
         with
         | Ok () -> ()
         | Error `Timeout -> fail "the raised permit count should admit the waiting request");
        Eio.Promise.resolve resolve_release ())
    ]
;;

let test_lowering_the_permits_waits_for_holders_to_return () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let base_url = "http://lowered-permits.test:1" in
  let two = make_config ~base_url ~max_concurrent_requests:2 () in
  let one = make_config ~base_url ~max_concurrent_requests:1 () in
  publish_agreed [ "two", two ];
  let release_a, resolve_a = Eio.Promise.create () in
  let release_b, resolve_b = Eio.Promise.create () in
  let holding, resolve_holding = Eio.Promise.create () in
  let held = Atomic.make 0 in
  let waiter_ran = ref false in
  let hold release () =
    Provider_admission.with_admission ~config:two (fun () ->
      if Atomic.fetch_and_add held 1 = 1 then Eio.Promise.resolve resolve_holding ();
      Eio.Promise.await release)
  in
  Eio.Fiber.all
    [ hold release_a
    ; hold release_b
    ; (fun () ->
        Eio.Promise.await holding;
        Provider_admission.with_admission ~config:two (fun () -> waiter_ran := true))
    ; (fun () ->
        await_queued ~clock ~config:two 1;
        publish_agreed [ "one", one ];
        Eio.Promise.resolve resolve_a ();
        Eio.Time.sleep clock 0.05;
        check bool "one holder still holds the only permit" false !waiter_ran;
        Eio.Promise.resolve resolve_b ())
    ];
  check bool "the waiter ran once both holders returned" true !waiter_ran
;;

(* A request that meets a full endpoint reports its wait once, with the
   config's identity and class; one granted at once reports nothing, and
   nothing is reported once the observer is removed. *)
let test_a_queued_request_reports_its_wait () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let base_url = "http://queued-wait.test:1" in
  let config ?(admission_class = Admission_class.Standard) () =
    { (make_config ~base_url ~max_concurrent_requests:1 ()) with
      provider_id = Some "queued-wait-provider"
    ; admission_class
    }
  in
  let reports = ref [] in
  let remove =
    Provider_admission.install_wait_observer (fun (wait : Provider_admission.wait) ->
      reports := wait :: !reports)
  in
  Fun.protect
    ~finally:remove
    (fun () ->
       Provider_admission.with_admission ~config:(config ()) (fun () -> ());
       check int "a permit granted at once reports nothing" 0 (List.length !reports);
       let occupied, occupied_resolver = Eio.Promise.create () in
       let release, release_resolver = Eio.Promise.create () in
       Eio.Fiber.all
         [ (fun () ->
             Provider_admission.with_admission ~config:(config ()) (fun () ->
               Eio.Promise.resolve occupied_resolver ();
               Eio.Promise.await release))
         ; (fun () ->
             Eio.Promise.await occupied;
             Provider_admission.with_admission
               ~config:(config ~admission_class:Priority ())
               (fun () -> ()))
         ; (fun () ->
             Eio.Promise.await occupied;
             (match
                Provider_admission.with_admission_until
                  ~clock
                  ~deadline_at:(Eio.Time.now clock +. 0.05)
                  ~config:(config ())
                  (fun () -> ())
              with
              | Ok () -> fail "the bounded wait should expire while the permit is held"
              | Error `Permit_wait_expired -> ());
             Eio.Promise.resolve release_resolver ())
         ];
       let summary (wait : Provider_admission.wait) =
         ( Admission_class.to_string wait.admission_class
         , (match wait.outcome with
            | Wait_granted -> "granted"
            | Wait_expired -> "expired")
         , Option.is_some wait.waited_ms )
       in
       check
         (list (triple string string bool))
         "the expired standard wait, then the granted priority wait"
         [ "standard", "expired", true; "priority", "granted", true ]
         (List.rev_map summary !reports);
       List.iter
         (fun (wait : Provider_admission.wait) ->
            check (option string) "provider id" (Some "queued-wait-provider") wait.provider_id;
            check string "model" "admission-model" wait.model_id;
            check string "kind" "openai_compat" wait.kind)
         !reports;
       remove ();
       reports := [];
       let occupied, occupied_resolver = Eio.Promise.create () in
       let release, release_resolver = Eio.Promise.create () in
       Eio.Fiber.both
         (fun () ->
            Provider_admission.with_admission ~config:(config ()) (fun () ->
              Eio.Promise.resolve occupied_resolver ();
              Eio.Promise.await release))
         (fun () ->
            Eio.Promise.await occupied;
            Eio.Fiber.both
              (fun () -> Provider_admission.with_admission ~config:(config ()) (fun () -> ()))
              (fun () ->
                 Eio.Time.sleep clock 0.02;
                 Eio.Promise.resolve release_resolver ()));
       check int "no observer, no report" 0 (List.length !reports))
;;

(* A remover clears only its own installation, so an older install's
   remover cannot take away the observer installed after it. *)
let test_a_stale_remover_keeps_the_later_observer () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let config =
    make_config ~base_url:"http://stale-remover.test:1" ~max_concurrent_requests:1 ()
  in
  let first = ref 0
  and second = ref 0 in
  let remove_first = Provider_admission.install_wait_observer (fun _ -> incr first) in
  let remove_second = Provider_admission.install_wait_observer (fun _ -> incr second) in
  Fun.protect ~finally:remove_second (fun () ->
    remove_first ();
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         Eio.Fiber.both
           (fun () -> Provider_admission.with_admission ~config (fun () -> ()))
           (fun () ->
              Eio.Time.sleep clock 0.02;
              Eio.Promise.resolve release_resolver ())));
  check int "the replaced observer saw nothing" 0 !first;
  check int "the later observer saw the wait" 1 !second
;;

let reject_dispatch_transport : Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> fail "invalid declaration must never dispatch")
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ _ ->
        fail "invalid declaration must never dispatch")
  })
;;

let test_zero_declaration_rejected_before_dispatch () =
  Eio_main.run
  @@ fun env ->
  let config =
    make_config ~base_url:"http://invalid.test:1" ~max_concurrent_requests:0 ()
  in
  match
    (Complete.complete
      ~net:(Eio.Stdenv.net env)
      ~transport:reject_dispatch_transport
      ~config
      ~messages:[]
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_error.AcceptRejected { reason }) ->
    check
      bool
      "rejection names the offending field"
      true
      (Agent_core_strings.contains_substring ~needle:"max_concurrent_requests" ~haystack:reason)
  | Ok _ -> fail "expected AcceptRejected for max_concurrent_requests = 0"
  | Error _ -> fail "expected AcceptRejected, got a different error kind"
;;

let test_zero_priority_run_limit_rejected_before_dispatch () =
  Eio_main.run
  @@ fun env ->
  let config =
    make_config
      ~base_url:"http://invalid-run-limit.test:1"
      ~max_concurrent_requests:1
      ~admission_priority_run_limit:0
      ()
  in
  match
    (Complete.complete
      ~net:(Eio.Stdenv.net env)
      ~transport:reject_dispatch_transport
      ~config
      ~messages:[]
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_error.AcceptRejected { reason }) ->
    check
      bool
      "rejection names the offending field"
      true
      (Agent_core_strings.contains_substring
         ~needle:"admission_priority_run_limit"
         ~haystack:reason)
  | Ok _ -> fail "expected AcceptRejected for admission_priority_run_limit = 0"
  | Error _ -> fail "expected AcceptRejected, got a different error kind"
;;

let test_run_limit_without_max_rejected_before_dispatch () =
  Eio_main.run
  @@ fun env ->
  let config =
    make_config
      ~base_url:"http://run-limit-without-max.test:1"
      ~admission_priority_run_limit:3
      ()
  in
  match
    (Complete.complete
      ~net:(Eio.Stdenv.net env)
      ~transport:reject_dispatch_transport
      ~config
      ~messages:[]
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_error.AcceptRejected { reason }) ->
    check
      bool
      "rejection names the missing field"
      true
      (Agent_core_strings.contains_substring
         ~needle:"needs max_concurrent_requests"
         ~haystack:reason)
  | Ok _ -> fail "expected AcceptRejected for a run limit without max_concurrent_requests"
  | Error _ -> fail "expected AcceptRejected, got a different error kind"
;;

(* Wiring-level counterfactual: this goes through Complete.complete, so it
   fails if the with_admission call is ever removed from the dispatch path —
   unlike the module-level tests above, which would keep passing. *)
let test_complete_dispatch_is_admitted () =
  Eio_main.run
  @@ fun env ->
  let config =
    make_config ~base_url:"http://wired.test:1" ~max_concurrent_requests:2 ()
  in
  let in_flight = Atomic.make 0 in
  let max_seen = Atomic.make 0 in
  let counting_transport : Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun _ ->
          record_max_seen ~in_flight ~max_seen;
          Eio.Fiber.yield ();
          Eio.Fiber.yield ();
          Atomic.decr in_flight;
          { Llm_transport.response =
              Error
                (Http_error.NetworkError
                   { message = "test transport declines"; kind = Http_error.Unknown })
          ; latency_ms = None
          })
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ -> fail "sync test must not stream")
    })
  in
  let job () =
    ignore
      ((Complete.complete
         ~net:(Eio.Stdenv.net env)
         ~transport:counting_transport
         ~config
         ~messages:[]
         ())).Llm_provider.Completion_outcome.result
  in
  Eio.Fiber.all (List.init 6 (fun _ -> job));
  check int "every dispatch completed" 0 (Atomic.get in_flight);
  check bool "bound was contended" true (Atomic.get max_seen >= 2);
  check
    bool
    "Complete.complete respects the declared bound"
    true
    (Atomic.get max_seen <= 2)
;;

(* Call deadlines: [call_timeout_s] bounds the wait for a permit and the round
   trip after it as one span. Values are wide enough that a deadline which
   restarted after admission, or one that ignored the queue, lands clearly
   outside the asserted window. *)
let call_deadline_s = 1.0
let call_deadline_slack_s = 0.5

let slow_declining_transport ~clock ~on_dispatch ~provider_takes_s : Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync =
      (fun _ ->
        on_dispatch ();
        Eio.Time.sleep clock provider_takes_s;
        { Llm_transport.response =
            Error
              (Http_error.NetworkError
                 { message = "test transport declines"; kind = Http_error.Unknown })
        ; latency_ms = None
        })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> fail "sync test must not stream")
  })
;;

let within_call_deadline ~started ~clock =
  let elapsed = Eio.Time.now clock -. started in
  elapsed >= call_deadline_s && elapsed < call_deadline_s +. call_deadline_slack_s
;;

let test_call_deadline_ends_the_wait_for_a_permit () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    make_config ~base_url:"http://call-deadline-queue.test:1" ~max_concurrent_requests:1 ()
  in
  let release, resolve_release = Eio.Promise.create () in
  (* [Fiber.fork] runs the holder until it blocks, so it holds the only permit
     when the fork returns. *)
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () -> Eio.Promise.await release));
  let dispatched = ref false in
  let started = Eio.Time.now clock in
  (match
     (Complete.complete
       ~net:(Eio.Stdenv.net env)
       ~clock
       ~transport:
         (slow_declining_transport
            ~clock
            ~on_dispatch:(fun () -> dispatched := true)
            ~provider_takes_s:0.0)
       ~config
       ~messages:[]
       ~call_timeout_s:call_deadline_s
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_error.TimeoutError { phase = Http_error.Queue; message }) ->
     check
       bool
       "the message names the call deadline"
       true
       (Agent_core_strings.contains_substring ~needle:"call_timeout_s" ~haystack:message)
   | Error (Http_error.TimeoutError { phase; _ }) ->
     failf "the wait ended in phase %s, not Queue" (Http_error.timeout_phase_to_label phase)
   | Error _ | Ok _ -> fail "expected a queue timeout while the permit was held");
  check bool "the wait ended at the call deadline" true (within_call_deadline ~started ~clock);
  check bool "nothing was sent" false !dispatched;
  (match Provider_admission.snapshot_for ~config with
   | Some snapshot ->
     check int "the expired waiter left the queue" 0 snapshot.Slot_scheduler.queue_length;
     check int "the holder still has its permit" 1 snapshot.Slot_scheduler.active
   | None -> fail "the scheduler must be registered");
  Eio.Promise.resolve resolve_release ()
;;

(* The stream entry: the same held permit, and the admission bound is the
   only bound a stream call takes before its permit. The transport must not
   be reached; a stream that was never admitted has no stream budgets to
   spend. *)
let test_admission_deadline_ends_the_wait_for_a_stream_permit () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    make_config ~base_url:"http://admission-deadline-queue.test:1" ~max_concurrent_requests:1 ()
  in
  let release, resolve_release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () -> Eio.Promise.await release));
  let dispatched = ref false in
  let transport : Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> fail "stream test must not complete synchronously")
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ ->
          dispatched := true;
          Error
            (Http_error.NetworkError
               { message = "test transport declines"; kind = Http_error.Unknown }))
    })
  in
  let started = Eio.Time.now clock in
  (match
     (Complete.complete_stream
       ~net:(Eio.Stdenv.net env)
       ~clock
       ~admission_timeout_s:call_deadline_s
       ~transport
       ~config
       ~messages:[]
       ~on_event:(fun _ -> ())
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_error.TimeoutError { phase = Http_error.Queue; message }) ->
     check
       bool
       "the message names the admission deadline"
       true
       (Agent_core_strings.contains_substring ~needle:"admission_timeout_s" ~haystack:message);
     check
       bool
       "the failure reports the held permit after this waiter left"
       true
       (Agent_core_strings.contains_substring
          ~needle:"admission_snapshot=after_wait max_slots=1 active=1 available=0 queue_length=0"
          ~haystack:message)
   | Error (Http_error.TimeoutError { phase; _ }) ->
     failf "the wait ended in phase %s, not Queue" (Http_error.timeout_phase_to_label phase)
   | Error _ | Ok _ -> fail "expected a queue timeout while the permit was held");
  check bool "the wait ended at the admission deadline" true (within_call_deadline ~started ~clock);
  check bool "the stream was never dispatched" false !dispatched;
  (match Provider_admission.snapshot_for ~config with
   | Some snapshot ->
     check int "the expired waiter left the queue" 0 snapshot.Slot_scheduler.queue_length;
     check int "the holder still has its permit" 1 snapshot.Slot_scheduler.active
   | None -> fail "the scheduler must be registered");
  Eio.Promise.resolve resolve_release ()
;;

let test_call_deadline_bounds_the_round_trip_with_what_the_wait_left () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    make_config ~base_url:"http://call-deadline-rest.test:1" ~max_concurrent_requests:1 ()
  in
  (* The holder gives the permit up after 0.6 s; the provider then takes far
     longer than the call has left. A deadline restarted at admission would
     end near 1.6 s. *)
  let holder_keeps_permit_s = 0.6 in
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () ->
      Eio.Time.sleep clock holder_keeps_permit_s));
  let dispatched = ref false in
  let started = Eio.Time.now clock in
  (match
     (Complete.complete
       ~net:(Eio.Stdenv.net env)
       ~clock
       ~transport:
         (slow_declining_transport
            ~clock
            ~on_dispatch:(fun () -> dispatched := true)
            ~provider_takes_s:5.0)
       ~config
       ~messages:[]
       ~call_timeout_s:call_deadline_s
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; message }) ->
     check
       bool
       "the message names the call deadline"
       true
       (Agent_core_strings.contains_substring ~needle:"call_timeout_s" ~haystack:message)
   | Error (Http_error.TimeoutError { phase; _ }) ->
     failf
       "the round trip ended in phase %s, not Non_streaming_body"
       (Http_error.timeout_phase_to_label phase)
   | Error _ | Ok _ -> fail "expected the round trip to end at the call deadline");
  check bool "the request was sent once the permit came" true !dispatched;
  check bool "the whole call ended at the call deadline" true (within_call_deadline ~started ~clock)
;;

let test_a_narrower_body_deadline_fires_inside_the_call_deadline () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let config =
    make_config ~base_url:"http://call-deadline-nested.test:1" ~max_concurrent_requests:1 ()
  in
  let body_deadline_s = 0.2 in
  let started = Eio.Time.now clock in
  (match
     (Complete.complete
       ~net:(Eio.Stdenv.net env)
       ~clock
       ~transport:
         (slow_declining_transport ~clock ~on_dispatch:ignore ~provider_takes_s:5.0)
       ~config
       ~messages:[]
       ~body_timeout_s:body_deadline_s
       ~call_timeout_s:call_deadline_s
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; message }) ->
     check
       bool
       "the message names the body deadline that fired"
       true
       (Agent_core_strings.contains_substring ~needle:"body_timeout_s" ~haystack:message)
   | Error (Http_error.TimeoutError { phase; _ }) ->
     failf "ended in phase %s, not Non_streaming_body" (Http_error.timeout_phase_to_label phase)
   | Error _ | Ok _ -> fail "expected the body deadline to fire");
  check
    bool
    "the narrower bound fired first"
    true
    (Eio.Time.now clock -. started < call_deadline_s)
;;

(* The helper the sync completion and the count-tokens measurement share:
   one deadline over the permit wait and the work under it, each expiry
   named for the caller to phase. *)
let test_one_deadline_over_the_permit_wait_and_the_work () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    make_config ~base_url:"http://permit-and-work.test:1" ~max_concurrent_requests:1 ()
  in
  let deadline_at () = Eio.Time.now clock +. call_deadline_s in
  (* The permit is free: the work runs and outruns the deadline. *)
  let started = Eio.Time.now clock in
  (match
     Provider_admission.with_admission_and_work_until
       ~clock
       ~deadline_at:(deadline_at ())
       ~config
       (fun () -> Eio.Time.sleep clock (call_deadline_s *. 4.0))
   with
   | Error Provider_admission.Work_expired -> ()
   | Ok () -> fail "the work outran the deadline and was not cut"
   | Error
       ( Provider_admission.Permit_wait_expired
       | Provider_admission.Permit_granted_as_deadline_passed ) ->
     fail "a free permit was reported as a wait");
  check bool "the work was cut at the deadline" true (within_call_deadline ~started ~clock);
  (* The permit is held: the wait ends at the deadline and the work never runs. *)
  let release, resolve_release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () -> Eio.Promise.await release));
  let ran = ref false in
  let started = Eio.Time.now clock in
  (match
     Provider_admission.with_admission_and_work_until
       ~clock
       ~deadline_at:(deadline_at ())
       ~config
       (fun () -> ran := true)
   with
   | Error Provider_admission.Permit_wait_expired -> ()
   | Ok () -> fail "the work ran without the permit"
   | Error
       ( Provider_admission.Work_expired
       | Provider_admission.Permit_granted_as_deadline_passed ) ->
     fail "a held permit was reported as anything but a wait");
  check bool "the wait ended at the deadline" true (within_call_deadline ~started ~clock);
  check bool "the work never ran" false !ran;
  (match Provider_admission.snapshot_for ~config with
   | Some snapshot ->
     check int "the expired waiter left the queue" 0 snapshot.Slot_scheduler.queue_length;
     check int "the holder still has its permit" 1 snapshot.Slot_scheduler.active
   | None -> fail "the scheduler must be registered");
  Eio.Promise.resolve resolve_release ()
;;

(* What a bounded wait writes to its caller's cell: nothing when the permit
   is granted at once; [Waiting_for_permit] while it waits, then
   [Wait_settled_at] the instant the wait ended, however it ended -- granted
   late, expired, or cancelled from outside. A caller stands its watchdog
   down on the first and counts again from the second, so the second must
   come on every path, and before the work runs. *)
let test_a_bounded_wait_writes_its_callers_cell_on_every_path () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    make_config ~base_url:"http://wait-observer.test:1" ~max_concurrent_requests:1 ()
  in
  let wait = Atomic.make Provider_admission.Before_any_wait in
  let deadline_at () = Eio.Time.now clock +. call_deadline_s in
  let describe = function
    | Provider_admission.Before_any_wait -> "Before_any_wait"
    | Provider_admission.Waiting_for_permit -> "Waiting_for_permit"
    | Provider_admission.Wait_settled_at at -> Printf.sprintf "Wait_settled_at %.3f" at
  in
  (* A settle instant: after the wait began, and not after now. *)
  let check_settled ~label ~began_at =
    match Atomic.get wait with
    | Provider_admission.Wait_settled_at at ->
      let now = Eio.Time.now clock in
      if at < began_at || at > now
      then failf "%s: settled at %.3f, outside [%.3f, %.3f]" label at began_at now
    | other -> failf "%s: expected Wait_settled_at, got %s" label (describe other)
  in
  (* Granted at once: no wait, nothing written. *)
  (match
     Provider_admission.with_admission_until ~wait ~clock ~deadline_at:(deadline_at ()) ~config (fun () -> ())
   with
   | Ok () -> ()
   | Error `Permit_wait_expired -> fail "a free permit expired");
  check string "a permit granted at once is no wait" "Before_any_wait" (describe (Atomic.get wait));
  (* Held until released before the deadline: waited, then granted. The
     holder's release fiber reads the cell while the wait is on. *)
  let release, resolve_release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () -> Eio.Promise.await release));
  let seen_while_held = ref None in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Time.sleep clock (call_deadline_s /. 4.0);
    seen_while_held := Some (Atomic.get wait);
    Eio.Promise.resolve resolve_release ());
  let began_at = Eio.Time.now clock in
  let seen_by_the_work = ref None in
  (match
     Provider_admission.with_admission_until
       ~wait
       ~clock
       ~deadline_at:(deadline_at ())
       ~config
       (fun () -> seen_by_the_work := Some (Atomic.get wait))
   with
   | Ok () -> ()
   | Error `Permit_wait_expired -> fail "a permit released before the deadline expired");
  check
    (option string)
    "the cell said Waiting_for_permit while the permit was held"
    (Some "Waiting_for_permit")
    (Option.map describe !seen_while_held);
  (match !seen_by_the_work with
   | Some (Provider_admission.Wait_settled_at _) -> ()
   | Some other -> failf "the work ran with the cell at %s, not settled" (describe other)
   | None -> fail "the work did not run once the permit came");
  check_settled ~label:"granted late" ~began_at;
  (* Held past the deadline: waited, then expired. *)
  Atomic.set wait Provider_admission.Before_any_wait;
  let release, resolve_release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Provider_admission.with_admission ~config (fun () -> Eio.Promise.await release));
  let began_at = Eio.Time.now clock in
  (match
     Provider_admission.with_admission_until
       ~wait
       ~clock
       ~deadline_at:(deadline_at ())
       ~config
       (fun () -> fail "the work ran while the permit was held")
   with
   | Error `Permit_wait_expired -> ()
   | Ok () -> fail "a held permit was granted");
  check_settled ~label:"expired" ~began_at;
  (* Cancelled from outside while waiting: still settled. *)
  Atomic.set wait Provider_admission.Before_any_wait;
  let began_at = Eio.Time.now clock in
  (match
     Eio.Fiber.first
       (fun () ->
          match
            Provider_admission.with_admission_until
              ~wait
              ~clock
              ~deadline_at:(deadline_at ())
              ~config
              (fun () -> fail "the work ran while the permit was held")
          with
          | Ok () | Error `Permit_wait_expired -> `Wait_ended)
       (fun () ->
          Eio.Time.sleep clock (call_deadline_s /. 4.0);
          `Cancelled_from_outside)
   with
   | `Cancelled_from_outside -> ()
   | `Wait_ended -> fail "the wait ended before the outside cancel");
  check_settled ~label:"cancelled from outside" ~began_at;
  Eio.Promise.resolve resolve_release ()
;;

(* Seats taken before the work: each test names its own endpoints. *)
let seat_config base_url = make_config ~base_url ~max_concurrent_requests:1 ()

(* The seats of one endpoint, as a walk names them. *)
let endpoint config = Provider_admission.Endpoint_seats config

let active config =
  match Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.Slot_scheduler.active
  | None -> 0
;;

let queued config =
  match Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.Slot_scheduler.queue_length
  | None -> 0
;;

let test_offer_holds_both_limits_and_is_returned_on_every_exit () =
  Eio_main.run @@ fun _ ->
  let module A = Provider_admission in
  let physical = seat_config "http://first-offer.test:1" in
  let config = { physical with admission_account = Some (account "first-offer") } in
  let sibling = { config with api_key = Secret.of_string "other" } in
  let granted f =
    match A.if_available ~config f with
    | Ok value -> value
    | Error `Busy -> fail "the previous permit was not returned"
  in
  let blocked target =
    match A.if_available ~config:target (fun _ -> fail "a full permit was given twice") with
    | Ok () -> fail "the account was full"
    | Error `Busy -> check int "nothing enqueued" 0 (queued target)
  in
  A.with_admission ~config:physical (fun () ->
    blocked config;
    check int "the unavailable endpoint gave back the account" 0 (active config));
  let invalid f =
    match f () with
    | () -> fail "an invalid permit was accepted"
    | exception Invalid_argument _ -> ()
  in
  let unused = granted Fun.id in
  invalid (fun () -> A.with_admission ~config ~offer:unused (fun () -> ()));
  granted (fun offer ->
    invalid (fun () -> A.with_admission ~config:sibling ~offer (fun () -> ())));
  let exception Interrupted in
  (match granted (fun offer -> A.with_admission ~config ~offer (fun () ->
           blocked physical;
           blocked sibling;
           raise Interrupted)) with
   | () -> fail "the failure disappeared"
   | exception Interrupted -> ());
  granted (fun offer ->
    A.with_admission ~config ~offer (fun () -> blocked config);
    check (pair int int) "released before the offer scope ends" (0, 0) (active physical, active config);
    invalid (fun () -> A.with_admission ~config ~offer (fun () -> ())))
;;

let test_a_stream_uses_the_offered_permit_until_transport_returns () =
  Eio_main.run @@ fun env ->
  let config = seat_config "http://offer-stream.test:1" in
  let prepared = Complete.prepare_request ~config ~messages:[ Types.user_msg "answer" ] () in
  let serialized =
    match Complete.admit_request_body ~stream:true prepared with
    | Ok request -> request
    | Error _ -> fail "the sample stream request failed validation"
  in
  let started = ref false in
  let transport = Llm_transport.custom
      { complete_sync = (fun _ -> fail "a stream was sent as an ordinary request")
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ ->
          started := true;
          check (pair int int) "one permit for the stream" (1, 0) (active config, queued config);
          Error (Http_error.NetworkError { message = "declined"; kind = Http_error.Unknown }))
      }
  in
  match Provider_admission.if_available ~config (fun offer ->
          Complete.complete_stream_serialized ~net:env#net ~clock:env#clock
            ~admission_timeout_s:call_deadline_s ~transport ~offer serialized ~on_event:ignore ()) with
  | Error `Busy -> fail "an empty endpoint was busy"
  | Ok outcome ->
    check bool "dispatched without queueing for the permit again" true !started;
    (match outcome.result with
     | Error (Http_error.NetworkError _) -> ()
     | _ -> fail "the transport result was replaced");
    check (pair int int) "nothing held after the transport error" (0, 0) (active config, queued config)
;;

let test_a_seat_is_taken_at_the_first_endpoint_free_now () =
  Eio_main.run
  @@ fun _env ->
  let a = seat_config "http://seat-first-free-a.test:1" in
  let b = seat_config "http://seat-first-free-b.test:1" in
  let index_a, seat_a = take_first_seat (0, endpoint a) [ 1, endpoint b ] in
  check int "the first endpoint has a free permit" 0 index_a;
  let index_b, seat_b = take_first_seat (0, endpoint a) [ 1, endpoint b ] in
  check int "a full first endpoint is passed for a free one" 1 index_b;
  check int "nothing queued on the full endpoint" 0 (queued a);
  Provider_admission.release_seat seat_a;
  Provider_admission.release_seat seat_b;
  check (pair int int) "both permits returned" (0, 0) (active a, active b)
;;

let test_an_endpoint_without_a_declaration_gives_a_seat_at_once () =
  Eio_main.run
  @@ fun _env ->
  let a = seat_config "http://seat-undeclared-a.test:1" in
  let undeclared = make_config ~base_url:"http://seat-undeclared-u.test:1" () in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let index, seat = take_first_seat (0, endpoint a) [ 1, endpoint undeclared ] in
  check int "the endpoint without a declaration" 1 index;
  check int "nothing queued on the full endpoint" 0 (queued a);
  Provider_admission.release_seat seat;
  Provider_admission.release_seat seat_a;
  check int "the held permit returned" 0 (active a)
;;

let test_a_full_walk_waits_in_every_queue_and_keeps_the_first_permit () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let a = seat_config "http://seat-every-queue-a.test:1" in
  let b = seat_config "http://seat-every-queue-b.test:1" in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let _, seat_b = take_first_seat (0, endpoint b) [] in
  let taken =
    Eio.Fiber.pair
      (fun () -> take_first_seat (0, endpoint a) [ 1, endpoint b ])
      (fun () ->
        await_queued ~clock ~config:a 1;
        await_queued ~clock ~config:b 1;
        Provider_admission.release_seat seat_b)
    |> fst
  in
  let index, seat = taken in
  check int "the endpoint that freed first" 1 index;
  check int "the wait left the other queue" 0 (queued a);
  check (pair int int) "one permit on each endpoint" (1, 1) (active a, active b);
  Provider_admission.release_seat seat;
  Provider_admission.release_seat seat_a;
  check (pair int int) "every permit returned" (0, 0) (active a, active b)
;;

(* Two slots of one lane can name the same account. The walk then stands in
   that account's queue twice; one stand takes the freed permit and the other
   leaves the queue without a second permit. *)

let test_a_permit_granted_after_the_first_goes_back () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let a = seat_config "http://seat-second-grant-a.test:1" in
  let b = seat_config "http://seat-second-grant-b.test:1" in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let _, seat_b = take_first_seat (0, endpoint b) [] in
  let taken =
    Eio.Fiber.pair
      (fun () -> take_first_seat (0, endpoint a) [ 1, endpoint b ])
      (fun () ->
        await_queued ~clock ~config:a 1;
        await_queued ~clock ~config:b 1;
        (* Both grants are made before the waiting fibers run again. *)
        Provider_admission.release_seat seat_a;
        Provider_admission.release_seat seat_b)
    |> fst
  in
  let _, seat = taken in
  check int "one permit held across both endpoints" 1 (active a + active b);
  check (pair int int) "nothing left queued" (0, 0) (queued a, queued b);
  Provider_admission.release_seat seat;
  check (pair int int) "every permit returned" (0, 0) (active a, active b)
;;

let test_a_cancelled_seat_wait_leaves_nothing_held_or_queued () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let a = seat_config "http://seat-cancelled-a.test:1" in
  let b = seat_config "http://seat-cancelled-b.test:1" in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let _, seat_b = take_first_seat (0, endpoint b) [] in
  let outcome =
    Eio.Fiber.first
      (fun () ->
        let (_ : int * Provider_admission.seat) =
          take_first_seat (0, endpoint a) [ 1, endpoint b ]
        in
        `Seated)
      (fun () ->
        await_queued ~clock ~config:a 1;
        await_queued ~clock ~config:b 1;
        `Cancelled_the_wait)
  in
  check bool "the wait was cancelled" true (outcome = `Cancelled_the_wait);
  check (pair int int) "nothing left queued" (0, 0) (queued a, queued b);
  Provider_admission.release_seat seat_a;
  Provider_admission.release_seat seat_b;
  check (pair int int) "every permit returned" (0, 0) (active a, active b)
;;

let test_returning_a_seat_twice_returns_it_once () =
  Eio_main.run
  @@ fun _env ->
  let a = seat_config "http://seat-returned-twice.test:1" in
  let _, seat = take_first_seat (0, endpoint a) [] in
  Provider_admission.release_seat seat;
  Provider_admission.release_seat seat;
  check int "the permit returned once" 0 (active a);
  let _, again = take_first_seat (0, endpoint a) [] in
  check int "the permit can be taken again" 1 (active a);
  Provider_admission.release_seat again
;;

(* A scheduler the caller owns, such as one official client account. *)
let owned_scheduler () = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None

let scheduler_source scheduler =
  Provider_admission.Scheduler_seats
    { scheduler; admission_class = Admission_class.Standard }
;;

let owned_active scheduler = (Slot_scheduler.snapshot scheduler).Slot_scheduler.active

let await_owned_queued ~clock scheduler count =
  let deadline = Eio.Time.now clock +. 10.0 in
  let rec loop () =
    if (Slot_scheduler.snapshot scheduler).Slot_scheduler.queue_length >= count
    then ()
    else if Eio.Time.now clock > deadline
    then failf "%d requests never queued on the owned scheduler" count
    else (
      Eio.Time.sleep clock 0.001;
      loop ())
  in
  loop ()
;;

let test_a_full_endpoint_is_passed_for_a_free_owned_scheduler () =
  Eio_main.run
  @@ fun _env ->
  let a = seat_config "http://seat-owned-pass-a.test:1" in
  let owned = owned_scheduler () in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let index, seat =
    take_first_seat (0, endpoint a) [ 1, scheduler_source owned ]
  in
  check int "the owned scheduler with a free permit" 1 index;
  check int "nothing queued on the full endpoint" 0 (queued a);
  check int "the permit counts on the owned scheduler" 1 (owned_active owned);
  Provider_admission.release_seat seat;
  Provider_admission.release_seat seat_a;
  check (pair int int) "every permit returned" (0, 0) (active a, owned_active owned)
;;

let test_a_full_walk_takes_the_first_permit_of_an_endpoint_or_an_owned_scheduler () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let a = seat_config "http://seat-owned-wait-a.test:1" in
  let owned = owned_scheduler () in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let _, held_owned = take_first_seat (1, scheduler_source owned) [] in
  let taken =
    Eio.Fiber.pair
      (fun () ->
        take_first_seat (0, endpoint a) [ 1, scheduler_source owned ])
      (fun () ->
        await_queued ~clock ~config:a 1;
        await_owned_queued ~clock owned 1;
        Provider_admission.release_seat held_owned)
    |> fst
  in
  let index, seat = taken in
  check int "the owned scheduler freed first" 1 index;
  check int "the wait left the endpoint queue" 0 (queued a);
  check (pair int int) "one permit on each source" (1, 1) (active a, owned_active owned);
  Provider_admission.release_seat seat;
  Provider_admission.release_seat seat_a;
  check (pair int int) "every permit returned" (0, 0) (active a, owned_active owned)
;;

let test_undemanded_sources_are_not_resolved () =
  let first = owned_scheduler () and next = owned_scheduler () in
  let never () = fail "resolved a source beyond the chosen seat" in
  let a = "first", scheduler_source first and b = "next", scheduler_source next in
  let owner, held = Provider_admission.take_first_seat a never in
  check string "first is free" "first" owner;
  Fun.protect ~finally:(fun () -> Provider_admission.release_seat held) (fun () ->
    let owner, taken = Provider_admission.take_first_seat a (Seq.cons b never) in
    check string "first full, second free" "next" owner;
    Provider_admission.release_seat taken;
    let stop = Seq.cons (Error "before dispatch") never in
    let on_wait _ = fail "a refusal cannot be reported as a wait" in
    (match Provider_admission.take_first_seat_until ~on_wait a stop with
     | Ok (_, unexpected) ->
       Provider_admission.release_seat unexpected;
       fail "a refusal cannot acquire a later permit"
     | Error reason -> check string "typed stop" "before dispatch" reason);
    check int "the earlier permit is still occupied" 1 (owned_active first);
    check int "no waiter remains after refusal" 0 (Slot_scheduler.snapshot first).Slot_scheduler.queue_length;
    check int "second permit returned" 0 (owned_active next))
;;

let test_a_seat_knows_the_endpoint_that_gave_it () =
  Eio_main.run
  @@ fun _env ->
  let a = seat_config "http://seat-of-endpoint-a.test:1" in
  let b = seat_config "http://seat-of-endpoint-b.test:1" in
  let undeclared = make_config ~base_url:"http://seat-of-endpoint-u.test:1" () in
  let owned = owned_scheduler () in
  let _, seat_a = take_first_seat (0, endpoint a) [] in
  let _, seat_u = take_first_seat (0, endpoint undeclared) [] in
  let _, seat_owned = take_first_seat (0, scheduler_source owned) [] in
  check bool "a's seat is a's" true (Provider_admission.seat_is_of_endpoint seat_a a);
  check bool "a's seat is not b's" false (Provider_admission.seat_is_of_endpoint seat_a b);
  check
    bool
    "an endpoint without a declaration gives the seat that holds nothing"
    true
    (Provider_admission.seat_is_of_endpoint seat_u undeclared);
  check
    bool
    "the seat that holds nothing is not a declared endpoint's"
    false
    (Provider_admission.seat_is_of_endpoint seat_u a);
  check
    bool
    "an owned scheduler's seat is no endpoint's"
    false
    (Provider_admission.seat_is_of_endpoint seat_owned a);
  List.iter Provider_admission.release_seat [ seat_a; seat_u; seat_owned ];
  check (pair int int) "every permit returned" (0, 0) (active a, owned_active owned)
;;

let () =
  run
    "provider_admission"
    [ ( "admission"
      , [ test_case
            "no declaration runs directly"
            `Quick
            test_no_declaration_runs_directly
        ; test_case "bounded concurrency" `Quick test_bounded_concurrency
        ; test_case "a one-use offer holds the account and endpoint until return" `Quick
            test_offer_holds_both_limits_and_is_returned_on_every_exit
        ; test_case "a stream uses its offer once, including on transport failure" `Quick
            test_a_stream_uses_the_offered_permit_until_transport_returns
        ; test_case "one account shares the same permit across endpoint and key rotation" `Quick
            test_account_shares_ordinary_and_exact_capacity
        ; test_case "an older physical holder does not reserve the shared account" `Quick
            test_legacy_holder_preserves_the_physical_ceiling
        ; test_case "several Exact aliases occupy one account queue position" `Quick
            test_exact_aliases_queue_once_on_their_shared_account
        ; test_case "a chat runs first across the keys of one account" `Quick
            test_priority_runs_first_across_keys_of_one_account
        ; test_case "a priority seat passes a waiting background request" `Quick
            test_priority_seat_passes_a_waiting_background_request
        ; test_case "shared account rotates background producers under foreground load"
            `Quick test_background_turns_follow_shared_account
        ; test_case "dual-scheduler with_admission does not livelock across simultaneous releases"
            `Quick
            test_dual_scheduler_livelock_with_admission
        ; test_case "dual-scheduler take_first_seat does not livelock across simultaneous releases"
            `Quick
            test_dual_scheduler_livelock_take_first_seat
        ; test_case "conflicting account declarations fail before publication" `Quick
            test_account_catalog_conflicts
        ; test_case "api keys admit independently" `Quick test_identity_separates_api_keys
        ; test_case
            "conflicting declaration is rejected"
            `Quick
            test_conflicting_declaration_is_rejected
        ; test_case
            "conflict error sanitizes base_url"
            `Quick
            test_conflict_error_sanitizes_base_url
        ; test_case
            "a different priority run limit is a conflict"
            `Quick
            test_a_different_priority_run_limit_is_a_conflict
        ; test_case
            "configs on one account that disagree are named"
            `Quick
            test_configs_on_one_account_that_disagree_are_named
        ; test_case
            "a published allowance governs requests from older configs"
            `Quick
            test_a_published_allowance_governs_requests_from_older_configs
        ; test_case
            "raising the permits admits a waiting request at once"
            `Quick
            test_raising_the_permits_admits_a_waiting_request_at_once
        ; test_case
            "lowering the permits waits for holders to return"
            `Quick
            test_lowering_the_permits_waits_for_holders_to_return
        ; test_case
            "a queued request reports its wait"
            `Quick
            test_a_queued_request_reports_its_wait
        ; test_case
            "a stale remover keeps the later observer"
            `Quick
            test_a_stale_remover_keeps_the_later_observer
        ; test_case
            "zero declaration rejected before dispatch"
            `Quick
            test_zero_declaration_rejected_before_dispatch
        ; test_case
            "zero priority run limit rejected before dispatch"
            `Quick
            test_zero_priority_run_limit_rejected_before_dispatch
        ; test_case
            "a run limit without max_concurrent_requests is rejected before dispatch"
            `Quick
            test_run_limit_without_max_rejected_before_dispatch
        ; test_case
            "Complete.complete dispatch is admitted"
            `Quick
            test_complete_dispatch_is_admitted
        ] )
    ; ( "seat"
      , [ test_case "an acquired seat or refusal ends source resolution" `Quick
            test_undemanded_sources_are_not_resolved
        ; test_case
            "a seat is taken at the first endpoint free now"
            `Quick
            test_a_seat_is_taken_at_the_first_endpoint_free_now
        ; test_case
            "an endpoint without a declaration gives a seat at once"
            `Quick
            test_an_endpoint_without_a_declaration_gives_a_seat_at_once
        ; test_case
            "a full walk waits in every queue and keeps the first permit"
            `Quick
            test_a_full_walk_waits_in_every_queue_and_keeps_the_first_permit
        ; test_case
            "a permit granted after the first goes back"
            `Quick
            test_a_permit_granted_after_the_first_goes_back
        ; test_case
            "a cancelled seat wait leaves nothing held or queued"
            `Quick
            test_a_cancelled_seat_wait_leaves_nothing_held_or_queued
        ; test_case
            "returning a seat twice returns it once"
            `Quick
            test_returning_a_seat_twice_returns_it_once
        ; test_case
            "a full endpoint is passed for a free owned scheduler"
            `Quick
            test_a_full_endpoint_is_passed_for_a_free_owned_scheduler
        ; test_case
            "a full walk takes the first permit of an endpoint or an owned scheduler"
            `Quick
            test_a_full_walk_takes_the_first_permit_of_an_endpoint_or_an_owned_scheduler
        ; test_case
            "a seat knows the endpoint that gave it"
            `Quick
            test_a_seat_knows_the_endpoint_that_gave_it
        ] )
    ; ( "call_deadline"
      , [ test_case
            "ends the wait for a permit"
            `Quick
            test_call_deadline_ends_the_wait_for_a_permit
        ; test_case
            "bounds the round trip with what the wait left"
            `Quick
            test_call_deadline_bounds_the_round_trip_with_what_the_wait_left
        ; test_case
            "a narrower body deadline fires inside it"
            `Quick
            test_a_narrower_body_deadline_fires_inside_the_call_deadline
        ; test_case
            "the admission deadline ends the wait for a stream permit"
            `Quick
            test_admission_deadline_ends_the_wait_for_a_stream_permit
        ; test_case
            "one deadline over the permit wait and the work"
            `Quick
            test_one_deadline_over_the_permit_wait_and_the_work
        ; test_case
            "a bounded wait writes its caller's cell on every path"
            `Quick
            test_a_bounded_wait_writes_its_callers_cell_on_every_path
        ] )
    ]
;;
