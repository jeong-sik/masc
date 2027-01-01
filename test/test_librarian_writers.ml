(* The writers of a process (RFC librarian-call-only-proposes §8.6, §9.5,
   §11.1): a registered Keeper gets its one writer when it is first asked
   about, a Keeper that is not registered gets none, and a Keeper that was
   taken out and put back is written to again. *)

open Alcotest
module Writers = Masc.Librarian_writers
module Writer = Masc.Librarian_writer
module Machine = Masc.Librarian_machine
module Store = Masc.Librarian_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Envelope = Masc.Librarian_envelope
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects

let cli_binding = Agent_core.Checkpoint_objects.digest_of_bytes "fixture client"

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

let start_turn_log (place : Machine.place) =
  match
    Turn_store.append
      ~path:
        (Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id:place.keeper_id)
      ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> ()
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

(* Every line gets the next second. *)
let ticking () =
  let clock = ref 200.0 in
  fun () ->
    clock := !clock +. 1.0;
    !clock
;;

type fixture =
  { writers : Writers.t
  ; registered : string list ref
  ; memory_dir : string
  ; place : string -> Machine.place
  }

(* [keepers] are registered. Each has a turn log unless it is named in
   [without_turn_log]. [store_start] is the first step of every store start
   (§8.6), and [now] the clock every writer reads. *)
let fixture
      ?(without_turn_log = [])
      ?(store_start = fun (_ : string) -> Ok ())
      ?(before_create = fun () -> ())
      ?(before_lookup = fun () -> ())
      ?(now = ticking ())
      ~sw
      keepers
  =
  let memory_dir = Filename.temp_dir "memory" "" in
  let turns_dir = Filename.temp_dir "turns" "" in
  let place keeper_id : Machine.place = { memory_dir; turns_dir; keeper_id } in
  List.iter
    (fun keeper -> if not (List.mem keeper without_turn_log) then start_turn_log (place keeper))
    keepers;
  let registered = ref keepers in
  { writers =
      Writers.create ~sw ~now
        ~registered:(fun keeper ->
          before_lookup ();
          List.mem keeper !registered)
        ~place:(fun keeper ->
          before_create ();
          place keeper)
        ~stores:(fun keeper -> Masc_test_deps.stores_of_place (place keeper))
        ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
        ~start_turn_log:store_start
  ; registered
  ; memory_dir
  ; place
  }
;;

let with_switch body = Eio_main.run (fun (_ : Eio_unix.Stdenv.base) -> Eio.Switch.run body)

(* Like [with_switch], but also hands the body the real clock so a wait can let
   wall time pass while a systhread-backed write finishes. *)
let with_clock_switch body =
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw -> body ~clock sw))

let stop_text : Store.stop -> string = function
  | Log_diverged _ -> "diverged"
  | Memory_unreadable -> "memory unreadable"
  | Log_unreadable -> "log unreadable"
  | Store_unwritable -> "store unwritable"
  | Raised { detail } -> "raised: " ^ detail
;;

let unavailable_text : Machine.unavailable -> string = function
  | Store_stopped stop -> "the store is stopped: " ^ stop_text stop
  | Writers_closed -> "writers closed"
  | Keeper_retired -> "the keeper is retired"
;;

let write_text : Machine.write_answer -> string = function
  | Written line -> Printf.sprintf "written as commit %d" line.seq
  | Already_held -> "already held"
  | Already_done -> "already done"
  | Recovery_required (Append_unconfirmed stop) -> "unconfirmed: " ^ stop_text stop
  | Recovery_required (Snapshot_pending _) -> "committed in journal"
  | Already_absent -> "already absent"
  | Refused refusal -> "refused: " ^ Direct.refusal_kind refusal
  | Not_a_snapshot (_ : Envelope.refusal) -> "not a snapshot"
  | Unavailable why -> unavailable_text why
;;

let act_text : Machine.act_answer -> string = function
  | Done -> "done"
  | Not_done Nothing_to_resume -> "nothing to resume"
  | Not_done Not_stopped -> "not stopped"
  | Not_done Snapshot_mismatch -> "snapshot mismatch"
  | Not_done Snapshot_unreadable -> "snapshot unreadable"
  | Not_done Not_replaced -> "not replaced"
  | Not_done Turn_log_unread -> "turn log unread"
  | Not_done (Not_the_head _) -> "not the head"
  | Not_done Not_the_faulted_line -> "not the faulted line"
  | Not_done Turn_log_stopped_on_line -> "the turn log is stopped on the line"
  | Not_done Content_unread -> "content unread"
  | Not_done (Act_unavailable why) -> unavailable_text why
;;

let retirement_text : Writer.retirement -> string = function
  | Retired_now -> "retired"
  | Still_registered -> "still registered"
;;

let status_text : Writer.status -> string = function
  | Booting -> "booting"
  | Open (Started _) -> "open at its start"
  | Open (Committed { seq; _ }) -> Printf.sprintf "open at commit %d" seq
  | Stopped stop -> "stopped: " ^ stop_text stop
  | Retired -> "retired"
;;

let statuses f =
  List.map (fun (keeper, status) -> keeper ^ ": " ^ status_text status) (Writers.statuses f.writers)
;;

(* What each writer holds, by the state of its machine (§12). *)
let held f =
  List.map
    (fun (keeper, (held : Writer.held)) ->
       keeper
       ^ ": "
       ^
       match held with
       | Held_booting -> "booting"
       | Held { state = Idle _; _ } -> "idle"
       | Held { state = Asking _; _ } -> "asking"
       | Held { state = Resting _; _ } -> "resting"
       | Held { state = Refused_at_bottom _; _ } -> "refused at the bottom"
       | Held { state = Stopped stop; _ } -> "stopped: " ^ stop_text stop
       | Held_retired -> "retired")
    (Writers.held f.writers)
