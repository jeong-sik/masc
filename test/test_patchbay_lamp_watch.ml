open Alcotest
open Masc
module Watch = Patchbay_lamp_watch
module Input = Server_observation_input

exception Done

let slug name =
  match Patchbay_first_class.validate_slug name with
  | Ok slug -> slug
  | Error detail -> failwith detail

let lamps ?(cable_turns = []) status =
  {
    Watch.rosters =
      [
        {
          Patchbay_engine.group_id = slug "builders";
          members = [ ("piano", status) ];
        };
      ];
    cable_turns;
  }

let keeper change = Input.Keeper { keeper = "piano"; change }

(* What can move a lamp is what [Patchbay_group_rosters.keeper_status] reads. *)
let test_inputs_that_move_a_lamp () =
  List.iter
    (fun (label, input, expected) ->
      check bool label expected (Watch.can_move_a_lamp input))
    [
      ( "a phase change",
        keeper
          (Input.Phase
             {
               previous = Keeper_state_machine.Running;
               current = Keeper_state_machine.Paused;
             }),
        true );
      ("a turn", keeper Input.Turn, true);
      ("a turn's start or finish", keeper Input.Composite, true);
      ("a Keeper row", keeper Input.Row, true);
      ("the event queue", keeper Input.Event_queue, true);
      ( "the queue's waiting rows",
        keeper
          (Input.Waiting_inventory Keeper_waiting_inventory_broadcast.Event_queue),
        true );
      ("a Keeper made or removed", Input.Every_keeper_row, true);
      ("a chat line", keeper Input.Chat, false);
      ( "an approval count",
        keeper
          (Input.Waiting_inventory
             Keeper_waiting_inventory_broadcast.Approval_count),
        false );
      (* The worker's own notice must not wake it. *)
      ( "the patchbay dataset",
        Input.Dataset Workspace_dataset_event.Patchbay,
        false );
    ]

(* A flag of a Keeper in this workspace wakes the worker; one in another
   workspace does not, and the scope's end stops it. *)
let test_follows_this_workspaces_wake_flags () =
  let dir = Filename.temp_dir "masc-lamp-watch" "" in
  Fun.protect
    ~finally:(fun () -> Sys.rmdir dir)
    (fun () ->
      let own =
        match Config_dir_resolver.canonical_base_path dir with
        | Ok path -> path
        | Error error ->
            failwith (Config_dir_resolver.canonical_base_path_error_to_string error)
      in
      let signals = ref 0 in
      let mine = Keeper_wake_flag.create ~base_path:own ~keeper:"piano" in
      let other = Keeper_wake_flag.create ~base_path:(own ^ "-other") ~keeper:"piano" in
      Eio_main.run (fun _ ->
          Eio.Switch.run (fun sw ->
              Watch.follow_wake_flags ~sw ~base_path:dir (fun () -> incr signals);
              Keeper_wake_flag.set mine true;
              check int "this workspace's flag wakes the worker" 1 !signals;
              Keeper_wake_flag.set other true;
              check int "another workspace's flag does not" 1 !signals));
      Keeper_wake_flag.set mine false;
      check int "the scope's end stops it" 1 !signals)

(* Runs [watch] over lamps the test sets. [announce] records how many reads
   had run when it was called, so a notice can be tied to its read. *)
let with_watch ?(pooled = false) ~announce_result f =
  Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Time.with_timeout_exn clock 20.0 (fun () ->
          let drawn = ref (lamps Patchbay_engine.Member_idle) in
          let reads = Atomic.make 0 in
          let read = Eio.Stream.create 8 in
          let announced = Eio.Stream.create 8 in
          let changes = Change_signal.create () in
          match
            Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
            Eio.Switch.run (fun sw ->
                if pooled then
                  Domain_pool_ref.set
                    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
                Watch.watch ~sw ~clock ~changes
                  ~read:(fun () ->
                    let value = !drawn in
                    Eio.Stream.add read (Atomic.fetch_and_add reads 1 + 1);
                    value)
                  ~announce:(fun () ->
                    let at = Atomic.get reads in
                    Eio.Stream.add announced at;
                    announce_result at);
                f ~drawn ~read ~announced ~changes;
                raise Done)
          with
          | () -> ()
          | exception Done -> ()))

let test_announces_a_lamp_only_when_it_changes () =
  with_watch
    ~announce_result:(fun _ -> Ok ())
    (fun ~drawn ~read ~announced ~changes ->
      check int "the first read" 1 (Eio.Stream.take read);
      check int "the first lamps are announced" 1 (Eio.Stream.take announced);
      Change_signal.announce changes;
      check int "an input reads the lamps again" 2 (Eio.Stream.take read);
      drawn := lamps Patchbay_engine.Member_busy;
      Change_signal.announce changes;
      (* Had the second read announced, its notice would come first. *)
      check int "only the read whose lamp moved is announced" 3
        (Eio.Stream.take announced))

let reads_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
         String.ends_with ~suffix:"Patchbay_lamp_watch.read_on_pool"
           (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let test_reads_the_lamps_on_the_pool () =
  let before = reads_on_the_pool () in
  with_watch ~pooled:true
    ~announce_result:(fun _ -> Ok ())
    (fun ~drawn ~read:_ ~announced ~changes ->
      check int "the first lamps are announced" 1 (Eio.Stream.take announced);
      drawn := lamps Patchbay_engine.Member_busy;
      Change_signal.announce changes;
      check int "a moved lamp is announced" 2 (Eio.Stream.take announced);
      check int "each read was one pool job" 2 (reads_on_the_pool () - before))

(* The Keeper a cable ends at may be in no group. Its turn lights the cable
   and moves no lamp. *)
let test_announces_a_turn_that_took_a_cables_row () =
  with_watch
    ~announce_result:(fun _ -> Ok ())
    (fun ~drawn ~read ~announced ~changes ->
      check int "the first read" 1 (Eio.Stream.take read);
      check int "the first lamps are announced" 1 (Eio.Stream.take announced);
      drawn :=
        lamps Patchbay_engine.Member_idle
          ~cable_turns:
            [
              ( "violin",
                {
                  Patchbay_keeper_delivery.turn_started_at = 1_700_000_000.0;
                  event_ids = [ "ev-1" ];
                } );
            ];
      Change_signal.announce changes;
      check int "the turn's start is announced" 2 (Eio.Stream.take announced);
      drawn := lamps Patchbay_engine.Member_idle;
      Change_signal.announce changes;
      check int "and so is its end" 3 (Eio.Stream.take announced))

let test_a_notice_that_fails_goes_out_with_the_next_read () =
  with_watch
    ~announce_result:(fun at -> if Int.equal at 1 then Error (Failure "down") else Ok ())
    (fun ~drawn:_ ~read ~announced ~changes ->
      check int "the first read" 1 (Eio.Stream.take read);
      check int "the first notice fails" 1 (Eio.Stream.take announced);
      Change_signal.announce changes;
      check int "the same lamps are announced again" 2
        (Eio.Stream.take announced))

(* The rule {!Last_announced.offer} keeps for every producer that uses it. *)
let test_a_notice_that_does_not_go_out_leaves_no_last_value () =
  let last = Last_announced.create ~equal:Int.equal () in
  let refuse = ref true and sent = ref [] in
  let offer value =
    match
      Last_announced.offer last value ~announce:(fun () ->
        if !refuse then (refuse := false; Error (Failure "the stream refused"))
        else (sent := value :: !sent; Ok ()))
    with
    | Last_announced.Announced -> "announced"
    | Unchanged -> "unchanged"
    | Not_sent (_ : exn) -> "not sent" in
  check string "the first notice fails" "not sent" (offer 1);
  check string "the same value goes out on the next offer" "announced" (offer 1);
  check string "then it is the last value" "unchanged" (offer 1);
  refuse := true;
  check string "the notice for a new value fails" "not sent" (offer 2);
  check string "going back to the announced value announces it" "announced" (offer 1);
  let refused = Failure "the announcer raised" in
  (match Last_announced.offer last 3 ~announce:(fun () -> raise refused) with
   | _ -> fail "the announcer's exception was lost"
   | exception exn when exn == refused -> ());
  check string "a notice that raised leaves no last value" "announced" (offer 1);
  check (list int) "the notices that went out" [ 1; 1; 1 ] !sent

let () =
  run "patchbay_lamp_watch"
    [
      ( "inputs",
        [
          test_case "the inputs that move a lamp" `Quick test_inputs_that_move_a_lamp;
          test_case "follows this workspace's wake flags" `Quick
            test_follows_this_workspaces_wake_flags;
        ] );
      ( "watch",
        [
          test_case "announces a lamp only when it changes" `Quick
            test_announces_a_lamp_only_when_it_changes;
          test_case "reads the lamps on the pool" `Quick
            test_reads_the_lamps_on_the_pool;
          test_case "announces a turn that took a cable's row" `Quick
            test_announces_a_turn_that_took_a_cables_row;
          test_case "a notice that fails goes out with the next read" `Quick
            test_a_notice_that_fails_goes_out_with_the_next_read;
          test_case "a notice that does not go out leaves no last value" `Quick
            test_a_notice_that_does_not_go_out_leaves_no_last_value;
        ] );
    ]
