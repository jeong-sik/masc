module Declaration = Patchbay_loop_laws.Declaration

(* Durable per-file locking uses File_lock_eio.with_durable_lock_observed
   (Cross_context_mutex + non-blocking flock with unbounded cooperative retry),
   so neither Eio fibers nor non-Eio callers ever hold a Stdlib.Mutex across
   yielding I/O. External effects (Keeper queue admission, lane-addon RPC, SSE) and
   workspace preloads (rosters, task owners) always run outside the lock. *)
let installed : bool Atomic.t = Atomic.make false
let active_config : Workspace.config option Atomic.t = Atomic.make None

let goal_producer_file_path ~config_root =
  Filename.concat config_root "patchbay-goal-producer.json"

(* Why a group's idle signal is held back. *)
type held_back =
  | At_work  (* A member has work, or nobody is idle. *)
  | Unplaced  (* A Keeper that may be a member could not be placed. *)

(* A group under its workspace. *)
module Group_map = Map.Make (struct
  type t = string * Patchbay_first_class.slug

  let compare (path, group) (other_path, other_group) =
    match String.compare path other_path with
    | 0 -> Patchbay_first_class.compare_slug group other_group
    | order -> order
end)

(* The idle signals that are held back. The end of a member's turn asks for its
   group's signal, and the start of its sending lets it go: when the sending
   raises, some cables may have carried the event, so it is not sent again. A
   restart forgets them. *)
let held_idle_signals : held_back Group_map.t Atomic.t =
  Atomic.make Group_map.empty

(* Changes what is held for the group and answers what was held until now. *)
let rec change_held group change =
  let before = Atomic.get held_idle_signals in
  if
    Atomic.compare_and_set held_idle_signals before
      (Group_map.update group change before)
  then Group_map.find_opt group before
  else change_held group change

(* The work that keeps a signal back can go without a question of its own: a row
   leaves its queue without a turn, a turn is stopped, a Keeper is placed in
   another group. So the end of any turn asks again for each signal held back,
   and so does a cycle that opened no turn ([turn_ended] is false), which ends
   nobody's work and asks for nothing else. A Keeper whose declaration could not
   be read may be in any group, and its open turn holds the signal of each back.
   A group's members are looked at right before its answer: the signal of the
   group before it may have given one of them work. *)
let ask_for_idle_groups ~(config : Workspace.config) ~now ~turn_ended
    ~keeper_name : unit =
  let module Roles = Patchbay_loop_laws.Roles in
  let base_path = config.base_path in
  let owner_of =
    Runtime_account_access.engine_keeper_admission_of
      (Runtime_account_access.read_once ())
  in
  match owner_of keeper_name with
  | Runtime_account_access.Authz_uncertain ->
      (* Nobody's membership is known. What is held stays held. *)
      ()
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper ->
      (* A Keeper the engine does not start now, such as one whose owner was
         disabled during its turn, is in no roster. The end of its turn asks
         for the held signals alone. *)
      let held_before = Atomic.get held_idle_signals in
      let members, unread =
        Patchbay_group_rosters.read_group_members ~owner_of ~base_path
          ~config_root:(Patchbay_routing.config_root_of config)
      in
      (* A group that was removed has no signal to wait for. *)
      Group_map.iter
        (fun ((path, group_id) as group) (_ : held_back) ->
          if String.equal path base_path then
            match Patchbay_group_rosters.group_scan unread group_id with
            | Roles.Absent ->
                let (_ : held_back option) =
                  change_held group (Fun.const None)
                in
                ()
            | Roles.Listed | Roles.Pending _ | Roles.Unlisted -> ())
        held_before;
      let unplaced = List.map fst unread.Patchbay_group_rosters.declarations @ unread.Patchbay_group_rosters.aliases in
      List.iter
        (fun (group_id, names) ->
          let group = (base_path, group_id) in
          let asks held =
            let held = Option.is_some held in
            if turn_ended then Roles.end_asks String.equal keeper_name names held
            else held
          in
          (* Held before the members are looked at: a cycle that takes the last
             row out of a queue meanwhile finds it and asks again. *)
          let before =
            change_held group (function
              | None when asks None -> Some At_work
              | held -> held)
          in
          if asks before then begin
            let scan = Patchbay_group_rosters.group_scan unread group_id in
            let hidden = Roles.hidden scan unplaced in
            match
              Roles.all_idle scan
                (List.map (Patchbay_group_rosters.keeper_status ~base_path) names)
                (List.map (Patchbay_group_rosters.unplaced_status ~base_path) hidden)
            with
            | Patchbay_engine.Gate_opens ->
                (* Of two that ask at once, one takes the signal. *)
                if Option.is_some (change_held group (Fun.const None)) then
                  Patchbay_routing.emit_best_effort ~label:"group_all_idle" ~config ~now
                    (Patchbay_producer.envelope
                       (Patchbay_producer.Group_all_idle
                          { event_id = Patchbay_routing.next_event_id ~prefix:"idle"; group_id }))
            | Patchbay_engine.Gate_shuts -> ()
            | Patchbay_engine.Gate_unread -> (
                match change_held group (Option.map (Fun.const Unplaced)) with
                | Some At_work ->
                    Log.Keeper.warn "patchbay_runtime: all_idle of group %s is held back: %s"
                      (Patchbay_first_class.slug_to_string group_id)
                      (match Patchbay_group_rosters.members_unread_of unread group_id with
                       | Some why -> why
                       | None ->
                           "the declaration of " ^ String.concat ", " hidden ^ " was not read")
                | Some Unplaced | None -> ())
          end)
        members

let on_keeper_idle ~config ?now ~keeper_name () =
  let now = match now with Some t -> t | None -> Time_compat.now () in
  ask_for_idle_groups ~config ~now ~turn_ended:true ~keeper_name

(* In-memory queue that keeps observe_tool_dispatch off file I/O on the
   tool-dispatch caller's fiber when a server Eio root switch is active. One
   drainer routes the events in the order the tools settled.
   [tool_queue_mutex] only guards non-yielding Queue/ref operations — never I/O,
   logging, or Eio suspension.

   The queue has no cap. A tool call does not wait for the patchbay, and an
   event left out would be a cable that does not ring with nothing to say
   why. Its length is how far the tools settling run ahead of one event
   routing. It is lost with the process, as every event of a source the
   patchbay does not keep is. *)
let tool_queue_mutex = Stdlib.Mutex.create ()

let tool_queue
    : (Workspace.config * Patchbay_signal.trigger_envelope * Ids.Turn_ref.t option)
      Queue.t =
  Queue.create ()

let tool_drainer_sw : Eio.Switch.t option ref = ref None

let clear_tool_drainer ~sw =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      match !tool_drainer_sw with
      | Some active when active == sw -> tool_drainer_sw := None
      | Some _ | None -> ())

(* Whether the caller starts the drainer: none drains under [sw] yet. *)
let enqueue_tool_item ~sw item : bool =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      Queue.push item tool_queue;
      match !tool_drainer_sw with
      | Some active when active == sw -> false
      | Some _ | None ->
          tool_drainer_sw := Some sw;
          true)