;;

let view_text f keeper =
  match Writers.view f.writers keeper with
  | Error `Booting -> "booting"
  | Error (`Stopped stop) -> "stopped: " ^ stop_text stop
  | Error `No_writer -> "no writer"
  | Ok view ->
    Printf.sprintf "%s, from message %d"
      (match view.covers_through with
       | Before_first -> "nothing read"
       | Through _ -> "read")
      view.covered.closed_messages
;;

let remember claim =
  Direct.Remember
    { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript }
;;

let write f keeper claim =
  write_text (Writers.write f.writers keeper ~by:Effects.Keeper ~trace:"turn" (remember claim))
;;

let port = "the port is 8935"
let owner = "the owner is the release team"
let probe = "the probe runs every minute"

let test_first_answer_is_booting () =
  with_switch (fun sw ->
    let f = fixture ~sw [ "keeper-a" ] in
    check (list string) "no writer before anyone asks" [] (statuses f);
    check string "the first reading makes the writer and does not wait for it" "booting"
      (view_text f "keeper-a");
    check (list string) "the table holds it" [ "keeper-a: booting" ] (statuses f);
    check string "a write waits for the boot" "written as commit 1" (write f "keeper-a" port);
    check string "the view is the line that write committed" "nothing read, from message 4"
      (view_text f "keeper-a"))
;;

let test_observation_covers_the_whole_read () =
  with_switch (fun sw ->
    let tick = ticking () in
    let on_step = Atomic.make (fun () -> ()) in
    let now () = Atomic.get on_step (); tick () in
    let id = "keeper-a" in
    let f = fixture ~sw ~now [ id ] in
    let sample () = Writers.observe f.writers id in
    let published () =
      match sample () with
      | Published (ticket, line) -> ticket, line
      | Unchecked _ -> fail "the writer should be waiting for the next event"
    in
    Writers.await_publication f.writers id;
    (match sample () with
     | Unchecked Not_started -> ()
     | _ -> fail "an observation must not start a writer");
    check (list string) "no side effect" [] (statuses f);
    check string "first view starts boot" "booting" (view_text f id);
    (match sample () with
     | Unchecked Booting -> ()
     | _ -> fail "snapshot unchecked during boot");
    check string "first write" "written as commit 1" (write f id port);
    let first, before = published () in
    check bool "same interval between events" true
      (Writer.same_interval first (fst (published ())));
    (* Sample from the step itself, while the last published status
       is Open. A no-op event also ends the old quiet interval. *)
    let busy = Atomic.make false in
    Atomic.set on_step (fun () ->
      match sample () with
      | Unchecked Busy -> Atomic.set busy true
      | _ -> ());
    check string "no recovery needed" "nothing to resume" (act_text (Writers.resume f.writers id));
    Atomic.set on_step (fun () -> ());
    check bool "the event observed itself" true (Atomic.get busy);
    let second, after = published () in
    check bool "same line" true (before = after);
    check bool "new interval despite the same bytes" false (Writer.same_interval first second))
;;

let test_publication_wait_during_retirement () =
  with_clock_switch (fun ~clock sw ->
    Eio.Time.with_timeout_exn clock 10. @@ fun () ->
    let id = "keeper-a" in
    let inspect = ref (fun () -> ()) in
    let f = fixture ~sw ~before_lookup:(fun () -> !inspect ()) [id] in
    check string "first commit" "written as commit 1" (write f id port);
    let wait () = Writers.await_publication f.writers id in
    wait ();
    (* Stop inside the retire event, after the old interval ended. Its
       writer will never publish another one. *)
    let inside, entered = Eio.Promise.create () in
    let release, finish = Eio.Promise.create () in
    f.registered := [];
    inspect := (fun () ->
      match Writers.observe f.writers id with
      | Unchecked Busy ->
        inspect := ignore;
        Eio.Promise.resolve entered ();
        Eio.Promise.await release
      | _ -> ());
    let retired = Eio.Fiber.fork_promise ~sw (fun () -> Writers.retire f.writers id) in
    Eio.Promise.await inside;
    let waiting, started = Eio.Promise.create () in
    let reader = Eio.Fiber.fork_promise ~sw (fun () ->
      Eio.Promise.resolve started ();
      wait ()) in
    Eio.Promise.await waiting;
    check bool "reader waits for publication or retirement" true
      (Option.is_none (Eio.Promise.peek reader));
    Eio.Promise.resolve finish ();
    check bool "retired" true (Eio.Promise.await_exn retired = Writer.Retired_now);
    Eio.Promise.await_exn reader;
    check (list string) "no successor created by a dependent read" [] (statuses f))
;;

let test_unregistered_keeper_has_no_writer () =
  with_switch (fun sw ->
    let f = fixture ~sw [] in
    (* It has a turn log: the writer is missing because of the registry. *)
    start_turn_log (f.place "keeper-a");
    check string "its view" "no writer" (view_text f "keeper-a");
    check string "a write" "the keeper is retired" (write f "keeper-a" port);
    check string "a resume" "the keeper is retired"
      (act_text (Writers.resume f.writers "keeper-a"));
    check string "an adoption" "the keeper is retired"
      (act_text
         (Writers.adopt f.writers "keeper-a" ~by:"operator-1"
            ~observed:(Digest.digest_of_bytes "anything")));
    check (list string) "no writer was made" [] (statuses f);
    check int "and no file of its Memory" 0 (Array.length (Sys.readdir f.memory_dir)))
;;

let test_closed_table_is_not_retirement () =
  with_switch (fun _ ->
    let f = Eio.Switch.run (fun sw -> fixture ~sw [ "keeper-a" ]) in
    check (list string) "registry is still live" [ "keeper-a" ] !(f.registered);
    check string "the workspace switch ended" "writers closed" (write f "keeper-a" port);
    check string "same reason on operator actions" "writers closed"
      (act_text (Writers.resume f.writers "keeper-a"));
    check (list string) "no spurious replacement" [] (statuses f))
;;

(* Both calls keep the table reference across workspace shutdown. The
   first has published its candidate but has not confirmed membership.
   The other has already sent a request to that pending candidate. *)
let test_closed_during_reservation () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 @@ fun () ->
  Eio.Switch.run (fun outer ->
    let ready, publish = Eio.Promise.create () in
    let pending, notify = Eio.Promise.create () in
    let exited, exit = Eio.Promise.create () in
    let shutdown, finish = Eio.Promise.create () in
    let boots = Atomic.make 0 in
    Eio.Fiber.fork ~sw:outer (fun () ->
      Eio.Switch.run (fun sw ->
        let reserved = ref (fun () -> false) in
        let before_lookup () =
          if !reserved () then (
            Eio.Promise.resolve notify ();
            Eio.Promise.await exited)
        in
        let store_start _ = Atomic.incr boots; Ok () in
        let f = fixture ~sw ~before_lookup ~store_start [ "keeper-a" ] in
        reserved := (fun () -> statuses f <> []);
        Eio.Promise.resolve publish f;
        Eio.Promise.await shutdown);
      Eio.Promise.resolve exit ());
    let f = Eio.Promise.await ready in
    let first =
      Eio.Fiber.fork_promise ~sw:outer (fun () ->
        Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
          Domain.self (), write f "keeper-a" port))
    in
    Eio.Promise.await pending;
    let queued = Eio.Fiber.fork_promise ~sw:outer (fun () -> write f "keeper-a" owner) in
    Eio.Promise.resolve finish ();
    let domain, answer = Eio.Promise.await_exn first in
    check bool "the owner is on a separate domain" true (domain <> Domain.self ());
    check string "owner cannot enqueue after shutdown" "writers closed" answer;
    check string "untouched retry also sees shutdown" "writers closed"
      (Eio.Promise.await_exn queued);
    check int "no boot" 0 (Atomic.get boots);
    check int "no files touched" 0 (Array.length (Sys.readdir f.memory_dir)))
;;

let test_retire_lookup_fails () =
  with_switch (fun sw ->
    let calls = ref 0 in
    let before_lookup () =
      incr calls;
      if !calls = 2 then failwith "membership lookup"
    in
    let f = fixture ~sw ~before_lookup [ "keeper-a" ] in
    calls := 2;
    check string "opened" "written as commit 1" (write f "keeper-a" port);
    f.registered := [];
    calls := 0;
    check string "retirement cannot release the files" "still registered"
      (retirement_text (Writers.retire f.writers "keeper-a"));
    check string "the writer is stopped after the failed lookup"
      "the store is stopped: raised: Failure(\"membership lookup\")" (write f "keeper-a" owner);
    check string "a later retirement releases the files" "retired"
      (retirement_text (Writers.retire f.writers "keeper-a")))
;;

(* A second writer for the same Keeper would not get the lock, and its write
   would be refused as unwritable. *)
let test_one_writer_per_keeper () =
  with_switch (fun sw ->
    let f = fixture ~sw [ "keeper-a"; "keeper-b" ] in
    let first, second =
      Eio.Fiber.pair (fun () -> write f "keeper-a" port) (fun () -> write f "keeper-a" owner)
    in
    check string "the write that asked first" "written as commit 1" first;
    check string "the write that asked while the writer was booting" "written as commit 2" second;
    check string "another Keeper has its own writer and log" "written as commit 1"
      (write f "keeper-b" port);
    check (list string) "one writer each"
      [ "keeper-a: open at commit 2"; "keeper-b: open at commit 1" ]
      (statuses f))
;;

(* Close the workspace during a protected write. Both callers outlive
   the writer. Only the request it has started may reach the journal. *)
let declared : Machine.declared =
  let lane_slot : Masc.Librarian_memory_lane.slot_key =
    { id = "claude_code.fast"
    ; target = Cli { runtime_id = "claude_code.fast"; api_name = "claude-sonnet-5"; binding = cli_binding }
    ; window = 200_000
    }
  in
  { value =
      { question =
          { prompt = "memory prompt"
          ; answer_schemas =
              { Masc.Librarian_memory_lane.range = `Assoc [ "type", `String "object" ]
              ; item_alone = `Assoc [ "type", `String "object" ]
              ; room = `Assoc [ "type", `String "object" ]
              }
          ; max_output_tokens = 4096
          }
      ; slots = [ lane_slot ]
      ; unadmitted = []
      }
  ; resolved = { Runtime_exact_output_registry.slots = [] }
  }
;;

(* The snapshot and journal are installed while the switch is closing.
   The protected step can answer, but its new room fiber cannot start. *)
let test_shutdown_after_growth () =
  let module Render = Masc.Keeper_memory_os_render in
  with_clock_switch (fun ~clock outer ->
    Eio.Time.with_timeout_exn clock 10.0 @@ fun () ->
    Masc_test_deps.with_file_owned_values
      [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
    let keeper_id = "keeper-a" in
    let f = fixture ~sw:outer [ keeper_id ] in
    let place = f.place keeper_id in
    let entered, notify = Eio.Promise.create () in
    let closing, release = Eio.Promise.create () in
    let launches = Atomic.make 0 in
    let ask_room _ = Atomic.incr launches; Masc.Librarian_room_result.Room_failed Raised in
    let owner =
      Writer.create ~now:(ticking ()) ~registered:(fun () -> true)
        ~declared:(fun () -> Some declared) ~stores:(Masc_test_deps.stores_of_place place)
        ~ask:Masc_test_deps.never_asks ~ask_room ~start_turn_log:(fun () -> Ok ()) place
    in
    let on_growth _ ~keeper_id:_ =
      Eio.Promise.resolve notify ();
      Eio.Promise.await closing;
      None
    in
    Fun.protect ~finally:(fun () -> Render.set_molt_receiver None) @@ fun () ->
    Render.set_molt_receiver (Some
      { unavailable = on_growth; request = (fun _ ~keeper_id:_ _ -> fail "unexpected remote wake") });
    let receipt = Eio.Switch.run (fun sw ->
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) Eio.Fiber.await_cancel);
      Eio.Fiber.fork_daemon ~sw (fun () -> Writer.run owner; `Stop_daemon);
      let answer =
        Eio.Fiber.fork_promise ~sw:outer (fun () ->
          Writer.write owner ~by:Effects.Keeper ~trace:"turn" (remember (String.make 220 'x')))
      in
      Eio.Promise.await entered;
      answer)
    in
    let module Journal = Masc.Librarian_log_store in
    let path = Journal.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id in
    (match Journal.read_tail path with
     | Ok (Written { last = Committed line; _ }) -> check int "one committed line" 1 line.seq
     | _ -> fail "missing journal entry");
    (match Eio.Promise.await_exn receipt with
     | Answered answer -> check string "confirmed before dispatch" "written as commit 1" (write_text answer)
     | Ended -> fail "a committed request became retryable");
    check int "no fiber started on the closing switch" 0 (Atomic.get launches);
    match (Writer.handoff owner).growth with
    | Some { current_bytes; threshold_bytes } ->
      check int "the new growth crossed the normal limit" 200 threshold_bytes;
      check bool "the unissued reason is recoverable" true (current_bytes > threshold_bytes)
    | None -> fail "the newly computed request was lost")
