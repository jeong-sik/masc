(** The runner that answers a Keeper's Slack guests from its guest inbox (RFC
    a-keeper-answers-its-slack-guests §3.2): one message from its claim to
    its closing row ({!Slack_guest_message_cases}); the walk a saved patch
    names, answering it ({!Slack_guest_patch_walk_cases}); here, one message at a
    time per conversation, walks of several conversations up to the slots,
    a drain that outlives a message that raised, and what a start of a new
    run closes, tells and runs again, once per run. The judgment, the host,
    the walk and Slack are fakes; the inbox and the conversation are real
    files in a temporary directory. *)

open Alcotest
open Masc
open Slack_guest_runner_rig

(* ---------------------------------------------------------------- *)
(* Order and slots                                                  *)
(* ---------------------------------------------------------------- *)

let test_one_conversation_is_answered_in_order () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    let rig = rig () in
    let running = ref 0 in
    let most = ref 0 in
    let walk ~host ~key ~guest ~walk_id =
      incr running;
      most := max !most !running;
      Eio.Fiber.yield ();
      let run = answering_walk rig ~host ~key ~guest ~walk_id in
      decr running;
      run
    in
    with_runner ~slots:3 env base_path (deps ~walk rig) (fun runner ->
      (* The gateway wakes once per message: two drains of one Keeper. *)
      receive base_path (message key 1);
      Runner.wake runner ~engine_name;
      receive base_path (message key 2);
      Runner.wake runner ~engine_name);
    check int "never two walks of one conversation" 1 !most;
    check_walked "each walked once, in order" rig [ "guest 1"; "guest 2" ];
    check
      (list (pair string string))
      "the second walk followed the first"
      [ "guest 1", answer_of "guest 1"; "guest 2", answer_of "guest 2" ]
      (exchanges base_path key))
;;

let test_conversations_walk_together_up_to_the_slots () =
  with_base_path (fun env base_path ->
    List.iter (fun n -> receive base_path (message (thread_key (message_ts n)) n)) [ 1; 2; 3 ];
    let rig = rig () in
    let running = ref 0 in
    let most = ref 0 in
    let two_running, now_two = Eio.Promise.create () in
    let go, let_go = Eio.Promise.create () in
    let walk ~host ~key ~guest ~walk_id =
      incr running;
      most := max !most !running;
      if !running = 2 && not (Eio.Promise.is_resolved two_running)
      then Eio.Promise.resolve now_two ();
      Eio.Promise.await go;
      let run = answering_walk rig ~host ~key ~guest ~walk_id in
      decr running;
      run
    in
    with_runner ~slots:2 env base_path (deps ~walk rig) (fun runner ->
      Runner.wake runner ~engine_name;
      Eio.Promise.await two_running;
      check int "two at once, the third waits" 2 !running;
      Eio.Promise.resolve let_go ());
    check int "never more than the slots" 2 !most;
    check int "each walked once" 3 (List.length !(rig.walked));
    List.iter
      (fun n -> check_kinds "answered" base_path n [ "received"; "claimed"; "answering"; "answered" ])
      [ 1; 2; 3 ])
;;

(* The first message raises after answering, and the guest's next message
   arrives meanwhile, its wake lost: the drain takes it once the first is
   closed. *)
let test_an_exception_ends_the_message_not_the_drain () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let send ~authorize ~keeper_name ~channel_id ~thread_ts ~text =
      if String.equal text (answer_of "guest 1")
      then (
        receive base_path (message key 2);
        failwith "send broke")
      else recording_send rig ~authorize ~keeper_name ~channel_id ~thread_ts ~text
    in
    answer_all env base_path (deps ~send rig);
    check_failed "the first, after answering" base_path 1
      (Line.Executor Line.Executor_failure.Exit_after_answering);
    check_kinds "the second, without a wake" base_path 2
      [ "received"; "claimed"; "answering"; "answered" ];
    check_walked "each walked once" rig [ "guest 1"; "guest 2" ];
    check_posted "the second answer" rig [ reply (answer_of "guest 2") ])
;;

(* ---------------------------------------------------------------- *)
(* A start of a new run                                             *)
(* ---------------------------------------------------------------- *)

