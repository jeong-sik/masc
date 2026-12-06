open Alcotest

module L = Keeper_heartbeat_laws

let policy_to_string = function
  | L.Wp_now -> "now"
  | L.Wp_at_tick -> "at_tick"
  | L.Wp_carry -> "carry"
;;

let stage_to_string = function
  | L.Stage_30m -> "30m"
  | L.Stage_1h -> "1h"
  | L.Stage_2h -> "2h"
;;

let test_enumerations () =
  check int "5 sender kinds" 5 (List.length L.all_sender_kinds);
  check int "11 input kinds" 11 (List.length L.all_input_kinds);
  check int "3 wake policies" 3 (List.length L.all_stimulus_wake_policies);
  check int "2 completion authorities" 2 (List.length L.all_completion_authority_kinds);
  check int "3 idle backoff stages" 3 (List.length L.all_idle_backoff_stages);
  check int "2 idle activities" 2 (List.length L.all_idle_activities)
;;

let test_exhaustive_55_cell_wake_policy_matrix () =
  let now_count = ref 0 in
  let tick_count = ref 0 in
  let carry_count = ref 0 in
  List.iter
    (fun ik ->
      List.iter
        (fun sk ->
          let p = L.stimulus_wake_policy_of ik sk in
          (match p with
           | L.Wp_now -> incr now_count
           | L.Wp_at_tick -> incr tick_count
           | L.Wp_carry -> incr carry_count);
          (* Human & connector senders never coalesce At_tick. *)
          (match sk with
           | L.Sk_human | L.Sk_connector ->
             check bool "human/connector never At_tick" true (p <> L.Wp_at_tick)
           | L.Sk_keeper | L.Sk_own_async | L.Sk_system -> ());
          (* Ambient / approved inputs always Carry. *)
          match ik with
          | L.Ik_board_reaction_or_vote
          | L.Ik_board_attention_ambient
          | L.Ik_task_outcome_approved ->
            check string "ambient/approved carries" "carry" (policy_to_string p)
          | L.Ik_own_async_completion | L.Ik_scheduled_wake ->
            check string "own_async/scheduled wakes now" "now" (policy_to_string p)
          | L.Ik_direct_message
          | L.Ik_board_mention_or_reply
          | L.Ik_board_broadcast
          | L.Ik_delegate_completion
          | L.Ik_task_cancelled_or_rejected
          | L.Ik_workspace_broadcast -> ())
        L.all_sender_kinds)
    L.all_input_kinds;
  check int "25 Now cells" 25 !now_count;
  check int "15 At_tick cells" 15 !tick_count;
  check int "15 Carry cells" 15 !carry_count;
  check int "55 total cells" 55 (!now_count + !tick_count + !carry_count)
;;

let test_task_verdict_wake_policy () =
  check
    string
    "approved by human -> carry"
    "carry"
    (policy_to_string
       (L.task_verdict_wake_policy L.Ik_task_outcome_approved L.Auth_human_operator));
  check
    string
    "approved by system -> carry"
    "carry"
    (policy_to_string
       (L.task_verdict_wake_policy L.Ik_task_outcome_approved L.Auth_system_llm_agent));
  check
    string
    "rejected by human -> now"
    "now"
    (policy_to_string
       (L.task_verdict_wake_policy L.Ik_task_cancelled_or_rejected L.Auth_human_operator));
  check
    string
    "rejected by system -> at_tick"
    "at_tick"
    (policy_to_string
       (L.task_verdict_wake_policy L.Ik_task_cancelled_or_rejected L.Auth_system_llm_agent))
;;

let test_adaptive_idle_stage_laws () =
  List.iter
    (fun st ->
      check
        string
        "reaction override forces 30m"
        "30m"
        (stage_to_string (L.effective_idle_stage true st));
      check
        string
        "no reaction preserves boundary stage"
        (stage_to_string st)
        (stage_to_string (L.effective_idle_stage false st));
      check
        string
        "reacted self-wake resets to 30m"
        "30m"
        (stage_to_string (L.next_self_wake_stage L.Act_reacted_since_self_wake st));
      check
        string
        "two quiet self-wakes saturate at 2h"
        "2h"
        (stage_to_string
           (L.next_self_wake_stage
              L.Act_quiet_since_self_wake
              (L.next_self_wake_stage L.Act_quiet_since_self_wake st))))
    L.all_idle_backoff_stages;
  check
    string
    "quiet 30m -> 1h"
    "1h"
    (stage_to_string (L.next_self_wake_stage L.Act_quiet_since_self_wake L.Stage_30m));
  check
    string
    "quiet 1h -> 2h"
    "2h"
    (stage_to_string (L.next_self_wake_stage L.Act_quiet_since_self_wake L.Stage_1h));
  check
    string
    "quiet 2h -> 2h"
    "2h"
    (stage_to_string (L.next_self_wake_stage L.Act_quiet_since_self_wake L.Stage_2h))
;;

let () =
  run
    "keeper_heartbeat_laws"
    [ ( "laws"
      , [ test_case "finite enumerations" `Quick test_enumerations
        ; test_case "exhaustive 55-cell wake policy matrix" `Quick test_exhaustive_55_cell_wake_policy_matrix
        ; test_case "task verdict authority wake policy" `Quick test_task_verdict_wake_policy
        ; test_case "adaptive idle stage laws" `Quick test_adaptive_idle_stage_laws
        ] )
    ]
;;
