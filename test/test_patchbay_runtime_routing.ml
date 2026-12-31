open Test_patchbay_runtime_fixture

module Patchbay_keeper_delivery = Masc.Patchbay_keeper_delivery
module Patchbay_routing = Masc.Patchbay_routing

module Patchbay_runtime = Masc.Patchbay_runtime
module Workspace = Masc.Workspace

let read_schedules config =
  match Schedule_store.read_state_result config with
  | Ok st -> st.schedules
  | Error err ->
      Alcotest.failf "Schedule_store.read_state_result failed: %s"
        (Schedule_store.read_error_to_string err)

module Keepalive = Env_config_keeper.KeeperKeepalive
module Signal = Masc.Keeper_keepalive_signal

(* Whether the running Keeper [name] was told to wake now. *)
let woken_now ~(config : Workspace.config) name =
  match Masc.Keeper_registry.get ~base_path:config.base_path name with
  | Some entry -> Masc.Keeper_wake_flag.get entry.fiber_wakeup
  | None -> Alcotest.failf "%s is not registered" name

(* Each wake leaves one row in its Keeper's queue and no schedule. The row's
   urgency records the wake, and the wake decides how a running Keeper is
   told: [now] sets its wake flag, [at_tick] sets its next tick boundary as a
   deadline, [carry] tells it nothing. *)
let test_emit_trigger_wake_modes () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path = Filename.concat (Filename.concat config_root "patches") "wakes.toml" in
  write_raw patch_path
    "[patch]\nname = \"Wake Modes\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-now\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-tick\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:beta.in.inbox\"\nwake = \"at_tick\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-carry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:gamma.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let now = 1_700_000_050.0 in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-wake-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-42";
      fact = Patchbay_signal.Task_submitted;
      refs =
        [
          {
            Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
            id = "task-42";
            revision_digest = "rev-1";
          };
        ];
      actor = Some "submitter";
    }
  in
  let keepers = [ "alpha"; "beta"; "gamma" ] in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun keeper_name ->
          Signal.clear_at_tick_pending ~base_path:config.base_path ~keeper_name)
        keepers;
      Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) keepers;
      let effects = Patchbay_routing.emit_trigger ~config ~now env in
      Alcotest.(check int) "3 Wake_keeper effects dispatched" 3 (List.length effects);
      Alcotest.(check int) "no wake makes a schedule" 0
        (List.length (read_schedules config));
      let sentence = "Task task-42 was submitted for verification by submitter." in
      List.iter
        (fun (keeper_name, urgency) ->
          check_rows
            (keeper_name ^ " holds one row of its wake's urgency")
            [ ("ev-wake-1", urgency, sentence) ]
            (queued_events ~config keeper_name))
        [ ("alpha", "immediate"); ("beta", "normal"); ("gamma", "low") ];
      Alcotest.(check (list bool))
        "only the now wake sets the running Keeper's wake flag"
        [ true; false; false ]
        (List.map (woken_now ~config) keepers);
      let expected_tick = Signal.next_turn_tick ~now ~keeper_name:"beta" in
      (* The shipped tick is 300 seconds, so the wake is within one tick. *)
      Alcotest.(check bool) "the at_tick wake is after now" true (expected_tick > now);
      (match Keepalive.turn_tick_sec () with
       | Ok (Keepalive.Every seconds) ->
           Alcotest.(check bool) "the at_tick wake is within one tick" true
             (expected_tick <= now +. seconds)
       | Ok Keepalive.Off -> Alcotest.fail "the shipped tick is 300 seconds, not off"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check (list (option (float 0.001))))
        "only the at_tick wake sets a deadline, at the Keeper's next tick boundary"
        [ None; Some expected_tick; None ]
        (List.map
           (fun keeper_name ->
             Signal.at_tick_deadline_opt ~base_path:config.base_path
               ~keeper_name)
           keepers))

(* The sentence a Keeper reads for a task "submitter" submitted. *)
let task_sentence task_id =
  Printf.sprintf "Task %s was submitted for verification by submitter." task_id

(* The ref of a turn of [keeper_name]: the Keeper's trace and the turn's
   number, as the turn paths build it. *)
let turn_ref keeper_name =
  Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn:1

(* One event is one row per Keeper. Routed again, or delivered by another
   cable, it finds the row already there, and the row keeps the wake it first
   came with. *)
let test_an_event_delivered_twice_is_one_row () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  let envelope = task_submitted ~event_id:"ev-1" ~task_id:"task-1" in
  let one_row = [ ("ev-1", "low", task_sentence "task-1") ] in
  emit ~config ~now:t0 envelope;
  check_rows "the event is queued once" one_row (queued_events ~config "gamma");
  emit ~config ~now:(t0 +. 2.0) envelope;
  check_rows "routing the same event again adds no row" one_row
    (queued_events ~config "gamma");
  (match
     Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:(t0 +. 3.0)
       ~keeper_name:"gamma" ~wake:Patchbay_first_class.Wake_now
       ~cable_id:"c-other" ~operator_authority:false envelope
   with
  | Patchbay_passage.Already_held _ -> ()
  | Patchbay_passage.Delivered _ ->
      Alcotest.fail "another cable queued the same event again"
  | Patchbay_passage.Refused { detail } ->
      Alcotest.failf "the queue refused the second delivery: %s" detail
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the second delivery was not made");
  check_rows "another cable's delivery adds no row and keeps the first wake"
    one_row
    (queued_events ~config "gamma")

(* A carry cable from a Keeper's own turn_closed back to its inbox. The event
   is named by the closed turn's ref, and its row waits in the queue without
   waking the Keeper. *)
let test_turn_closed_event_is_named_by_its_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~turn:(Some (turn_ref "gamma")));
  check_rows "the row is named by the turn's ref and wakes no one"
    [
      ( "trace-gamma#1",
        "low",
        "gamma finished a turn. Check whether there is work for you." );
    ]
    (queued_events ~config "gamma")

(* A turn that ended before it built its first request passed no ref, so its
   turn_closed event gets a minted id. *)
let test_turn_closed_before_the_first_request_gets_a_minted_id () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~turn:None);
  let minted = Printf.sprintf "pb-%s-turn-" Patchbay_routing.boot_nonce in
  match queued_events ~config "gamma" with
  | [ (event_id, _urgency, sentence) ] ->
      Alcotest.(check string) "the Keeper reads that the turn finished"
        "gamma finished a turn. Check whether there is work for you." sentence;
      Alcotest.(check bool) "the turn_closed event has a minted id" true
        (String.starts_with ~prefix:minted event_id)
  | rows ->
      Alcotest.failf "expected only the turn_closed row, got %d"
        (List.length rows)