let drain_tool_queue ~sw =
  Dispatch_caller.without_turn @@ fun () ->
  Fun.protect
    ~finally:(fun () -> clear_tool_drainer ~sw)
    (fun () ->
      (* Yield first so observe_tool_dispatch returns before any I/O runs. *)
      Eio.Fiber.yield ();
      let rec loop () =
        let next_opt =
          Stdlib.Mutex.protect tool_queue_mutex (fun () ->
              match Queue.take_opt tool_queue with
              | Some item -> Some item
              | None ->
                  (match !tool_drainer_sw with
                  | Some active when active == sw -> tool_drainer_sw := None
                  | Some _ | None -> ());
                  None)
        in
        match next_opt with
        | None -> ()
        | Some (config, envelope, origin_turn_ref) ->
            Dispatch_caller.without_turn (fun () ->
              Patchbay_routing.emit_best_effort ~label:"tool_dispatch" ~config
                ?origin_turn_ref envelope);
            loop ()
      in
      loop ())

let fork_tool_drainer ~sw =
  try Eio.Fiber.fork ~sw (fun () -> drain_tool_queue ~sw) with
  | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
  | exn ->
      clear_tool_drainer ~sw;
      Log.Keeper.warn "patchbay_runtime: tool_dispatch fork failed: %s"
        (Printexc.to_string exn)

