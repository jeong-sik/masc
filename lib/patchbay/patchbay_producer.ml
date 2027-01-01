module FC = Patchbay_first_class
module S = Patchbay_signal

type task_move =
  | Created
  | Submitted of string option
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
  | Measured

type board_move =
  | Post_published
  | Comment_published of { comment_id : string }
  | Post_upvoted of { voter : string }

type panel_ending =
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
  | Addon_exact_requested of {
      event_id : string;
      run_id : string;
      installation_id : string;
      output_id : string;
      request_id : string;
      request_ref : FC.payload_ref;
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
  | Panel_finished of {
      event_id : string;
      preset : FC.slug;
      subject_key : string;
      ending : panel_ending;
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
    | Submitted _ -> S.Task_submitted
    | Transitioned transition -> S.Task_transitioned transition
  in
  (FC.Mod_tasks, fact)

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

let addon_exact_voice ~run_id ~installation_id ~output_id =
  ( FC.Mod_addon { run_id; installation_id },
    S.Addon_exact_requested { output_id } )

let addon_action_voice ~run_id ~installation_id ~action_id =
  ( FC.Mod_addon { run_id; installation_id },
    S.Addon_action_completed { action_id } )

let group_all_idle_voice ~group_id = (FC.Mod_group group_id, S.Group_all_idle)

let goal_voice ~goal_id move =
  let fact =
    match move with
    | Phase_moved phase -> S.Goal_phase_changed phase
    | Measured -> S.Goal_measured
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

let panel_voice ~preset ending =
  let fact =
    match ending with
    | Settled -> S.Panel_settled
    | Degraded -> S.Panel_degraded
  in
  (FC.Mod_panel preset, fact)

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
      let verification =
        match move with
        | Submitted (Some id) ->
            [ pointer FC.Verification_ref ~id ~revision_digest:id ]
        | Created | Submitted None | Transitioned _ -> []
      in
      {
        event_id;
        source;
        subject_key = task_id;
        fact;
        refs =
          pointer FC.Task_ref ~id:task_id ~revision_digest
          :: (verification @ goal_pointers goals ~revision_digest);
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
      let producer = String_util.option_trim producer in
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
  | Addon_exact_requested
      { event_id; run_id; installation_id; output_id; request_id; request_ref } ->
      let source, fact = addon_exact_voice ~run_id ~installation_id ~output_id in
      {
        event_id;
        source;
        subject_key = request_id;
        fact;
        refs = [ request_ref ];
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
  | Panel_finished
      { event_id; preset; subject_key; ending; run_id; evidence_digest } ->
      let source, fact = panel_voice ~preset ending in
      {
        event_id;
        source;
        subject_key;
        fact;
        refs =
          [
            pointer FC.Panel_run_ref ~id:run_id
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
        | Patch_walk_receipt_record.Failed failure ->
            (S.Walk_failed (Patch_walk_names.without_time failure), [])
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
  | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _ | Group_all_idle _
  | Goal_recorded _ | Board_moved _ | Panel_finished _ | Schedule_due _
  | Walk_finished _ ->
      S.Goal_links_read

let of_task_work ~event_id ~task_id ~(work : Patchbay_task_input.work)
    ~submission_verification_id ~goals ~revision_digest ~actor =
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
  | Submitted -> moved (Submitted submission_verification_id)
  | Completed -> moved (Transitioned S.Task_done)
  | Claimed -> moved (Transitioned S.Task_claimed)
  | Started -> moved (Transitioned S.Task_started)
  | Cancelled -> moved (Transitioned S.Task_cancelled)
  | Released -> moved (Transitioned S.Task_released)
  | Approved producer -> decided producer S.Verdict_approved None
  | Rejected producer -> decided producer S.Verdict_rejected None
  | Rejected_with_flaws { producer; progress } ->
      decided producer S.Verdict_rejected (Some progress)

let task_moves verification_id =
  Created :: Submitted verification_id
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
  Measured :: Criterion_reviewed :: List.map (fun phase -> Phase_moved phase) S.all_of_goal_phase

let tool_outcomes = [ Succeeded; Failed ]

let board_moves =
  [
    Post_published;
    Comment_published { comment_id = "witness-comment" };
    Post_upvoted { voter = "witness-voter" };
  ]

let panel_endings = [ Settled; Degraded ]

(* One end for each jack a check rings. *)
let check_endings : Keeper_check_ending.t list =
  let steps = Failure_progress_laws.Items ("witness-step", []) in
  [
    Judged Passed;
    Judged (Failed { steps; progress = First });
    Judged (Stopped (By_check "witness-reason"));
    Not_judged "witness-reason";
  ]

(* An add-on has a distinct port per output, exact output or action. Both the
   generic producer witness and a concrete example use this classification. *)
let on_port ~output ~exact ~action ~other : FC.out_port -> _ = function
  | FC.Out_addon_output id -> output id
  | FC.Out_addon_exact id -> exact id
  | FC.Out_addon_action_completed id -> action id
  | ( FC.Out_all | FC.Out_turn_closed | FC.Out_approval_requested
    | FC.Out_approval_approved | FC.Out_approval_rejected
    | FC.Out_task_submitted | FC.Out_task_created | FC.Out_task_claimed
    | FC.Out_task_started | FC.Out_task_done | FC.Out_task_cancelled
    | FC.Out_verdict_approved | FC.Out_verdict_rejected
    | FC.Out_verdict_stopped | FC.Out_group_all_idle
    | FC.Out_goal_phase_changed | FC.Out_goal_executing
    | FC.Out_goal_verifying | FC.Out_goal_awaiting_confirmation
    | FC.Out_goal_completed | FC.Out_goal_blocked | FC.Out_goal_paused
    | FC.Out_goal_dropped | FC.Out_goal_measured | FC.Out_goal_criterion_reviewed
    | FC.Out_panel_settled | FC.Out_panel_degraded
    | FC.Out_board_post_published | FC.Out_board_comment_published
    | FC.Out_board_upvoted | FC.Out_schedule_tick | FC.Out_tool_called
    | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_utility_fire
    | FC.Out_switch_branch _ | FC.Out_walk_answered | FC.Out_walk_blocked
    | FC.Out_walk_failed | FC.Out_check_passed | FC.Out_check_failed
    | FC.Out_check_stopped | FC.Out_check_invalid | FC.Out_connector_message
    | FC.Out_owner_mention
    | FC.Out_connector_answer _ | FC.Out_tool_input _ ) as port -> other port

type example =
  | Fixed of t
  | For_task of (actor:string option -> goal:string option -> t)
  | For_verdict of (producer:string option -> goal:string option -> t)
  | For_work of (keeper_name:string -> goal:string option -> t)
  | For_goal of (goal_id:string -> t)
  | For_check of (keeper_name:string -> goal:string option -> t)
  | For_member of (keeper_name:string -> t)
  | For_approval of (tool_name:string option -> goal:string option -> t)
  | For_member_approval of
      (keeper_name:string -> tool_name:string option -> goal:string option -> t)
  | For_schedule of (keeper_name:string -> t)

type example_input =
  | Fixed_input
  | Task_input
  | Verdict_input
  | Work_input
  | Goal_input
  | Check_input
  | Member_input
  | Approval_input
  | Member_approval_input
[@@deriving enumerate]

let example_input = function
  | Fixed _ | For_schedule _ -> Fixed_input
  | For_task _ -> Task_input
  | For_verdict _ -> Verdict_input
  | For_work _ -> Work_input
  | For_goal _ -> Goal_input
  | For_check _ -> Check_input
  | For_member _ -> Member_input
  | For_approval _ -> Approval_input
  | For_member_approval _ -> Member_approval_input

let example_input_name = function
  | Fixed_input -> "fixed"
  | Task_input -> "task"
  | Verdict_input -> "verdict"
  | Work_input -> "work"
  | Goal_input -> "goal"
  | Check_input -> "check"
  | Member_input -> "member"
  | Approval_input -> "approval"
  | Member_approval_input -> "member_approval"

(* Choose by the same facts and ports as [produces], never by parsing a
   printable address. Multi-event outputs need a concrete event instead. *)
let example (jack : FC.out_jack) =
  let event_id = "patchbay-example" in
  let revision_digest = event_id and task_id = event_id in
  let goals id = Goals_linked (Option.to_list id) in
  let fits item =
    let event = match item with
      | Fixed event -> event
      | For_task make -> make ~actor:None ~goal:None
      | For_verdict make -> make ~producer:None ~goal:None
      | For_goal make -> make ~goal_id:event_id
      | For_check make | For_work make -> make ~keeper_name:event_id ~goal:None
      | For_approval make -> make ~tool_name:None ~goal:None
      | For_member_approval make -> make ~keeper_name:event_id ~tool_name:None ~goal:None
      | For_member make | For_schedule make -> make ~keeper_name:event_id
    in
    S.out_port_matches_fact jack.port (envelope event).fact
  in
  let single item = if fits item then Some item else None in
  let one build values =
    match List.filter fits (List.map build values) with
    | [sample] -> Some sample
    | [] | _ :: _ :: _ -> None
  in
  let port = FC.equal_out_port jack.port in
  let approval moment ~keeper_name ~tool_name ~goal =
    let tool_name = Option.value tool_name ~default:event_id in
    let task = Option.map (fun id -> (task_id, Goals_linked [ id ])) goal in
    Approval_moved {approval_id = event_id; keeper_name; tool_name; moment; task}
  in
  let work move ~actor ~goal =
    Task_moved {event_id; task_id; move; goals = goals goal; revision_digest; actor}
  in
  (* Completion authority identifies a person or a verification run.
     A Keeper selection can only supply the producer of this work. *)
  let verdict (verdict, flaw_progress) ~producer ~goal =
    Verdict_given {event_id; task_id; verification_id = event_id; verdict;
                   flaw_progress; goals = goals goal; producer; actor = None}
  in
  (* A stopped rejection also rings the ordinary rejection port.
     Use a rejection with no flaw history for that ordinary example. *)
  let decisions = if port FC.Out_verdict_stopped then verdicts
    else List.filter (fun (_, progress) -> Option.is_none progress) verdicts
  in
  if port FC.Out_all || port FC.Out_goal_phase_changed then None
  else match jack.owner with
  | FC.Mod_tasks ->
      one (fun move -> For_task (work move)) (task_moves (Some event_id))
  | Mod_verifier ->
      one (fun decision -> For_verdict (verdict decision)) decisions
  | Mod_goal scope ->
      one (fun move ->
          let make ~goal_id = Goal_recorded {event_id; goal_id; move; revision_digest; actor = None} in
          match scope with
          | FC.All_goals -> For_goal make
          | Specific_goal goal_id -> Fixed (make ~goal_id)) goal_moves
  | (Mod_keeper _ | Mod_group _) when port FC.Out_task_created || port FC.Out_task_submitted ->
      one (fun move -> For_work (fun ~keeper_name -> work move ~actor:(Some keeper_name)))
        (task_moves (Some event_id))
  | (Mod_keeper _ | Mod_group _) when port FC.Out_verdict_approved || port FC.Out_verdict_rejected
                                    || port FC.Out_verdict_stopped ->
      one (fun decision -> For_work (fun ~keeper_name ->
          verdict decision ~producer:(Some keeper_name))) decisions
  | Mod_keeper keeper_name when port FC.Out_turn_closed ->
      single (Fixed (Keeper_turn_closed {event_id; keeper_name}))
  | Mod_keeper keeper_name ->
      one (fun moment -> For_approval (approval moment ~keeper_name)) S.all_of_approval_moment
  | Mod_group group when port FC.Out_group_all_idle ->
      Some (Fixed (Group_all_idle {event_id; group_id = group}))
  | Mod_group _ when port FC.Out_turn_closed ->
      single (For_member (fun ~keeper_name -> Keeper_turn_closed {event_id; keeper_name}))
  | Mod_group _ when port FC.Out_approval_requested || port FC.Out_approval_approved
                     || port FC.Out_approval_rejected ->
      one (fun moment -> For_member_approval (approval moment)) S.all_of_approval_moment
  | Mod_group group ->
      one (fun ending -> For_check (fun ~keeper_name ~goal ->
          Check_finished {
            finish = {run_id = event_id; group; check = group; keeper_name; task_id; ending; revision_digest};
            goals = goals goal })) check_endings
  | Mod_schedule schedule_id ->
      single (For_schedule (fun ~keeper_name ->
        Schedule_due {schedule_id; occurrence_id = event_id; keeper_name; message = ""}))
  | Mod_tool tool_name ->
      one (fun outcome -> Fixed (Tool_settled {event_id; tool_name; outcome; actor = None})) tool_outcomes
  | Mod_board scope ->
      let board = match scope with FC.All_boards -> None | Sub_board board -> Some board in
      one (fun move -> Fixed (Board_moved {event_id; board; post_id = event_id; move; actor = None})) board_moves
  | Mod_addon {run_id; installation_id} ->
      let output_ref = pointer FC.Addon_output_ref ~id:event_id ~revision_digest in
      on_port jack.port ~other:(fun _ -> None)
        ~output:(fun output_id ->
          Some (Fixed (Addon_output_committed {event_id; run_id; installation_id; output_id; output_ref})))
        ~exact:(fun output_id ->
          Some (Fixed (Addon_exact_requested
            {event_id; run_id; installation_id; output_id; request_id = event_id;
             request_ref = pointer FC.Exact_request_ref ~id:event_id ~revision_digest})))
        ~action:(fun action_id ->
          Some (Fixed (Addon_action_completed
            {event_id; run_id; installation_id; action_id; subject_key = event_id; output_ref})))
  | Mod_panel _ | Mod_utility _ | Mod_walk _ -> None

(* What a module is, whatever its name. *)
type kind =
  | Keeper
  | Group
  | One_goal
  | All_goals
  | Tasks
  | Verifier
  | Panel
  | One_board
  | All_boards
  | Schedule
  | Addon
  | Tool
  | Utility
  | Walk
[@@deriving eq]

let kind_of : FC.module_addr -> kind = function
  | FC.Mod_keeper (_ : string) -> Keeper
  | FC.Mod_group (_ : FC.slug) -> Group
  | FC.Mod_goal (FC.Specific_goal (_ : string)) -> One_goal
  | FC.Mod_goal FC.All_goals -> All_goals
  | FC.Mod_tasks -> Tasks
  | FC.Mod_verifier -> Verifier
  | FC.Mod_panel (_ : FC.slug) -> Panel
  | FC.Mod_board (FC.Sub_board (_ : FC.slug)) -> One_board
  | FC.Mod_board FC.All_boards -> All_boards
  | FC.Mod_schedule (_ : string) -> Schedule
  | FC.Mod_addon { run_id = _; installation_id = _ } -> Addon
  | FC.Mod_tool (_ : string) -> Tool
  | FC.Mod_utility (_ : FC.slug) -> Utility
  | FC.Mod_walk (_ : FC.slug) -> Walk

(* The name of every module, output and action in the events below. *)
let witness = "witness"

open Result.Syntax

(* An event of every constructor and every way it can turn out. [slug] is
   [witness]. *)
let witness_events slug =
  let* key =
    Patch_walk_key.make ~patch_id:slug ~walk_id:slug ~event_id:witness
  in
  let* answer =
    Patch_walk_answer_store.answer_ref ~key
      ~digest:(Agent_core_sha256.hex witness)
  in
  (* Include optional links and submission receipts so the same events
     describe all the fields a filter can read, even on an out.all jack. *)
  let goals = Goals_linked [ witness ] in
  let output_ref =
    pointer FC.Addon_output_ref ~id:witness ~revision_digest:witness
  in
  Ok
    (List.concat
       [
         List.map
           (fun move ->
             Task_moved
               {
                 event_id = witness;
                 task_id = witness;
                 move;
                 goals;
                 revision_digest = witness;
                 actor = Some witness;
               })
           (Submitted None :: task_moves (Some witness));
         List.map
           (fun (verdict, flaw_progress) ->
             Verdict_given
               {
                 event_id = witness;
                 task_id = witness;
                 verification_id = witness;
                 verdict;
                 flaw_progress;
                 goals;
                 (* The producer is the Keeper whose work is judged. The
                    actor is a verification run or a person, never that
                    Keeper. Only supply a witness actor for a Keeper. *)
                 producer = Some witness;
                 actor = None;
               })
           verdicts;
         List.map
           (fun outcome ->
             Tool_settled
               {
                 event_id = witness;
                 tool_name = witness;
                 outcome;
                 actor = Some witness;
               })
           tool_outcomes;
         List.map
           (fun moment ->
             Approval_moved
               {
                 approval_id = witness;
                 keeper_name = witness;
                 tool_name = witness;
                 moment;
                 task = Some (witness, goals);
               })
           S.all_of_approval_moment;
         List.map
           (fun move ->
             Goal_recorded
               {
                 event_id = witness;
                 goal_id = witness;
                 move;
                 revision_digest = witness;
                 actor =
                   (match move with
                   | Phase_moved _ | Measured -> Some witness
                   | Criterion_reviewed -> None);
               })
           goal_moves;
         List.map
           (fun move ->
             Board_moved
               {
                 event_id = witness;
                 board = Some slug;
                 post_id = witness;
                 move;
                 actor = Some witness;
               })
           board_moves;
         List.map
           (fun ending ->
             Panel_finished
               {
                 event_id = witness;
                 preset = slug;
                 subject_key = witness;
                 ending;
                 run_id = witness;
                 evidence_digest = witness;
               })
           panel_endings;
         List.map
           (fun ending ->
             Check_finished
               {
                 finish =
                   {
                     run_id = witness;
                     group = slug;
                     check = slug;
                     keeper_name = witness;
                     task_id = witness;
                     ending;
                     revision_digest = witness;
                   };
                 goals;
               })
           check_endings;
         List.map
           (fun result -> Walk_finished { key; subject_key = witness; result })
           [
             Patch_walk_receipt_record.Answered answer;
             Patch_walk_receipt_record.Answered_reviewed answer;
             Patch_walk_receipt_record.Blocked Patch_walk_laws.Off_instructions;
             Patch_walk_receipt_record.Failed Patch_walk_laws.Walk_error;
           ];
         [
           Keeper_turn_closed { event_id = witness; keeper_name = witness };
           Group_all_idle { event_id = witness; group_id = slug };
           Schedule_due
             {
               schedule_id = witness;
               occurrence_id = witness;
               keeper_name = witness;
               message = "";
             };
           Addon_output_committed
             {
               event_id = witness;
               run_id = witness;
               installation_id = witness;
               output_id = witness;
               output_ref;
             };
           Addon_exact_requested
             {
               event_id = witness;
               run_id = witness;
               installation_id = witness;
               output_id = witness;
               request_id = witness;
               request_ref =
                 pointer FC.Exact_request_ref ~id:witness
                   ~revision_digest:witness;
             };
           Addon_action_completed
             {
               event_id = witness;
               run_id = witness;
               installation_id = witness;
               action_id = witness;
               subject_key = witness;
               output_ref;
             };
         ];
       ])

(* What a module of each kind can hear, by the match the engine makes before a
   cable's filter and gate. Every Keeper of these events is in the group they
   name. The grammar takes [witness]; were it to refuse it, nothing would be
   heard and the producer suite would say so for every jack. *)
let heard : (kind * S.trigger_envelope) list =
  let heard =
    let* slug = FC.validate_slug witness in
    let* events = witness_events slug in
    let groups_of_keeper (_ : string) = [ slug ] in
    Ok
      (List.concat_map
         (fun event ->
           let env = envelope event in
           List.map
             (fun addr -> (kind_of addr, env))
             (S.heard_at ~groups_of_keeper env))
         events)
  in
  Result.value heard ~default:[]

(* An add-on's port names an output, an exact output or an action of its own,
   and the events above name [witness]. *)
let at_witness =
  on_port
    ~output:(fun _ -> FC.Out_addon_output witness)
    ~exact:(fun _ -> FC.Out_addon_exact witness)
    ~action:(fun _ -> FC.Out_addon_action_completed witness)
    ~other:Fun.id

type signal_filter =
  | Tool_name
  | Goal_id
  | Verdict_approved
  | Verdict_rejected
[@@deriving enumerate, eq]

type signal_fields = {
  can_name_actor : bool;
  filters : signal_filter list;
  references : FC.payload_ref_kind list;
}
[@@deriving eq]

let fields_for (event : S.trigger_envelope) =
  let matches filter = S.filter_matches_envelope filter event in
  let criterion = function
    | Tool_name -> S.Filter_tool_name witness
    | Goal_id -> S.Filter_goal_id witness
    | Verdict_approved -> S.Filter_verdict S.Verdict_approved
    | Verdict_rejected -> S.Filter_verdict S.Verdict_rejected
  in
  {
    can_name_actor = Option.is_some event.actor;
    filters = List.filter (fun field -> matches (criterion field)) all_of_signal_filter;
    references =
      List.filter (fun kind -> matches (S.Filter_has_ref kind)) FC.all_payload_ref_kinds;
  }

(* Build one entry per module kind and port, never per workspace name.
   [out.all] observes exactly the events heard at that module. *)
module Output = Hashtbl.Make (struct
  type t = kind * FC.out_port

  let equal (a, p) (b, q) = equal_kind a b && FC.equal_out_port p q
  let hash = Hashtbl.hash
end)

let signals =
  let table = Output.create (List.length heard) in
  List.iter
    (fun (owner, (env : S.trigger_envelope)) ->
      let fields = fields_for env in
      List.iter
        (fun port ->
          if S.out_port_matches_fact port env.fact then
            let key = (owner, port) in
            let cases = Option.value (Output.find_opt table key) ~default:[] in
            if not (List.exists (equal_signal_fields fields) cases) then
              Output.replace table key (fields :: cases))
        (FC.Out_all :: S.out_ports_of_fact env.fact))
    heard;
  table

let fields_at key = Option.value (Output.find_opt signals key) ~default:[]

let output_key ({ owner; port } : FC.out_jack) = (kind_of owner, at_witness port)

let signal_cases jack = fields_at (output_key jack)

let event_references (jack : FC.out_jack) =
  match jack.owner with
  | FC.Mod_utility _ ->
      (* Utilities forward the event that reaches them. They have no
         independent producer and may be wired before their inputs. *)
      FC.produced_ref_kinds jack.port
  | FC.Mod_keeper _ | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier
  | Mod_panel _ | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_walk _ ->
      match signal_cases jack with
      | [] -> []
      | [ fields ] -> fields.references
      | cases ->
          List.filter (fun kind -> List.exists (fun fields ->
              List.exists (FC.equal_payload_ref_kind kind) fields.references) cases)
            FC.all_payload_ref_kinds

let validate_graph = S.validate_graph ~event_references

type local_output =
  | Panel_all
  | Panel_settled
  | Panel_degraded
  | Walk_answered
  | Walk_blocked
  | Walk_failed
[@@deriving enumerate]

let local_signals =
  let fields = function
    | Panel_all -> fields_at (Panel, FC.Out_all)
    | Panel_settled -> fields_at (Panel, FC.Out_panel_settled)
    | Panel_degraded -> fields_at (Panel, FC.Out_panel_degraded)
    | Walk_answered -> fields_at (Walk, FC.Out_walk_answered)
    | Walk_blocked -> fields_at (Walk, FC.Out_walk_blocked)
    | Walk_failed -> fields_at (Walk, FC.Out_walk_failed)
  in
  List.map (fun output -> (output, fields output)) all_of_local_output

let produces ?walks jack =
  Result.is_ok (FC.validate_out_jack ?walks jack) && Output.mem signals (output_key jack)

let has_runtime_source ?utilities ?walks (jack : FC.out_jack) =
  Result.is_ok (FC.validate_out_jack ?utilities ?walks jack)
  &&
  match jack.port with
  (* A utility passes on what reaches it. The host follows a connector path's
     cables itself, for each connector message and answer, the cable of a post
     that calls the owner, and the cable of a tool call at the Gate: no event
     of a producer rings them. *)
  | FC.Out_utility_fire | FC.Out_switch_branch _ | FC.Out_connector_message
  | FC.Out_owner_mention
  | FC.Out_connector_answer _ | FC.Out_tool_input _ ->
      true
  | FC.Out_all | FC.Out_turn_closed | FC.Out_approval_requested
  | FC.Out_approval_approved | FC.Out_approval_rejected | FC.Out_task_submitted
  | FC.Out_task_created | FC.Out_task_claimed | FC.Out_task_started
  | FC.Out_task_done | FC.Out_task_cancelled | FC.Out_verdict_approved
  | FC.Out_verdict_rejected | FC.Out_verdict_stopped | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_measured | FC.Out_goal_criterion_reviewed | FC.Out_panel_settled
  | FC.Out_panel_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted
  | FC.Out_schedule_tick | FC.Out_addon_output _ | FC.Out_addon_exact _
  | FC.Out_addon_action_completed _ | FC.Out_tool_called
  | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_check_passed
  | FC.Out_check_failed | FC.Out_check_stopped | FC.Out_check_invalid
  | FC.Out_walk_answered | FC.Out_walk_blocked | FC.Out_walk_failed ->
      produces ?walks jack
