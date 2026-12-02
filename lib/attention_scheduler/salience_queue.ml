(* See salience_queue.mli. *)

let ( let* ) = Result.bind

type lane =
  | Q0_interrupt
  | Q1_contract_sla
  | Q2_scheduled_cadence
  | Q3_world_salience
  | Q4_dream_consolidation

let lane_to_string = function
  | Q0_interrupt -> "q0_interrupt"
  | Q1_contract_sla -> "q1_contract_sla"
  | Q2_scheduled_cadence -> "q2_scheduled_cadence"
  | Q3_world_salience -> "q3_world_salience"
  | Q4_dream_consolidation -> "q4_dream_consolidation"
;;

let lane_of_string = function
  | "q0_interrupt" -> Ok Q0_interrupt
  | "q1_contract_sla" -> Ok Q1_contract_sla
  | "q2_scheduled_cadence" -> Ok Q2_scheduled_cadence
  | "q3_world_salience" -> Ok Q3_world_salience
  | "q4_dream_consolidation" -> Ok Q4_dream_consolidation
  | unknown -> Error (Printf.sprintf "unknown salience lane %S" unknown)
;;

let lane_rank = function
  | Q0_interrupt -> 0
  | Q1_contract_sla -> 1
  | Q2_scheduled_cadence -> 2
  | Q3_world_salience -> 3
  | Q4_dream_consolidation -> 4
;;

type wake_mode =
  | Wake_now
  | Wake_at_tick
  | Carry_only

let wake_mode_to_string = function
  | Wake_now -> "now"
  | Wake_at_tick -> "at_tick"
  | Carry_only -> "carry"
;;

let stronger_wake_mode a b =
  match a, b with
  | Wake_now, (Wake_now | Wake_at_tick | Carry_only) -> Wake_now
  | (Wake_at_tick | Carry_only), Wake_now -> Wake_now
  | Wake_at_tick, (Wake_at_tick | Carry_only) -> Wake_at_tick
  | Carry_only, Wake_at_tick -> Wake_at_tick
  | Carry_only, Carry_only -> Carry_only
;;

type owner_posture =
  | Active_owner
  | Paused_quarantine
  | Requeue_requested of { operator_id : string }

type policy = {
  q0_weight_bps : int;
  q1_weight_bps : int;
  q2_weight_bps : int;
  q3_weight_bps : int;
  q4_weight_bps : int;
  coalesce_bonus_per_occurrence_bps : int;
  coalesce_bonus_cap_bps : int;
}

type stimulus = {
  lane : lane;
  topic_key : string;
  evidence_id : string;
  wake_mode : wake_mode;
  base_salience_bps : int;
  observed_tick : int;
  summary : string;
}

type digest_envelope = {
  lane : lane;
  topic_key : string;
  wake_mode : wake_mode;
  occurrence_count : int;
  first_observed_tick : int;
  last_observed_tick : int;
  max_base_salience_bps : int;
  latest_summary : string;
  evidence_ids : string list;
  retained_items : stimulus list;
}

type error =
  | Empty_keeper_id
  | Empty_operator_id
  | Empty_topic_key
  | Empty_evidence_id
  | Duplicate_evidence_id of string
  | Invalid_salience_bps of int
  | Negative_tick of int
  | Invalid_slot_budget of int
  | Invalid_policy_bps of string * int
  | Invalid_recovery_transition of string

let error_to_string = function
  | Empty_keeper_id -> "keeper_id must not be empty"
  | Empty_operator_id -> "operator_id must not be empty"
  | Empty_topic_key -> "topic_key must not be empty"
  | Empty_evidence_id -> "evidence_id must not be empty"
  | Duplicate_evidence_id id ->
    Printf.sprintf "evidence_id %S already exists in another topic envelope" id
  | Invalid_salience_bps bps ->
    Printf.sprintf "salience %d bps lies outside 0..10000" bps
  | Negative_tick tick -> Printf.sprintf "observed_tick %d is negative" tick
  | Invalid_slot_budget slots ->
    Printf.sprintf "slot_budget %d must be positive" slots
  | Invalid_policy_bps (field, value) ->
    Printf.sprintf "policy field %s=%d must lie in 0..100000" field value
  | Invalid_recovery_transition detail -> detail