let dispatch_tool_envelope ~config ?origin_turn_ref envelope =
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception Invalid_argument _ -> ()
      | () ->
          if enqueue_tool_item ~sw (config, envelope, origin_turn_ref) then
            fork_tool_drainer ~sw)
  | None -> (
      match (Eio_context.get_root_switch_opt (), Eio_context.owner_post ()) with
      | Some sw, Some post ->
          if enqueue_tool_item ~sw (config, envelope, origin_turn_ref) then (
            try post (fun () -> drain_tool_queue ~sw) with
            | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
            | exn ->
                clear_tool_drainer ~sw;
                Log.Keeper.warn
                  "patchbay_runtime: tool_dispatch owner_post failed: %s"
                  (Printexc.to_string exn))
      | Some _, None ->
          (* Root switch exists on this domain but is no longer live; drop
             without blocking the tool-dispatch caller during shutdown. *)
          ()
      | None, (Some _ | None) ->
          (* Standalone / unit-test context with no active server root switch. *)
          Patchbay_routing.emit_best_effort ~label:"tool_dispatch" ~config
            ?origin_turn_ref envelope)

(* [observer_id] is this module's tool-dispatch registration. Returning it
   tells the tool path that this success was routed here, so the dispatch
   observer does not route the same call a second time. *)
let observe_lane_tool_success observer_id ~config ~keeper_name ~tool_name content =
  match Json_util.assoc_member_opt "patchbay_subject" content with
  | Some (`String subject)
    when String_util.is_lowercase_sha256_hex subject ->
      let attempt =
        match Json_util.assoc_member_opt "patchbay_retry" content with
        | Some (`Bool true) -> Patchbay_routing.next_event_id ~prefix:"act"
        | _ -> "initial"
      in
      let actor = Some keeper_name in
      let origin_turn_ref =
        match Patchbay_kept_sources.current_keeper_safe () with
        | Some current when String.equal current keeper_name ->
            Patchbay_kept_sources.current_turn_ref_safe ()
        | Some _ | None -> None
      in
      let envelope =
        Patchbay_producer.envelope
          (Tool_settled
             { event_id = "addon-tool-" ^ tool_name ^ "-" ^ subject ^ "-" ^ attempt
             ; tool_name
             ; outcome = Succeeded
             ; actor
             })
      in
      dispatch_tool_envelope ~config ?origin_turn_ref { envelope with subject_key = subject };
      Some observer_id
  | _ -> None

let observe_tool_dispatch outcome result =
  match (outcome, result) with
  | Dispatch_outcome.No_handler, _ | Dispatch_outcome.Handled, None -> ()
  | Dispatch_outcome.Handled, Some r -> (
      match Atomic.get active_config with
      | None -> ()
      | Some config -> (
          let tool_name = Tool_result.tool_name r in
          let outcome_opt =
            match Keeper_tool_settlement.of_result r with
            | Succeeded -> Some Patchbay_producer.Succeeded
            | Failed -> Some Patchbay_producer.Failed
            | Unsettled -> None
          in
          match outcome_opt with
          | None -> ()
          | Some outcome ->
              let actor = Patchbay_kept_sources.current_keeper_safe () in
              let origin_turn_ref = Patchbay_kept_sources.current_turn_ref_safe () in
              let event_id = Patchbay_routing.next_event_id ~prefix:"tool" in
              Patchbay_producer.Tool_settled
                { event_id; tool_name; outcome; actor }
              |> Patchbay_producer.envelope
              |> dispatch_tool_envelope ~config ?origin_turn_ref))

let rec chain_atomic_hook cell wrap =
  let prev = Atomic.get cell in
  if not (Atomic.compare_and_set cell prev (wrap prev)) then
    chain_atomic_hook cell wrap

let register_active_config (config : Workspace.config) =
  Atomic.set active_config (Some config)

let active_config_for ~base_path =
  match Atomic.get active_config with
  | Some cfg when String.equal cfg.base_path base_path -> Some cfg
  | Some _ | None -> None

(* The Lane add-on runtime calls its observers on the worker's own fiber, so
   the work runs on a fiber of the server instead, which yields first to let
   the worker go on. With no server switch nothing runs. *)
let fork_for_addon ~base_path (work : Workspace.config -> unit) =
  match
    (active_config_for ~base_path, Eio_context.get_owner_root_switch_opt ())
  with
  | Some config, Some sw -> (
      try
        Eio.Switch.check sw;
        Eio.Fiber.fork ~sw (fun () ->
            Eio.Fiber.yield ();
            work config)
      with Eio.Cancel.Cancelled _ -> ())
  | Some _, None | None, Some _ | None, None -> ()

(* A settle that does not run leaves the receipt owing it until
   [recover_addon_acts]. *)
let on_addon_action_settled ~base_path ~instance_id:_ ~request_id ~requester =
  if String.equal requester Patchbay_addon_host.requester then
    fork_for_addon ~base_path (fun config ->
        Patchbay_addon_host.settle ~config
          ~emit:(Patchbay_routing.emit_for_addon ~config) ~request_id)