(* A Task builder-a submitted for verification, and the verification. *)
let review_task ?goal_id config =
  let created =
    Workspace.add_task_with_result ?goal_id config ~title:"verify the output"
      ~priority:2 ~description:""
    |> Result.map_error Workspace.add_task_error_to_string
    |> Result.get_ok
  in
  let task_id = created.Workspace.task_id in
  (task_id, submit_for_review config ~producer:"builder-a" ~task_id)

(* A verification is answered once, so the verdict event is named by the
   verification's id. The verdict is routed from the backlog's outbox, as
   every other fact of a Task is. *)
let test_verdict_event_is_named_by_its_verification () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"verdict"
    [
      carry_cable ~id:"c-verdict" ~from:"domain:verifier.out.verdict_approved"
        ~to_:"keeper:lead.in.inbox";
    ];
  let task_id, verification_id =
    with_installed_runtime ~config (fun () ->
        let task_id, verification_id = review_task config in
        decide_task config ~task_id ~verification_id
          ~verdict:Masc_domain.Verdict_approved;
        (task_id, verification_id))
  in
  check_rows
    "the lead's row names the verification and says which task was approved, \
     and by whom"
    [
      ( verification_id,
        "low",
        Printf.sprintf "Task %s was approved in verification by judge-9 (verification_id %s)."
          task_id verification_id );
    ]
    (queued_events ~config "lead")

(* A rejection whose flaws did not shrink rings [verdict_rejected] and
   [verdict_stopped] together. A rejection without flaws, a first one and a
   shrunk one ring [verdict_rejected] alone (RFC
   a-production-template-brings-qualified-desks-and-typed-checks, layer 5). *)
let test_a_rejection_whose_flaws_did_not_shrink_rings_verdict_stopped () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"stopped"
    [
      carry_cable ~id:"c-rejected" ~from:"domain:verifier.out.verdict_rejected"
        ~to_:"keeper:lead.in.inbox";
      carry_cable ~id:"c-stopped" ~from:"domain:verifier.out.verdict_stopped"
        ~to_:"keeper:auditor.in.inbox";
    ];
  let reject ~task_id ~verification_id ids =
    let flaws =
      Option.map
        (fun ids ->
          Rejection_flaws.of_list
            (List.map
               (fun id -> { Rejection_flaws.id; description = "fix " ^ id })
               ids)
          |> Result.map_error Rejection_flaws.refusal_to_string
          |> Result.get_ok)
        ids
    in
    decide_task config ~task_id ~verification_id
      ~verdict:(Masc_domain.Verdict_rejected { reason = "not yet"; flaws })
  in
  let task_id, verifications =
    with_installed_runtime ~config (fun () ->
        let task_id, without_flaws = review_task config in
        let next ids verification_id =
          reject ~task_id ~verification_id ids;
          resubmit config ~producer:"builder-a" ~task_id
        in
        let first = next None without_flaws in
        let shrunk = next (Some [ "alt-text"; "contrast" ]) first in
        let stopped = next (Some [ "alt-text" ]) shrunk in
        reject ~task_id ~verification_id:stopped
          (Some [ "alt-text"; "focus-order" ]);
        (task_id, [ without_flaws; first; shrunk; stopped ]))
  in
  let rejected verification_id =
    ( verification_id,
      "low",
      Printf.sprintf "Task %s was rejected in verification by judge-9 (verification_id %s)."
        task_id verification_id )
  in
  let did_not_shrink verification_id =
    ( verification_id,
      "low",
      Printf.sprintf
        "Task %s was rejected in verification by judge-9, and its flaws did \
         not shrink (verification_id %s)."
        task_id verification_id )
  in
  match verifications with
  | [ without_flaws; first; shrunk; stopped ] ->
      check_rows "verdict_rejected hears every rejection"
        [
          rejected without_flaws;
          rejected first;
          rejected shrunk;
          did_not_shrink stopped;
        ]
        (queued_events ~config "lead");
      check_rows "verdict_stopped hears only the one whose flaws did not shrink"
        [ did_not_shrink stopped ]
        (queued_events ~config "auditor")
  | _ -> Alcotest.fail "four verifications were opened"

(* The Board's signal hook into the patchbay, as the server sets it. A post,
   a comment under it and an upvote of it each leave one row for a Keeper
   wired to domain:board, and a downvote leaves none. A Direct post, a comment
   under it and an upvote of it leave none: a cable tells no Keeper of a post
   it cannot open. An Unlisted post and a comment under it leave none: the
   Board keeps such a post out of every Keeper's feed. A post in a sub-board
   is heard at that sub-board's jack and at domain:board. *)
let test_board_writes_ring_the_board_jacks () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module Board = Masc.Board in
  let module Board_dispatch = Masc.Board_dispatch in
  let module Recipient_lookup = Masc.Recipient_lookup in
  Mirage_crypto_rng_unix.use_default ();
  write_carry_patch ~config_root ~name:"board"
    (carry_cable ~id:"c-dev" ~from:"board:dev.out.post_published"
       ~to_:"keeper:watcher.in.inbox"
    :: List.map
         (fun port ->
           carry_cable ~id:("c-" ^ port) ~from:("domain:board.out." ^ port)
             ~to_:"keeper:lead.in.inbox")
         [ "post_published"; "comment_published"; "upvoted" ]);
  let every_name_declared =
    Recipient_lookup.make (fun candidate ->
        Ok
          (Result.to_option
             (Board.Agent_id.parse
                (Recipient_lookup.Candidate.to_string candidate))))
  in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok
    (Board_dispatch.init_jsonl ~base_path
       ~recipient_lookup:every_name_declared ());
  Board_dispatch.set_board_signal_hook
    (Patchbay_runtime.observe_board_signal ~config);
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.set_board_signal_hook (fun _ -> ());
      Board_dispatch.reset_for_test ())
    (fun () ->
      let reader = Masc_board_handlers.Board_access.Operator in
      let written = function
        | Ok value -> value
        | Error error -> Alcotest.fail (Board.show_board_error error)
      in
      let post ?visibility ?hearth content =
        match
          Board_dispatch.create_post ~author:"poster" ~content
            ~post_kind:Board.Human_post ?visibility ?hearth ()
        with
        | Ok (post : Board.post) -> Board.Post_id.to_string post.id
        | Error failure ->
            Alcotest.fail (Board.Post_publication_failure.to_string failure)
      in
      let reply post_id =
        let (_ : Board.comment) =
          written
            (Board_dispatch.add_comment ~reader ~post_id ~author:"replier"
               ~content:"a reply" ())
        in
        ()
      in
      let vote post_id ~voter direction =
        let (_ : int) =
          written (Board_dispatch.vote ~reader ~voter ~post_id ~direction)
        in
        ()
      in
      let open_post = post "an open post" in
      reply open_post;
      vote open_post ~voter:"upvoter" Board.Up;
      vote open_post ~voter:"downvoter" Board.Down;
      let direct_post = post ~visibility:Board.Direct "@lead a direct post" in
      reply direct_post;
      vote direct_post ~voter:"upvoter" Board.Up;
      let unlisted_post = post ~visibility:Board.Unlisted "a receipt" in
      reply unlisted_post;
      let dev_post = post ~hearth:"dev" "a post in the dev sub-board" in
      let look = " Check whether there is work for you." in
      let sentences keeper_name =
        queued_events ~config keeper_name
        |> List.map (fun ((_ : string), (_ : string), sentence) -> sentence)
        |> List.sort String.compare
      in
      let published post_id =
        Printf.sprintf "Board post %s was published by poster.%s" post_id look
      in
      Alcotest.(check (list string))
        "a row for each open post, the comment and the upvote, and no other"
        (List.sort String.compare
           [
             published open_post;
             Printf.sprintf "A comment was added to Board post %s by replier.%s"
               open_post look;
             Printf.sprintf "Board post %s was upvoted by upvoter.%s" open_post
               look;
             published dev_post;
           ])
        (sentences "lead");
      Alcotest.(check (list string))
        "the sub-board's jack hears the post in it and no other"
        [ published dev_post ] (sentences "watcher"))

