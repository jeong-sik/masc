module FC = Patchbay_first_class
module S = Patchbay_signal

type task_move =
  | Created
  | Submitted
  | Transitioned of S.task_transition

let task_move_of_action : Patchbay_task_input.Action.t -> task_move = function
  | Submit_for_verification -> Submitted
  | Claim -> Transitioned S.Task_claimed
  | Start -> Transitioned S.Task_started
  | Done_action -> Transitioned S.Task_done
  | Cancel -> Transitioned S.Task_cancelled
  | Release -> Transitioned S.Task_released

type tool_outcome =
  | Succeeded
  | Failed

type goal_move =
  | Phase_moved of S.goal_phase
  | Criterion_reviewed

type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      goal_ids : string list;
      revision_digest : string;
      actor : string option;
    }
  | Verdict_given of {
      event_id : string;
      task_id : string;
      verification_id : string;
      verdict : S.verdict;
      goal_ids : string list;
      producer : string option;
      actor : string option;
    }
  | Tool_settled of {
      event_id : string;
      tool_name : string;
      outcome : tool_outcome;
      actor : string option;
    }
  | Keeper_turn_closed of {
      event_id : string;
      keeper_name : string;
    }
  | Schedule_due of {
      schedule_id : string;
      occurrence_id : string;
      keeper_name : string;
      message : string;
    }
  | Addon_output_committed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      output_id : string;
      parents : Patchbay_signal.causal_root list option;
      output_ref : FC.payload_ref;
    }
  | Addon_action_completed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      output_ref : FC.payload_ref;
      subject_ref : FC.payload_ref option;
      parents : S.causal_root list;
    }
  | Fusion_finished of {
      event_id : string; preset : FC.slug; subject_key : string;
      result : S.fusion_result; subject_ref : FC.payload_ref option;
      output_ref : FC.payload_ref; causes : S.causal_root list;
    }
  | Group_all_idle of {
      event_id : string;
      group_id : FC.slug;
    }
  | Goal_recorded of {
      event_id : string;
      goal_id : string;
      move : goal_move;
      revision_digest : string;
      actor : string option;
    }

(* The facts each constructor emits: the module an event comes from and the
   fact it carries. [envelope] and [produces] both read these, and a cable's
   out jack hears an event by these two alone. *)

let task_voice move =
  let fact =
    match move with
    | Created -> S.Task_created
    | Submitted -> S.Task_submitted
    | Transitioned transition -> S.Task_transitioned transition
  in
  (FC.Mod_tasks, fact)

let normalize_producer = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let verdict_voice ~producer verdict =
  (FC.Mod_verifier, S.Verification_verdict { verdict; producer })

let tool_voice ~tool_name outcome =
  let fact =
    match outcome with
    | Succeeded -> S.Tool_succeeded { tool_name }
    | Failed -> S.Tool_failed { tool_name }
  in
  (FC.Mod_tool tool_name, fact)

let turn_voice ~keeper_name = (FC.Mod_keeper keeper_name, S.Turn_closed)

let addon_output_voice ~run_id ~installation_id ~output_id =
  ( FC.Mod_addon { run_id; installation_id },
    S.Addon_output_committed { output_id } )

let addon_action_voice ~run_id ~installation_id ~action_id =
  ( FC.Mod_addon { run_id; installation_id },
    S.Addon_action_completed { action_id } )

let group_all_idle_voice ~group_id = (FC.Mod_group group_id, S.Group_all_idle)

let goal_voice ~goal_id move =
  let fact =
    match move with
    | Phase_moved phase -> S.Goal_phase_changed phase
    | Criterion_reviewed -> S.Goal_criterion_reviewed
  in
  (FC.Mod_goal (FC.Specific_goal goal_id), fact)

let pointer kind ~id ~revision_digest : FC.payload_ref =
  { kind; id; revision_digest }