(* The outputs some enabled patch draws a cable from. This is the source side
   of the engine's own match, without the cable's filter, so an output
   left out here would have routed nowhere. An add-on commits far more often
   than a patch listens, and a routing pass whose port some cable leaves reads
   every roster.
   Nothing keeps a commit to route it later, so a patch that could not be read
   is not asked, as the routing pass does not ask it. *)
let cabled_addon_outputs ~(config : Workspace.config) ~run_id ~installation_id
    output_ids =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  let config_root = Patchbay_routing.config_root_of config in
  let patches = (Patchbay_routing.read_patches ~config_root ()).enabled in
  let listens output_id =
    let fact = Patchbay_signal.Addon_output_committed { output_id } in
    List.exists
      (fun (patch : Patchbay_toml.patch_doc) ->
        List.exists
          (fun (cable : Patchbay_signal.cable) ->
            Patchbay_first_class.equal_module_addr cable.from_jack.owner owner
            && Patchbay_signal.out_port_matches_fact cable.from_jack.port fact)
          patch.cables)
      patches
  in
  List.filter listens output_ids

let on_addon_observation_committed ~base_path ~run_id ~installation_id
    ~instance_id ~seq ~output_ids =
  fork_for_addon ~base_path (fun config ->
      match cabled_addon_outputs ~config ~run_id ~installation_id output_ids with
      | [] -> ()
      | _ :: _ as output_ids ->
          Patchbay_addon_host.publish_outputs
            ~emit:(fun envelope ->
              Patchbay_routing.emit_best_effort ~label:"addon output" ~config envelope)
            ~run_id ~installation_id
            ~instance_id ~seq ~output_ids)

let recover_addon_acts ~(config : Workspace.config) =
  Patchbay_addon_host.recover ~config
    ~emit:(Patchbay_routing.emit_for_addon ~config)

let recover_panel_runs ~(config : Workspace.config) =
  Patchbay_panel_host.recover ~config
    ~emit:(Patchbay_routing.emit_for_panel ~config)

let recover_walks ~(config : Workspace.config) =
  Patchbay_walk_host.recover
    ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
    ~config ~exits:(Patchbay_routing.walk_exits ~config)

(* A moment of an approval request, as the approval queue tells it. The
   request's Keeper is the source, so the moment is heard at that Keeper's
   jack and at its groups'. With no Keeper declared under that name there is
   no address to hear it. The event names no owner, so a cable into a group's
   [route_owner] jack hands it out as [dispatch_one] does: the Keeper that
   asked is told the decision by the approval queue itself. *)
let observe_approval_moment ~base_path ~keeper_name ~approval_id ~tool_name
    ~task_id (moment : Keeper_approval_queue.approval_moment) =
  match active_config_for ~base_path with
  | None -> ()
  | Some config -> (
      match Patchbay_keeper_delivery.keeper_declaration ~config keeper_name with
      | Declaration.Absent ->
          Log.Keeper.info
            "patchbay_runtime: approval moment not routed, no keeper has the \
             name keeper=%s approval=%s"
            keeper_name approval_id
      | Declaration.Retry detail ->
          (* Approval moments have no retained source row. *)
          Log.Keeper.warn
            "patchbay_runtime: approval source directory not read keeper=%s approval=%s: %s"
            keeper_name approval_id detail
      | Declaration.Enqueue _ ->
          let moment =
            match moment with
            | Keeper_approval_queue.Approval_requested ->
                Patchbay_signal.Approval_requested
            | Keeper_approval_queue.Approval_decided
                Keeper_approval_queue_rules_types.Decision.Approve ->
                Patchbay_signal.Approval_approved
            | Keeper_approval_queue.Approval_decided
                (Keeper_approval_queue_rules_types.Decision.Reject
                   (_ : string)) ->
                Patchbay_signal.Approval_rejected
          in
          let task =
            Option.map
              (fun task_id -> (task_id, Patchbay_kept_sources.goals_of_task config ~task_id))
              task_id
          in
          let moved =
            Patchbay_producer.Approval_moved
              { approval_id; keeper_name; tool_name; moment; task }
          in
          let origin_turn_ref =
            match Patchbay_kept_sources.current_keeper_safe () with
            | Some current when String.equal current keeper_name ->
                Patchbay_kept_sources.current_turn_ref_safe ()
            | Some _ | None -> None
          in
          Patchbay_routing.emit_best_effort ~label:"approval" ~config
            ~goal_links:(Patchbay_producer.goal_links moved)
            ?origin_turn_ref
            ~subject_owner:(Patchbay_routing.Owner_at_event None)
            (Patchbay_producer.envelope moved))