module S = Patchbay_signal
module FC = Patchbay_first_class

(* A new trigger_fact constructor stops this match from compiling. Give it a
   row in [cases] below: the row checks how the Keeper reads it. A schedule
   tick has none: it is queued as the scheduled work it carries, with the
   schedule's own message, and not as a sentence about an event. A guest's
   message and the answer to it have none either, nor has a tool call at the
   Gate: no cable of theirs ends in a Keeper's inbox. A post that calls the
   owner is queued as the post itself. *)
let _every_fact_has_a_row : S.trigger_fact -> unit = function
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _
  | S.Turn_closed | S.Approval _ | S.Task_submitted | S.Task_created
  | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_measured | S.Goal_criterion_reviewed
  | S.Verification_verdict _
  | S.Addon_output_committed _ | S.Addon_exact_requested _
  | S.Addon_action_completed _ | S.Schedule_tick _
  | S.Group_all_idle
  | S.Board_post_published | S.Board_comment_published | S.Board_upvoted
  | S.Panel_settled | S.Panel_degraded | S.Walk_ended _ | S.Check_ended _
  | S.Connector_message _ | S.Owner_mentioned _ | S.Connector_answer _
  | S.Tool_input _ ->
      ()

(* Every fact as a Keeper reads it, in the row the runtime queues: the Work it
   is about, what happened and who did it. A Task or Goal change says what
   changed; any other event says what happened and asks the Keeper to look
   for work. The Work is the Task or Goal a ref names, else the event's
   subject as it is. A deliberation's end is read with its stored outcome,
   in [test_a_deliberation_end_tells_the_keeper_its_outcome]. *)
