(* One Keeper's writer (RFC librarian-call-only-proposes §8.6, §9): the fiber
   that boots the store, answers what arrives in the order it arrived, holds
   the lock for as long as it lives, and ends when its Keeper is gone. A
   writer that has ended says so and does nothing with what it is sent. *)

open Alcotest
module Writer = Masc.Librarian_writer
module Machine = Masc.Librarian_machine
module Store = Masc.Librarian_store
module Log = Masc.Librarian_log
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Envelope = Masc.Librarian_envelope
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects
module Notifications = Masc.Keeper_memory_commit_notifications

let keeper_id = "keeper-a"

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 4
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let new_place () : Machine.place =
  { memory_dir = Filename.temp_dir "memory" ""
  ; turns_dir = Filename.temp_dir "turns" ""
  ; keeper_id
  }
;;

let start_turn_log (place : Machine.place) =
  match
    Turn_store.append
      ~path:(Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id)
      ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> ()
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

let started_place () =
  let place = new_place () in
  start_turn_log place;
  place
;;

let stop_text : Store.stop -> string = function
  | Log_diverged _ -> "diverged"
  | Memory_unreadable -> "memory unreadable"
  | Log_unreadable -> "log unreadable"
  | Store_unwritable -> "store unwritable"
  | Raised { detail } -> "raised: " ^ detail
;;

let status_text writer =
  match Writer.status writer with
  | Booting -> "booting"
  | Open (Started _) -> "open at its start"
  | Open (Committed { seq; _ }) -> Printf.sprintf "open at commit %d" seq
  | Stopped stop -> "stopped: " ^ stop_text stop
  | Retired -> "retired"
;;

let unavailable_text : Machine.unavailable -> string = function
  | Store_stopped stop -> "the store is stopped: " ^ stop_text stop
  | Writers_closed -> "writers closed"
  | Keeper_retired -> "the keeper is retired"
;;

let ended = "the writer ended"

let write_text : Machine.write_answer Writer.asked -> string = function
  | Ended -> ended
  | Answered (Written line) -> Printf.sprintf "written as commit %d" line.seq
  | Answered Already_held -> "already held"
  | Answered Already_done -> "already done"
  | Answered (Recovery_required _) -> "needs recovery"
  | Answered Already_absent -> "already absent"
  | Answered (Refused refusal) -> "refused: " ^ Direct.refusal_kind refusal
  | Answered (Not_a_snapshot (_ : Envelope.refusal)) -> "not a snapshot"
  | Answered (Unavailable why) -> unavailable_text why
;;

let act_text : Machine.act_answer Writer.asked -> string = function
  | Ended -> ended
  | Answered Done -> "done"
  | Answered (Not_done Nothing_to_resume) -> "nothing to resume"
  | Answered (Not_done Not_stopped) -> "not stopped"
  | Answered (Not_done Snapshot_mismatch) -> "snapshot mismatch"
  | Answered (Not_done Snapshot_unreadable) -> "snapshot unreadable"
  | Answered (Not_done Not_replaced) -> "not replaced"
  | Answered (Not_done Turn_log_unread) -> "turn log unread"
  | Answered (Not_done (Not_the_head _)) -> "not the head"
  | Answered (Not_done Not_the_faulted_line) -> "not the faulted line"
  | Answered (Not_done Turn_log_stopped_on_line) -> "the turn log is stopped on the line"
  | Answered (Not_done Content_unread) -> "content unread"
  | Answered (Not_done (Act_unavailable why)) -> unavailable_text why
;;

let retirement_text : Writer.retirement -> string = function
  | Retired_now -> "retired"
  | Still_registered -> "still registered"
;;

let remember claim =
  Direct.Remember
    { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript }
;;

let write writer claim =
  write_text (Writer.write writer ~by:Effects.Keeper ~trace:"turn" (remember claim))
;;

(* Every line gets the next second. *)
let ticking () =
  let clock = ref 200.0 in
  fun () ->
    clock := !clock +. 1.0;
    !clock
;;

let with_switch body = Eio_main.run (fun (_ : Eio_unix.Stdenv.base) -> Eio.Switch.run body)