;;

let test_shutdown_before_queued_write () =
  with_clock_switch (fun ~clock outer ->
    Eio.Time.with_timeout_exn clock 10.0 @@ fun () ->
    let entered, notify = Eio.Promise.create () in
    let closing, release = Eio.Promise.create () in
    let hold = Atomic.make false in
    let tick = ticking () in
    let now () =
      if Atomic.exchange hold false then (
        Eio.Promise.resolve notify ();
        Eio.Promise.await closing);
      tick ()
    in
    let f, active, queued =
      Eio.Switch.run (fun sw ->
        Eio.Fiber.fork_daemon ~sw (fun () ->
          Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) Eio.Fiber.await_cancel);
        let f = fixture ~sw ~now [ "keeper-a" ] in
        check string "open writer" "written as commit 1" (write f "keeper-a" port);
        let submit claim =
          Eio.Fiber.fork_promise ~sw:outer (fun () ->
            Writers.write f.writers "keeper-a" ~by:Effects.Keeper ~trace:"turn" (remember claim))
        in
        Atomic.set hold true;
        let active = submit owner in
        Eio.Promise.await entered;
        let queued = submit probe in
        f, active, queued)
    in
    check string "the active write answered" "written as commit 2"
      (write_text (Eio.Promise.await_exn active));
    (match Eio.Promise.await_exn queued with
     | Machine.Unavailable _ -> ()
     | answer -> failf "expected an unavailable writer, got %s" (write_text answer));
    let module Journal = Masc.Librarian_log_store in
    let path = Journal.path_for_keepers_dir ~keepers_dir:f.memory_dir ~keeper_id:"keeper-a" in
    match Journal.read_tail path with
    | Ok (Written { last = Committed line; _ }) ->
      check int "no third commit" 2 line.seq
    | Ok (Written { last = Started _; _ } | Nothing_written) | Error _ ->
      fail "expected a committed journal")