;;

type t = {
  keeper_id : string;
  posture : owner_posture;
  envelopes : digest_envelope list;
}

let check_policy_field name value =
  if value < 0 || value > 100_000
  then Error (Invalid_policy_bps (name, value))
  else Ok ()
;;

let validate_policy policy =
  let* () = check_policy_field "q0_weight_bps" policy.q0_weight_bps in
  let* () = check_policy_field "q1_weight_bps" policy.q1_weight_bps in
  let* () = check_policy_field "q2_weight_bps" policy.q2_weight_bps in
  let* () = check_policy_field "q3_weight_bps" policy.q3_weight_bps in
  let* () = check_policy_field "q4_weight_bps" policy.q4_weight_bps in
  let* () =
    check_policy_field
      "coalesce_bonus_per_occurrence_bps"
      policy.coalesce_bonus_per_occurrence_bps
  in
  let* () =
    check_policy_field "coalesce_bonus_cap_bps" policy.coalesce_bonus_cap_bps
  in
  Ok policy
;;

let create ~keeper_id ~posture =
  if String.equal (String.trim keeper_id) ""
  then Error Empty_keeper_id
  else Ok { keeper_id; posture; envelopes = [] }
;;

let keeper_id queue = queue.keeper_id
let posture queue = queue.posture
let pause_to_quarantine queue = { queue with posture = Paused_quarantine }

let request_quarantine_requeue ~operator_id queue =
  let op = String.trim operator_id in
  if String.equal op ""
  then Error Empty_operator_id
  else (
    match queue.posture with
    | Paused_quarantine | Requeue_requested _ ->
      Ok { queue with posture = Requeue_requested { operator_id = op } }
    | Active_owner ->
      Error
        (Invalid_recovery_transition
           "queue is already Active_owner; cannot request quarantine requeue"))
;;

let complete_quarantine_requeue queue =
  match queue.posture with
  | Requeue_requested { operator_id = _ } ->
    Ok { queue with posture = Active_owner }
  | Paused_quarantine ->
    Error
      (Invalid_recovery_transition
         "Paused_quarantine must pass through Requeue_requested before Active_owner")
  | Active_owner -> Ok queue
;;

let same_lane a b = Int.equal (lane_rank a) (lane_rank b)

let rebuild_envelope_from_items ~lane ~topic_key (items : stimulus list) =
  match items with
  | [] -> None
  | first :: rest ->
    let wake_mode, first_tick, last_tick, max_salience, latest_summary =
      List.fold_left
        (fun (wm, f_t, l_t, max_s, _sum) (s : stimulus) ->
           ( stronger_wake_mode wm s.wake_mode
           , Int.min f_t s.observed_tick
           , Int.max l_t s.observed_tick
           , Int.max max_s s.base_salience_bps
           , s.summary ))
        ( first.wake_mode
        , first.observed_tick
        , first.observed_tick
        , first.base_salience_bps
        , first.summary )
        rest
    in
    let evidence_ids = List.map (fun (s : stimulus) -> s.evidence_id) items in
    Some
      { lane
      ; topic_key
      ; wake_mode
      ; occurrence_count = List.length items
      ; first_observed_tick = first_tick
      ; last_observed_tick = last_tick
      ; max_base_salience_bps = max_salience
      ; latest_summary
      ; evidence_ids
      ; retained_items = items
      }
;;

let merge_stimulus (stim : stimulus) (env : digest_envelope) =
  let already_present =
    List.exists
      (fun (existing : stimulus) ->
         String.equal existing.evidence_id stim.evidence_id)
      env.retained_items
  in
  let items =
    if already_present then env.retained_items else env.retained_items @ [ stim ]
  in
  let evidence_ids =
    if already_present then env.evidence_ids else env.evidence_ids @ [ stim.evidence_id ]
  in
  { lane = env.lane
  ; topic_key = env.topic_key
  ; wake_mode = stronger_wake_mode env.wake_mode stim.wake_mode
  ; occurrence_count = List.length items
  ; first_observed_tick = Int.min env.first_observed_tick stim.observed_tick
  ; last_observed_tick = Int.max env.last_observed_tick stim.observed_tick
  ; max_base_salience_bps =
      Int.max env.max_base_salience_bps stim.base_salience_bps
  ; latest_summary = stim.summary
  ; evidence_ids
  ; retained_items = items
  }