let test_start_waits_for_each_app_outside_the_slots () =
  with_base_path (fun env base_path ->
    let old_run = Line.Run_id.fresh () in
    let inbox = inbox base_path in
    let claim () = (Option.get (ok "claim" (Inbox.claim_next inbox old_run))).claim in
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    ok "acting" (Inbox.mark_acting inbox (claim ()));
    ignore (claim () : Inbox.claim);
    let other = "sol" in
    let theirs = ok "other inbox" (Inbox.load ~base_path ~engine_name:other) in
    let other_message = message (thread_key ~engine_name:other (message_ts 3)) 3 in
    ignore (ok "other message" (Inbox.receive theirs other_message) : Inbox.receipt);
    let rig = rig () in
    let sent, resolve = Eio.Promise.create () in
    let send ~authorize ~keeper_name ~channel_id ~thread_ts ~text =
      let result = recording_send rig ~authorize ~keeper_name ~channel_id ~thread_ts ~text in
      if String.equal keeper_name other then Eio.Promise.resolve resolve ();
      result
    in
    let recheck (r : Line.received) =
      match Slack_apps.open_keeper_bot ~keeper_name:r.conversation.engine_name with
      | None -> Message.Undecided "no verified app"
      | Some _ -> Message.Still_admitted
    in
    Slack_apps.begin_keeper_app_load ();
    with_runner ~slots:1 env base_path (deps ~recheck ~send rig) (fun runner ->
      Runner.wake_existing runner;
      Eio.Fiber.yield ();
      check_posted "discovery sends nothing" rig [];
      Slack_apps.set_keeper_apps ~folder_problems:[] [ starting engine_name; starting other ];
      hello other;
      Eio.Promise.await sent;
      check_kinds "notice still owed" base_path 1 [ "received"; "claimed"; "acting" ];
      check_kinds "no premature release" base_path 2 [ "received"; "claimed" ];
      hello engine_name);
    check_failed "acted" base_path 1 Line.Restart_after_acting;
    check_kinds "answered without a new message" base_path 2
      [ "received"; "claimed"; "claimed"; "answering"; "answered" ];
    check_walked "the other Keeper had the slot first" rig [ "guest 3"; "guest 2" ];
    check_posted "one notice and one answer after verification" rig
      [ Reply { keeper = other; channel = channel_id; thread = message_ts 3; text = answer_of "guest 3" }
      ; ephemeral Notice.Cannot_answer
      ; reply ~thread:(message_ts 2) (answer_of "guest 2")
      ])
;;

let test_inactive_app_leaves_a_message_for_registration () =
  let module Gateway = Server_slack_in_process_gateway in
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    Env_config_slack.configure_connector Disabled;
    Slack_apps.begin_keeper_app_load ();
    answer_all env base_path (deps rig);
    check_kinds "disabled finished without a claim" base_path 1 [ "received" ];
    Env_config_slack.configure_connector Enabled;
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    with_runner env base_path (deps rig) (fun runner ->
      Runner.wake_existing runner;
      Eio.Fiber.yield ();
      check_kinds "missing app left the message" base_path 1 [ "received" ];
      let previous = Atomic.exchange Gateway.guest_runner (Gateway.Running (Runner.wake runner)) in
      Fun.protect ~finally:(fun () -> Atomic.set Gateway.guest_runner previous) (fun () ->
        Slack_apps.upsert_keeper_app ~keeper_name:engine_name (snd (starting engine_name));
        Gateway.For_testing.wake_guest_inbox ~base_path ~keeper_name:engine_name;
        hello engine_name));
    check_posted "registration wakes the original message" rig [ reply (answer_of "guest 1") ])
;;

(* The notice to the acted message raises; the claimed one still runs. *)
let test_a_start_closes_tells_and_runs_again () =
  with_base_path (fun env base_path ->
    let old_run = Line.Run_id.fresh () in
    let inbox = inbox base_path in
    let claim_of n =
      match ok "claim" (Inbox.claim_next inbox old_run) with
      | Some { claim; received } when Line.Event_id.equal received.event_id (event n) -> claim
      | Some _ | None -> failf "the old run did not claim %d" n
    in
    (* The old run: message 1 acted, message 2 was being sent, message 3 was
       only claimed. *)
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    receive base_path (message (thread_key (message_ts 3)) 3);
    let first = claim_of 1 in
    ok "acting" (Inbox.mark_acting inbox first);
    let second = claim_of 2 in
    ok "answering" (Inbox.answering inbox second ~text:"half sent");
    ignore (claim_of 3 : Inbox.claim);
    (* A walk the old run left on disk. *)
    let leftover =
      List.fold_left
        Filename.concat
        (Conversation.guests_dir ~base_path ~engine_name)
        [ "walks"; "old-walk" ]
    in
    Fs_compat.mkdir_p leftover;
    let rig = rig () in
    let send_ephemeral ~authorize ~keeper_name ~channel_id ~user_id ~thread_ts ~text =
      ignore
        (recording_ephemeral rig ~authorize ~keeper_name ~channel_id ~user_id ~thread_ts ~text
         : (unit, Server_slack_in_process_gateway.reply_failure) result);
      failwith "ephemeral broke"
    in
    with_runner env base_path (deps ~send_ephemeral rig) Runner.wake_existing;
    check bool "the leftover walk is gone" false (Sys.file_exists leftover);
    check_failed "acted" base_path 1 Line.Restart_after_acting;
    check_failed "was sending" base_path 2 Line.Restart_while_answering;
    check_kinds "claimed again and answered" base_path 3
      [ "received"; "claimed"; "claimed"; "answering"; "answered" ];
    check_walked "only the claimed one walks again" rig [ "guest 3" ];
    check_posted
      "the acted one is told, the one being sent is not"
      rig
      [ ephemeral Notice.Cannot_answer; reply ~thread:(message_ts 3) (answer_of "guest 3") ])