;;

let test_stopped_and_resumed () =
  with_switch (fun sw ->
    let f = fixture ~without_turn_log:[ "keeper-a" ] ~sw [ "keeper-a" ] in
    check string "a Keeper without a turn log" "the store is stopped: store unwritable"
      (write f "keeper-a" port);
    check string "its view says why" "stopped: store unwritable" (view_text f "keeper-a");
    check (list string) "and what it holds is the stopped machine"
      [ "keeper-a: stopped: store unwritable" ] (held f);
    start_turn_log (f.place "keeper-a");
    check string "a resume" "done" (act_text (Writers.resume f.writers "keeper-a"));
    check string "opens it" "nothing read, from message 4" (view_text f "keeper-a");
    check (list string) "and it holds the open one" [ "keeper-a: idle" ] (held f);
    check string "an open store has nothing to resume" "nothing to resume"
      (act_text (Writers.resume f.writers "keeper-a")))
;;

let test_off_and_on_again () =
  with_switch (fun sw ->
    let f = fixture ~sw [ "keeper-a" ] in
    check string "while registered" "written as commit 1" (write f "keeper-a" port);
    Writers.compaction_epoch_advanced f.writers "keeper-a" ~epoch_id:5;
    f.registered := [];
    let trigger = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 6 } in
    check bool "a live owner cannot accept for an absent Keeper" false
      (Writers.request_molt f.writers "keeper-a" ~trigger);
    Writers.pulse f.writers [];
    (* Retirement runs asynchronously on the writers' switch so a retiring
       writer never stalls the global maintenance pulse. *)
    let rec wait_retired attempts =
      if statuses f = [] || attempts <= 0
      then ()
      else (
        Eio.Fiber.yield ();
        wait_retired (attempts - 1))
    in
    wait_retired 50;
    check (list string) "the pulse retires the writer of a Keeper that is gone" [] (statuses f);
    check string "its Memory takes no write" "the keeper is retired" (write f "keeper-a" owner);
    check string "and has no view" "no writer" (view_text f "keeper-a");
    f.registered := [ "keeper-a" ];
    check string "registered again, its write is not refused" "written as commit 2"
      (write f "keeper-a" owner);
    check (list string) "by a new writer that read the log the first one left"
      [ "keeper-a: open at commit 2" ]
      (statuses f);
    match Writers.held f.writers with
    | [ _, Writer.Held state ] ->
      check bool "completed removal discards the previous lifetime's pending work" true
        (Masc.Pending_molt_lattice.is_bottom state.pending_molt)
    | _ -> fail "missing the re-registered writer")