;;

let exists_in_other_envelope (stim : stimulus) envelopes =
  List.exists
    (fun (env : digest_envelope) ->
       let same_bucket =
         same_lane env.lane stim.lane && String.equal env.topic_key stim.topic_key
       in
       (not same_bucket)
       && List.exists (String.equal stim.evidence_id) env.evidence_ids)
    envelopes
;;

let rec upsert_envelope (stim : stimulus) = function
  | [] ->
    [ { lane = stim.lane
      ; topic_key = stim.topic_key
      ; wake_mode = stim.wake_mode
      ; occurrence_count = 1
      ; first_observed_tick = stim.observed_tick
      ; last_observed_tick = stim.observed_tick
      ; max_base_salience_bps = stim.base_salience_bps
      ; latest_summary = stim.summary
      ; evidence_ids = [ stim.evidence_id ]
      ; retained_items = [ stim ]
      }
    ]
  | env :: rest ->
    if same_lane env.lane stim.lane && String.equal env.topic_key stim.topic_key
    then merge_stimulus stim env :: rest
    else env :: upsert_envelope stim rest
;;

let enqueue (stim : stimulus) queue =
  if String.equal (String.trim stim.topic_key) ""
  then Error Empty_topic_key
  else if String.equal (String.trim stim.evidence_id) ""
  then Error Empty_evidence_id
  else if stim.base_salience_bps < 0 || stim.base_salience_bps > 10_000
  then Error (Invalid_salience_bps stim.base_salience_bps)
  else if stim.observed_tick < 0
  then Error (Negative_tick stim.observed_tick)
  else if exists_in_other_envelope stim queue.envelopes
  then Error (Duplicate_evidence_id stim.evidence_id)
  else Ok { queue with envelopes = upsert_envelope stim queue.envelopes }
;;

let find_stimulus_by_id ~evidence_id queue =
  let rec loop = function
    | [] -> None
    | (env : digest_envelope) :: rest ->
      (match
         List.find_opt
           (fun (s : stimulus) -> String.equal s.evidence_id evidence_id)
           env.retained_items
       with
       | Some found -> Some found
       | None -> loop rest)
  in
  loop queue.envelopes
;;

let consume_stimulus_by_id ~evidence_id queue =
  let matched = ref None in
  let envelopes =
    List.filter_map
      (fun (env : digest_envelope) ->
         if Option.is_some !matched
         then Some env
         else (
           let found, remaining =
             List.partition
               (fun (s : stimulus) -> String.equal s.evidence_id evidence_id)
               env.retained_items
           in
           match found with
           | [] -> Some env
           | item :: _ ->
             matched := Some item;
             rebuild_envelope_from_items
               ~lane:env.lane
               ~topic_key:env.topic_key
               remaining))
      queue.envelopes
  in
  !matched, { queue with envelopes }
;;

let pending_envelope_count queue = List.length queue.envelopes

let total_coalesced_stimuli queue =
  List.fold_left (fun acc env -> acc + env.occurrence_count) 0 queue.envelopes
;;

let lane_weight_bps (policy : policy) = function
  | Q0_interrupt -> policy.q0_weight_bps
  | Q1_contract_sla -> policy.q1_weight_bps
  | Q2_scheduled_cadence -> policy.q2_weight_bps
  | Q3_world_salience -> policy.q3_weight_bps
  | Q4_dream_consolidation -> policy.q4_weight_bps
;;

let effective_score_bps ~(policy : policy) (env : digest_envelope) =
  let extra_occurrences = Int.max 0 (env.occurrence_count - 1) in
  let raw_bonus = extra_occurrences * policy.coalesce_bonus_per_occurrence_bps in
  let bonus = Int.min policy.coalesce_bonus_cap_bps raw_bonus in
  lane_weight_bps policy env.lane + env.max_base_salience_bps + bonus
;;