let test_every_fact_reads_as_work () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let look = " Check whether there is work for you." in
  let task = [ (FC.Task_ref, "task-1") ] in
  let cases =
    [ (S.Task_submitted, "task-1", task, Some "ana",
       "Task task-1 was submitted for verification by ana.")
    ; (S.Task_submitted, "task-9", [], Some "ana",
       "task-9 was submitted for verification by ana.")
    ; (S.Task_created, "task-1", task @ [ (FC.Goal_ref, "goal-1") ], Some "ana",
       "Task task-1 was created by ana.")
    ; (S.Task_transitioned S.Task_claimed, "task-1", task, Some "ana",
       "Task task-1 was claimed by ana.")
    ; (S.Task_transitioned S.Task_started, "task-1", task, Some "ana",
       "Task task-1 was started by ana.")
    ; (S.Task_transitioned S.Task_done, "task-1", task, Some "ana",
       "Task task-1 was marked done by ana.")
    ; (S.Task_transitioned S.Task_cancelled, "task-1", task, None,
       "Task task-1 was cancelled.")
    ; (S.Task_transitioned S.Task_released, "task-1", task, Some "ana",
       "Task task-1 was released back to todo by ana.")
    ; (S.Verification_verdict
         { verdict = S.Verdict_approved; producer = Some "ana"; flaw_progress = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-1") ],
       Some "judge", "Task task-1 was approved in verification by judge (verification_id vrf-1).")
    ; (S.Verification_verdict
         { verdict = S.Verdict_rejected; producer = None; flaw_progress = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-2") ],
       Some "judge", "Task task-1 was rejected in verification by judge (verification_id vrf-2).")
    ; (S.Verification_verdict
         {
           verdict = S.Verdict_rejected;
           producer = Some "ana";
           flaw_progress = Some S.Flaw_progress.Shrunk;
         },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-3") ],
       Some "judge", "Task task-1 was rejected in verification by judge (verification_id vrf-3).")
    ; (S.Verification_verdict
         {
           verdict = S.Verdict_rejected;
           producer = Some "ana";
           flaw_progress = Some S.Flaw_progress.Not_shrinking;
         },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-4") ],
       Some "judge",
       "Task task-1 was rejected in verification by judge, and its flaws did \
        not shrink (verification_id vrf-4).")
    ]
    @ List.map
        (fun (phase, words) ->
          (S.Goal_phase_changed phase, "goal-1", [ (FC.Goal_ref, "goal-1") ],
           Some "ana", "Goal goal-1 moved to " ^ words ^ " by ana."))
        [ (S.Goal_executing, "executing")
        ; (S.Goal_verifying, "verifying")
        ; (S.Goal_awaiting_confirmation, "awaiting confirmation")
        ; (S.Goal_completed, "completed")
        ; (S.Goal_dropped, "dropped")
        ; (S.Goal_paused, "paused")
        ; (S.Goal_blocked, "blocked")
        ]
    @ [ (S.Goal_criterion_reviewed, "goal-1", [ (FC.Goal_ref, "goal-1") ], None,
         "Goal goal-1 had its criterion reviewed.")
      ; (S.Goal_measured, "goal-1", [ (FC.Goal_ref, "goal-1") ], Some "ana",
         "Goal goal-1 has a new measurement by ana.")
      ; (S.Turn_closed, "gamma", [], Some "gamma", "gamma finished a turn." ^ look)
      ; (S.Approval { moment = S.Approval_requested; tool_name = "tool_execute" },
         "appr-1", task, Some "ana",
         "A tool_execute call by ana for Task task-1 is waiting for approval." ^ look)
      ; (S.Approval { moment = S.Approval_approved; tool_name = "tool_execute" },
         "appr-1", [], Some "ana", "A tool_execute call by ana was approved." ^ look)
      ; (S.Approval { moment = S.Approval_rejected; tool_name = "tool_execute" },
         "appr-1", task, Some "ana",
         "A tool_execute call by ana for Task task-1 was rejected." ^ look)
      ; (S.Tool_called { tool_name = "masc_transition" }, "masc_transition", [],
         Some "ana", "A masc_transition call by ana started." ^ look)
      ; (S.Tool_succeeded { tool_name = "masc_transition" }, "masc_transition",
         [], Some "ana", "A masc_transition call by ana succeeded." ^ look)
      ; (S.Tool_failed { tool_name = "masc_transition" }, "masc_transition", [],
         None, "A masc_transition call failed." ^ look)
      ; (S.Addon_output_committed { output_id = "summary" },
         "run-1/inst-1:summary", [ (FC.Addon_output_ref, "run-1/inst-1:summary") ],
         None, "Add-on output summary was updated." ^ look)
      ; (S.Addon_action_completed { action_id = "lint" }, "task-42",
         [ (FC.Addon_output_ref, "run-1/inst-1:act:lint") ], None,
         "Add-on action lint finished for task-42." ^ look)
      ; (S.Group_all_idle, "builders", [], None,
         "Every Keeper in group builders is idle." ^ look)
      ; (S.Board_post_published, "post-1", [ (FC.Board_post_ref, "post-1") ],
         Some "ana", "Board post post-1 was published by ana." ^ look)
      ; (S.Board_comment_published, "post-1",
         [ (FC.Board_post_ref, "post-1#c:c-1") ], Some "ana",
         "A comment was added to Board post post-1 by ana." ^ look)
      ; (S.Board_upvoted, "post-1", [ (FC.Board_post_ref, "post-1#v:ana") ],
         Some "ana", "Board post post-1 was upvoted by ana." ^ look)
      ; (S.Walk_ended S.Walk_answered, "task-1",
         [ (FC.Walk_result_ref, "patch-walk:1") ], None,
         "A walk about task-1 answered." ^ look)
      ; (S.Walk_ended (S.Walk_blocked Patch_walk_laws.Secret), "task-1", [],
         None,
         "A walk about task-1 ended without an answer: its reviewer blocked \
          the draft (secret)." ^ look)
      ; (S.Walk_ended (S.Walk_failed Patch_walk_laws.Walk_error), "task-1", [],
         None,
         "A walk about task-1 ended without an answer: it failed (walk_error)."
         ^ look)
      ; (S.Check_ended { check = slug "page"; ending = Passed },
         "task-1", (FC.Check_ref, "run-1") :: task, Some "ana",
         "Check page on Task task-1, started by ana, passed." ^ look)
      ; (S.Check_ended
           { check = slug "page"
           ; ending =
               Not_shrinking
                 { previous = Failure_progress_laws.Items ("render", [])
                 ; current = Failure_progress_laws.Items ("schema", [ "render" ])
                 }
           },
         "task-1", (FC.Check_ref, "run-2") :: task, Some "ana",
         "Check page on Task task-1, started by ana, stopped, because the \
          steps it fails at did not shrink: they were render, and now they \
          are schema, render." ^ look)
      ; (S.Check_ended
           { check = slug "page"; ending = Timed_out { limit_sec = 10 } },
         "task-1", (FC.Check_ref, "run-3") :: task, Some "ana",
         "Check page on Task task-1, started by ana, ended without a \
          verdict: it ran past its limit of 10 seconds." ^ look)
      ]
  in
  let event_id i = Printf.sprintf "ev-%d" i in
  List.iteri
    (fun i (fact, subject_key, refs, actor, _) ->
      let envelope : S.trigger_envelope =
        {
          event_id = event_id i;
          source = FC.Mod_tasks;
          subject_key;
          fact;
          refs =
            List.map
              (fun (kind, id) -> { FC.kind; id; revision_digest = "rev" })
              refs;
          actor;
        }
      in
      match
        Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:t0 ~keeper_name:"gamma"
          ~wake:FC.Wake_carry ~cable_id:"c-every" ~operator_authority:false
          envelope
      with
      | Patchbay_passage.Delivered _ -> ()
      | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
      | Patchbay_passage.Not_delivered _ ->
          Alcotest.failf "%s was not queued" (event_id i))
    cases;
  let by_event rows =
    List.sort (fun (a, _) (b, _) -> String.compare a b) rows
  in
  Alcotest.(check (list (pair string string)))
    "each event's row reads as its sentence"
    (by_event
       (List.mapi (fun i (_, _, _, _, sentence) -> (event_id i, sentence)) cases))
    (by_event
       (List.map
          (fun (id, _urgency, sentence) -> (id, sentence))
          (queued_events ~config "gamma")))

(* A server always installs the patchbay. With no patch written, a finished
   Keeper turn routes nothing: the Keeper's queue gets no row. *)
let test_installed_runtime_without_patches_writes_nothing () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~turn:(Some (turn_ref "gamma")));
  check_rows "the Keeper's queue gets no row" [] (queued_events ~config "gamma")

(* A carry cable into a group's broadcast jack gives each member a row of its
   own. *)
let test_carry_group_broadcast_reaches_each_member () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        ("[keeper]\nname = \"" ^ name
       ^ "\"\ngroup = \"builders\"\ninstructions = \"build\"\n"))
    [ "builder-a"; "builder-b" ];
  write_carry_patch ~config_root ~name:"broadcast"
    [
      carry_cable ~id:"c-all" ~from:"domain:tasks.out.task_submitted"
        ~to_:"group:builders.in.broadcast";
    ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let row = [ ("ev-1", "low", task_sentence "task-1") ] in
  check_rows "builder-a holds the row" row (queued_events ~config "builder-a");
  check_rows "builder-b holds a row of its own" row
    (queued_events ~config "builder-b")

let test_concurrent_emit_trigger_fibers () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "concurrent.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Concurrent\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-conc\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let tasks =
    List.init 4 (fun i () ->
        let task_id = Printf.sprintf "task-conc-%d" i in
        let env : Patchbay_signal.trigger_envelope =
          {
            event_id = Printf.sprintf "ev-conc-%d" i;
            source = Patchbay_first_class.Mod_tasks;
            subject_key = task_id;
            fact = Patchbay_signal.Task_submitted;
            refs =
              [
                {
                  Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
                  id = task_id;
                  revision_digest = "rev-1";
                };
              ];
            actor = Some "worker-1";
          }
        in
        match
          Patchbay_routing.emit_trigger ~config
            ~now:(1_700_000_200.0 +. float_of_int i)
            env
        with
        | _ :: _ -> ()
        | [] -> Alcotest.failf "expected dispatched effect for %s" task_id)
  in
  Eio.Fiber.all tasks;
  Alcotest.(check (list string))
    "all 4 concurrent deliveries are queued without a lost update"
    [ "ev-conc-0"; "ev-conc-1"; "ev-conc-2"; "ev-conc-3" ]
    (queued_events ~config "watcher"
    |> List.map (fun (event_id, _urgency, _sentence) -> event_id)
    |> List.sort String.compare)

let test_command_cables () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module Command = Masc.Keeper_command_result in
  let cable id tool port keeper =
    carry_cable ~id
      ~from:("tool:" ^ tool ^ ".out." ^ port)
      ~to_:("keeper:" ^ keeper ^ ".in.inbox")
  in
  write_carry_patch ~config_root ~name:"command-routing"
    [ cable "pass" "Execute" "succeeded" "alpha"; cable "fail" "Execute" "failed" "beta"
    ; cable "pass-internal" "tool_execute" "succeeded" "alpha"
    ; cable "fail-internal" "tool_execute" "failed" "beta"
    ; cable "read" "Read" "succeeded" "gamma"
    ; cable "read-failed" "Read" "failed" "gamma" ];
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  let emit result =
    Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some result)
  in
  let completed ?(tool_name = "Execute") ?metadata () =
    (* The displayed body is untrusted, and may only be a preview. *)
    emit (Tool_result.make_ok ~tool_name ~start_time:(Tool_timing.start ())
            ~data:(`Assoc ["ok", `Bool true]) ?metadata ())
  in
  let evidence fields = Masc.Keeper_tool_call_log.execution_evidence_metadata fields in
  let metadata observation = evidence [Command.evidence_field observation] in
  let count name = List.length (queued_events ~config name) in
  let expect why pass fail =
    Alcotest.(check (pair int int)) why (pass, fail) (count "alpha", count "beta")
  in
  completed ~metadata:(metadata (Process (Unix.WEXITED 0))) ();
  expect "only confirmed exit zero selects the success receiver" 1 0;
  let nested = `Assoc ["producer", metadata (Process (Unix.WEXITED 124))] in
  completed ~tool_name:"tool_execute" ~metadata:nested ();
  expect "a gate-authorized nonzero exit selects the failure receiver" 1 1;
  completed ~metadata:(metadata (Timed_out (Default 12.))) ();
  completed ~metadata:(metadata (Process (Unix.WSIGNALED Sys.sigterm))) ();
  expect "a deadline and a signal reach the failure receiver" 1 3;
  completed ~metadata:(metadata (Started "run-one")) ();
  completed ~metadata:(metadata Unknown) ();
  completed ();
  completed ~metadata:(evidence [Command.evidence_field (Process (Unix.WEXITED 0));
                                 Command.evidence_field Unknown]) ();
  completed ~metadata:(`Assoc ["producer", metadata (Process (Unix.WEXITED 0));
                               "producer", metadata (Process (Unix.WEXITED 1))]) ();
  emit (Tool_result.make_deferred ~tool_name:"Execute"
          ~start_time:(Tool_timing.start ()) ());
  let failure ?(tool_name = "Execute") effect_disposition =
    emit (Tool_result.make_err ~tool_name ~start_time:(Tool_timing.start ())
            ~class_:Dependency_unavailable ~effect_disposition ~metadata:(metadata Unknown)
            "no child status")
  in
  failure Effect_outcome_unknown;
  expect "no settlement on start, lost transport, ambiguity or admission" 1 3;
  failure Proven_pre_effect;
  expect "a confirmed refusal is still a failed call" 1 4;
  failure Proven_post_effect;
  expect "a lost publication after the command is a tool failure" 1 5;
  completed ~tool_name:"Read" ();
  Alcotest.(check int) "other tools keep their completion route" 1 (count "gamma");
  failure ~tool_name:"Read" Effect_outcome_unknown;
  Alcotest.(check int) "other tools keep their failure route" 2 (count "gamma")