;;

let test_pulse_from_another_domain () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let f = fixture ~sw [ "keeper-a"; "keeper-b" ] in
  check string "open before retirement" "written as commit 1" (write f "keeper-a" port);
  f.registered := [ "keeper-b" ];
  let sender = Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
    Writers.pulse f.writers [ "keeper-b" ];
    Writers.pulse f.writers [];
    Domain.self ())
  in
  check bool "the pulse crossed domains" true (sender <> Domain.self ());
  let rec retired () =
    if List.mem_assoc "keeper-a" (Writers.statuses f.writers)
    then (Eio.Fiber.yield (); retired ())
  in
  retired ();
  check string "the spawner still owns other writers" "written as commit 1"
    (write f "keeper-b" port);
  f.registered := [ "keeper-a"; "keeper-b" ];
  check string "old writer released the lock" "written as commit 2" (write f "keeper-a" owner)
;;

let test_retirement_lookup_interrupted () =
  with_clock_switch (fun ~clock sw ->
    Eio.Time.with_timeout_exn clock 10. @@ fun () ->
    let reported, failed = Eio.Promise.create () in
    let inspect = ref (fun () -> ()) in
    let f = fixture ~sw ~before_lookup:(fun () -> !inspect ()) [ "keeper-a"; "keeper-b" ] in
    check string "first commit" "written as commit 1" (write f "keeper-a" port);
    Writers.compaction_epoch_advanced f.writers "keeper-a" ~epoch_id:8;
    f.registered := [ "keeper-b" ];
    inspect := (fun () ->
      if List.assoc_opt "keeper-a" (Writers.statuses f.writers) = Some Writer.Retired then (
        inspect := ignore;
        f.registered := [ "keeper-a"; "keeper-b" ];
        Eio.Promise.resolve failed ();
        failwith "registration lookup after lock release"));
    Writers.pulse f.writers [];
    Eio.Promise.await reported;
    check string "the spawner survived the failed lookup" "written as commit 1"
      (write f "keeper-b" port);
    check string "the retry recovered the first writer" "written as commit 2"
      (write f "keeper-a" owner);
    (match List.assoc_opt "keeper-a" (Writers.held f.writers) with
     | Some (Writer.Held state) ->
       check (option int) "lookup failure kept the payload" (Some 8)
         state.pending_molt.compaction_epoch
     | _ -> fail "expected a successor");
    f.registered := [ "keeper-b" ];
    Writers.pulse f.writers [];
    let rec gone () =
      if List.mem_assoc "keeper-a" (Writers.statuses f.writers)
      then (Eio.Fiber.yield (); gone ())
    in
    gone ())
;;

let test_pulse_isolates_membership_failures () =
  with_clock_switch (fun ~clock sw ->
    Eio.Time.with_timeout_exn clock 10. @@ fun () ->
    let failure = ref None in
    let before_lookup () =
      match !failure with
      | None -> ()
      | Some exn -> failure := None; raise exn
    in
    let f = fixture ~sw ~before_lookup [ "keeper-a"; "keeper-b" ] in
    let keys () = List.map fst (Writers.statuses f.writers) in
    failure := Some (Failure "first boot lookup");
    Writers.pulse f.writers [ "keeper-a"; "keeper-b" ];
    check (list string) "a later boot still runs" [ "keeper-b" ] (keys ());
    check string "retry recovers the skipped Keeper" "written as commit 1" (write f "keeper-a" port);
    check string "other owner remains available" "written as commit 1" (write f "keeper-b" port);
    f.registered := [];
    failure := Some (Failure "first removal lookup");
    Writers.pulse f.writers [];
    let rec await_keys wanted =
      if keys () <> wanted then (Eio.Fiber.yield (); await_keys wanted)
    in
    await_keys [ "keeper-a" ];
    Writers.pulse f.writers [];
    await_keys [];
    failure := Some Sys.Break;
    check_raises "reserved exceptions are still visible" Sys.Break
      (fun () -> Writers.pulse f.writers [ "keeper-a" ]))
;;

