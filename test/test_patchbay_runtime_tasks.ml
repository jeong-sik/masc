open Test_patchbay_runtime_fixture

module Patchbay_kept_sources = Masc.Patchbay_kept_sources
module Patchbay_runtime = Masc.Patchbay_runtime
module Workspace = Masc.Workspace

module FC = Patchbay_first_class

(* Task creation tells its observers after every lock it held is released.
   The patchbay is one observer, and it never decides whether a Task is
   created. *)

let task_ids_in_backlog config =
  List.map (fun (t : Masc_domain.task) -> t.id) (Workspace.read_backlog config).tasks

let create_batch ?created_by config titles =
  match
    Workspace.batch_add_tasks_with_contracts_result ?created_by config
      (List.map (fun title -> (title, 2, "", None, None)) titles)
  with
  | Ok created -> created.Workspace.task_ids
  | Error err ->
      Alcotest.failf "batch_add_tasks_with_contracts_result: %s"
        (Workspace.batch_add_tasks_error_to_string err)

let with_created_observer observer f =
  let saved = Atomic.get Workspace_hooks.observe_task_created_fn in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_created_fn saved)
    (fun () ->
      Atomic.set Workspace_hooks.observe_task_created_fn observer;
      f ())

(* What runs when the patchbay is not installed: an observer that only
   counts. *)
let test_a_task_is_created_with_no_patchbay () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let calls = ref 0 in
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> incr calls)
    (fun () ->
      let single = create_one ~created_by:"coordinator" config "one" in
      let batch = create_batch ~created_by:"coordinator" config [ "two"; "three" ] in
      Alcotest.(check (list string))
        "backlog" (single :: batch) (task_ids_in_backlog config);
      Alcotest.(check int) "one observer call per Task" 3 !calls)

let test_a_task_is_created_when_its_observer_raises () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let heard = ref [] in
  with_created_observer
    (fun _config ~created_by:_ ~task_id ~goal_id:_ ->
      heard := task_id :: !heard;
      failwith "observer down")
    (fun () ->
      let single = create_one ~created_by:"coordinator" config "one" in
      let batch = create_batch ~created_by:"coordinator" config [ "two"; "three" ] in
      Alcotest.(check (list string))
        "backlog" (single :: batch) (task_ids_in_backlog config);
      Alcotest.(check (list string))
        "every Task reached the observer once" (single :: batch)
        (List.rev !heard))

let test_a_cancellation_from_the_observer_propagates () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ ->
      raise (Eio.Cancel.Cancelled Exit))
    (fun () ->
      (match
         Workspace.add_task_with_result config ~title:"one" ~priority:2
           ~description:""
       with
      | exception Eio.Cancel.Cancelled _ -> ()
      | Ok _ | Error _ -> Alcotest.fail "the cancellation did not propagate");
      Alcotest.(check int)
        "the Task was committed before its observer ran" 1
        (List.length (task_ids_in_backlog config)))

(* The members of group [workers]. *)
let workers = [ "worker-a"; "worker-b" ]

(* Two workers in group [workers], and a patch whose cable wakes one of them
   when [coordinator] creates a Task. *)
let write_hand_out ~base_path ~config_root =
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "workers.toml")
    "[group]\nname = \"Workers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"workers\"\ninstructions = \"work\"\n"
           name))
    workers;
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "hand-out.toml")
    "[patch]\nname = \"Hand Out\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"created-to-workers\"\n\
     from = \"keeper:coordinator.out.task_created\"\n\
     to = \"group:workers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"

let test_a_task_the_coordinator_creates_wakes_one_worker () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  (* The hook [install] puts in place, on a counting hook. Setting it directly
     checks the chaining whichever test installed first. *)
  let prior_calls = ref 0 in
  Patchbay_runtime.install ();
  with_created_observer
    (Patchbay_runtime.chain_task_created
       (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> incr prior_calls))
    (fun () ->
      let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
      Alcotest.(check int) "one worker woken" 1
        (List.length (woken_keepers ~config workers));
      let (_ : string) = create_one ~created_by:"worker-a" config "own work" in
      let (_ : string) = create_one config "no creator" in
      Alcotest.(check int) "no one else woken" 1
        (List.length (woken_keepers ~config workers));
      let (_ : string list) =
        create_batch ~created_by:"coordinator" config [ "first"; "second" ]
      in
      Alcotest.(check int)
        "each Task of a batch wakes a worker" 3
        (List.length (woken_keepers ~config workers));
      Alcotest.(check int) "the replaced hook ran once per Task" 5 !prior_calls)

