(** Deterministic concurrency contracts for durable event-queue owner locks.

    Every interleaving below is controlled by an explicit [Atomic] barrier.
    There are no timing thresholds: a participant either reaches the protected
    transition or remains blocked until the owning Keeper lane releases it. *)

module Persistence_source = Keeper_event_queue_persistence
module Persistence = struct
  include Persistence_source

  let load ~base_path ~keeper_name =
    match load_result ~base_path ~keeper_name with
    | Ok queue -> queue
    | Error detail -> Alcotest.fail detail
  ;;

end
module Queue = Keeper_event_queue

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Unix.unlink path
;;

let with_temp_dir prefix f =
  let base_path = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> rm_rf base_path) (fun () -> f base_path)
;;

let require_ok label = function
  | Ok value -> value
  | Error message -> Alcotest.failf "%s: %s" label message
;;

let require_some label = function
  | Some value -> value
  | None -> Alcotest.failf "%s: missing result" label
;;

let rec await_atomic flag =
  if Atomic.get flag
  then ()
  else (
    Eio.Fiber.yield ();
    await_atomic flag)
;;

let await_atomic_in_domain flag =
  while not (Atomic.get flag) do
    Domain.cpu_relax ()
  done
;;

let stimulus ~post_id ~arrived_at : Queue.stimulus =
  { post_id; urgency = Queue.Normal; arrived_at; payload = Queue.Bootstrap }
;;

let post_ids queue =
  Queue.to_list queue
  |> List.map (fun (item : Queue.stimulus) -> item.post_id)
;;

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let int_field name json =
  match json_field name json with
  | Some (`Int value) -> value
  | _ -> Alcotest.failf "expected int field %S" name
;;

let bool_field name json =
  match json_field name json with
  | Some (`Bool value) -> value
  | _ -> Alcotest.failf "expected bool field %S" name
;;