(* What a Board signal is to the patchbay. An edit, a reaction, a downvote
   and a vote on a comment ring no jack. *)
let board_move_of_signal (signal : Board_dispatch.board_signal) :
    Patchbay_producer.board_move option =
  match signal.kind with
  | Board_dispatch.Board_post_created -> Some Patchbay_producer.Post_published
  | Board_dispatch.Board_comment_added { comment_id; parent_id = _ } ->
      Some
        (Patchbay_producer.Comment_published
           { comment_id = Board.Comment_id.to_string comment_id })
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_post (_ : string);
        direction = Board.Up;
        voter;
        target_author = _;
      } ->
      Some (Patchbay_producer.Post_upvoted { voter })
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_post (_ : string);
        direction = Board.Down;
        voter = _;
        target_author = _;
      }
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_comment (_ : string);
        direction = Board.Up | Board.Down;
        voter = _;
        target_author = _;
      }
  | Board_dispatch.Board_post_updated { content_updated_at = _ }
  | Board_dispatch.Board_reaction_changed
      (_ : Board_dispatch.board_reaction_change) ->
      None

(* The Board tells each write once, after its store took it, so a counter
   names the event. The event carries the post's id and no text of it. A
   sub-board whose name is no patchbay slug has no [board:<slug>] jack: its
   posts are heard at [domain:board].

   A write on a Direct post is no event. Only its author and the Keepers it
   names can open it, and the Board tells them itself; a cable would tell
   another Keeper that the post exists and who wrote it. The post is read as
   a reader the Board names nowhere, who opens every post but a Direct one.

   A write on an Unlisted post is no event either. The Board keeps such a
   post out of every Keeper's feed ([Board_audience]): the runtime writes
   verification requests, verdict receipts and the results of deliberations
   a Keeper asked for this way. A submission and a verdict ring the Task and
   verifier jacks.

   Nothing raised here leaves, but a cancellation: the server's Board hook
   wakes Keepers after this returns. *)
let observe_board_signal ~(config : Workspace.config)
    ({ signal; audience = _ } : Board_dispatch.addressed_board_signal) =
  match board_move_of_signal signal with
  | None -> ()
  | Some move -> (
      try
        match
          Board_dispatch.read_post
            ~reader:Masc_board_handlers.Board_access.Anonymous
            ~post_id:signal.post_id
        with
        | Error (Board.Read_post_not_found (_ : string)) ->
            (* A Direct post, or one the Board dropped since the write. *)
            ()
        | Error
            (( Board.Read_invalid_id (_ : string)
             | Board.Read_comment_not_found (_ : string)
             | Board.Read_source_unavailable (_ : Board.board_error) ) as
             error) ->
            Log.Keeper.warn
              "patchbay_runtime: board write not routed, post %s was not \
               read: %s"
              signal.post_id
              (Board.show_board_read_error error)
        | Ok (post : Board.post) -> (
            match post.visibility with
            | Board.Unlisted | Board.Direct -> ()
            | Board.Public | Board.Internal ->
                let board =
                  Option.bind signal.hearth (fun hearth ->
                      Result.to_option
                        (Patchbay_first_class.validate_slug hearth))
                in
                let origin_turn_ref =
                  match Patchbay_kept_sources.current_keeper_safe () with
                  | Some current when String.equal current signal.author ->
                      Patchbay_kept_sources.current_turn_ref_safe ()
                  | Some _ | None -> None
                in
                let (_ : Patchbay_engine.dispatched_effect list) =
                  Patchbay_producer.Board_moved
                    {
                      event_id = Patchbay_routing.next_event_id ~prefix:"board";
                      board;
                      post_id = signal.post_id;
                      move;
                      actor = Some signal.author;
                    }
                  |> Patchbay_producer.envelope
                  |> Patchbay_routing.route_trigger ~config ?origin_turn_ref ~subject_owner:(Patchbay_routing.Owner_at_event None)
                in
                ())
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Log.Keeper.warn "patchbay_runtime: board write of post %s raised: %s"
            signal.post_id (Printexc.to_string exn))

(* The thunk runs after the commit that wrote the outbox row, with the
   backlog lock released. *)
