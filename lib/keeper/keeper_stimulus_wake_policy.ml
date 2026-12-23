type sender_kind =
  | Human_sender
  | Connector_sender
  | Keeper_sender
  | Own_async_sender
  | System_sender

type input_kind =
  | Direct_message
  | Board_mention_or_reply
  | Board_broadcast
  | Board_reaction_or_vote
  | Board_attention_ambient
  | Delegate_completion
  | Own_async_completion
  | Task_cancelled_or_rejected
  | Task_outcome_approved
  | Scheduled_wake
  | Workspace_broadcast

type stimulus_wake_policy =
  | Now
  | At_tick
  | Carry

module Laws = Keeper_heartbeat_laws

let sender_to_laws = function
  | Human_sender -> Laws.Sk_human
  | Connector_sender -> Laws.Sk_connector
  | Keeper_sender -> Laws.Sk_keeper
  | Own_async_sender -> Laws.Sk_own_async
  | System_sender -> Laws.Sk_system
;;

let sender_of_laws = function
  | Laws.Sk_human -> Human_sender
  | Laws.Sk_connector -> Connector_sender
  | Laws.Sk_keeper -> Keeper_sender
  | Laws.Sk_own_async -> Own_async_sender
  | Laws.Sk_system -> System_sender
;;

let input_to_laws = function
  | Direct_message -> Laws.Ik_direct_message
  | Board_mention_or_reply -> Laws.Ik_board_mention_or_reply
  | Board_broadcast -> Laws.Ik_board_broadcast
  | Board_reaction_or_vote -> Laws.Ik_board_reaction_or_vote
  | Board_attention_ambient -> Laws.Ik_board_attention_ambient
  | Delegate_completion -> Laws.Ik_delegate_completion
  | Own_async_completion -> Laws.Ik_own_async_completion
  | Task_cancelled_or_rejected -> Laws.Ik_task_cancelled_or_rejected
  | Task_outcome_approved -> Laws.Ik_task_outcome_approved
  | Scheduled_wake -> Laws.Ik_scheduled_wake
  | Workspace_broadcast -> Laws.Ik_workspace_broadcast
;;

let input_of_laws = function
  | Laws.Ik_direct_message -> Direct_message
  | Laws.Ik_board_mention_or_reply -> Board_mention_or_reply
  | Laws.Ik_board_broadcast -> Board_broadcast
  | Laws.Ik_board_reaction_or_vote -> Board_reaction_or_vote
  | Laws.Ik_board_attention_ambient -> Board_attention_ambient
  | Laws.Ik_delegate_completion -> Delegate_completion
  | Laws.Ik_own_async_completion -> Own_async_completion
  | Laws.Ik_task_cancelled_or_rejected -> Task_cancelled_or_rejected
  | Laws.Ik_task_outcome_approved -> Task_outcome_approved
  | Laws.Ik_scheduled_wake -> Scheduled_wake
  | Laws.Ik_workspace_broadcast -> Workspace_broadcast
;;

let policy_to_laws = function
  | Now -> Laws.Wp_now
  | At_tick -> Laws.Wp_at_tick
  | Carry -> Laws.Wp_carry
;;

let policy_of_laws = function
  | Laws.Wp_now -> Now
  | Laws.Wp_at_tick -> At_tick
  | Laws.Wp_carry -> Carry
;;

let authority_to_laws = function
  | Masc_domain.Human_operator _ -> Laws.Auth_human_operator
  | Masc_domain.System_llm_agent _ -> Laws.Auth_system_llm_agent
;;

(* Verify once at module load that every OCaml <-> [Keeper_heartbeat_laws]
   adapter is a two-way bijection across all 5 senders, 11 inputs, and 3 wake
   policies. *)
let () =
  List.iter
    (fun s -> assert (sender_to_laws (sender_of_laws s) = s))
    Laws.all_sender_kinds;
  List.iter
    (fun i -> assert (input_to_laws (input_of_laws i) = i))
    Laws.all_input_kinds;
  List.iter
    (fun p -> assert (policy_to_laws (policy_of_laws p) = p))
    Laws.all_stimulus_wake_policies
;;

(* Total exhaustive 11x5 wake policy delegated to the Rocq-proved matrix in
   [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v] via [Keeper_heartbeat_laws]:
   human/connector direct attention and own-async completions wake Now;
   keeper-authored peer communication coalesces At_tick on a staggered grid;
   ambient reactions, votes, discoverable attention, and approved outcomes Carry. *)
let stimulus_wake_policy_of ~input_kind ~sender_kind =
  Laws.stimulus_wake_policy_of (input_to_laws input_kind) (sender_to_laws sender_kind)
  |> policy_of_laws
;;

let task_verdict_wake_policy ~input_kind authority =
  Laws.task_verdict_wake_policy (input_to_laws input_kind) (authority_to_laws authority)
  |> policy_of_laws
;;

let cancellation_wake_policy canceller =
  Laws.cancellation_wake_policy canceller |> policy_of_laws
;;

let urgency_of_stimulus_wake_policy = function
  | Now -> Keeper_event_queue.Immediate
  | At_tick -> Keeper_event_queue.Normal
  | Carry -> Keeper_event_queue.Low
;;

let stimulus_wake_policy_of_urgency = function
  | Keeper_event_queue.Immediate -> Now
  | Keeper_event_queue.Normal -> At_tick
  | Keeper_event_queue.Low -> Carry
;;

(* A wake recorded as an urgency reads back as the same wake. *)
let () =
  List.iter
    (fun policy ->
       let policy = policy_of_laws policy in
       assert (
         stimulus_wake_policy_of_urgency (urgency_of_stimulus_wake_policy policy) = policy))
    Laws.all_stimulus_wake_policies
;;

let effective_urgency (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Task_outcome outcome ->
    task_verdict_wake_policy ~input_kind:Task_outcome_approved outcome.to_authority
    |> urgency_of_stimulus_wake_policy
  | Completion_authority_rejected rejection ->
    task_verdict_wake_policy ~input_kind:Task_cancelled_or_rejected rejection.car_authority
    |> urgency_of_stimulus_wake_policy
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
  | Tool_result_ready _ | Schedule_due _ | Connector_attention _
  | Hitl_resolved _ | Ask_answered _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Composition_completed _ | Check_run_finished _ | Fork_completed _
  (* The cable chose the wake and the row records it. *)
  | Patchbay_event _ ->
    stimulus.urgency
;;

(* The two rows [Keeper_world_observation.keeper_cycle_decision] serves at a
   due periodic boundary instead of opening a turn for: a cable's event whose
   cable chose [carry], and a Task outcome whose verdict the table carries.
   Every other row gives the cycle that reads it a reason for a turn,
   whatever urgency it was queued with. *)
let carried (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Patchbay_event _ | Task_outcome _ ->
    (match stimulus_wake_policy_of_urgency (effective_urgency stimulus) with
     | Carry -> true
     | Now | At_tick -> false)
  | Completion_authority_rejected _ | Board_signal _ | Board_routing_pending _
  | Board_attention _ | Bootstrap | Tool_result_ready _
  | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Task_cancelled _ | Workspace_message _ | Delegate_completed _
  | Composition_completed _ | Check_run_finished _ | Fork_completed _ ->
    false
;;