let demands_wake ~current_tick ~boundary_reached (env : digest_envelope) =
  if env.first_observed_tick > current_tick
  then false
  else (
    match env.wake_mode with
    | Wake_now -> true
    | Wake_at_tick -> boundary_reached
    | Carry_only -> false)
;;

let actionable_wake_count ~current_tick ~boundary_reached queue =
  match queue.posture with
  | Paused_quarantine | Requeue_requested _ -> 0
  | Active_owner ->
    List.fold_left
      (fun count env ->
         if demands_wake ~current_tick ~boundary_reached env
         then count + 1
         else count)
      0
      queue.envelopes
;;

type turn_slice = {
  admitted : digest_envelope list;
  deferred_count : int;
  quarantined : bool;
}

let eligible_for_turn ~include_carry ~boundary_reached (env : digest_envelope) =
  match env.wake_mode with
  | Wake_now -> true
  | Wake_at_tick -> boundary_reached || include_carry
  | Carry_only -> include_carry
;;

let compare_envelopes ~policy (a : digest_envelope) (b : digest_envelope) =
  match Int.compare (lane_rank a.lane) (lane_rank b.lane) with
  | 0 ->
    (match
       Int.compare
         (effective_score_bps ~policy b)
         (effective_score_bps ~policy a)
     with
     | 0 ->
       (match Int.compare a.first_observed_tick b.first_observed_tick with
        | 0 -> String.compare a.topic_key b.topic_key
        | ord -> ord)
     | ord -> ord)
  | ord -> ord
;;

let rec split_at n acc = function
  | [] -> List.rev acc, []
  | rest when n <= 0 -> List.rev acc, rest
  | x :: xs -> split_at (n - 1) (x :: acc) xs
;;

let plan_turn_slice ~policy ~slot_budget ~include_carry ~boundary_reached queue =
  let* policy = validate_policy policy in
  if slot_budget <= 0
  then Error (Invalid_slot_budget slot_budget)
  else (
    match queue.posture with
    | Paused_quarantine | Requeue_requested _ ->
      let slice =
        { admitted = []
        ; deferred_count = List.length queue.envelopes
        ; quarantined = true
        }
      in
      Ok (slice, queue)
    | Active_owner ->
      let eligible, ineligible =
        List.partition
          (eligible_for_turn ~include_carry ~boundary_reached)
          queue.envelopes
      in
      let ordered = List.sort (compare_envelopes ~policy) eligible in
      let admitted, overflow = split_at slot_budget [] ordered in
      let remaining = overflow @ ineligible in
      let slice =
        { admitted
        ; deferred_count = List.length remaining
        ; quarantined = false
        }
      in
      Ok (slice, { queue with envelopes = remaining }))
;;

let stimulus_to_yojson (s : stimulus) =
  `Assoc
    [ "lane", `String (lane_to_string s.lane)
    ; "topic_key", `String s.topic_key
    ; "evidence_id", `String s.evidence_id
    ; "wake_mode", `String (wake_mode_to_string s.wake_mode)
    ; "base_salience_bps", `Int s.base_salience_bps
    ; "observed_tick", `Int s.observed_tick
    ; "summary", `String s.summary
    ]
;;

let envelope_to_yojson (env : digest_envelope) =
  `Assoc
    [ "lane", `String (lane_to_string env.lane)
    ; "topic_key", `String env.topic_key
    ; "wake_mode", `String (wake_mode_to_string env.wake_mode)
    ; "occurrence_count", `Int env.occurrence_count
    ; "first_observed_tick", `Int env.first_observed_tick
    ; "last_observed_tick", `Int env.last_observed_tick
    ; "max_base_salience_bps", `Int env.max_base_salience_bps
    ; "latest_summary", `String env.latest_summary
    ; "evidence_ids", `List (List.map (fun id -> `String id) env.evidence_ids)
    ; "retained_items", `List (List.map stimulus_to_yojson env.retained_items)
    ]
;;

let turn_slice_to_yojson (slice : turn_slice) =
  `Assoc
    [ "admitted", `List (List.map envelope_to_yojson slice.admitted)
    ; "deferred_count", `Int slice.deferred_count
    ; "quarantined", `Bool slice.quarantined
    ]
;;