let chain_task_publication prev config observation =
  let published = prev config observation in
  fun () ->
    published ();
    Patchbay_kept_sources.offer_task_sources ~config

(* A creation and a verdict tell their observers after every lock of the
   commit is released. The commit wrote the outbox row; this routes it. *)
let chain_task_created prev config ~created_by ~task_id ~goal_id =
  prev config ~created_by ~task_id ~goal_id;
  Patchbay_kept_sources.offer_task_sources ~config

let chain_verification_verdict prev config ~task_id ~producer ~authority
    ~verification_id ~decision =
  prev config ~task_id ~producer ~authority ~verification_id ~decision;
  Patchbay_kept_sources.offer_task_sources ~config

let install () =
  if Atomic.compare_and_set installed false true then begin
    Atomic.set Workspace_hooks.prepare_patchbay_task_source_fn
      Patchbay_kept_sources.prepare_patchbay_task_source;
    chain_atomic_hook Workspace_hooks.prepare_task_publication_fn
      chain_task_publication;
    chain_atomic_hook Workspace_hooks.observe_task_created_fn chain_task_created;
    chain_atomic_hook Workspace_hooks.verification_notify_verdict_fn
      chain_verification_verdict;
    let observer_id =
      Tool_dispatch.register_identified_observer observe_tool_dispatch
    in
    Keeper_approval_queue.install_approval_moment_observer
      observe_approval_moment;
    Keeper_lane_addon_runtime.install_success_observer
      (observe_lane_tool_success observer_id);
    Lane_addon_action_dispatch.install_action_settled_observer on_addon_action_settled;
    Lane_addon_instance_record.install_observation_committed_observer
      on_addon_observation_committed;
    Lane_addon_exact_rings.install_port Patchbay_exact_ring.port
  end

(* Runs [work] with the registered config in a fiber of the root switch, after
   the caller's next pause. The caller is a turn that is ending or the loop
   that ran it, and neither waits for routing. Nothing runs when uninstalled,
   shutting down, or [config]'s workspace is not the registered one. *)
let after_turn ~(config : Workspace.config) work =
  if Atomic.get installed then
    match
      ( active_config_for ~base_path:config.base_path,
        Eio_context.get_root_switch_opt () )
    with
    | Some active, Some sw -> (
        try
          Eio.Switch.check sw;
          Eio.Fiber.fork ~sw (fun () ->
              Eio.Fiber.yield ();
              work active)
        with Eio.Cancel.Cancelled _ -> ())
    | Some _, None | None, Some _ | None, None -> ()

let emit_turn_closed ~config ~keeper_name ~turn =
  (* A turn that built its first request is named by its ref, the join key
     its turn record carries. One that ended before then passed no ref and
     gets a minted id. *)
  let event_id =
    match turn with
    | Some turn -> Ids.Turn_ref.to_string turn
    | None -> Patchbay_routing.next_event_id ~prefix:"turn"
  in
  Patchbay_producer.Keeper_turn_closed { event_id; keeper_name }
  |> Patchbay_producer.envelope
  |> Patchbay_routing.emit_best_effort ~label:"turn_closed" ~config
       ?origin_turn_ref:turn

let look_for_idle_group ~turn_ended ~config ~keeper_name =
  try
    ask_for_idle_groups ~config ~now:(Time_compat.now ()) ~turn_ended ~keeper_name
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_runtime: the look at idle groups raised keeper=%s: %s"
        keeper_name (Printexc.to_string exn)

let on_keeper_turn_closed ~config ~keeper_name ~turn =
  after_turn ~config (fun active ->
      emit_turn_closed ~config:active ~keeper_name ~turn)

let on_keeper_rows_settled ~config ~keeper_name =
  after_turn ~config (fun active ->
      look_for_idle_group ~turn_ended:true ~config:active ~keeper_name)

let on_keeper_cycle_without_turn ~(config : Workspace.config) ~keeper_name =
  if
    Group_map.exists
      (fun (path, (_ : Patchbay_first_class.slug)) (_ : held_back) ->
        String.equal path config.base_path)
      (Atomic.get held_idle_signals)
  then
    after_turn ~config (fun active ->
        look_for_idle_group ~turn_ended:false ~config:active ~keeper_name)

let on_keeper_turn_finished ~config ~keeper_name ~turn =
  after_turn ~config (fun active ->
      emit_turn_closed ~config:active ~keeper_name ~turn;
      look_for_idle_group ~turn_ended:true ~config:active ~keeper_name)