(* One [goal] pointer per Goal the Task is linked to, at the revision of the
   Task's own pointer. *)
let goal_pointers goal_ids ~revision_digest =
  List.map
    (fun goal_id -> pointer FC.Goal_ref ~id:goal_id ~revision_digest)
    goal_ids

let envelope : t -> S.trigger_envelope = function
  | Task_moved { event_id; task_id; move; goal_ids; revision_digest; actor } ->
      let source, fact = task_voice move in
      { causes = [];
        event_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest
          :: goal_pointers goal_ids ~revision_digest;
        actor;
      }
  | Verdict_given
      { event_id; task_id; verification_id; verdict; goal_ids; producer; actor }
    ->
      let producer = normalize_producer producer in
      let source, fact = verdict_voice ~producer verdict in
      { causes = [];
        event_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest:verification_id
          :: pointer FC.Verification_ref ~id:verification_id
               ~revision_digest:(S.verdict_to_string verdict)
          :: goal_pointers goal_ids ~revision_digest:verification_id;
        actor;
      }
  | Tool_settled { event_id; tool_name; outcome; actor } ->
      let source, fact = tool_voice ~tool_name outcome in
      { causes = []; event_id; source; subject_key = tool_name; fact; refs = []; actor }
  | Keeper_turn_closed { event_id; keeper_name } ->
      let source, fact = turn_voice ~keeper_name in
      { causes = [];
        event_id;
        source;
        subject_key = keeper_name;
        fact;
        refs = [];
        actor = Some keeper_name;
      }
  | Schedule_due { schedule_id; occurrence_id; keeper_name; message } ->
      {
        event_id = "schedule-tick-" ^ occurrence_id;
        source = FC.Mod_schedule schedule_id;
        subject_key = occurrence_id;
        fact = S.Schedule_tick { keeper_name; message };
        refs =
          [ pointer FC.Schedule_occurrence_ref ~id:occurrence_id
              ~revision_digest:occurrence_id ];
        actor = None;
        causes = [];
      }
  | Addon_output_committed
      { event_id; run_id; installation_id; output_id; output_ref; parents } ->
      let source, fact =
        addon_output_voice ~run_id ~installation_id ~output_id
      in
      { causes = Option.fold ~none:[] ~some:(fun parents ->
          S.derived_output_causes ~parents ~event_id ~revision_digest:output_ref.revision_digest) parents;
        event_id;
        source;
        subject_key = output_ref.id;
        fact;
        refs = [ output_ref ];
        actor = None;
      }
  | Addon_action_completed
      { event_id; run_id; installation_id; action_id; subject_key; output_ref; subject_ref; parents }
    ->
      let source, fact =
        addon_action_voice ~run_id ~installation_id ~action_id
      in
      { causes = S.derived_output_causes ~parents ~event_id ~revision_digest:output_ref.revision_digest;
        event_id;
        source;
        subject_key;
        fact;
        refs = output_ref :: Option.to_list subject_ref;
        actor = None;
      }
  | Fusion_finished {event_id;preset;subject_key;result;subject_ref;output_ref;causes} ->
      {S.event_id;source=FC.Mod_fusion preset;subject_key;
       fact=S.Fusion_finished {result;subject=subject_ref};refs=[output_ref];actor=None;causes}
  | Group_all_idle { event_id; group_id } ->
      let source, fact = group_all_idle_voice ~group_id in
      { causes = [];
        event_id;
        source;
        subject_key = FC.slug_to_string group_id;
        fact;
        refs = [];
        actor = None;
      }
  | Goal_recorded { event_id; goal_id; move; revision_digest; actor } ->
      let source, fact = goal_voice ~goal_id move in
      { causes = [];
        event_id;
        source;
        subject_key = goal_id;
        fact;
        refs = [ pointer FC.Goal_ref ~id:goal_id ~revision_digest ];
        actor;
      }

let task_event ~event_id ~task_id ~(work:Patchbay_task_input.work) ~goal_ids ~revision_digest ~actor =
  let movement move = envelope (Task_moved
    { event_id; task_id; move; goal_ids; revision_digest; actor }) in
  let decision producer verdict = envelope (Verdict_given
    { event_id; task_id; verification_id=event_id; verdict; goal_ids; producer=Some producer; actor }) in
  match work with
  | Created -> movement Created
  | Approved producer -> decision producer S.Verdict_approved
  | Rejected producer -> decision producer S.Verdict_rejected
  | Submitted -> movement Submitted
  | Completed -> movement (Transitioned S.Task_done)
  | Claimed -> movement (Transitioned S.Task_claimed)
  | Started -> movement (Transitioned S.Task_started)
  | Cancelled -> movement (Transitioned S.Task_cancelled)
  | Released -> movement (Transitioned S.Task_released)

let task_moves =
  Created :: Submitted
  :: List.map
       (fun transition -> Transitioned transition)
       [
         S.Task_claimed;
         S.Task_started;
         S.Task_done;
         S.Task_cancelled;
         S.Task_released;
       ]

let verdicts = [ S.Verdict_approved; S.Verdict_rejected ]

let goal_moves =
  Criterion_reviewed :: List.map (fun phase -> Phase_moved phase) S.all_of_goal_phase

let tool_outcomes = [ Succeeded; Failed ]

let addon_port_id : FC.out_port -> string option = function
  | FC.Out_addon_output id | FC.Out_addon_action_completed id -> Some id
  | FC.Out_all | FC.Out_turn_closed | FC.Out_task_submitted
  | FC.Out_task_created
  | FC.Out_task_claimed | FC.Out_task_started | FC.Out_task_done
  | FC.Out_task_cancelled | FC.Out_verdict_approved | FC.Out_verdict_rejected | FC.Out_group_all_idle | FC.Out_stalled
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted | FC.Out_schedule_tick
  | FC.Out_tool_called | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_utility_fire
  | FC.Out_switch_branch _ ->
      None

(* Witness envelopes spanning every constructor, instantiated with [jack]'s own
   module names so [produces] asks the exact same [heard_at] and
   [out_port_matches_fact] questions the engine asks. *)
let witness_producers_for ({ owner; port } : FC.out_jack) =
  let fusion_preset = match owner with
    | FC.Mod_fusion slug -> Some slug
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ -> None in
  let keeper_name =
    match owner with
    | FC.Mod_keeper k -> k
    | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
        "witness-keeper"
  in
  let tool_name =
    match owner with
    | FC.Mod_tool t -> t
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
    | FC.Mod_utility _ ->
        "witness-tool"
  in
  let run_id, installation_id, addon_id =
    match owner with
    | FC.Mod_addon { run_id; installation_id } ->
        ( run_id,
          installation_id,
          Option.value (addon_port_id port) ~default:installation_id )
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
    | FC.Mod_utility _ ->
        ("witness-run", "witness-addon", "witness-addon")
  in
  let goal_id =
    match owner with
    | FC.Mod_goal (FC.Specific_goal g) -> g
    | FC.Mod_goal FC.All_goals | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
        "witness-goal"
  in
  let groups_of_keeper k =
    match owner with
    | FC.Mod_group gid when String.equal k keeper_name -> [ gid ]
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
        []
  in
  let witnesses =
    List.map
      (fun move ->
        Task_moved
          {
            event_id = "w-task";
            task_id = "task-1";
            move;
            goal_ids = [];
            revision_digest = "rev-1";
            actor = Some keeper_name;
          })
      task_moves
    @ List.map
        (fun verdict ->
          Verdict_given
            {
              event_id = "w-verdict";
              task_id = "task-1";
              verification_id = "ver-1";
              verdict;
              goal_ids = [];
              producer = Some keeper_name;
              actor = Some "witness-verifier";
            })
        verdicts
    @ List.map
        (fun outcome ->
          Tool_settled
            {
              event_id = "w-tool";
              tool_name;
              outcome;
              actor = Some keeper_name;
            })
        tool_outcomes
    @ [
        Keeper_turn_closed { event_id = "w-turn"; keeper_name };
        Addon_output_committed
          {
            parents = None;
            event_id = "w-out";
            run_id;
            installation_id;
            output_id = addon_id;
            output_ref =
              pointer FC.Addon_output_ref
                ~id:(Printf.sprintf "%s/%s:%s" run_id installation_id addon_id)
                ~revision_digest:"rev-1";
          };
        Addon_action_completed
          {
            event_id = "w-act";
            parents = [];
            run_id;
            installation_id;
            action_id = addon_id;
            subject_key = "task-1";
            output_ref =
              pointer FC.Addon_output_ref
                ~id:
                  (Printf.sprintf "%s/%s:act:%s" run_id installation_id addon_id)
                ~revision_digest:"rev-1";
            subject_ref = None;
          };
      ]
    @ List.map
        (fun move ->
          Goal_recorded
            {
              event_id = "w-goal";
              goal_id;
              move;
              revision_digest = "rev-1";
              actor = Some keeper_name;
            })
        goal_moves
    @ (match fusion_preset with
       | None -> []
       | Some preset -> List.map (fun result -> Fusion_finished {
           event_id="w-fusion";preset;subject_key="task-1";result;subject_ref=None;
           output_ref=pointer FC.Fusion_run_ref ~id:"w-run" ~revision_digest:"rev-1";causes=[]})
           [S.Fusion_settled;S.Fusion_degraded])
    @ (match owner with
      | FC.Mod_group group_id ->
          [ Group_all_idle { event_id = "w-group-idle"; group_id } ]
      | FC.Mod_schedule schedule_id ->
          [
            Schedule_due
              { schedule_id; occurrence_id = "w-occurrence"; keeper_name; message = "" };
          ]
      | FC.Mod_keeper _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
      | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
          [])
  in
  (groups_of_keeper, witnesses)

(* The engine's match before a cable's filter and gate. *)
let rings ~groups_of_keeper (jack : FC.out_jack) (env : S.trigger_envelope) =
  List.exists (FC.equal_module_addr jack.owner)
    (S.heard_at ~groups_of_keeper env)
  && S.out_port_matches_fact jack.port env.fact

let produces jack =
  Result.is_ok (FC.validate_out_jack jack)
  &&
  let groups_of_keeper, witnesses = witness_producers_for jack in
  List.exists (fun p -> rings ~groups_of_keeper jack (envelope p)) witnesses

let has_runtime_source ?utilities (jack : FC.out_jack) =
  Result.is_ok (FC.validate_out_jack ?utilities jack)
  &&
  match jack.port with
  | FC.Out_stalled | FC.Out_utility_fire | FC.Out_switch_branch _ -> true
  | FC.Out_all | FC.Out_turn_closed | FC.Out_task_submitted
  | FC.Out_task_created | FC.Out_task_claimed | FC.Out_task_started
  | FC.Out_task_done | FC.Out_task_cancelled | FC.Out_verdict_approved
  | FC.Out_verdict_rejected | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted
  | FC.Out_schedule_tick | FC.Out_addon_output _
  | FC.Out_addon_action_completed _ | FC.Out_tool_called
  | FC.Out_tool_succeeded | FC.Out_tool_failed ->
      produces jack