let start ?(registered = fun () -> true) ?(start_turn_log = fun () -> Ok ()) ~sw place =
  let writer =
    Writer.create ~now:(ticking ()) ~registered ~declared:(fun () -> None)
      ~stores:(Masc_test_deps.stores_of_place place) ~ask:Masc_test_deps.never_asks
      ~ask_room:Masc_test_deps.never_makes_room
      ~start_turn_log place
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Writer.run writer;
    `Stop_daemon);
  writer
;;

let test_write_waits_for_the_boot () =
  with_switch (fun sw ->
    let writer = start ~sw (started_place ()) in
    check string "a write sent before the store is open is answered once it is"
      "written as commit 1" (write writer "the port is 8935");
    check string "the status is the line that write committed" "open at commit 1"
      (status_text writer);
    match Writer.status writer with
    | Open line ->
      let view = Writer.view line in
      check bool "nothing is read yet" true
        (match view.covers_through with
         | Before_first -> true
         | Through _ -> false);
      check int "reading starts at the mark the turn log started with" 4
        view.covered.closed_messages;
      check (option string) "no working state yet" None view.working_state
    | Booting | Stopped _ | Retired -> fail "the store is not open")
;;

let test_writes_are_answered_in_the_order_they_came () =
  with_switch (fun sw ->
    let writer = start ~sw (started_place ()) in
    let first, second =
      Eio.Fiber.pair
        (fun () -> write writer "the port is 8935")
        (fun () -> write writer "the owner is the release team")
    in
    check string "the one that came first" "written as commit 1" first;
    check string "the one that came second" "written as commit 2" second)
;;

(* Catch the interruption outside the writer's own switch. Keeping the
   caller alive across a failed writer is how another domain sees it. *)
let test_taken_request_is_not_retryable () =
  with_switch (fun sw ->
    let place = started_place () in
    let clock = ticking () in
    let interrupt = ref false in
    let now () = if !interrupt then raise Sys.Break else clock () in
    let writer =
      Writer.create ~now ~registered:(fun () -> true) ~declared:(fun () -> None)
        ~stores:(Masc_test_deps.stores_of_place place) ~ask:Masc_test_deps.never_asks
        ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(fun () -> Ok ()) place
    in
    let terminated, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      match Writer.run writer with
      | () -> fail "the writer swallowed the interruption"
      | exception Sys.Break -> Eio.Promise.resolve finish ());
    check string "the writer has booted" "written as commit 1" (write writer "the port is 8935");
    interrupt := true;
    let taken = Writer.write writer ~by:Keeper ~trace:"turn" (remember "the owner is the release team") in
    Eio.Promise.await terminated;
    (match taken with
     | Answered (Recovery_required (Append_unconfirmed (Raised _))) -> ()
     | Answered _ | Ended -> failf "an interrupted write was reported as %s" (write_text taken));
    check string "an untouched later write can be retried" ended (write writer "the probe runs"))
;;

(* Growth classification runs after persistence, before settlement.
   The writer can lose its reply even after installing the snapshot. *)
let test_exception_after_install () =
  let module Render = Masc.Keeper_memory_os_render in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  with_switch (fun sw ->
    let writer = start ~sw place in
    let taken =
      Masc_test_deps.with_file_owned_values
        [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
      Fun.protect ~finally:(fun () -> Render.set_molt_receiver None)
      @@ fun () ->
      Render.set_molt_receiver
        (Some
           { unavailable = (fun _ ~keeper_id:_ -> failwith "after install")
           ; request = (fun _ ~keeper_id:_ _ -> fail "a local commit never posts its wake")
           });
      Writer.write writer ~by:Keeper ~trace:"turn" (remember (String.make 220 'x'))
    in
    (match taken, Writer.status writer with
     | Answered (Recovery_required (Append_unconfirmed (Raised _))), Stopped (Raised _) -> ()
     | _ -> failf "expected interruption before settlement, got %s" (write_text taken));
    (match Writer.write writer ~by:Keeper ~trace:"turn" (remember "first retry") with
     | Answered (Unavailable (Store_stopped (Raised _))) -> ()
     | _ -> fail "a stopped writer took another write");
    check string "resume" "done" (act_text (Writer.resume writer));
    check string "the first write survived" "open at commit 1" (status_text writer);
    check string "the next commit follows it" "written as commit 2" (write writer "second claim"))
;;

(* Cancellation from an observer happens after settlement. The raised
   event cannot overwrite the promise when stopping the writer. *)
let test_cancel_after_reply () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  with_switch (fun sw ->
    let directory = Unix.realpath place.memory_dir in
    let writer =
      Writer.create ~now:(ticking ()) ~registered:(fun () -> true) ~declared:(fun () -> None)
        ~stores:(Masc_test_deps.stores_of_place place) ~ask:Masc_test_deps.never_asks
        ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(fun () -> Ok ()) place
    in
    let unsubscribe =
      Notifications.subscribe (fun (event : Notifications.event) ->
        if String.equal event.keepers_dir directory && event.revision = 2 then
          raise (Eio.Cancel.Cancelled Exit))
    in
    Eio.Switch.on_release sw unsubscribe;
    let ended, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      match Writer.run writer with
      | () -> fail "notification cancellation was swallowed"
      | exception Eio.Cancel.Cancelled Exit -> Eio.Promise.resolve finish ());
    check string "settled before notify" "written as commit 1" (write writer "the port is 8935");
    Eio.Promise.await ended;
    unsubscribe ();
    check string "retired after cleanup" "retired" (status_text writer);
    let next = start ~sw place in
    check string "only one commit before cancellation" "written as commit 2" (write next "the owner"))
;;

let test_molt_taken_before_exception () =
  with_switch (fun sw ->
    let place = started_place () in
    let clock = ticking () in
    let fail_once = Atomic.make false in
    let now () =
      if Atomic.exchange fail_once false then failwith "clock after mailbox exchange" else clock ()
    in
    let writer =
      Writer.create ~now ~registered:(fun () -> true) ~declared:(fun () -> None)
        ~stores:(Masc_test_deps.stores_of_place place) ~ask:Masc_test_deps.never_asks
        ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(fun () -> Ok ()) place
    in
    Eio.Fiber.fork_daemon ~sw (fun () -> Writer.run writer; `Stop_daemon);
    check string "the writer is open" "written as commit 1" (write writer "a fact");
    Writer.compaction_epoch_advanced writer ~epoch_id:7;
    check string "first reason latched with no lane" "nothing to resume"
      (act_text (Writer.resume writer));
    let growth : Masc.Librarian_lifecycle.molt_trigger =
      Memory_growth_molt_requested { current_bytes = 900; threshold_bytes = 200 }
    in
    Atomic.set fail_once true;
    Writer.request_molt writer ~trigger:growth;
    let (_ : string) = write writer "cannot commit in a stopped store" in
    (match Writer.held writer with
     | Held { state = Stopped (Raised _); pending_molt; _ } ->
       check bool "preserve both the old reason and the one taken before the exception" true
         (Masc.Pending_molt_lattice.triggers pending_molt =
            [ Compaction_epoch_advanced { epoch_id = 7 }; growth ])
     | _ -> fail "the injected exception must stop only this writer");
    check string "the store reopens" "done" (act_text (Writer.resume writer));
    match Writer.held writer with
    | Held { pending_molt; _ } ->
      check bool "the epoch survives a growth recheck while the lane is absent" true
        (pending_molt.compaction_epoch = Some 7)
    | _ -> fail "a resumed writer must have a state")