;;

(* A wake later in the run neither sweeps the walks nor starts the inbox
   again: the walk running now keeps its folder. *)
let test_a_later_wake_neither_sweeps_nor_starts_again () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    let walking, now_walking = Eio.Promise.create () in
    let go, let_go = Eio.Promise.create () in
    let walk ~host ~key ~guest ~walk_id =
      let walk_base =
        List.fold_left
          Filename.concat
          (Conversation.guests_dir ~base_path ~engine_name)
          [ "walks"; walk_id ]
      in
      Fs_compat.mkdir_p walk_base;
      Eio.Promise.resolve now_walking walk_base;
      Eio.Promise.await go;
      answering_walk rig ~host ~key ~guest ~walk_id
    in
    with_runner ~slots:1 env base_path (deps ~walk rig) (fun runner ->
      Runner.wake runner ~engine_name;
      let walk_base = Eio.Promise.await walking in
      Runner.wake runner ~engine_name;
      for _ = 1 to 10 do
        Eio.Fiber.yield ()
      done;
      check bool "the running walk keeps its folder" true (Sys.file_exists walk_base);
      Eio.Promise.resolve let_go ());
    check_kinds "answered" base_path 1 [ "received"; "claimed"; "answering"; "answered" ];
    check_walked "walked once" rig [ "guest 1" ])
;;

(* Files sit beside the Keepers' runtime folders, such as
   [<keeper>.json]. A file is no Keeper folder: no guest folder is looked
   for under it, so it is neither woken nor reported unreadable. *)
let test_a_file_beside_the_keeper_folders_is_no_keeper () =
  with_base_path (fun _env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
    Fs_compat.mkdir_p (Filename.concat keepers_dir "luna");
    List.iter
      (fun name ->
         Out_channel.with_open_bin (Filename.concat keepers_dir name) (fun oc ->
           output_string oc "{}"))
      [ engine_name ^ ".json"; "luna.decisions.jsonl" ];
    match Runner.guest_folders ~base_path with
    | Error detail -> fail detail
    | Ok { Runner.with_guests; unreadable } ->
      check (list string) "only the Keeper with a guest folder" [ engine_name ] with_guests;
      check (list (pair string string)) "no file is an unreadable folder" [] unreadable)
;;

let () =
  run
    "server_slack_guest_runner"
    [ "one message", Slack_guest_message_cases.one_message
    ; "exit rows", Slack_guest_message_cases.exit_rows
    ; "a patch's walk", Slack_guest_patch_walk_cases.cases
    ; ( "order and slots"
      , [ test_case
            "one conversation is answered in order"
            `Quick
            test_one_conversation_is_answered_in_order
        ; test_case
            "conversations walk together up to the slots"
            `Quick
            test_conversations_walk_together_up_to_the_slots
        ; test_case
            "an exception ends the message, not the drain"
            `Quick
            test_an_exception_ends_the_message_not_the_drain
        ] )
    ; ( "start"
      , [ test_case "restored claims and notices wait for their own app"
            `Quick test_start_waits_for_each_app_outside_the_slots
        ; test_case "disabled and absent apps leave the message for registration"
            `Quick test_inactive_app_leaves_a_message_for_registration
        ; test_case
            "a start closes, tells and runs again"
            `Quick
            test_a_start_closes_tells_and_runs_again
        ; test_case
            "a later wake neither sweeps nor starts again"
            `Quick
            test_a_later_wake_neither_sweeps_nor_starts_again
        ; test_case
            "a file beside the Keeper folders is no Keeper"
            `Quick
            test_a_file_beside_the_keeper_folders_is_no_keeper
        ] )
    ]
;;