let test_retire_before_the_files_go () =
  with_switch (fun sw ->
    let f = fixture ~sw [ "keeper-a" ] in
    let retire () = retirement_text (Writers.retire f.writers "keeper-a") in
    check string "registration protects the files even before first use" "still registered" (retire ());
    check string "its first write" "written as commit 1" (write f "keeper-a" port);
    check string "a registered Keeper's writer is not retired" "still registered" (retire ());
    check string "and goes on" "written as commit 2" (write f "keeper-a" owner);
    f.registered := [];
    check string "out of the registry, it is" "retired" (retire ());
    check (list string) "and leaves the table" [] (statuses f);
    (* Nothing holds the files: a writer outside the table takes the lock. *)
    let bare =
      Writer.create ~now:(ticking ()) ~registered:(fun () -> true) ~declared:(fun () -> None)
        ~stores:(Masc_test_deps.stores_of_place (f.place "keeper-a")) ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
        ~start_turn_log:(fun () -> Ok ())
        (f.place "keeper-a")
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Writer.run bare;
      `Stop_daemon);
    check string "the lock is free" "written as commit 3"
      (match Writer.write bare ~by:Effects.Keeper ~trace:"turn" (remember probe) with
       | Answered answer -> write_text answer
       | Ended -> "the writer ended"))
;;

let test_retire_before_writer_publication () =
  with_switch (fun sw ->
    let creating, ready = Eio.Promise.create () in
    let retired, resume = Eio.Promise.create () in
    let boots = ref 0 in
    let before_create () =
      Eio.Promise.resolve ready ();
      Eio.Promise.await retired
    in
    let store_start _ = incr boots; Ok () in
    let f = fixture ~sw ~before_create ~store_start [ "keeper-a" ] in
    let answer, retirement =
      Eio.Fiber.pair
        (fun () -> write f "keeper-a" port)
        (fun () ->
           Eio.Promise.await creating;
           f.registered := [];
           let outcome = Writers.retire f.writers "keeper-a" in
           Eio.Promise.resolve resume ();
           retirement_text outcome)
    in
    check string "removal can proceed" "retired" retirement;
    check string "the old lookup cannot write after retirement" "the keeper is retired" answer;
    check int "no boot" 0 !boots;
    check (list string) "no abandoned reservation" [] (statuses f);
    check int "the store is still absent" 0 (Array.length (Sys.readdir f.memory_dir)))
;;

let test_lookup_failure_after_publication () =
  with_switch (fun sw ->
    let reserved = ref (fun () -> false) in
    let failed = ref false in
    let before_lookup () =
      if not !failed && !reserved ()
      then (
        failed := true;
        failwith "registry unavailable")
    in
    let f = fixture ~sw ~before_lookup [ "keeper-a" ] in
    reserved := (fun () -> statuses f <> []);
    check_raises "registration could not be confirmed" (Failure "registry unavailable")
      (fun () -> ignore (view_text f "keeper-a" : string));
    check (list string) "the failed lookup releases the reservation" [] (statuses f);
    check string "a fresh writer can commit" "written as commit 1" (write f "keeper-a" port))
;;

let test_growth_during_reservation_failure () =
  with_switch (fun sw ->
    let offered = ref false in
    let inject = ref (fun () -> ()) in
    let before_lookup () = if not !offered then !inject () in
    let f = fixture ~sw ~before_lookup [ "keeper-a" ] in
    inject := (fun () ->
      if statuses f <> [] then (
        offered := true;
        Writers.compaction_epoch_advanced f.writers "keeper-a" ~epoch_id:7;
        Writers.compaction_epoch_advanced f.writers "keeper-a" ~epoch_id:9;
        let trigger = Masc.Librarian_lifecycle.Memory_growth_molt_requested
            { current_bytes = 640; threshold_bytes = 500 } in
        check bool "a concurrent offer was accepted" true
          (Writers.request_molt f.writers "keeper-a" ~trigger);
        failwith "registration interrupted"));
    check_raises "the failed lookup still propagates" (Failure "registration interrupted")
      (fun () -> ignore (view_text f "keeper-a" : string));
    check string "the retry makes a working owner" "written as commit 1" (write f "keeper-a" port);
    match List.assoc_opt "keeper-a" (Writers.held f.writers) with
    | Some (Writer.Held state) ->
      check (option int) "retry receives the newest pending epoch" (Some 9)
        state.pending_molt.compaction_epoch;
      check (option int) "retry receives pending growth" (Some 640)
        (Option.map (fun (g : Masc.Pending_molt_lattice.growth) -> g.current_bytes)
           state.pending_molt.growth)
    | _ -> fail "expected a live writer")
;;

let test_removal_checks_writer_after_membership () =
  with_switch (fun sw ->
    let checking, ready = Eio.Promise.create () in
    let unregistered, resume = Eio.Promise.create () in
    let block_once = ref true in
    let before_lookup () =
      if !block_once
      then (
        block_once := false;
        Eio.Promise.resolve ready ();
        Eio.Promise.await unregistered)
    in
    let f = fixture ~sw ~before_lookup [ "keeper-a" ] in
    let result, () =
      Eio.Fiber.pair
        (fun () -> Writers.retire f.writers "keeper-a")
        (fun () ->
           Eio.Promise.await checking;
           check string "the new writer boots" "written as commit 1" (write f "keeper-a" owner);
           f.registered := [];
           Eio.Promise.resolve resume ())
    in
    check string "removal completed" "retired" (retirement_text result);
    check (list string) "the writer installed during the check also ended" [] (statuses f))
;;

let test_pulse_gives_every_registered_keeper_its_writer () =
  with_switch (fun sw ->
    let f = fixture ~sw [ "keeper-a"; "keeper-b" ] in
    Writers.pulse f.writers [ "keeper-a"; "keeper-b"; "keeper-c" ];
    check (list string) "before anyone asks, and none for the one that is not registered"
      [ "keeper-a: booting"; "keeper-b: booting" ]
      (statuses f);
    check string "the writer the pulse made takes the write" "written as commit 1"
      (write f "keeper-a" port))
;;

(* §9.2: a writer whose own code raises stops, and no other writer does. It
   stays in the table and takes its events, so nothing boots it again but a
   resume. *)
let test_a_boot_that_raises_stops_its_writer_only () =
  with_switch (fun sw ->
    let raising = ref true in
    let store_start keeper =
      if !raising && String.equal keeper "keeper-a"
      then failwith "the store start raised"
      else Ok ()
    in
    let f = fixture ~store_start ~sw [ "keeper-a"; "keeper-b" ] in
    let stopped = "the store is stopped: raised: Failure(\"the store start raised\")" in
    check string "a write to the writer whose boot raised" stopped (write f "keeper-a" port);
    check string "another Keeper's writer goes on" "written as commit 1" (write f "keeper-b" port);
    Writers.turn_closed f.writers "keeper-a";
    Writers.pulse f.writers [ "keeper-a"; "keeper-b" ];
    check string "a closed turn and a pulse do not boot it again" stopped
      (write f "keeper-a" owner);
    check (list string) "both stay in the table"
      [ "keeper-a: stopped: raised: Failure(\"the store start raised\")"
      ; "keeper-b: open at commit 1"
      ]
      (statuses f);
    raising := false;
    check string "a resume" "done" (act_text (Writers.resume f.writers "keeper-a"));
    check string "boots it again" "written as commit 1" (write f "keeper-a" port))
;;

(* The event that raised is answered, and the next boot reads the log the
   writer left. *)
let test_an_event_that_raises_answers_its_caller () =
  with_switch (fun sw ->
    let raising = ref false in
    let clock = ticking () in
    let now () = if !raising then failwith "the clock raised" else clock () in
    let f = fixture ~now ~sw [ "keeper-a"; "keeper-b" ] in
    check string "a write before" "written as commit 1" (write f "keeper-a" port);
    raising := true;
    check string "the write whose event raised"
      "unconfirmed: raised: Failure(\"the clock raised\")" (write f "keeper-a" owner);
    raising := false;
    check string "another Keeper's writer goes on" "written as commit 1" (write f "keeper-b" port);
    check string "a resume" "done" (act_text (Writers.resume f.writers "keeper-a"));
    check string "boots from the log the writer left" "written as commit 2"
      (write f "keeper-a" owner))
;;

(* Cancellation and the reserved exceptions are not a writer's to stop on:
   they end the switch the writers run in. *)
let test_a_reserved_exception_goes_up () =
  check_raises "Sys.Break ends the switch" Sys.Break (fun () ->
    with_switch (fun sw ->
      let f = fixture ~store_start:(fun (_ : string) -> raise Sys.Break) ~sw [ "keeper-a" ] in
      ignore (write f "keeper-a" port : string)))
;;

let test_world_promotions_dispatch_once_across_compact_and_subsequent_events () =
  with_clock_switch (fun ~clock sw ->
    let memory_dir = Filename.temp_dir "memory_promo" "" in
    let turns_dir = Filename.temp_dir "turns_promo" "" in
    let place keeper_id : Machine.place = { memory_dir; turns_dir; keeper_id } in
    start_turn_log (place "keeper-a");
    let asks_done = ref 0 in
    let dispatched : (string * Masc.Librarian_lifecycle.world_promotion list) list ref = ref [] in
    let question_id =
      match
        Masc.Librarian_question_id.of_halves
          ~front:(String.make 32 '1') ~back:(String.make 32 '2')
      with
      | Some id -> id
      | None -> fail "invalid test question id"
    in
    let ask_room (input : Masc.Librarian_ask.room_input) : Masc.Librarian_room_result.t =
      let line =
        match input.tail () with
        | Some line -> line
        | None -> fail "writer tail unavailable during molt ask"
      in
      let snap_path =
        Masc.Keeper_memory_os_current_layout.path_for_keepers_dir
          ~keepers_dir:input.place.memory_dir ~keeper_id:input.place.keeper_id
      in
      let snap =
        let raw = In_channel.with_open_bin snap_path In_channel.input_all in
        match Masc.Keeper_memory_os_snapshot_codec.of_json (Yojson.Safe.from_string raw) with
        | Ok s -> s
        | Error _ -> fail "snapshot decode failed in molt ask"
      in
      let memory =
        List.mapi (fun i f -> Printf.sprintf "m%d" (i + 1), Types.memory_id f) snap.facts
      in
      let answer : Masc.Librarian_answer.t =
        { question = question_id
        ; working_state = Keep
        ; ops =
            [ Promote_to_world
                { refs = [ "m1" ]; replaces = []
                ; scope = "workspace"
                ; claim = "Promoted invariant from " ^ input.asked.trace
                ; category = Constraint
                ; facets = [ "sqlite_wal" ]
                }
            ]
        }
      in
      let question : Masc.Librarian_room_result.question =
        { id = question_id
        ; memory
        ; shared = []
        ; shown_memory = None
        ; basis = Masc.Librarian_log.snapshot_after line
        ; trace = input.asked.trace
        }
      in
      incr asks_done;
      Room_answered { question; answer; slot = "claude_code.fast" }
    in
    let writers =
      Writers.create ~sw ~now:(ticking ())
        ~registered:(fun k -> String.equal k "keeper-a")
        ~place
        ~stores:(fun k -> Masc_test_deps.stores_of_place (place k))
        ~ask:Masc_test_deps.never_asks
        ~ask_room
        ~start_turn_log:(fun (_ : string) -> Ok ())
    in
    Writers.set_world_promotions_callback writers
      (Some (fun ~keeper_id promos -> dispatched := (keeper_id, promos) :: !dispatched));
    Writers.declaration_changed writers (Some declared);
    let sync_write trace claim =
      Writers.write writers "keeper-a" ~by:Effects.Keeper ~trace (remember claim)
    in
    check string "seed fact committed" "written as commit 1"
      (write_text (sync_write "turn-1" port));
    let wait_until pred =
      let rec loop attempts =
        if pred () then ()
        else if attempts <= 0 then fail "timed out waiting for writer state"
        else (
          Eio.Time.sleep clock 0.001;
          loop (attempts - 1))
      in
      loop 5000
    in
    let writer_idle () =
      match Writers.held writers with
      | [ "keeper-a", Writer.Held { state = Idle _; _ } ] -> true
      | _ -> false
    in
    (* Epoch 1: promotion-only molt commits via Store.changes, compacts log
       (advancing tail seq beyond the promotion seq), and dispatches once. *)
    Writers.compaction_epoch_advanced writers "keeper-a" ~epoch_id:1;
    wait_until (fun () -> !asks_done >= 1 && writer_idle ());
    check int "epoch 1 promotion dispatched exactly once" 1 (List.length !dispatched);
    (* Subsequent events after compact_log must NOT re-emit the previous promotion. *)
    Writers.pulse writers [ "keeper-a" ];
    Writers.turn_closed writers "keeper-a";
    ignore (sync_write "turn-2" owner : Machine.write_answer);
    Writers.pulse writers [ "keeper-a" ];
    ignore (sync_write "turn-3" probe : Machine.write_answer);
    check int "no duplicate promotion dispatch after pulse/turn_closed/writes"
      1 (List.length !dispatched);
    (* Epoch 2: a genuinely new promotion batch dispatches once more, and again
       does not re-emit on subsequent events. *)
    Writers.compaction_epoch_advanced writers "keeper-a" ~epoch_id:2;
    wait_until (fun () -> !asks_done >= 2 && writer_idle ());
    Writers.pulse writers [ "keeper-a" ];
    ignore (sync_write "turn-4" probe : Machine.write_answer);
    check int "epoch 2 new promotion dispatched exactly once (total 2)"
      2 (List.length !dispatched))
;;

let () =
  run "librarian_writers"
    [ ( "a registered Keeper"
      , [ test_case "the first answer is booting" `Quick test_first_answer_is_booting
        ; test_case "publication wait ends on retirement" `Quick test_publication_wait_during_retirement
        ; test_case "a read crossing an event cannot be certified" `Quick
            test_observation_covers_the_whole_read
        ; test_case "has one writer" `Quick test_one_writer_per_keeper
        ; test_case "shutdown before a queued write leaves the journal intact" `Quick
            test_shutdown_before_queued_write
        ; test_case "shutdown between install and dispatch" `Quick test_shutdown_after_growth
        ; test_case "stopped and resumed" `Quick test_stopped_and_resumed
        ] )
    ; ( "the registry"
      , [ test_case "a Keeper that is not registered has no writer" `Quick
            test_unregistered_keeper_has_no_writer
        ; test_case "off and on again" `Quick test_off_and_on_again
        ; test_case "retire from another domain" `Quick test_pulse_from_another_domain
        ; test_case "retirement lookup raises after release" `Quick
            test_retirement_lookup_interrupted
        ; test_case "a membership lookup cannot block the batch" `Quick
            test_pulse_isolates_membership_failures
        ; test_case "a closed workspace does not unregister a Keeper" `Quick
            test_closed_table_is_not_retirement
        ; test_case "closure during reservation also releases a queued waiter" `Quick
            test_closed_during_reservation
        ; test_case "a failed retirement lookup stops the writer" `Quick
            test_retire_lookup_fails
        ; test_case "retire before the files go" `Quick test_retire_before_the_files_go
        ; test_case "retirement can finish between lookup and publication" `Quick
            test_retire_before_writer_publication
        ; test_case "the registry raises after publication" `Quick
            test_lookup_failure_after_publication
        ; test_case "accepted notices survive an interrupted reservation" `Quick
            test_growth_during_reservation_failure
        ; test_case "a concurrent writer is retired after checking membership" `Quick
            test_removal_checks_writer_after_membership
        ; test_case "the pulse" `Quick test_pulse_gives_every_registered_keeper_its_writer
        ] )
    ; ( "a writer whose code raises"
      , [ test_case "a boot that raises stops its writer only" `Quick
            test_a_boot_that_raises_stops_its_writer_only
        ; test_case "an event that raises answers its caller" `Quick
            test_an_event_that_raises_answers_its_caller
        ; test_case "a reserved exception goes up" `Quick test_a_reserved_exception_goes_up
        ] )
    ; ( "world promotions"
      , [ test_case "promotion-only molt dispatches once across compact_log and later events"
            `Quick test_world_promotions_dispatch_once_across_compact_and_subsequent_events
        ] )
    ]
;;