let test_tool_dispatch_async_under_root_switch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "async-tool.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Async Tool\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-async-tool\"\nfrom = \"tool:masc_dos_load.out.succeeded\"\n\
     to = \"keeper:asyncwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let delivered () = List.length (queued_events ~config "asyncwatch") in
  let eio_snap = Eio_context.snapshot_state () in
  (* Capture after [install]: it chains once per process, so putting back
     hooks captured before it could unchain the cases after this one. *)
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          let ok_res =
            Tool_result.make_ok ~tool_name:"masc_dos_load"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res);
          (* Drainer yields before running file I/O, so caller returns first:
             the routing pass has not written a passage line yet. *)
          Alcotest.(check bool)
            "observer returns before the background routing pass" false
            (Sys.file_exists (passage_record_dir config)));
      Alcotest.(check int) "background drainer queued the first row" 1
        (delivered ());
      (* A subsequent root switch spawns a fresh drainer cleanly. *)
      Eio.Switch.run (fun sw2 ->
          Eio_context.set_switch sw2;
          let ok_res2 =
            Tool_result.make_ok ~tool_name:"masc_dos_load"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res2));
      Alcotest.(check int) "fresh switch drainer queued the second row" 2
        (delivered ()))

(* Jobs a pool worker took under a name ending with [suffix]. Work run in place
   is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
      match member lane json with
      | `Null -> acc
      | lane_json ->
          List.fold_left
            (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
            acc
            (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]

(* Every tool call that settles starts a pass. The pass reads the patches in
   one pool job, and the rosters in another only when some cable leaves a port
   that rings for the event. *)
let test_a_pass_reads_the_rosters_only_for_an_event_a_port_hears () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"task-only" [ task_carry_cable ];
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.run @@ fun sw ->
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let pass envelope =
    let patches_before = pool_jobs_named "Patchbay_routing.read_patches" in
    let rosters_before = pool_jobs_named "Patchbay_group_rosters.read_group_members" in
    let effects = Patchbay_routing.emit_trigger ~config ~now:t0 envelope in
    ( List.length effects
    , pool_jobs_named "Patchbay_routing.read_patches" - patches_before
    , pool_jobs_named "Patchbay_group_rosters.read_group_members" - rosters_before )
  in
  let tool_call =
    Patchbay_producer.envelope
      (Patchbay_producer.Tool_settled
         {
           event_id = "ev-unheard-tool";
           tool_name = "masc_board_post";
           outcome = Patchbay_producer.Succeeded;
           actor = Some "alpha";
         })
  in
  Alcotest.(check (triple int int int))
    "a tool call no port hears: no effect, the patches, no roster" (0, 1, 0)
    (pass tool_call);
  Alcotest.(check (triple int int int))
    "a submission a cable hears: one effect, the patches, the rosters" (1, 1, 1)
    (pass (task_submitted ~event_id:"ev-heard" ~task_id:"task-heard"));
  Alcotest.(check int) "and its receiver has the row" 1
    (List.length (queued_events ~config "gamma"))

let test_runtime_heard_at_keeper_and_group_jacks () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\ninstructions = \"build\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "heard-live.toml")
    "[patch]\nname = \"Live Heard-At\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-k-sub\"\nfrom = \"keeper:builder-a.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-sub\"\nfrom = \"group:builders.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-verdict\"\n\
     from = \"group:builders.out.verdict_approved\"\n\
     to = \"keeper:lead.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      let task_id, verification_id = review_task config in
      (* Both keeper:builder-a and group:builders cables match, but reviewer is
         woken at most once for that event_id. *)
      Alcotest.(check int)
        "reviewer hears the submission once across keeper+group cables" 1
        (List.length (queued_events ~config "reviewer"));
      decide_task config ~task_id ~verification_id
        ~verdict:Masc_domain.Verdict_approved;
      Alcotest.(check int)
        "verdict producer fires group:builders.out.verdict_approved" 1
        (List.length (queued_events ~config "lead")))

(* A Task move goes to the owner the move committed. The backlog here
   already names another owner, as it does when a later move of the Task
   committed before this one was observed. *)
let test_a_move_goes_to_the_owner_it_committed () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"builders\"\ninstructions = \"build\"\n"
           name))
    [ "builder-a"; "builder-b" ];
  let task_id = create_one config "owned task" in
  (match Workspace.claim_task_r config ~agent_name:"builder-b" ~task_id () with
  | Ok _ -> ()
  | Error err ->
      Alcotest.failf "claim: %s" (Masc_domain.masc_error_to_string err));
  write_carry_patch ~config_root ~name:"owner"
    [
      "[[cables]]\nid = \"c-owner\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"group:builders.in.route_owner\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n";
    ];
  with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~agent_name:"builder-a" ~task_id ()) ());
  Alcotest.(check (list string))
    "the wake goes to the submitter the move names, not to the owner the \
     backlog names now"
    [ "builder-a" ]
    (woken_keepers ~config [ "builder-a"; "builder-b" ])

(* The group [reviewers] of rev-a and rev-b, and a cable that tells the
   coordinator when the group is idle. *)
let write_idle_watch ~base_path ~config_root =
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw (Filename.concat keepers_dir "rev-b.toml")
    "[keeper]\nname = \"rev-b\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "idle-watch.toml")
    "[patch]\nname = \"Group All Idle\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-all-idle\"\nfrom = \"group:reviewers.out.all_idle\"\n\
     to = \"keeper:coordinator.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n"

(* What a queued channel row names: the message in the Keeper's own log. *)
let record_channel_message ~base_path ~keeper_name ~event_id =
  let module Attention = Masc.Keeper_external_attention in
  match
    Attention.record_original ~base_path
      {
        Attention.event_id;
        dedupe_key = event_id;
        keeper_name;
        conversation =
          {
            conversation_id = "gate:test";
            surface = Attention.Gate { label = "test"; address = [] };
          };
        external_message = None;
        source_label = "test";
        actor =
          {
            actor_id = None;
            display_name = Some "someone";
            authority = Masc.Keeper_chat_store.External;
            account = None;
          };
        urgency = Attention.Ambient;
        content_preview = "a message";
        content_ref = None;
        received_at = 1_700_000_900.0;
        metadata = [];
        attachments = None;
      }
  with
  | Ok (`Recorded _) -> ()
  | Ok (`Duplicate _) -> Alcotest.failf "%s was already recorded" event_id
  | Error detail -> Alcotest.failf "%s was not recorded: %s" event_id detail

(* Queues a Task event for [keeper_name], as a cable with [wake] delivers it. *)
let deliver_row ~config ~now ~keeper_name ~event_id ~wake =
  match
    Patchbay_keeper_delivery.deliver_to_keeper ~config ~now ~keeper_name ~wake
      ~cable_id:("c-into-" ^ keeper_name) ~operator_authority:false
      (task_submitted ~event_id ~task_id:"task-idle")
  with
  | Patchbay_passage.Delivered _ -> ()
  | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.failf "%s's queue did not take %s" keeper_name event_id

(* The rows leave the queue as they do when they are settled without a turn. *)
let empty_queue ~(config : Workspace.config) keeper_name =
  let module Queue = Masc.Keeper_registry_event_queue in
  let base_path = config.base_path in
  match
    Result.bind (Queue.pending_selections_result ~base_path keeper_name)
      (fun selections ->
        Queue.ack_all_pending_result ~base_path keeper_name ~selections)
  with
  | Ok () -> ()
  | Error detail ->
      Alcotest.failf "%s's queue was not emptied: %s" keeper_name detail

let test_boot_nonce_event_ids_and_group_all_idle () =
  let is_lower_hex16 s =
    String.length s = 16
    && String.for_all
         (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
         s
  in
  Alcotest.(check bool)
    "boot_nonce is 16 lowercase hex chars" true
    (is_lower_hex16 Patchbay_routing.boot_nonce);
  let n1 = Patchbay_routing.fresh_boot_nonce () in
  let n2 = Patchbay_routing.fresh_boot_nonce () in
  Alcotest.(check bool) "fresh nonce 1 is 16-hex" true (is_lower_hex16 n1);
  Alcotest.(check bool) "fresh nonce 2 is 16-hex" true (is_lower_hex16 n2);
  Alcotest.(check bool) "fresh nonces differ" false (String.equal n1 n2);
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_idle_watch ~base_path ~config_root;
  let coordinator_rows () = queued_events ~config "coordinator" in
  let now = 1_700_000_900.0 in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      (* 1. Neither member runs: a group with no idle member says nothing. *)
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      check_rows "stopped members alone are not an idle group" []
        (coordinator_rows ());
      (* 2. rev-a idles while rev-b waits for its model: the group is at
         work. *)
      List.iter (register_running ~config) [ "rev-a"; "rev-b" ];
      let rev_b =
        match Masc.Keeper_registry.get ~base_path:config.base_path "rev-b" with
        | Some entry -> entry
        | None -> Alcotest.fail "rev-b is not registered"
      in
      Atomic.set rev_b.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      check_rows "a busy member suppresses group all_idle" []
        (coordinator_rows ());
      (* 3. Both idle: the end of rev-a's turn emits Group_all_idle. *)
      Atomic.set rev_b.waiting_for_inference false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      (match coordinator_rows () with
      | [ (event_id, urgency, sentence) ] ->
          let expected_prefix = "pb-" ^ Patchbay_routing.boot_nonce ^ "-idle-" in
          Alcotest.(check bool)
            "event_id carries pb-<boot_nonce>-idle-<n> prefix" true
            (String.starts_with ~prefix:expected_prefix event_id);
          Alcotest.(check string)
            "the carry cable's row wakes no one" "low" urgency;
          Alcotest.(check string)
            "a member idle and none busy emits Group_all_idle"
            "Every Keeper in group reviewers is idle. Check whether there is \
             work for you."
            sentence
      | rows ->
          Alcotest.failf "expected 1 row for coordinator, got %d"
            (List.length rows));
      let queue_for_rev_b = deliver_row ~config ~now ~keeper_name:"rev-b" in
      (* 4. A row its cable carried opens no turn, so rev-b is still free and
         the group is seen idle once more. *)
      queue_for_rev_b ~event_id:"ev-carried"
        ~wake:Patchbay_first_class.Wake_carry;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a carried row waiting leaves its Keeper idle" 2
        (List.length (coordinator_rows ()));
      (* 5. A wake latched for rev-b finds only the carried row. No turn
         opens for that row, so the group is seen idle again. *)
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a latched wake with only a carried row leaves its Keeper idle" 3
        (List.length (coordinator_rows ()));
      let queue_low_for_rev_b post_id payload =
        match
          Masc.Keeper_registry_event_queue.enqueue_stimulus_once_durable_result
            ~base_path:config.base_path "rev-b"
            {
              Keeper_event_queue.post_id;
              urgency = Keeper_event_queue.Low;
              arrived_at = now;
              payload;
            }
        with
        | Masc.Keeper_registry_event_queue.Stimulus_enqueued -> ()
        | Masc.Keeper_registry_event_queue.Stimulus_already_present
        | Masc.Keeper_registry_event_queue.Stimulus_shutdown_reserved _
        | Masc.Keeper_registry_event_queue.Stimulus_storage_error _ ->
            Alcotest.failf "rev-b's queue did not take %s" post_id
      in
      (* 6. A Board post that calls no one is queued low. A wake sent for
         something else starts a cycle, and the cycle opens a turn for it. *)
      queue_low_for_rev_b "ev-post"
        (Keeper_event_queue.Board_signal
           {
             kind = Keeper_event_queue.Post_created;
             author = "someone";
             title = "a post";
             content = "for whoever reads it";
             hearth = None;
             updated_at = None;
             audience = Keeper_event_queue.Audience_discoverable;
           });
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a latched wake with a row to read keeps the group at work" 3
        (List.length (coordinator_rows ()));
      (* 7. With no wake latched the same row waits for the periodic
         boundary, and its Keeper is free until then. *)
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row queued without a wake leaves its Keeper idle" 4
        (List.length (coordinator_rows ()));
      (* 8. rev-b's heartbeat took the wake and started its cycle, and the
         cycle waits behind rev-b's chat turn. No wake is latched any more;
         the cycle still opens a turn for the post. *)
      Masc.Keeper_wake_flag.set rev_b.cycle_before_turn true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a cycle before its turn with a row to read keeps the group at work" 4
        (List.length (coordinator_rows ()));
      Masc.Keeper_wake_flag.set rev_b.cycle_before_turn false;
      (* 9. A channel message is queued low as well, but the end of a turn
         opens the next one for it. With no wake latched it still keeps rev-b
         at work, once rev-b's log holds the message. No turn can take it
         before. *)
      queue_low_for_rev_b "ev-channel"
        (Keeper_event_queue.Connector_attention
           {
             event_id = "ev-channel";
             channel = Keeper_continuation_channel.unrouted "test";
           });
      let rev_b_reads_as status =
        Patchbay_group_rosters.keeper_status ~base_path:config.base_path "rev-b"
        = status
      in
      Alcotest.(check bool)
        "a channel message with nothing to read leaves its Keeper idle" true
        (rev_b_reads_as Patchbay_engine.Member_idle);
      record_channel_message ~base_path:config.base_path ~keeper_name:"rev-b"
        ~event_id:"ev-channel";
      Alcotest.(check bool) "with its text there its Keeper has work" true
        (rev_b_reads_as Patchbay_engine.Member_busy);
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a waiting channel message keeps the group at work" 4
        (List.length (coordinator_rows ()));
      empty_queue ~config "rev-b";
      (* 10. A [now] row is work the group has not started. The delivery
         latches a wake; the row keeps rev-b at work without it. *)
      queue_for_rev_b ~event_id:"ev-waking" ~wake:Patchbay_first_class.Wake_now;
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row waiting to open a turn keeps the group at work" 4
        (List.length (coordinator_rows ())))

(* rev-a's turn ends while a row waits for rev-b, and the group's signal is held
   back. The row then leaves rev-b's queue without a turn, so no turn of a
   member ends any more. The next cycle of rev-b brings the signal. *)
let test_a_held_signal_outlives_the_work_it_waited_for () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_idle_watch ~base_path ~config_root;
  let now = 1_700_000_900.0 in
  let signals () = List.length (queued_events ~config "coordinator") in
  let rev_b_cycles_without_a_turn () =
    with_installed_runtime ~config (fun () ->
        Patchbay_runtime.on_keeper_cycle_without_turn ~config
          ~keeper_name:"rev-b")
  in
  let hold_a_signal_behind ~event_id =
    deliver_row ~config ~now ~keeper_name:"rev-b" ~event_id
      ~wake:Patchbay_first_class.Wake_now;
    Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ()
  in
  let group_file =
    Filename.concat (Filename.concat config_root "groups") "reviewers.toml"
  in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) [ "rev-a"; "rev-b" ];
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int)
        "a cycle without a turn asks for no signal of its own" 0 (signals ());
      hold_a_signal_behind ~event_id:"ev-waits";
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int)
        "the row still waits for a turn of rev-b" 0 (signals ());
      empty_queue ~config "rev-b";
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int) "the row is gone" 1 (signals ());
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int) "and the signal goes out once" 1 (signals ());
      (* A group whose file cannot be read may still be there. *)
      hold_a_signal_behind ~event_id:"ev-of-an-unread-group";
      write_raw group_file "[group\n";
      rev_b_cycles_without_a_turn ();
      write_idle_watch ~base_path ~config_root;
      empty_queue ~config "rev-b";
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int)
        "a group whose file reads again still owes its signal" 2 (signals ());
      (* A group that is removed takes what was held for it with it. *)
      hold_a_signal_behind ~event_id:"ev-of-a-group";
      Sys.remove group_file;
      rev_b_cycles_without_a_turn ();
      write_idle_watch ~base_path ~config_root;
      empty_queue ~config "rev-b";
      rev_b_cycles_without_a_turn ();
      Alcotest.(check int)
        "a group made again under its name owes nothing" 2 (signals ()))

(* A Keeper whose declaration does not load may be in any group. Its open turn
   holds the signal of each group back. The end of any turn asks again for a
   signal held back, and the end of this Keeper's turn for nothing else. *)
let test_an_unread_member_in_a_turn_holds_the_idle_signal () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_idle_watch ~base_path ~config_root;
  let signals () = List.length (queued_events ~config "coordinator") in
  let now = 1_700_000_900.0 in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) [ "rev-a"; "rev-b" ];
      let registered name =
        match Masc.Keeper_registry.get ~base_path:config.base_path name with
        | Some entry -> entry
        | None -> Alcotest.failf "%s is not registered" name
      in
      let rev_a = registered "rev-a" in
      let rev_b = registered "rev-b" in
      Atomic.set rev_b.waiting_for_inference true;
      write_raw
        (Filename.concat
           (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
           "rev-b.toml")
        "[keeper\n";
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "rev-b may be in the group and is in a turn" 0 (signals ());
      Atomic.set rev_b.waiting_for_inference false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
      Alcotest.(check int) "the end of its turn brings the signal" 1 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
      Alcotest.(check int)
        "its next turn ends with no signal held back" 1 (signals ());
      (* A turn that its owner stops ends without this question. *)
      Atomic.set rev_b.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Atomic.set rev_b.waiting_for_inference false;
      Alcotest.(check int) "the signal is held back again" 1 (signals ());
      Atomic.set rev_a.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Atomic.set rev_a.waiting_for_inference false;
      Alcotest.(check int) "a member at work keeps it back" 1 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Alcotest.(check int)
        "the end of any other turn brings it" 2 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Alcotest.(check int) "and it goes out once" 2 (signals ());
      (* No turn opens for this row before rev-b's declaration loads. *)
      deliver_row ~config ~now ~keeper_name:"rev-b" ~event_id:"ev-waits"
        ~wake:Patchbay_first_class.Wake_now;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row that opens no turn holds nothing back" 3 (signals ()))

let suites =
  [ ( "routing"
    , [ Alcotest.test_case
            "each wake leaves one queue row of its urgency and no schedule"
            `Quick test_emit_trigger_wake_modes
      ; Alcotest.test_case "an event delivered twice is one row" `Quick
            test_an_event_delivered_twice_is_one_row
      ; Alcotest.test_case "a turn_closed event is named by its turn" `Quick
            test_turn_closed_event_is_named_by_its_turn
      ; Alcotest.test_case
            "a turn closed before its first request gets a minted id" `Quick
            test_turn_closed_before_the_first_request_gets_a_minted_id
      ; Alcotest.test_case "a verdict event is named by its verification"
            `Quick test_verdict_event_is_named_by_its_verification
      ; Alcotest.test_case
            "a rejection whose flaws did not shrink rings verdict_stopped"
            `Quick
            test_a_rejection_whose_flaws_did_not_shrink_rings_verdict_stopped
      ; Alcotest.test_case "Board writes ring the Board jacks" `Quick
            test_board_writes_ring_the_board_jacks
      ; Alcotest.test_case "all four wake modes survive preview until turn completion"
            `Quick Test_patchbay_runtime_turn.test_turn_delivery
      ; Alcotest.test_case "a move goes to the owner it committed" `Quick
            test_a_move_goes_to_the_owner_it_committed
      ; Alcotest.test_case "every event reads as the Work it is about"
            `Quick test_every_fact_reads_as_work
      ; Alcotest.test_case
            "an installed runtime with no patch writes nothing"
            `Quick test_installed_runtime_without_patches_writes_nothing
      ; Alcotest.test_case "carry: a group broadcast reaches each member"
            `Quick test_carry_group_broadcast_reaches_each_member
      ; Alcotest.test_case "concurrent Eio fibers serialize without deadlock"
            `Quick test_concurrent_emit_trigger_fibers
      ; Alcotest.test_case
            "observe_tool_dispatch drains asynchronously under Eio root switch"
            `Quick test_tool_dispatch_async_under_root_switch
      ; Alcotest.test_case "route observed commands, keep starts pending"
            `Quick test_command_cables
      ; Alcotest.test_case
            "a pass reads the rosters only for an event some port hears"
            `Quick test_a_pass_reads_the_rosters_only_for_an_event_a_port_hears
      ; Alcotest.test_case
            "live task_submitted and verdict producer heard at keeper and group"
            `Quick test_runtime_heard_at_keeper_and_group_jacks
      ; Alcotest.test_case
            "16-hex boot_nonce event_ids and group out.all_idle emission"
            `Quick test_boot_nonce_event_ids_and_group_all_idle
      ; Alcotest.test_case
            "a held idle signal outlives the work it waited for" `Quick
            test_a_held_signal_outlives_the_work_it_waited_for
      ; Alcotest.test_case
            "an unread member in a turn holds the idle signal" `Quick
            test_an_unread_member_in_a_turn_holds_the_idle_signal
      ] )
  ]