let list_field name json =
  match json_field name json with
  | Some (`List values) -> values
  | _ -> Alcotest.failf "expected list field %S" name
;;

let string_field name json =
  match json_field name json with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "expected string field %S" name
;;

let keeper_summary keeper_name json =
  match
    list_field "keepers" json
    |> List.find_opt (fun item ->
      String.equal keeper_name (string_field "keeper_name" item))
  with
  | Some summary -> summary
  | None -> Alcotest.failf "missing fleet summary for keeper %S" keeper_name
;;

let test_canonical_owner_and_cross_context_isolation () =
  with_temp_dir "event-queue-owner-a" (fun base_a ->
    with_temp_dir "event-queue-owner-b" (fun base_b ->
      let keeper_a = "owner_a" in
      let keeper_b = "owner_b" in
      let base_a_masc = Filename.concat base_a Common.masc_dirname in
      (match
         Persistence.update_result
           ~base_path:base_a
           ~keeper_name:"owner.with.internal.dots"
           (fun queue -> queue)
       with
       | Ok () -> ()
       | Error error ->
         Alcotest.failf "portable dotted Keeper identity was rejected: %s" error);
      List.iter
        (fun reserved_name ->
          match
            Persistence.update_result
              ~base_path:base_a
              ~keeper_name:reserved_name
              (fun queue -> queue)
          with
          | Error _ -> ()
          | Ok () ->
            Alcotest.failf
              "reserved Keeper path component %S resolved an owner lock"
              reserved_name)
        [ "."; ".." ];

      let held = Atomic.make false in
      let release = Atomic.make false in
      let holder_result = ref None in
      let holder =
        Domain.spawn (fun () ->
          Persistence.update_result
            ~base_path:base_a_masc
            ~keeper_name:keeper_a
            (fun queue ->
               Atomic.set held true;
               await_atomic_in_domain release;
               Queue.enqueue queue (stimulus ~post_id:"domain-a" ~arrived_at:1.0)))
      in
      Fun.protect
        ~finally:(fun () ->
          Atomic.set release true;
          holder_result := Some (Domain.join holder))
        (fun () ->
           await_atomic held;
           Eio.Switch.run (fun sw ->
             let same_attempted = Atomic.make false in
             let same_entered = Atomic.make false in
             let same_done, resolve_same_done = Eio.Promise.create () in
             Eio.Fiber.fork ~sw (fun () ->
               Atomic.set same_attempted true;
               let result =
                 Persistence.update_result
                   ~base_path:base_a
                   ~keeper_name:keeper_a
                   (fun queue ->
                      Atomic.set same_entered true;
                      Queue.enqueue
                        queue
                        (stimulus ~post_id:"fiber-a" ~arrived_at:2.0))
               in
               Eio.Promise.resolve resolve_same_done result);
             await_atomic same_attempted;
             Eio.Fiber.yield ();
             Alcotest.(check bool)
               "same owner cannot enter while Domain owns it"
               false
               (Atomic.get same_entered);

             Persistence.update_result
               ~base_path:base_a
               ~keeper_name:keeper_b
               (fun queue ->
                  Queue.enqueue queue (stimulus ~post_id:"other-keeper" ~arrived_at:3.0))
             |> require_ok "different keeper proceeds while owner A is held";
             Persistence.update_result
               ~base_path:base_b
               ~keeper_name:keeper_a
               (fun queue ->
                  Queue.enqueue queue (stimulus ~post_id:"other-base" ~arrived_at:4.0))
             |> require_ok "different BasePath proceeds while owner A is held";

             Atomic.set release true;
             Eio.Promise.await same_done
             |> require_ok "same-owner fiber completes after release"));
      require_some "Domain holder join" !holder_result
      |> require_ok "Domain holder update";

      Alcotest.(check (list string))
        "BasePath aliases preserve both serialized updates exactly once"
        [ "domain-a"; "fiber-a" ]
        (Persistence.load ~base_path:base_a ~keeper_name:keeper_a |> post_ids);
      Alcotest.(check (list string))
        "different keeper persisted independently"
        [ "other-keeper" ]
        (Persistence.load ~base_path:base_a ~keeper_name:keeper_b |> post_ids);
      Alcotest.(check (list string))
        "different BasePath persisted independently"
        [ "other-base" ]
        (Persistence.load ~base_path:base_b ~keeper_name:keeper_a |> post_ids)))
;;

let test_cancelled_waiter_does_not_leak_owner_lock () =
  with_temp_dir "event-queue-owner-cancel" (fun base_path ->
    let keeper_name = "cancel_owner" in
    let peer_name = "cancel_peer" in
    let held = Atomic.make false in
    let release = Atomic.make false in
    let holder_result = ref None in
    let holder =
      Domain.spawn (fun () ->
        Persistence.update_result ~base_path ~keeper_name (fun queue ->
          Atomic.set held true;
          await_atomic_in_domain release;
          queue))
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set release true;
        holder_result := Some (Domain.join holder))
      (fun () ->
         await_atomic held;
         let waiter_started = Atomic.make false in
         let waiter_entered = Atomic.make false in
         let first_result =
           Eio.Fiber.first
             (fun () ->
                Atomic.set waiter_started true;
                (match
                   Persistence.update_result ~base_path ~keeper_name (fun queue ->
                     Atomic.set waiter_entered true;
                     Queue.enqueue
                       queue
                       (stimulus ~post_id:"cancelled" ~arrived_at:5.0))
                 with
                 | Ok () -> `Waiter_committed
                 | Error message -> `Waiter_failed message))
             (fun () ->
                await_atomic waiter_started;
                `Cancel_waiter)
         in
         (match first_result with
          | `Cancel_waiter -> ()
          | `Waiter_committed ->
            Alcotest.fail "same-owner waiter committed before its owner released"
          | `Waiter_failed message ->
            Alcotest.failf
              "same-owner waiter failed instead of remaining blocked: %s"
              message);
         Alcotest.(check bool)
           "cancelled waiter never entered persistence transform"
           false
           (Atomic.get waiter_entered);
         Persistence.update_result ~base_path ~keeper_name:peer_name (fun queue ->
           Queue.enqueue
             queue
             (stimulus ~post_id:"peer-during-cancel" ~arrived_at:5.5))
         |> require_ok "peer owner proceeds while cancelled owner remains held";
         Atomic.set release true);
    require_some "cancel holder join" !holder_result
    |> require_ok "cancel holder update";

    Persistence.update_result ~base_path ~keeper_name (fun queue ->
      Queue.enqueue queue (stimulus ~post_id:"survivor" ~arrived_at:6.0))
    |> require_ok "owner remains usable after waiter cancellation";
    Alcotest.(check (list string))
      "cancelled waiter committed no durable stimulus"
      [ "survivor" ]
      (Persistence.load ~base_path ~keeper_name |> post_ids);
    Alcotest.(check (list string))
      "peer owner persisted during cancellation"
      [ "peer-during-cancel" ]
      (Persistence.load ~base_path ~keeper_name:peer_name |> post_ids))
;;

let test_selection_batch_keeps_positions_and_errors () =
  with_temp_dir "event-queue-batch" (fun base_path ->
    let admit keeper_name post_id =
      Persistence.update_result ~base_path ~keeper_name (fun queue ->
        Queue.enqueue queue (stimulus ~post_id ~arrived_at:11.0))
      |> require_ok "admit selection"
    in
    admit "alpha" "first";
    admit "beta" "second";
    admit "broken" "third";
    let wal =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
        (Filename.concat "broken" Persistence.transition_wal_filename)
    in
    Out_channel.with_open_bin wal (fun out -> output_string out "truncated");
    let names = [ "beta"; "broken"; "alpha"; ".."; "beta"; "missing" ] in
    let batch names = Persistence.load_selections_for_keepers ~base_path names in
    let expected =
      List.map (fun keeper_name ->
        Persistence.load_selections_with_errors ~base_path ~keeper_name) names
    in
    let posts (row : Persistence.selections_with_errors) =
      List.map (fun (entry : Keeper_event_queue_state.pending_selection) ->
        entry.source.post_id) row.pending
    in
    Alcotest.(check (list (list string))) "per-owner pending entries"
      [ [ "second" ]; []; [ "first" ]; []; [ "second" ]; [] ] (List.map posts expected);
    Alcotest.(check (list bool)) "only faulty entries report errors"
      [ false; true; false; true; false; false ]
      (List.map (fun (r : Persistence.selections_with_errors) -> r.read_errors <> []) expected);
    Alcotest.(check bool) "same selections and diagnostics in input order"
      true (batch names = expected);
    Alcotest.(check bool) "domain reader" true
      (Domain.join (Domain.spawn (fun () -> batch names)) = expected);
    admit "missing" "late";
    Alcotest.(check (list (list string))) "next read sees the write"
      [ [ "late" ]; [ "first" ] ] (List.map posts (batch [ "missing"; "alpha" ]));
    Alcotest.(check string) "broken WAL remains" "truncated"
      (In_channel.with_open_bin wal In_channel.input_all))
;;

let test_cancel_batch_behind_owner () =
  with_temp_dir "event-queue-batch-cancel" (fun base_path ->
    let keeper_name = "held" in
    let entered = Atomic.make false and release = Atomic.make false in
    let names = [ "free"; keeper_name; "later" ] in
    let reader () =
      let busy, signal = Eio.Promise.create () in
      let batch () =
        Persistence.For_testing.load_selections_with_contention
          ~on_contention:(Eio.Promise.resolve signal) ~base_path names
      in
      let await_busy () =
        Alcotest.(check string) "contested owner" keeper_name (Eio.Promise.await busy)
      in
      batch, await_busy
    in
    Persistence.update_result ~base_path ~keeper_name:"later" (fun queue ->
      Queue.enqueue queue (stimulus ~post_id:"suffix" ~arrived_at:6.0))
    |> require_ok "admit suffix";
    let writer =
      Domain.spawn (fun () ->
        Persistence.update_result ~base_path ~keeper_name (fun queue ->
          Atomic.set entered true;
          await_atomic_in_domain release;
          Queue.enqueue queue (stimulus ~post_id:"committed" ~arrived_at:5.0)))
    in
    let rows =
      Fun.protect
        ~finally:(fun () ->
          Atomic.set release true;
          require_ok "batch writer" (Domain.join writer))
        (fun () ->
           await_atomic entered;
           let batch, await_busy = reader () in
           let cancelled =
             Eio.Fiber.first
               (fun () -> ignore (batch ()); false)
               (fun () -> await_busy (); true)
           in
           Alcotest.(check bool) "cancel while the writer holds the queue" true cancelled;
           let batch, await_busy = reader () in
           let rows, () =
             Eio.Fiber.pair batch (fun () ->
               await_busy ();
               Persistence.update_result ~base_path ~keeper_name:"free" (fun queue ->
                 Queue.enqueue queue (stimulus ~post_id:"after-prefix" ~arrived_at:7.0))
               |> require_ok "update the already observed prefix";
               Atomic.set release true)
           in
           rows)
    in
    let posts (row : Persistence.selections_with_errors) =
      Alcotest.(check bool) "successful read" true (row.read_errors = []);
      List.map (fun (entry : Keeper_event_queue_state.pending_selection) ->
        entry.source.post_id) row.pending
    in
    Alcotest.(check (list (list string)))
      "keep the prefix and resume with the commit and suffix"
      [ []; [ "committed" ]; [ "suffix" ] ] (List.map posts rows))
;;

let test_exception_does_not_poison_owner_or_other_lane () =
  with_temp_dir "event-queue-owner-exception" (fun base_path ->
    let keeper_a = "exception_owner" in
    let keeper_b = "exception_peer" in
    (match
       Persistence.update_result ~base_path ~keeper_name:keeper_a (fun _queue ->
         raise Exit)
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "raising transform was reported as committed");
    Persistence.update_result ~base_path ~keeper_name:keeper_a (fun queue ->
      Queue.enqueue queue (stimulus ~post_id:"same-owner" ~arrived_at:7.0))
    |> require_ok "same owner remains usable after exception";
    Persistence.update_result ~base_path ~keeper_name:keeper_b (fun queue ->
      Queue.enqueue queue (stimulus ~post_id:"peer-owner" ~arrived_at:8.0))
    |> require_ok "peer owner remains independent after exception";
    Alcotest.(check (list string))
      "same owner durable state after exception"
      [ "same-owner" ]
      (Persistence.load ~base_path ~keeper_name:keeper_a |> post_ids);
    Alcotest.(check (list string))
      "peer owner durable state after exception"
      [ "peer-owner" ]
      (Persistence.load ~base_path ~keeper_name:keeper_b |> post_ids))
;;

let test_fleet_summary_serializes_with_owner_commit () =
  with_temp_dir "event-queue-owner-summary" (fun base_path ->
    let keeper_name = "summary_owner" in
    let pending = stimulus ~post_id:"pending" ~arrived_at:9.0 in
    let second_pending = stimulus ~post_id:"second-pending" ~arrived_at:10.0 in
    Persistence.persist
      ~base_path
      ~keeper_name
      (Queue.empty
       |> fun queue -> Queue.enqueue queue second_pending
       |> fun queue -> Queue.enqueue queue pending);
    let transform_entered = Atomic.make false in
    let release = Atomic.make false in
    let writer_result = ref None in
    let writer =
      Domain.spawn (fun () ->
        Persistence.update_result ~base_path ~keeper_name (fun _queue ->
          Atomic.set transform_entered true;
          await_atomic_in_domain release;
          Queue.empty))
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set release true;
        writer_result := Some (Domain.join writer))
      (fun () ->
         await_atomic transform_entered;
         Eio.Switch.run (fun sw ->
           let summary_started = Atomic.make false in
           let summary_done = Atomic.make false in
           let summary, resolve_summary = Eio.Promise.create () in
           Eio.Fiber.fork ~sw (fun () ->
             Atomic.set summary_started true;
             let json =
               Persistence.fleet_summary_json
                 ~now:20.0
                 ~base_path
                 ~owner_lifecycle:(fun ~keeper_name:_ -> Persistence.Runnable)
             in
             Atomic.set summary_done true;
             Eio.Promise.resolve resolve_summary json);
           await_atomic summary_started;
           Eio.Fiber.yield ();
           Alcotest.(check bool)
             "summary blocks while the owner transaction is in progress"
             false
             (Atomic.get summary_done);
           Atomic.set release true;
           let json = Eio.Promise.await summary in
           let keeper = keeper_summary keeper_name json in
           Alcotest.(check bool)
             "summary count projection is complete"
             true
             (bool_field "counts_complete" keeper);
           Alcotest.(check int)
             "summary pending count comes from completed snapshot"
             0
             (int_field "pending_count" keeper)));
    require_some "split writer join" !writer_result
    |> require_ok "split writer update")
;;

let () =
  Eio_main.run (fun _env ->
    test_canonical_owner_and_cross_context_isolation ();
    test_cancelled_waiter_does_not_leak_owner_lock ();
    test_selection_batch_keeps_positions_and_errors ();
    test_cancel_batch_behind_owner ();
    test_exception_does_not_poison_owner_or_other_lane ();
    test_fleet_summary_serializes_with_owner_commit ());
  print_endline "test_keeper_event_queue_owner_lock: OK"
;;