;;

let test_reserved_molt_failure ~during_resume () =
  with_switch (fun sw ->
    let place = started_place () in
    let clock = ticking () in
    let interrupt = Atomic.make false in
    let now () = if Atomic.get interrupt then raise Sys.Break else clock () in
    let attempts = Atomic.make 0 in
    let start_turn_log () =
      if not during_resume then Ok ()
      else if Atomic.fetch_and_add attempts 1 = 0 then Error "no log yet"
      else raise Sys.Break
    in
    let writer =
      Writer.create ~now ~registered:(fun () -> true) ~declared:(fun () -> None)
        ~stores:(Masc_test_deps.stores_of_place place) ~ask:Masc_test_deps.never_asks
        ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log place
    in
    let terminated, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      match Writer.run writer with
      | () -> fail "the writer swallowed the interruption"
      | exception Sys.Break -> Eio.Promise.resolve finish ());
    let epoch = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 7 } in
    let growth = Masc.Librarian_lifecycle.Memory_growth_molt_requested
        { current_bytes = 900; threshold_bytes = 200 } in
    Writer.request_molt writer ~trigger:epoch;
    if during_resume then (
      Writer.request_molt writer ~trigger:growth;
      match Writer.resume writer with
      | Answered (Not_done (Act_unavailable (Store_stopped (Raised _)))) -> ()
      | _ -> fail "resume did not report the interrupted boot")
    else (
      check string "the epoch has been taken" "nothing to resume" (act_text (Writer.resume writer));
      Atomic.set interrupt true;
      Writer.request_molt writer ~trigger:growth);
    Eio.Promise.await terminated;
    check bool "the last held and taken reasons both reach the handoff" true
      (Masc.Pending_molt_lattice.triggers (Writer.handoff writer) = [ epoch; growth ]);
    check bool "a sealed writer refuses new work" false (Writer.offer_molt writer ~trigger:epoch))