(* [install] puts the creation hook in place: with nothing else set, a Task
   the coordinator creates wakes a worker. *)
let test_install_routes_a_created_task () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  with_installed_runtime ~config (fun () ->
      let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
      ());
  Alcotest.(check int) "one worker woken" 1
    (List.length (woken_keepers ~config workers))

(* A worker the engine does not admit by its owner, such as a definition
   nobody owns, never runs. Under a host-tool access the engine admits no
   name: the Task the coordinator creates wakes no worker. The access stays
   published until the routing fiber has run. Only the routing writes the
   passage record, and nothing else routes here, so the record shows that the
   routing ran. *)
let test_a_worker_the_engine_does_not_admit_takes_no_work () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Host_tool { base_path })
    (fun () ->
      with_installed_runtime ~config (fun () ->
          let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
          ()));
  Alcotest.(check (list string)) "no worker woken" [] (woken_keepers ~config workers);
  Alcotest.(check bool) "the routing wrote its passage line" true
    (Sys.file_exists (passage_record_dir config))

(* A batch hears each Task's Goal as the link stores it: trimmed, and none for
   a blank id. *)
let test_a_batch_announces_each_goal_trimmed () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let heard = ref [] in
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id ->
      heard := goal_id :: !heard)
    (fun () ->
      match
        Workspace.batch_add_tasks_with_contracts_result config
          [
            ("padded", 2, "", None, Some " goal-a ");
            ("blank", 2, "", None, Some "  ");
            ("loose", 2, "", None, None);
          ]
      with
      | Ok (_ : Workspace.batch_add_tasks_success) ->
          Alcotest.(check (list (option string)))
            "goals heard" [ Some "goal-a"; None; None ] (List.rev !heard)
      | Error err ->
          Alcotest.failf "batch_add_tasks_with_contracts_result: %s"
            (Workspace.batch_add_tasks_error_to_string err))

(* A Task created under a Goal carries a pointer at it, so a goal filter on
   task_created hears the Tasks created under that Goal and no others. *)
let test_a_goal_filter_hears_tasks_created_under_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-created\"\n\
     from = \"domain:tasks.out.task_created\"\n\
     to = \"keeper:planner.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n";
  let create ?goal_id title =
    match
      Workspace.add_task_with_result ?goal_id config ~title ~priority:2
        ~description:""
    with
    | Ok _ -> ()
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  Patchbay_runtime.install ();
  with_created_observer
    (Patchbay_runtime.chain_task_created
       (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> ()))
    (fun () ->
      create ~goal_id:"goal-2" "under goal-2";
      create "under no Goal";
      check_rows "no wake outside the cable's Goal" []
        (queued_events ~config "planner");
      create ~goal_id:"goal-1" "under goal-1";
      let urgencies =
        List.map (fun (_, urgency, _) -> urgency) (queued_events ~config "planner")
      in
      Alcotest.(check (list string))
        "the matching task_created cable requests one immediate wake"
        [ Keeper_event_queue.urgency_to_string Keeper_event_queue.Immediate ]
        urgencies)

(* A submission reads its Task's Goals from the link registry, so a goal
   filter on task_submitted hears a Task linked to that Goal, and a filter on
   another Goal does not. *)
let test_a_goal_filter_hears_a_submitted_task_linked_to_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-submitted\"\n\
     from = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:planner.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"goal-2-submitted\"\n\
     from = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:auditor.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-2\"\n\
     exclude_actor = false\n";
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"under goal-1" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~agent_name:"builder" ~task_id ()) ());
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "planner" ]
    (woken_keepers ~config [ "planner"; "auditor" ])

(* A verdict reads its Task's Goals from the link registry too, so a goal
   filter on verdict_approved hears the approval of a Task linked to that
   Goal, and a filter on another Goal does not. *)
let test_a_goal_filter_hears_an_approved_task_linked_to_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-approved\"\n\
     from = \"domain:verifier.out.verdict_approved\"\n\
     to = \"keeper:approver.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"goal-2-approved\"\n\
     from = \"domain:verifier.out.verdict_approved\"\n\
     to = \"keeper:auditor.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-2\"\n\
     exclude_actor = false\n";
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"under goal-1" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  with_installed_runtime ~config (fun () ->
      let verification_id =
        submit_for_review config ~producer:"builder" ~task_id
      in
      decide_task config ~task_id ~verification_id
        ~verdict:Masc_domain.Verdict_approved);
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "approver" ]
    (woken_keepers ~config [ "approver"; "auditor" ])

