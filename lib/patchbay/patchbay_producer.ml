module FC = Patchbay_first_class
module S = Patchbay_signal

type task_move =
  | Created
  | Submitted
  | Transitioned of S.task_transition

type task_goals =
  | Goals_linked of string list
  | Goals_unread

type tool_outcome =
  | Succeeded
  | Failed

type goal_move =
  | Phase_moved of S.goal_phase
  | Criterion_reviewed

type board_move =
  | Post_published
  | Comment_published of { comment_id : string }
  | Post_upvoted of { voter : string }

type fusion_ending =
  | Settled
  | Degraded

type check_finish = {
  run_id : string;
  group : FC.slug;
  check : FC.slug;
  keeper_name : string;
  task_id : string;
  ending : Keeper_check_ending.t;
  revision_digest : string;
}

type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      goals : task_goals;
      revision_digest : string;
      actor : string option;
    }
  | Verdict_given of {
      event_id : string;
      task_id : string;
      verification_id : string;
      verdict : S.verdict;
      flaw_progress : S.Flaw_progress.t option;
      goals : task_goals;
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
  | Approval_moved of {
      approval_id : string;
      keeper_name : string;
      tool_name : string;
      moment : S.approval_moment;
      task : (string * task_goals) option;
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
      output_ref : FC.payload_ref;
    }
  | Addon_action_completed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      output_ref : FC.payload_ref;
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
  | Board_moved of {
      event_id : string;
      board : FC.slug option;
      post_id : string;
      move : board_move;
      actor : string option;
    }
  | Fusion_finished of {
      event_id : string;
      preset : FC.slug;
      subject_key : string;
      ending : fusion_ending;
      run_id : string;
      evidence_digest : string;
    }
  | Walk_finished of {
      key : Patch_walk_key.t;
      subject_key : string;
      result : Patch_walk_receipt_record.walk_result;
    }
  | Check_finished of {
      finish : check_finish;
      goals : task_goals;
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

let verdict_voice ~producer ~flaw_progress verdict =
  (FC.Mod_verifier, S.Verification_verdict { verdict; producer; flaw_progress })

let tool_voice ~tool_name outcome =
  let fact =
    match outcome with
    | Succeeded -> S.Tool_succeeded { tool_name }
    | Failed -> S.Tool_failed { tool_name }
  in
  (FC.Mod_tool tool_name, fact)

let turn_voice ~keeper_name = (FC.Mod_keeper keeper_name, S.Turn_closed)

let approval_voice ~keeper_name ~tool_name moment =
  (FC.Mod_keeper keeper_name, S.Approval { moment; tool_name })

(* One id per approval and moment, with no part that changes at a restart.
   The approval queue tells each moment once. *)
let approval_event_id ~approval_id moment =
  Printf.sprintf "approval:%s:%s" approval_id (S.approval_moment_to_string moment)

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

let board_voice ~board move =
  let fact =
    match move with
    | Post_published -> S.Board_post_published
    | Comment_published { comment_id = _ } -> S.Board_comment_published
    | Post_upvoted { voter = _ } -> S.Board_upvoted
  in
  let scope =
    match board with Some slug -> FC.Sub_board slug | None -> FC.All_boards
  in
  (FC.Mod_board scope, fact)

let fusion_voice ~preset ending =
  let fact =
    match ending with
    | Settled -> S.Fusion_settled
    | Degraded -> S.Fusion_degraded
  in
  (FC.Mod_fusion preset, fact)

let check_voice ~group ~check ending =
  ( FC.Mod_group group,
    S.Check_ended { check; ending = Keeper_check_ending.event ending } )

(* A run ends once, so its id alone names the event, each time its record
   sends it. *)
let check_event_id ~run_id = "check-end:" ^ run_id

(* What the pointer of a Board event names: the post, the comment under it,
   or one voter's upvote of it. A post's id holds no [#], so what follows the
   first one is the comment or the voter. *)
let board_pointer_separator = '#'

let board_pointer_id ~post_id move =
  let under tag name =
    Printf.sprintf "%s%c%s:%s" post_id board_pointer_separator tag name
  in
  match move with
  | Post_published -> post_id
  | Comment_published { comment_id } -> under "c" comment_id
  | Post_upvoted { voter } -> under "v" voter

let board_pointer_post_id pointer_id =
  match String.index_opt pointer_id board_pointer_separator with
  | None -> pointer_id
  | Some at -> String.sub pointer_id 0 at

let schedule_tick_event_id ~occurrence_id = "schedule-tick-" ^ occurrence_id

let pointer kind ~id ~revision_digest : FC.payload_ref =
  { kind; id; revision_digest }

(* One [goal] pointer per Goal the Task is linked to, at the revision of the
   Task's own pointer. Links that were not read give no pointer. *)
let goal_pointers goals ~revision_digest =
  match goals with
  | Goals_unread -> []
  | Goals_linked goal_ids ->
      List.map
        (fun goal_id -> pointer FC.Goal_ref ~id:goal_id ~revision_digest)
        goal_ids

let envelope : t -> S.trigger_envelope = function
  | Task_moved { event_id; task_id; move; goals; revision_digest; actor } ->
      let source, fact = task_voice move in
      {
        event_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest
          :: goal_pointers goals ~revision_digest;
        actor;
      }
  | Verdict_given
      {
        event_id;
        task_id;
        verification_id;
        verdict;
        flaw_progress;
        goals;
        producer;
        actor;
      } ->
      let producer = normalize_producer producer in
      let source, fact = verdict_voice ~producer ~flaw_progress verdict in
      {
        event_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest:verification_id
          :: pointer FC.Verification_ref ~id:verification_id
               ~revision_digest:(S.verdict_to_string verdict)
          :: goal_pointers goals ~revision_digest:verification_id;
        actor;
      }
  | Tool_settled { event_id; tool_name; outcome; actor } ->
      let source, fact = tool_voice ~tool_name outcome in
      { event_id; source; subject_key = tool_name; fact; refs = []; actor }
  | Keeper_turn_closed { event_id; keeper_name } ->
      let source, fact = turn_voice ~keeper_name in
      {
        event_id;
        source;
        subject_key = keeper_name;
        fact;
        refs = [];
        actor = Some keeper_name;
      }
  | Approval_moved { approval_id; keeper_name; tool_name; moment; task } ->
      let source, fact = approval_voice ~keeper_name ~tool_name moment in
      let event_id = approval_event_id ~approval_id moment in
      (* The pointers carry the moment as their revision: the request and its
         decision are two revisions of the same Task pointer. *)
      let refs =
        match task with
        | None -> []
        | Some (task_id, goals) ->
            pointer FC.Task_ref ~id:task_id ~revision_digest:event_id
            :: goal_pointers goals ~revision_digest:event_id
      in
      {
        event_id;
        source;
        subject_key = approval_id;
        fact;
        refs;
        actor = Some keeper_name;
      }
  | Schedule_due { schedule_id; occurrence_id; keeper_name; message } ->
      {
        event_id = schedule_tick_event_id ~occurrence_id;
        source = FC.Mod_schedule schedule_id;
        subject_key = occurrence_id;
        fact = S.Schedule_tick { keeper_name; message };
        refs =
          [ pointer FC.Schedule_occurrence_ref ~id:occurrence_id
              ~revision_digest:occurrence_id ];
        actor = None;
      }
  | Addon_output_committed
      { event_id; run_id; installation_id; output_id; output_ref } ->
      let source, fact =
        addon_output_voice ~run_id ~installation_id ~output_id
      in
      {
        event_id;
        source;
        subject_key = output_ref.id;
        fact;
        refs = [ output_ref ];
        actor = None;
      }
  | Addon_action_completed
      { event_id; run_id; installation_id; action_id; subject_key; output_ref }
    ->
      let source, fact =
        addon_action_voice ~run_id ~installation_id ~action_id
      in
      { event_id; source; subject_key; fact; refs = [ output_ref ]; actor = None }
  | Group_all_idle { event_id; group_id } ->
      let source, fact = group_all_idle_voice ~group_id in
      {
        event_id;
        source;
        subject_key = FC.slug_to_string group_id;
        fact;
        refs = [];
        actor = None;
      }
  | Goal_recorded { event_id; goal_id; move; revision_digest; actor } ->
      let source, fact = goal_voice ~goal_id move in
      {
        event_id;
        source;
        subject_key = goal_id;
        fact;
        refs = [ pointer FC.Goal_ref ~id:goal_id ~revision_digest ];
        actor;
      }
  | Board_moved { event_id; board; post_id; move; actor } ->
      let source, fact = board_voice ~board move in
      {
        event_id;
        source;
        subject_key = post_id;
        fact;
        refs =
          [
            pointer FC.Board_post_ref
              ~id:(board_pointer_id ~post_id move)
              ~revision_digest:event_id;
          ];
        actor;
      }
  | Fusion_finished
      { event_id; preset; subject_key; ending; run_id; evidence_digest } ->
      let source, fact = fusion_voice ~preset ending in
      {
        event_id;
        source;
        subject_key;
        fact;
        refs =
          [
            pointer FC.Fusion_run_ref ~id:run_id
              ~revision_digest:evidence_digest;
          ];
        actor = None;
      }
  | Walk_finished { key; subject_key; result } ->
      let ending, refs =
        match result with
        | Patch_walk_receipt_record.Answered answer
        | Patch_walk_receipt_record.Answered_reviewed answer ->
            ( S.Walk_answered,
              [
                pointer FC.Walk_result_ref
                  ~id:(Patch_walk_key.receipt_id key)
                  ~revision_digest:answer.digest;
              ] )
        | Patch_walk_receipt_record.Blocked reason -> (S.Walk_blocked reason, [])
        | Patch_walk_receipt_record.Failed failure -> (S.Walk_failed failure, [])
      in
      {
        event_id = Patch_walk_key.output_event_id key;
        source = FC.Mod_walk key.walk_id;
        subject_key;
        fact = S.Walk_ended ending;
        refs;
        actor = None;
      }
  | Check_finished
      {
        finish =
          { run_id; group; check; keeper_name; task_id; ending; revision_digest };
        goals;
      } ->
      let source, fact = check_voice ~group ~check ending in
      {
        event_id = check_event_id ~run_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest
          :: pointer FC.Check_ref ~id:run_id ~revision_digest
          :: goal_pointers goals ~revision_digest;
        actor = Some keeper_name;
      }

let goal_links : t -> S.goal_links = function
  | Task_moved { goals = Goals_unread; _ }
  | Verdict_given { goals = Goals_unread; _ }
  | Approval_moved { task = Some ((_ : string), Goals_unread); _ }
  | Check_finished { goals = Goals_unread; _ } ->
      S.Goal_links_unread
  | Task_moved { goals = Goals_linked _; _ }
  | Verdict_given { goals = Goals_linked _; _ }
  | Approval_moved { task = None | Some ((_ : string), Goals_linked _); _ }
  | Check_finished { goals = Goals_linked _; _ }
  | Tool_settled _ | Keeper_turn_closed _
  | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle _
  | Goal_recorded _ | Board_moved _ | Fusion_finished _ | Schedule_due _
  | Walk_finished _ ->
      S.Goal_links_read

let of_task_work ~event_id ~task_id ~(work : Patchbay_task_input.work) ~goals
    ~revision_digest ~actor =
  let moved move =
    Task_moved { event_id; task_id; move; goals; revision_digest; actor }
  in
  let decided producer verdict flaw_progress =
    Verdict_given
      {
        event_id;
        task_id;
        verification_id = event_id;
        verdict;
        flaw_progress;
        goals;
        producer = Some producer;
        actor;
      }
  in
  match work with
  | Created -> moved Created
  | Submitted -> moved Submitted
  | Completed -> moved (Transitioned S.Task_done)
  | Claimed -> moved (Transitioned S.Task_claimed)
  | Started -> moved (Transitioned S.Task_started)
  | Cancelled -> moved (Transitioned S.Task_cancelled)
  | Released -> moved (Transitioned S.Task_released)
  | Approved producer -> decided producer S.Verdict_approved None
  | Rejected producer -> decided producer S.Verdict_rejected None
  | Rejected_with_flaws { producer; progress } ->
      decided producer S.Verdict_rejected (Some progress)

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

(* A verdict and its flaws' progress: an approval has none, and a rejection
   has none or one of each. *)
let verdicts =
  (S.Verdict_approved, None) :: (S.Verdict_rejected, None)
  :: List.map
       (fun progress -> (S.Verdict_rejected, Some progress))
       S.Flaw_progress.all

let goal_moves =
  Criterion_reviewed :: List.map (fun phase -> Phase_moved phase) S.all_of_goal_phase

let tool_outcomes = [ Succeeded; Failed ]

let board_moves =
  [
    Post_published;
    Comment_published { comment_id = "witness-comment" };
    Post_upvoted { voter = "witness-voter" };
  ]

let fusion_endings = [ Settled; Degraded ]

(* One end for each jack a check rings. *)
let check_endings : Keeper_check_ending.t list =
  let steps = Failure_progress_laws.Items ("witness-step", []) in
  [
    Judged Passed;
    Judged (Failed { steps; progress = First });
    Judged (Stopped (By_check "witness-reason"));
    Not_judged "witness-reason";
  ]

let addon_port_id : FC.out_port -> string option = function
  | FC.Out_addon_output id | FC.Out_addon_action_completed id -> Some id
  | FC.Out_all | FC.Out_turn_closed | FC.Out_approval_requested
  | FC.Out_approval_approved | FC.Out_approval_rejected
  | FC.Out_task_submitted
  | FC.Out_task_created
  | FC.Out_task_claimed | FC.Out_task_started | FC.Out_task_done
  | FC.Out_task_cancelled | FC.Out_verdict_approved | FC.Out_verdict_rejected
  | FC.Out_verdict_stopped | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted | FC.Out_schedule_tick
  | FC.Out_tool_called | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_utility_fire
  | FC.Out_switch_branch _ | FC.Out_walk_answered | FC.Out_walk_blocked
  | FC.Out_walk_failed | FC.Out_check_passed | FC.Out_check_failed
  | FC.Out_check_stopped | FC.Out_check_invalid | FC.Out_guest_message ->
      None

(* One end of each kind for the walk. The patch is not asked about: the
   walk's own id stands for it. *)
let walk_witnesses walk_id =
  let ( let* ) made use =
    match made with Ok value -> use value | Error (_ : string) -> []
  in
  let* key =
    Patch_walk_key.make ~patch_id:walk_id ~walk_id ~event_id:"w-walk"
  in
  let* answer =
    Patch_walk_answer_store.answer_ref ~key
      ~digest:(Patch_walk_key.sha256_hex "w-answer")
  in
  List.map
    (fun result -> Walk_finished { key; subject_key = "task-1"; result })
    [
      Patch_walk_receipt_record.Answered answer;
      Patch_walk_receipt_record.Answered_reviewed answer;
      Patch_walk_receipt_record.Blocked Patch_walk_laws.Off_instructions;
      Patch_walk_receipt_record.Failed Patch_walk_laws.Walk_error;
    ]

(* Witness envelopes spanning every constructor, instantiated with [jack]'s own
   module names so [produces] asks the exact same [heard_at] and
   [out_port_matches_fact] questions the engine asks. *)
let witness_producers_for ({ owner; port } : FC.out_jack) =
  let keeper_name =
    match owner with
    | FC.Mod_keeper k -> k
    | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        "witness-keeper"
  in
  let tool_name =
    match owner with
    | FC.Mod_tool t -> t
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
    | FC.Mod_utility _ | FC.Mod_walk _ ->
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
    | FC.Mod_utility _ | FC.Mod_walk _ ->
        ("witness-run", "witness-addon", "witness-addon")
  in
  let goal_id =
    match owner with
    | FC.Mod_goal (FC.Specific_goal g) -> g
    | FC.Mod_goal FC.All_goals | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        "witness-goal"
  in
  let board =
    match owner with
    | FC.Mod_board (FC.Sub_board slug) -> Some slug
    | FC.Mod_board FC.All_boards | FC.Mod_keeper _ | FC.Mod_group _
    | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_fusion _
    | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        None
  in
  let groups_of_keeper k =
    match owner with
    | FC.Mod_group gid when String.equal k keeper_name -> [ gid ]
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        []
  in
  let check_finishes group =
    List.map
      (fun ending ->
        Check_finished
          {
            finish =
              {
                run_id = "w-check";
                group;
                check = group;
                keeper_name;
                task_id = "task-1";
                ending;
                revision_digest = "rev-1";
              };
            goals = Goals_linked [];
          })
      check_endings
  in
  let witnesses =
    List.map
      (fun move ->
        Task_moved
          {
            event_id = "w-task";
            task_id = "task-1";
            move;
            goals = Goals_linked [];
            revision_digest = "rev-1";
            actor = Some keeper_name;
          })
      task_moves
    @ List.map
        (fun (verdict, flaw_progress) ->
          Verdict_given
            {
              event_id = "w-verdict";
              task_id = "task-1";
              verification_id = "ver-1";
              verdict;
              flaw_progress;
              goals = Goals_linked [];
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
    @ List.map
        (fun moment ->
          Approval_moved
            {
              approval_id = "w-approval";
              keeper_name;
              tool_name;
              moment;
              task = Some ("task-1", Goals_linked []);
            })
        S.all_of_approval_moment
    @ [
        Keeper_turn_closed { event_id = "w-turn"; keeper_name };
        Addon_output_committed
          {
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
            run_id;
            installation_id;
            action_id = addon_id;
            subject_key = "task-1";
            output_ref =
              pointer FC.Addon_output_ref
                ~id:
                  (Printf.sprintf "%s/%s:act:%s" run_id installation_id addon_id)
                ~revision_digest:"rev-1";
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
    @ List.map
        (fun move ->
          Board_moved
            {
              event_id = "w-board";
              board;
              post_id = "witness-post";
              move;
              actor = Some keeper_name;
            })
        board_moves
    @ (match owner with
      | FC.Mod_group group_id ->
          Group_all_idle { event_id = "w-group-idle"; group_id }
          :: check_finishes group_id
      (* A Keeper hears the checks it started, whichever group's they are. *)
      | FC.Mod_keeper _ -> (
          match FC.validate_slug "witness-group" with
          | Ok group -> check_finishes group
          | Error (_ : string) -> [])
      | FC.Mod_fusion preset ->
          List.map
            (fun ending ->
              Fusion_finished
                {
                  event_id = "w-fusion";
                  preset;
                  subject_key = "task-1";
                  ending;
                  run_id = "witness-fusion-run";
                  evidence_digest = "rev-1";
                })
            fusion_endings
      | FC.Mod_schedule schedule_id ->
          [
            Schedule_due
              { schedule_id; occurrence_id = "w-occurrence"; keeper_name; message = "" };
          ]
      | FC.Mod_walk walk_id -> walk_witnesses walk_id
      | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
      | FC.Mod_board _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
          [])
  in
  (groups_of_keeper, witnesses)

(* The engine's match before a cable's filter and gate. *)
let rings ~groups_of_keeper (jack : FC.out_jack) (env : S.trigger_envelope) =
  List.exists (FC.equal_module_addr jack.owner)
    (S.heard_at ~groups_of_keeper env)
  && S.out_port_matches_fact jack.port env.fact

let produces ?walks jack =
  Result.is_ok (FC.validate_out_jack ?walks jack)
  &&
  let groups_of_keeper, witnesses = witness_producers_for jack in
  List.exists (fun p -> rings ~groups_of_keeper jack (envelope p)) witnesses

let has_runtime_source ?utilities ?walks (jack : FC.out_jack) =
  Result.is_ok (FC.validate_out_jack ?utilities ?walks jack)
  &&
  match jack.port with
  (* The guest inbox reads the cable: no event of a producer rings it. *)
  | FC.Out_utility_fire | FC.Out_switch_branch _ | FC.Out_guest_message -> true
  | FC.Out_all | FC.Out_turn_closed | FC.Out_approval_requested
  | FC.Out_approval_approved | FC.Out_approval_rejected | FC.Out_task_submitted
  | FC.Out_task_created | FC.Out_task_claimed | FC.Out_task_started
  | FC.Out_task_done | FC.Out_task_cancelled | FC.Out_verdict_approved
  | FC.Out_verdict_rejected | FC.Out_verdict_stopped | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted
  | FC.Out_schedule_tick | FC.Out_addon_output _
  | FC.Out_addon_action_completed _ | FC.Out_tool_called
  | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_check_passed
  | FC.Out_check_failed | FC.Out_check_stopped | FC.Out_check_invalid
  | FC.Out_walk_answered | FC.Out_walk_blocked | FC.Out_walk_failed ->
      produces ?walks jack