;;

let test_stopped_until_resumed () =
  with_switch (fun sw ->
    let place = new_place () in
    let writer = start ~sw place in
    check string "a Keeper without a turn log" "the store is stopped: store unwritable"
      (write writer "the port is 8935");
    check string "the status says so" "stopped: store unwritable" (status_text writer);
    check string "a resume runs the boot" "done" (act_text (Writer.resume writer));
    check string "which stops the same way" "stopped: store unwritable" (status_text writer);
    start_turn_log place;
    check string "with a turn log" "done" (act_text (Writer.resume writer));
    check string "the store opens" "open at its start" (status_text writer);
    check string "and takes the write" "written as commit 1" (write writer "the port is 8935");
    check string "an open store has nothing to resume" "nothing to resume"
      (act_text (Writer.resume writer)))
;;

(* §8.6: the store start's first step runs before every boot, the first one
   and a resume's. A first step that fails stops the store; one that writes
   the turn log's first line lets the boot open it. *)
let test_the_first_step_runs_before_every_boot () =
  with_switch (fun sw ->
    let place = new_place () in
    let steps = ref 0 in
    let writable = ref false in
    let first_step () =
      incr steps;
      if !writable
      then (
        start_turn_log place;
        Ok ())
      else Error "the directory is not writable"
    in
    let writer = start ~start_turn_log:first_step ~sw place in
    check string "a first step that fails stops the store" "the store is stopped: store unwritable"
      (write writer "the port is 8935");
    check int "the first boot ran it" 1 !steps;
    writable := true;
    check string "a resume" "done" (act_text (Writer.resume writer));
    check int "runs it again before its boot" 2 !steps;
    check string "and the store opens on the line it wrote" "open at its start"
      (status_text writer))
;;

module Fresh = Masc_test_deps.Fresh_process

let boot_with_pipe =
  let run () =
    with_switch (fun sw ->
      let place = started_place () in
      let starts = Atomic.make 0 in
      let start_turn_log () = Atomic.incr starts; Ok () in
      let path = Writer.lock_path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id in
      Unix.mkfifo path 0o600;
      let writer = start ~start_turn_log ~sw place in
      Writer.compaction_epoch_advanced writer ~epoch_id:7;
      check string "a bad lock stops the writer" "the store is stopped: store unwritable"
        (write writer "first attempt");
      check int "no turn-log mutation without ownership" 0 (Atomic.get starts);
      check bool "the FIFO is preserved" true ((Unix.lstat path).st_kind = Unix.S_FIFO);
      (match Writer.held writer with
       | Held state -> check (option int) "retain the epoch" (Some 7)
                         state.pending_molt.compaction_epoch
       | _ -> fail "expected a stopped owner");
      Unix.unlink path;
      check string "the same writer can recover" "done" (act_text (Writer.resume writer));
      check int "one successful start" 1 (Atomic.get starts);
      check string "the first commit is still available" "written as commit 1"
        (write writer "first attempt"))
  in
  { Fresh.all = [ () ]; name = (fun () -> "writer-lock-fifo"); run }
;;

let test_one_writer_holds_the_lock () =
  with_switch (fun sw ->
    let place = started_place () in
    let registered = ref true in
    let first = start ~registered:(fun () -> !registered) ~sw place in
    check string "the first writer" "written as commit 1" (write first "the port is 8935");
    let second = start ~sw place in
    check string "a second writer for the same Keeper does not get the lock"
      "the store is stopped: store unwritable"
      (write second "the owner is the release team");
    check string "a retirement while the Keeper is registered is dropped" "still registered"
      (retirement_text (Writer.retire first));
    check string "and the writer goes on" "written as commit 2"
      (write first "the owner is the release team");
    registered := false;
    check string "once the Keeper is gone the writer ends" "retired"
      (retirement_text (Writer.retire first));
    check string "its status says so" "retired" (status_text first);
    check string "it takes no write" ended (write first "the probe runs");
    check string "nor an act" ended (act_text (Writer.resume first));
    check string "a second retirement finds it ended" "retired"
      (retirement_text (Writer.retire first));
    check string "the lock is free: the second writer boots" "done"
      (act_text (Writer.resume second));
    check string "from the line the first one left" "open at commit 2" (status_text second);
    check string "and commits after it" "written as commit 3" (write second "the probe runs"))
;;

(* What the writer says the snapshot holds, in the order it said it. *)
let following (place : Machine.place) ~sw =
  let memory_dir = Unix.realpath place.memory_dir in
  let said = ref [] in
  Eio.Switch.on_release sw
    (Notifications.subscribe (fun (event : Notifications.event) ->
       if String.equal event.keepers_dir memory_dir
       then
         said
         := ( event.keeper_id
            , (match event.store with
               | Ordinary -> "ordinary"
               | Source_bound -> "source bound")
            , event.revision )
            :: !said));
  fun () -> List.rev !said
;;

let said = list (triple string string int)

let test_says_the_revision_the_snapshot_holds () =
  with_switch (fun sw ->
    let place = started_place () in
    let heard = following place ~sw in
    let writer = start ~sw place in
    check string "a write" "written as commit 1" (write writer "the port is 8935");
    check said "the store that opened, then the commit"
      [ keeper_id, "ordinary", 1; keeper_id, "ordinary", 2 ]
      (heard ());
    check string "a write that commits nothing" "already absent"
      (write_text
         (Writer.write writer ~by:Effects.Keeper ~trace:"turn"
            (Direct.Retract { id = Types.memory_id_of_claim "never written"; reason = "wrong" })));
    check int "says nothing" 2 (List.length (heard ()));
    check string "the claim seen again" "written as commit 2" (write writer "the port is 8935");
    check said "a commit that only moved last_seen left a new revision too"
      [ keeper_id, "ordinary", 1; keeper_id, "ordinary", 2; keeper_id, "ordinary", 3 ]
      (heard ()))
;;

let test_says_nothing_while_stopped () =
  with_switch (fun sw ->
    let place = new_place () in
    let heard = following place ~sw in
    let writer = start ~sw place in
    check string "a Keeper without a turn log" "the store is stopped: store unwritable"
      (write writer "the port is 8935");
    check said "a store that did not open" [] (heard ());
    start_turn_log place;
    check string "resumed with a turn log" "done" (act_text (Writer.resume writer));
    check said "the store that opened" [ keeper_id, "ordinary", 1 ] (heard ());
    check string "resumed again" "nothing to resume" (act_text (Writer.resume writer));
    check int "an open store that stays as it is says nothing more" 1 (List.length (heard ())))
;;

let () =
  Fresh.run_requested_case boot_with_pipe;
  run "librarian_writer"
    [ ( "writer"
      , [ test_case "a write waits for the boot" `Quick test_write_waits_for_the_boot
        ; test_case "writes are answered in the order they came" `Quick
            test_writes_are_answered_in_the_order_they_came
        ; test_case "an interrupted write already taken is never resent" `Quick
            test_taken_request_is_not_retryable
        ; test_case "failure after install before settlement" `Quick test_exception_after_install
        ; test_case "cancellation after settlement" `Quick test_cancel_after_reply
        ; test_case "molt taken before exception" `Quick test_molt_taken_before_exception
        ; test_case "interrupt after taking a molt" `Quick
            (test_reserved_molt_failure ~during_resume:false)
        ; test_case "interrupt during a resume boot" `Quick
            (test_reserved_molt_failure ~during_resume:true)
        ; test_case "stopped until resumed" `Quick test_stopped_until_resumed
        ; test_case "the first step runs before every boot" `Quick
            test_the_first_step_runs_before_every_boot
        ; test_case "a writer refuses a FIFO lock" `Quick (fun () ->
            Fresh.check boot_with_pipe () ~within_s:5. ~contract:"writer boot waited for a reader")
        ; test_case "one writer holds the lock" `Quick test_one_writer_holds_the_lock
        ] )
    ; ( "what it says"
      , [ test_case "the revision the snapshot holds" `Quick
            test_says_the_revision_the_snapshot_holds
        ; test_case "nothing while stopped" `Quick test_says_nothing_while_stopped
        ] )
    ]
;;