(* An approval request and its decision, as the approval queue itself tells
   them. The request's Keeper is the source, so each moment is heard at that
   Keeper's jack and at its group's, and it points at the request's Task and
   that Task's Goal. A request from a name no Keeper has is told to no one. *)
let test_an_approvals_moments_reach_the_cables () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module Queue = Masc.Keeper_approval_queue in
  (* The queue keys its store by this path, and the runtime finds the
     workspace's config by it. *)
  let queue_path = (config : Workspace.config).base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  write_raw
    (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\n\
     instructions = \"build\"\n";
  (* The Keeper that asks has run a turn, so it has its meta file. The
     approval queue delivers a decision only to a Keeper that has one. *)
  (match
     Result.bind
       (Masc_test_deps.meta_of_json_fixture
          (`Assoc [ ("name", `String "builder-a") ]))
       (Masc.Keeper_meta_store.replace_snapshot config)
   with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "the meta of builder-a: %s" detail);
  write_carry_patch ~config_root ~name:"approvals"
    [ carry_cable ~id:"c-asked" ~from:"keeper:builder-a.out.approval_requested"
        ~to_:"keeper:lead.in.inbox"
    ; carry_cable ~id:"c-approved" ~from:"group:builders.out.approval_approved"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-rejected" ~from:"group:builders.out.approval_rejected"
        ~to_:"keeper:reviewer.in.inbox"
    ; "[[cables]]\nid = \"c-goal\"\nfrom = \"keeper:builder-a.out.all\"\n\
       to = \"keeper:planner.in.inbox\"\nwake = \"carry\"\n\
       when = \"goal:goal-1\"\nexclude_actor = false\n"
    ; carry_cable ~id:"c-ghost" ~from:"keeper:ghost.out.approval_requested"
        ~to_:"keeper:alpha.in.inbox"
    ];
  let request ?task_id ~keeper_name tool_name =
    match
      Queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name ~tool_name ~call_summary:None
        ~input:(`Assoc [ ("target", `String tool_name) ])
        ~base_path:queue_path ?task_id ()
    with
    | Ok submission -> submission.approval_id
    | Error error ->
        Alcotest.failf "submit_pending: %s"
          (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  let decide id decision =
    match
      Queue.resolve_with_policy ~base_path:queue_path ~id ~decision
        ~source:Keeper_approval_queue_rules_types.Human_operator ()
    with
    | Ok _ -> ()
    | Error error ->
        Alcotest.failf "resolve_with_policy: %s"
          (Queue.resolve_error_to_string error)
  in
  (* The patchbay rows a Keeper's queue holds: each one's event and sentence,
     in an order that does not depend on arrival. *)
  let heard keeper_name =
    List.sort compare
      (List.map
         (fun (event_id, _urgency, sentence) -> (event_id, sentence))
         (queued_events ~config keeper_name))
  in
  (* A turn of [keeper_name] takes every row its queue holds. *)
  let take_rows keeper_name =
    match
      Result.bind
        (Keeper_event_queue_persistence.pending_selections_result
           ~base_path:queue_path ~keeper_name)
        (List.fold_left
           (fun taken selection ->
             Result.bind taken (fun () ->
                 Keeper_event_queue_persistence.ack_pending_result
                   ~base_path:queue_path ~keeper_name ~selection ()))
           (Ok ()))
    with
    | Ok () -> ()
    | Error reason ->
        Alcotest.failf "taking the rows of %s: %s" keeper_name reason
  in
  let look = " Check whether there is work for you." in
  let rows = Alcotest.(list (pair string string)) in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state (fun () ->
      (match Queue.install_persistence ~base_path:queue_path with
      | Ok _ -> ()
      | Error error ->
          Alcotest.failf "install_persistence: %s"
            (Masc.Keeper_approval_queue_result.install_error_to_string error));
      with_installed_runtime ~config (fun () ->
          let task_id =
            match
              Workspace.add_task_with_result ~goal_id:"goal-1" config
                ~title:"needs a tool" ~priority:2 ~description:""
            with
            | Ok created -> created.Workspace.task_id
            | Error err ->
                Alcotest.failf "add_task_with_result: %s"
                  (Workspace.add_task_error_to_string err)
          in
          let with_task =
            request ~task_id ~keeper_name:"builder-a" "tool_execute"
          in
          let asked_with_task =
            ( "approval:" ^ with_task ^ ":requested"
            , Printf.sprintf
                "A tool_execute call by builder-a for Task %s is waiting for \
                 approval.%s"
                task_id look )
          in
          Alcotest.check rows "the request is heard at the Keeper's own jack"
            [ asked_with_task ] (heard "lead");
          Alcotest.(check (list string))
            "and by the cable that asks for the Goal of its Task"
            [ fst asked_with_task ]
            (List.map fst (heard "planner"));
          Alcotest.(check int)
            "no decision is heard yet" 0
            (List.length (heard "watcher") + List.length (heard "reviewer"));
          decide with_task Keeper_approval_queue_rules_types.Decision.Approve;
          let approved_event = "approval:" ^ with_task ^ ":approved" in
          Alcotest.check rows "the approval is heard at the Keeper's group"
            [ ( approved_event
              , Printf.sprintf
                  "A tool_execute call by builder-a for Task %s was approved.%s"
                  task_id look )
            ]
            (heard "watcher");
          Alcotest.(check (list string))
            "the Goal cable hears the decision as a second event"
            (List.sort compare [ fst asked_with_task; approved_event ])
            (List.map fst (heard "planner"));
          Alcotest.(check int)
            "the request cable hears no decision" 1
            (List.length (heard "lead"));
          (* The same resolve request sent again repeats the delivery and
             tells nothing. With the watcher's row taken out of its queue, a
             second telling would show there as a new row. *)
          take_rows "watcher";
          decide with_task Keeper_approval_queue_rules_types.Decision.Approve;
          Alcotest.(check int)
            "a repeated delivery of the decision is not told again" 0
            (List.length (heard "watcher"));
          let without_task =
            request ~keeper_name:"builder-a" "filesystem_write"
          in
          decide without_task
            (Keeper_approval_queue_rules_types.Decision.Reject "not now");
          Alcotest.check rows "a request that names no Task is told without one"
            (List.sort compare
               [ asked_with_task
               ; ( "approval:" ^ without_task ^ ":requested"
                 , "A filesystem_write call by builder-a is waiting for approval."
                   ^ look )
               ])
            (heard "lead");
          Alcotest.check rows "the rejection is heard at the Keeper's group"
            [ ( "approval:" ^ without_task ^ ":rejected"
              , "A filesystem_write call by builder-a was rejected." ^ look )
            ]
            (heard "reviewer");
          Alcotest.(check int)
            "a request with no Task has no Goal for the Goal cable" 2
            (List.length (heard "planner"));
          let (_ : string) = request ~keeper_name:"ghost" "tool_execute" in
          Alcotest.(check int)
            "a request from a name no Keeper has is told to no one" 0
            (List.length (heard "alpha"))))

(* A Task's submission told through the hook the backlog calls points at the
   Goal the Task is linked to, so a goal filter on the submission jack hears
   the Tasks of its Goal. When the link registry does not read, the
   submission carries no Goal pointer: a cable that asks for a Goal adds no
   row and a line that says why, and a cable that asks for none delivers. *)
let test_a_goal_filter_hears_the_moves_of_its_goals_tasks () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let goal_cable ~id ~goal =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:planner.in.inbox\"\nwake = \"carry\"\n\
       when = \"goal:%s\"\nexclude_actor = false\n"
      id goal
  in
  write_carry_patch ~config_root ~name:"goal-moves"
    [ goal_cable ~id:"c-goal-1" ~goal:"goal-1"
    ; goal_cable ~id:"c-goal-2" ~goal:"goal-2"
    ; carry_cable ~id:"c-every" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let create ?goal_id title =
    match
      Workspace.add_task_with_result ?goal_id config ~title ~priority:2
        ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  let submit task_id =
    publish_committed_move
      config
      (submitted_move ~agent_name:"worker-1" ~task_id ()) ()
  in
  let rows keeper_name = List.length (queued_row_ids ~config keeper_name) in
  let linked =
    with_installed_runtime ~config (fun () ->
        let linked = create ~goal_id:"goal-1" "under goal-1" in
        let loose = create "under no Goal" in
        submit linked;
        submit loose;
        linked)
  in
  Alcotest.(check int)
    "the planner hears the submission of goal-1's Task only" 1
    (rows "planner");
  Alcotest.(check int) "the watcher hears both" 2 (rows "watcher");
  let primary = Workspace_goal_index.goal_task_links_path config in
  let original = In_channel.with_open_bin primary In_channel.input_all in
  write_raw primary {|{"links":"damaged"}|};
  with_installed_runtime ~config (fun () -> submit linked);
  Alcotest.(check int)
    "with the links unread the planner gets no row" 1 (rows "planner");
  Alcotest.(check int) "and the watcher still gets its row" 3 (rows "watcher");
  let told cable_id =
    List.filter_map
      (fun (line : Patchbay_passage.t) ->
        if not (String.equal line.cable_id cable_id) then None
        else
          Some
            (match (line.receiver, line.outcome) with
            | Patchbay_passage.Keeper { name; _ }, Patchbay_passage.Delivered _
              ->
                "delivered to " ^ name
            | ( Patchbay_passage.Cable_end jack
              , Patchbay_passage.Not_delivered Patchbay_passage.Goal_links_unread
              ) ->
                "goal links unread at " ^ FC.in_jack_to_string jack
            | _ -> "another line"))
      (passage_lines ~config)
  in
  Alcotest.(check (list string))
    "the goal-1 cable delivered once, then said why it did not"
    [ "delivered to planner"; "goal links unread at keeper:planner.in.inbox" ]
    (told "c-goal-1");
  Alcotest.(check (list string))
    "the goal-2 cable could not tell either"
    [ "goal links unread at keeper:planner.in.inbox" ]
    (told "c-goal-2");
  Alcotest.(check (list string))
    "the cable that asks for no Goal delivered each time"
    [ "delivered to watcher"; "delivered to watcher"; "delivered to watcher" ]
    (told "c-every");
  let open Yojson.Safe.Util in
  Alcotest.check json "Query.patchbay counts the withheld event with its reason"
    (Yojson.Safe.from_string
       {|{"undelivered":[{"reason":"GOAL_LINKS_UNREAD","count":1}],"waiting":{"rowCount":1}}|})
    (member "passage" (List.assoc "c-goal-1" (queried_cables ~config)));
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let recover () =
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config) in
  Alcotest.(check bool) "the goal filter still needs the links" true (pending ());
  write_raw (primary ^ Common.recovery_mirror_suffix) original;
  write_raw primary "{";
  recover ();
  Alcotest.(check bool) "a recovery copy cannot release the event" true (pending ());
  Alcotest.(check int) "no assignment from recovery" 1 (rows "planner");
  write_raw primary original;
  recover ();
  Alcotest.(check bool) "the primary released the event" false (pending ());
  Alcotest.(check int) "the linked receiver got its submission" 2 (rows "planner");
  Alcotest.(check int) "no second delivery to the watcher" 3 (rows "watcher")

(* The end of a check run rings the jack of how it ended, at the group that
   defines the check and at the Keeper that started the run, and no other
   ending's jack and no other group's. The record of check runs hands the end
   over again until the pass answers [Ok]: while the Task's Goal links do not
   read, a cable that asks for a Goal keeps the end owed, and the pass after
   they read adds a row at that cable's receiver alone. *)
let test_a_check_end_rings_its_group_and_its_keeper () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let goal_cable ~id ~goal ~to_ =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"group:page-desk.out.check_failed\"\n\
       to = \"%s\"\nwake = \"carry\"\nwhen = \"goal:%s\"\n\
       exclude_actor = false\n"
      id to_ goal
  in
  write_carry_patch ~config_root ~name:"check-ends"
    [ carry_cable ~id:"c-failed" ~from:"group:page-desk.out.check_failed"
        ~to_:"keeper:lead.in.inbox"
    ; carry_cable ~id:"c-stopped" ~from:"group:page-desk.out.check_stopped"
        ~to_:"keeper:approver.in.inbox"
    ; carry_cable ~id:"c-invalid" ~from:"keeper:builder-a.out.check_invalid"
        ~to_:"keeper:coordinator.in.inbox"
    ; carry_cable ~id:"c-keeper" ~from:"keeper:builder-a.out.check_failed"
        ~to_:"keeper:reviewer.in.inbox"
    ; carry_cable ~id:"c-other-keeper"
        ~from:"keeper:builder-b.out.check_failed"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-other-group"
        ~from:"group:other-desk.out.check_failed"
        ~to_:"keeper:watcher.in.inbox"
    ; goal_cable ~id:"c-goal-1" ~goal:"goal-1" ~to_:"keeper:planner.in.inbox"
    ; goal_cable ~id:"c-goal-2" ~goal:"goal-2" ~to_:"keeper:auditor.in.inbox"
    ];
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"the page" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  let happened_at = Time_compat.now () in
  let publish ~run_id ending =
    with_installed_runtime ~config (fun () ->
        Patchbay_kept_sources.publish_check_end ~config ~happened_at
          {
            run_id;
            group = slug "page-desk";
            check = slug "page";
            keeper_name = "builder-a";
            task_id;
            ending;
            revision_digest = "digest-" ^ run_id;
          })
  in
  let hearers =
    [ "lead"; "approver"; "coordinator"; "reviewer"; "watcher"; "planner"
    ; "auditor" ]
  in
  let heard () =
    List.concat_map
      (fun keeper_name ->
        List.map
          (fun (event_id, (_ : string), (_ : string)) ->
            keeper_name ^ " " ^ event_id)
          (queued_events ~config keeper_name))
      hearers
    |> List.sort String.compare
  in
  let check_heard label expected =
    Alcotest.(check (list string)) label (List.sort String.compare expected)
      (heard ())
  in
  let render = Failure_progress_laws.Items ("render", []) in
  let failed : Keeper_check_ending.t =
    Judged (Failed { steps = render; progress = First })
  in
  let primary = Workspace_goal_index.goal_task_links_path config in
  let original = read_raw primary in
  write_raw primary {|{"links":"damaged"}|};
  Alcotest.(check bool) "the end stays owed while the Goal links do not read"
    true
    (Result.is_error (publish ~run_id:"run-1" failed));
  let first = [ "lead check-end:run-1"; "reviewer check-end:run-1" ] in
  check_heard "a cable that asks for no Goal has its row" first;
  (* The recovery copy reads, and may be older than the links are. *)
  write_raw (primary ^ Common.recovery_mirror_suffix) original;
  write_raw primary "{";
  Alcotest.(check bool) "a recovery copy does not say which Goals it has" true
    (Result.is_error (publish ~run_id:"run-1" failed));
  check_heard "and gives no Goal's cable a row" first;
  write_raw primary original;
  Alcotest.(check (result unit string)) "once they read, the end is routed"
    (Ok ()) (publish ~run_id:"run-1" failed);
  let first = "planner check-end:run-1" :: first in
  check_heard "goal-1's cable gets its row, and no other a second one" first;
  Alcotest.(check (result unit string)) "a failure that did not shrink" (Ok ())
    (publish ~run_id:"run-2"
       (Judged (Stopped (Not_shrinking { previous = render; current = render }))));
  let second = "approver check-end:run-2" :: first in
  check_heard "rings check_stopped alone" second;
  Alcotest.(check (result unit string)) "a run past its limit" (Ok ())
    (publish ~run_id:"run-3" (Timed_out { limit_sec = 10 }));
  let third = "coordinator check-end:run-3" :: second in
  check_heard "rings check_invalid alone" third;
  Alcotest.(check (result unit string)) "an output that is no verdict" (Ok ())
    (publish ~run_id:"run-4" (Not_judged "the last line is not JSON"));
  check_heard "rings check_invalid alone too"
    ("coordinator check-end:run-4" :: third);
  let read ending =
    Printf.sprintf
      "Check page on Task %s, started by builder-a, %s. Check whether there \
       is work for you."
      task_id ending
  in
  check_told "what the lead reads"
    [ ("check-end:run-1", (read "failed at render", None)) ]
    ~base_path "lead";
  check_told "a reason is told beside the sentence"
    [ ( "check-end:run-3"
      , ( read
            "ended without a verdict: it ran past its limit of 10 seconds"
        , None ) )
    ; ( "check-end:run-4"
      , (read "ended without a verdict", Some "the last line is not JSON") )
    ]
    ~base_path "coordinator"

let test_current_review_observation () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  with_installed_runtime ~config @@ fun () ->
  let open Yojson.Safe.Util in
  let producer = "builder-a" in
  let task_id = create_one config "Review both layouts" in
  let read ?(reader = "reviewer") ?(limit = 0) args =
    match
      Masc.Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
        { config; agent_name = reader; sw = None }
        ~name:"masc_task_history"
        ~args:(`Assoc (("task_id", `String task_id) :: ("limit", `Int limit) :: args))
    with
    | None -> Alcotest.fail "history not routed"
    | Some result -> result
  in
  let flag = "include_current", `Bool true in
  let observe ?reader ?limit id =
    let result = read ?reader ?limit [flag; "verification_id", `String id] in
    if not (Tool_result.is_success result) then Alcotest.fail (Tool_result.message result);
    let page = Tool_result.data result in
    let current = member "current_review" page in
    (member "verification" page |> member "state" |> to_string,
     member "state" current |> to_string,
     member "reader_is_submitter" current |> to_bool_option)
  in
  let check = Alcotest.(check (triple string string (option bool))) in
  Alcotest.(check bool) "a Task alone cannot select a version" false
    (Tool_result.is_success (read [flag]));
  let first = submit_for_review config ~producer ~task_id in
  let exact = "verification_id", `String first in
  List.iter (fun invalid ->
      Alcotest.(check bool) "ambiguous or invalid current read" false
        (Tool_result.is_success (read (exact :: invalid))))
    [[flag; flag]; ["include_current", `Null]; ["include_current", `String "true"];
     [flag; "verification_id", `String "other"]; [flag; "task_id", `String "task-other"]];
  Alcotest.(check bool) "ordinary history does not load a live observation" true
    (verification_page ~config ~task_id first |> member "current_review" = `Null);
  check "independent recipient" ("submission_only", "pending", Some false) (observe first);
  check "the owner sees its own submission" ("submission_only", "pending", Some true)
    (observe ~reader:producer ~limit:2 first);
  check "a missing history is no evidence" ("not_observed", "unknown", None)
    (observe "unknown-version");
  decide_task config ~task_id ~verification_id:first
    ~verdict:(Masc_domain.Verdict_rejected { reason = "Capture is missing"; flaws = None });
  check "only this rejection is still with this producer" ("rejected", "returned", Some true)
    (observe ~reader:producer first);
  task_moved (Workspace_task.transition_task_r config ~task_id ~agent_name:producer
                ~action:Masc_domain.Release ());
  check "release ends the original assignment before a correction exists"
    ("rejected", "inactive", None) (observe ~reader:producer first);
  let successor = "builder-b" in
  task_moved (Workspace_task.claim_task_r config ~agent_name:successor ~task_id ~auto_start:true ());
  check "a new owner does not inherit a live rejection"
    ("rejected", "inactive", None) (observe ~reader:successor first);
  let second = resubmit config ~producer:successor ~task_id in
  check "a delayed rejection is history" ("rejected", "inactive", None) (observe first);
  check "the corrected report has its own review" ("submission_only", "pending", Some false)
    (observe second);
  let final = resubmit ~reason:"Correct the capture" config ~producer:successor ~task_id in
  check "replaced while awaiting a verdict" ("superseded", "inactive", None) (observe second);
  decide_task config ~task_id ~verification_id:final ~verdict:Masc_domain.Verdict_approved;
  check "completion leaves no active review" ("approved", "inactive", None) (observe final)

(* An earlier day's submission expires before its decision. Exercise
   both points in retention with the same still-open return. *)
let test_current_return_outlives_history ~retained_decision () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module D = Masc_domain in
  let module J = Yojson.Safe.Util in
  let task_id = create_one config "Check the shared screen" in
  let producer = "builder-a" in
  task_moved (Workspace_task.claim_task_r config ~agent_name:producer ~task_id ~auto_start:true ());
  let backlog = Workspace.read_backlog config in
  let item : D.pending_completion_rejection =
    { task_id; verification_id = "vrf-still-open"; producer
    ; reason = "missing the result after reload"
    ; authority = D.Human_operator { operator_id = "reviewer" }
    ; committed_at = D.now_iso () }
  in
  let put row =
    Workspace.write_backlog config { backlog with delivered_completion_rejections = [row] }
  in
  if retained_decision then (
    let module L = Workspace_task_loop_event in
    let module S = D.Task_status_tag in
    Workspace_utils_ops.log_event config
      (`Assoc [ L.Key.event_type, `String L.verdict_type
              ; L.Key.verdict_task, `String task_id
              ; L.Key.recorded_at, `String item.committed_at
              ; L.Key.from_status, `String (S.to_string S.Awaiting_verification)
              ; L.Key.to_status, `String (S.to_string S.In_progress)
              ; L.Key.verdict, `String "rejected"
              ; "verification_id", `String item.verification_id
              ; "authority_actor", `String (D.completion_authority_actor item.authority)
              ; "authority_kind", `String (D.completion_authority_kind item.authority)
              ; "reason", `String item.reason ]));
  let read ?(reader = producer) ?(id = item.verification_id) ?(limit = 1) () =
    let args = `Assoc [ "task_id", `String task_id; "verification_id", `String id
                      ; "include_current", `Bool true; "limit", `Int limit ] in
    let page =
      match Masc.Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
              { config; agent_name = reader; sw = None } ~name:"masc_task_history" ~args with
      | Some result when Tool_result.is_success result -> Tool_result.data result
      | Some result -> Alcotest.fail (Tool_result.message result)
      | None -> Alcotest.fail "history not routed"
    in
    let retained = retained_decision && String.equal id item.verification_id in
    let history = J.member "verification" page in
    Alcotest.(check string) "the historical result is unchanged"
      (if retained then "rejected" else "not_observed")
      J.(history |> member "state" |> to_string);
    Alcotest.(check bool) "no submission was inferred" true
      (J.member "submitted_at" history = `Null);
    let changes = J.(page |> member "changes" |> to_list) in
    Alcotest.(check (list string)) "only the retained reason is in history"
      (if retained && limit > 0 then [item.reason] else [])
      (List.map (fun row -> J.(row |> member "reason" |> to_string)) changes);
    let current = J.member "current_review" page in
    let state = J.(current |> member "state" |> to_string) in
    Alcotest.(check (option bool)) "only a confirmed producer can act"
      (if String.equal state "returned" then Some true else None)
      J.(current |> member "reader_is_submitter" |> to_bool_option);
    state,
    J.(current |> member "source" |> to_string_option),
    J.(current |> member "reason" |> to_string_option)
  in
  let check = Alcotest.(check (triple string (option string) (option string))) in
  let unknown = "unknown", None, None in
  put item;
  check "an exact producer can still correct the live return"
    ("returned", Some "current_rejection", if retained_decision then None else Some item.reason)
    (read ());
  check "the summary omits the reason"
    ("returned", Some "current_rejection", None) (read ~limit:0 ());
  check "another reader gets no outbox detail" unknown (read ~reader:"other" ());
  check "another version gets no outbox detail" unknown (read ~id:"vrf-older" ());
  put { item with producer = "other" };
  check "an inconsistent owner proves nothing" unknown (read ~reader:"other" ());
  if retained_decision then (
    put { item with authority = D.Human_operator { operator_id = "another-reviewer" } };
    check "the retained authority must agree" unknown (read ());
    put { item with authority = D.System_llm_agent { agent_run_id = "reviewer" } };
    check "the same name in another authority is insufficient" unknown (read ()));
  put item;
  task_moved (Workspace_task.transition_task_r config ~task_id ~agent_name:producer
                ~action:D.Release ());
  check "release ends the live lookup" unknown (read ())

let suites =
  [ ( "task creation"
    , [ Alcotest.test_case "a Task is created with no patchbay" `Quick
            test_a_task_is_created_with_no_patchbay
      ; Alcotest.test_case "a Task is created when its observer raises"
            `Quick test_a_task_is_created_when_its_observer_raises
      ; Alcotest.test_case "a cancellation from the observer propagates"
            `Quick test_a_cancellation_from_the_observer_propagates
      ; Alcotest.test_case "a Task the coordinator creates wakes one worker"
            `Quick test_a_task_the_coordinator_creates_wakes_one_worker
      ; Alcotest.test_case
            "a goal filter hears Tasks created under its Goal" `Quick
            test_a_goal_filter_hears_tasks_created_under_its_goal
      ; Alcotest.test_case
            "a goal filter hears a submitted Task linked to its Goal" `Quick
            test_a_goal_filter_hears_a_submitted_task_linked_to_its_goal
      ; Alcotest.test_case
            "a goal filter hears an approved Task linked to its Goal" `Quick
            test_a_goal_filter_hears_an_approved_task_linked_to_its_goal
      ; Alcotest.test_case "install routes a created Task" `Quick
            test_install_routes_a_created_task
      ; Alcotest.test_case
            "a worker the engine does not admit takes no work" `Quick
            test_a_worker_the_engine_does_not_admit_takes_no_work
      ; Alcotest.test_case "a batch announces each Goal trimmed" `Quick
            test_a_batch_announces_each_goal_trimmed
      ] )
  ; ( "task moves"
    , [ Alcotest.test_case "live review of one submission across rejection and replacement"
          `Quick test_current_review_observation
      ; Alcotest.test_case "current producer reads a return after history retention"
          `Quick (test_current_return_outlives_history ~retained_decision:false)
      ; Alcotest.test_case "current producer reads a return with only a retained verdict"
          `Quick (test_current_return_outlives_history ~retained_decision:true)
      ; Alcotest.test_case
            "a goal filter hears the moves of its Goal's Tasks" `Quick
            test_a_goal_filter_hears_the_moves_of_its_goals_tasks
      ] )
  ; ( "check runs"
    , [ Alcotest.test_case
            "a check's end rings its group and the Keeper that ran it" `Quick
            test_a_check_end_rings_its_group_and_its_keeper
      ] )
  ; ( "approvals"
    , [ Alcotest.test_case "an approval's moments reach the cables" `Quick
            test_an_approvals_moments_reach_the_cables
      ] )
  ]
