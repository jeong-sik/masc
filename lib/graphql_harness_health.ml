module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Digest_map = Map.Make (Agent_core_sha256)

let harness_health_cache_ttl_s = 60.0
let harness_health_cache_max_entries = 64

type harness_rail_status =
  | Hrs_healthy
  | Hrs_warning
  | Hrs_stale
  | Hrs_idle
[@@deriving enumerate]

let harness_rail_status_name = function
  | Hrs_healthy -> "HEALTHY"
  | Hrs_warning -> "WARNING"
  | Hrs_stale -> "STALE"
  | Hrs_idle -> "IDLE"

type harness_evaluation_gate =
  | Heg_structured_tool
  | Heg_invalid_verdict
  | Heg_evaluator_unavailable
[@@deriving enumerate]

let harness_evaluation_gate_of = function
  | Task.Anti_rationalization.Structured_tool -> Heg_structured_tool
  | Task.Anti_rationalization.Invalid_verdict -> Heg_invalid_verdict
  | Task.Anti_rationalization.Evaluator_unavailable ->
      Heg_evaluator_unavailable

let harness_evaluation_gate_name = function
  | Heg_structured_tool -> "STRUCTURED_TOOL"
  | Heg_invalid_verdict -> "INVALID_VERDICT"
  | Heg_evaluator_unavailable -> "EVALUATOR_UNAVAILABLE"

let harness_evaluation_gate_of_stored_string = function
  | "structured_tool" -> Ok Heg_structured_tool
  | "invalid_verdict" -> Ok Heg_invalid_verdict
  | "evaluator_unavailable" -> Ok Heg_evaluator_unavailable
  | other -> Error (Printf.sprintf "unknown stored gate: %s" other)

type harness_verdict_decision =
  | Hvd_approve
  | Hvd_reject
[@@deriving enumerate]

let harness_verdict_decision_and_reason = function
  | Task.Anti_rationalization.Approve reason -> (Hvd_approve, reason)
  | Task.Anti_rationalization.Reject { reason; flaws = _ } -> (Hvd_reject, reason)

let harness_verdict_decision_name = function
  | Hvd_approve -> "APPROVE"
  | Hvd_reject -> "REJECT"

let harness_evaluation_gate_typ =
  Schema.enum "HarnessEvaluationGate"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_evaluation_gate_name v) ~value:v)
         all_of_harness_evaluation_gate)

(* ------------------------------------------------------------------------- *)
(* Harness health                                                            *)
(* ------------------------------------------------------------------------- *)

let harness_max_recent_verdicts = 8
let harness_max_signal_scan = 500
let harness_calibration_scan_rows = 5000
let harness_max_failure_reasons = 5
let harness_evaluator_stale_after_s = 12. *. Masc_time_constants.hour
let harness_evaluator_fallback_warning_ratio = 0.8

let harness_scope_note =
  "The safety harness tracks supporting evaluator and long-running continuity \
   rails, so these signals are not a direct keep/discard judge for generator \
   iterations."

type harness_model_identity_unobserved_causes = {
  hmi_producer : int;
  hmi_evaluator : int;
  hmi_both : int;
}

type harness_model_identity_observation = {
  hmio_observed_verdict_count : int;
  hmio_unobserved_verdict_count : int;
  hmio_same_model_identity_count : int;
  hmio_distinct_model_identity_count : int;
  hmio_distinct_model_identity_rate : float option;
  hmio_unobserved_causes : harness_model_identity_unobserved_causes;
}

type harness_gate_count = {
  hgc_gate : harness_evaluation_gate;
  hgc_count : int;
}

type harness_calibration_stats = {
  hcs_total_verdicts : int;
  hcs_approve_count : int;
  hcs_reject_count : int;
  hcs_gate_distribution : harness_gate_count list;
  hcs_labeled_count : int;
  hcs_false_positive_count : int;
  hcs_false_negative_count : int;
  hcs_agreement_rate : float option;
  hcs_fallback_count : int;
  hcs_verdicts_with_generator_runtime : int;
  hcs_distinct_runtime_count : int;
  hcs_distinct_runtime_rate : float option;
  hcs_model_identity_observation : harness_model_identity_observation;
  hcs_recent_fallback_reasons : string list;
  hcs_unreadable_record_count : int;
}

type harness_health_overview = {
  hho_evaluator_status : harness_rail_status;
  hho_last_signal_at : float option;
  hho_stale_at : float option;
  hho_fallback_ratio : float option;
}

type harness_verdict_row = {
  hvr_timestamp : float;
  hvr_task_id : string;
  hvr_task_title : string;
  hvr_agent_name : string;
  hvr_gate : harness_evaluation_gate;
  hvr_decision : harness_verdict_decision;
  hvr_reason : string;
  hvr_evaluator_runtime : string;
  hvr_fallback_reason : string option;
  hvr_notes_hash : Agent_core_sha256.t;
}

type harness_health_snapshot = {
  hhs_generated_at : float;
  hhs_scope_note : string;
  hhs_overview : harness_health_overview;
  hhs_calibration : harness_calibration_stats;
  hhs_recent_verdicts : harness_verdict_row list;
  hhs_recent_verdicts_unreadable_count : int;
}

module Harness_health_cache_key = struct
  type t = {
    base_path : string;
    since : string option;
    until : string option;
  }

  let compare (a : t) (b : t) =
    match String.compare a.base_path b.base_path with
    | 0 -> (
        match Option.compare String.compare a.since b.since with
        | 0 -> Option.compare String.compare a.until b.until
        | c -> c)
    | c -> c
end

module HarnessHealthCacheMap = Map.Make (Harness_health_cache_key)

type cached_harness_health_entry = {
  hh_cached_at : float;
  hh_entry_id : int;
  hh_snapshot : harness_health_snapshot;
}

type harness_health_cache_state = {
  hhc_gen : int;
  hhc_entries : cached_harness_health_entry HarnessHealthCacheMap.t;
}

let harness_health_cache : harness_health_cache_state Atomic.t =
  Atomic.make { hhc_gen = 0; hhc_entries = HarnessHealthCacheMap.empty }

let rec atomic_update_harness_health_cache_committed f =
  let cur = Atomic.get harness_health_cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set harness_health_cache cur next then true
      else atomic_update_harness_health_cache_committed f

let is_harness_health_entry_live ~now (entry : cached_harness_health_entry) =
  now >= entry.hh_cached_at
  && now -. entry.hh_cached_at <= harness_health_cache_ttl_s

let insert_bounded_harness_health_cache ~now
    (key : Harness_health_cache_key.t)
    (entry : cached_harness_health_entry) entries =
  (* Sweep only expired entries; preserve entries with [hh_cached_at > now]
     so a slower concurrent loader does not drop a newer entry. *)
  let live_entries =
    HarnessHealthCacheMap.filter
      (fun _ e -> now -. e.hh_cached_at <= harness_health_cache_ttl_s)
      entries
  in
  let with_entry = HarnessHealthCacheMap.add key entry live_entries in
  let rec trim_to_max map =
    if HarnessHealthCacheMap.cardinal map <= harness_health_cache_max_entries
    then map
    else
      let victim =
        HarnessHealthCacheMap.fold
          (fun k e best ->
            if Harness_health_cache_key.compare k key = 0 then best
            else
              match best with
              | None -> Some (k, e)
              | Some (best_k, best_e) ->
                  let cmp_ts =
                    Float.compare e.hh_cached_at best_e.hh_cached_at
                  in
                  if
                    cmp_ts < 0
                    || (cmp_ts = 0
                        && Harness_health_cache_key.compare k best_k < 0)
                  then Some (k, e)
                  else best)
          map None
      in
      match victim with
      | None -> map
      | Some (victim_k, _) ->
          trim_to_max (HarnessHealthCacheMap.remove victim_k map)
  in
  trim_to_max with_entry

let invalidate_harness_health_cache ?base_path () =
  ignore
    (atomic_update_harness_health_cache_committed (fun cur ->
         let hhc_entries =
           match base_path with
           | None -> HarnessHealthCacheMap.empty
           | Some path ->
               HarnessHealthCacheMap.filter
                 (fun (k : Harness_health_cache_key.t) _ ->
                   not (String.equal k.base_path path))
                 cur.hhc_entries
         in
         Some { hhc_gen = cur.hhc_gen + 1; hhc_entries }))

let is_valid_yyyy_mm_dd (s : string) : bool =
  Option.is_some (Dated_jsonl.Layout.parse_date s)

let normalize_optional_date ~field = function
  | None | Some "" -> Ok None
  | Some s ->
      if is_valid_yyyy_mm_dd s then Ok (Some s)
      else
        Error
          (Printf.sprintf
             "Invalid harnessHealth %s date %S: expected valid YYYY-MM-DD"
             field s)

let validate_harness_health_window ~since ~until =
  match normalize_optional_date ~field:"since" since with
  | Error msg -> Error msg
  | Ok since -> (
      match normalize_optional_date ~field:"until" until with
      | Error msg -> Error msg
      | Ok until -> (
          match (since, until) with
          | Some s, Some u when String.compare s u > 0 ->
              Error
                (Printf.sprintf
                   "Invalid harnessHealth date range: since (%s) must not be \
                    after until (%s)"
                   s u)
          | None, None | None, Some _ | Some _, None | Some _, Some _ ->
              Ok (since, until)))

(* [Eval_calibration.read_window] defaults missing [since] to ["2020-01-01"]
   and missing [until] to ["2099-12-31"]. Expand the omitted side whenever a
   validated one-sided bound falls outside that default span so the window
   never silently inverts. *)
let effective_harness_health_window ~since ~until =
  match (since, until) with
  | None, Some u when String.compare u "2020-01-01" < 0 ->
      (Some "0000-01-01", Some u)
  | Some s, None when String.compare s "2099-12-31" > 0 ->
      (Some s, Some "9999-12-31")
  | None, None | None, Some _ | Some _, None | Some _, Some _ -> (since, until)

let identity_matching predicate identity =
  Option.bind identity (fun id -> if predicate id then Some id else None)

let newest_by_hash hash_of records =
  List.fold_left
    (fun newest record -> Digest_map.add (hash_of record) record newest)
    Digest_map.empty records

let load_harness_calibration_stats ?since ?until ~base_path () :
    harness_calibration_stats =
  let window =
    Eval_calibration.read_window ?since ?until ~base_path
      ~max_rows:harness_calibration_scan_rows ()
  in
  let ( approve_count,
        reject_count,
        structured_count,
        invalid_count,
        unavailable_count,
        fallback_count,
        recent_fallback_reasons,
        verdicts_with_generator,
        distinct_runtime_count ) =
    List.fold_left
      (fun (ac, rc, sc, ic, uc, fc, fbr, vwg, drc)
           (record : Eval_calibration.verdict_record) ->
        let ac', rc' =
          match record.verdict with
          | Task.Anti_rationalization.Approve _ -> (ac + 1, rc)
          | Task.Anti_rationalization.Reject _ -> (ac, rc + 1)
        in
        let sc', ic', uc', evaluator_failed =
          match record.gate with
          | Task.Anti_rationalization.Structured_tool ->
              (sc + 1, ic, uc, false)
          | Task.Anti_rationalization.Invalid_verdict ->
              (sc, ic + 1, uc, true)
          | Task.Anti_rationalization.Evaluator_unavailable ->
              (sc, ic, uc + 1, true)
        in
        let vwg', drc' =
          match record.generator_runtime with
          | Some gen_runtime
            when (not (String.equal gen_runtime ""))
                 && not (String.equal record.evaluator_runtime "") ->
              ( vwg + 1,
                if not (String.equal gen_runtime record.evaluator_runtime) then
                  drc + 1
                else drc )
          | Some _ | None -> (vwg, drc)
        in
        let fc' = if evaluator_failed then fc + 1 else fc in
        let fbr' =
          if evaluator_failed && List.length fbr < harness_max_failure_reasons
          then
            match record.fallback_reason with
            | Some reason when not (String.equal reason "") -> reason :: fbr
            | Some _ | None -> fbr
          else fbr
        in
        (ac', rc', sc', ic', uc', fc', fbr', vwg', drc'))
      (0, 0, 0, 0, 0, 0, [], 0, 0)
      window.verdicts
  in
  let total_verdicts = List.length window.verdicts in
  (* Matches StringMap.bindings order on Task.Anti_rationalization.gate_to_string:
     evaluator_unavailable < invalid_verdict < structured_tool. *)
  let gate_distribution =
    [ (Heg_evaluator_unavailable, unavailable_count)
    ; (Heg_invalid_verdict, invalid_count)
    ; (Heg_structured_tool, structured_count)
    ]
    |> List.filter_map (fun (gate, count) ->
           if count > 0 then Some { hgc_gate = gate; hgc_count = count }
           else None)
  in
  let verdict_hashes =
    newest_by_hash
      (fun (record : Eval_calibration.verdict_record) -> record.notes_hash)
      window.verdicts
  in
  let labeled_hashes =
    newest_by_hash
      (fun (record : Eval_calibration.label_record) -> record.notes_hash)
      window.labels
  in
  let false_pos, false_neg, agree =
    Digest_map.fold
      (fun hash (verdict : Eval_calibration.verdict_record) (fp, fn, ag) ->
        match Digest_map.find_opt hash labeled_hashes with
        | None -> (fp, fn, ag)
        | Some (label : Eval_calibration.label_record) -> (
            match (verdict.verdict, label.human_verdict) with
            | Task.Anti_rationalization.Approve _, Eval_calibration.Reject_label
              ->
                (fp + 1, fn, ag)
            | Task.Anti_rationalization.Reject _, Eval_calibration.Approve_label
              ->
                (fp, fn + 1, ag)
            | Task.Anti_rationalization.Approve _, Eval_calibration.Approve_label
            | Task.Anti_rationalization.Reject _, Eval_calibration.Reject_label
              ->
                (fp, fn, ag + 1)))
      verdict_hashes (0, 0, 0)
  in
  let labeled_total = false_pos + false_neg + agree in
  let agreement_rate =
    if labeled_total = 0 then None
    else Some (float_of_int agree /. float_of_int labeled_total)
  in
  let distinct_runtime_rate =
    if verdicts_with_generator = 0 then None
    else
      Some
        (float_of_int distinct_runtime_count
        /. float_of_int verdicts_with_generator)
  in
  let pair_summary =
    List.map
      (fun (record : Eval_calibration.verdict_record) ->
        let producer_identity =
          identity_matching
            (fun (identity : Runtime_response_identity.t) ->
              String.equal identity.actor record.agent_name)
            record.producer_execution
        in
        let evaluator_identity =
          identity_matching
            (fun (identity : Runtime_response_identity.t) ->
              String.equal identity.runtime_id record.evaluator_runtime)
            record.evaluator_execution
        in
        (producer_identity, evaluator_identity))
      window.verdicts
    |> Runtime_response_identity.summarize_pairs
  in
  let observed =
    pair_summary.same_model_identity_count
    + pair_summary.distinct_model_identity_count
  in
  let unobserved =
    pair_summary.producer_unobserved_count
    + pair_summary.evaluator_unobserved_count
    + pair_summary.both_unobserved_count
  in
  let model_identity_observation =
    {
      hmio_observed_verdict_count = observed;
      hmio_unobserved_verdict_count = unobserved;
      hmio_same_model_identity_count = pair_summary.same_model_identity_count;
      hmio_distinct_model_identity_count =
        pair_summary.distinct_model_identity_count;
      hmio_distinct_model_identity_rate =
        (if observed = 0 then None
         else
           Some
             (float_of_int pair_summary.distinct_model_identity_count
             /. float_of_int observed));
      hmio_unobserved_causes =
        {
          hmi_producer = pair_summary.producer_unobserved_count;
          hmi_evaluator = pair_summary.evaluator_unobserved_count;
          hmi_both = pair_summary.both_unobserved_count;
        };
    }
  in
  {
    hcs_total_verdicts = total_verdicts;
    hcs_approve_count = approve_count;
    hcs_reject_count = reject_count;
    hcs_gate_distribution = gate_distribution;
    hcs_labeled_count = labeled_total;
    hcs_false_positive_count = false_pos;
    hcs_false_negative_count = false_neg;
    hcs_agreement_rate = agreement_rate;
    hcs_fallback_count = fallback_count;
    hcs_verdicts_with_generator_runtime = verdicts_with_generator;
    hcs_distinct_runtime_count = distinct_runtime_count;
    hcs_distinct_runtime_rate = distinct_runtime_rate;
    hcs_model_identity_observation = model_identity_observation;
    hcs_recent_fallback_reasons = List.rev recent_fallback_reasons;
    hcs_unreadable_record_count = window.unreadable_rows;
  }

let compare_harness_verdict_key
    (ts1, task1, notes1, agent1, runtime1)
    (ts2, task2, notes2, agent2, runtime2) =
  match Float.compare ts2 ts1 with
  | 0 ->
      (match String.compare task1 task2 with
       | 0 ->
           (match Agent_core_sha256.compare notes1 notes2 with
            | 0 ->
                (match String.compare agent1 agent2 with
                 | 0 -> String.compare runtime1 runtime2
                 | order -> order)
            | order -> order)
       | order -> order)
  | order -> order

let load_harness_health_snapshot ?since ?until ~base_path () :
    harness_health_snapshot =
  let since, until = effective_harness_health_window ~since ~until in
  let calibration =
    load_harness_calibration_stats ?since ?until ~base_path ()
  in
  let recent_window =
    Eval_calibration.read_window ?since ?until ~base_path
      ~max_rows:harness_max_signal_scan ()
  in
  let sorted_recent =
    List.sort
      (fun (left : Eval_calibration.verdict_record)
           (right : Eval_calibration.verdict_record) ->
        compare_harness_verdict_key
          ( left.timestamp,
            left.task_id,
            left.notes_hash,
            left.agent_name,
            left.evaluator_runtime )
          ( right.timestamp,
            right.task_id,
            right.notes_hash,
            right.agent_name,
            right.evaluator_runtime ))
      recent_window.verdicts
  in
  let trimmed_recent =
    if List.length sorted_recent <= harness_max_recent_verdicts then
      sorted_recent
    else
      List.filteri
        (fun idx _ -> idx < harness_max_recent_verdicts)
        sorted_recent
  in
  let now = Time_compat.now () in
  let verdict_last =
    match trimmed_recent with
    | (item : Eval_calibration.verdict_record) :: _ -> Some item.timestamp
    | [] -> None
  in
  let fallback_ratio =
    if calibration.hcs_total_verdicts = 0 then 0.0
    else
      float_of_int calibration.hcs_fallback_count
      /. float_of_int calibration.hcs_total_verdicts
  in
  let evaluator_status =
    if calibration.hcs_total_verdicts = 0 then Hrs_idle
    else
      match verdict_last with
      | Some ts when now -. ts > harness_evaluator_stale_after_s -> Hrs_stale
      | Some _ | None ->
          if fallback_ratio > harness_evaluator_fallback_warning_ratio then
            Hrs_warning
          else Hrs_healthy
  in
  let overview =
    {
      hho_evaluator_status = evaluator_status;
      hho_last_signal_at = verdict_last;
      hho_stale_at =
        Option.map
          (fun ts -> ts +. harness_evaluator_stale_after_s)
          verdict_last;
      hho_fallback_ratio =
        (if calibration.hcs_total_verdicts = 0 then None else Some fallback_ratio);
    }
  in
  let recent_verdicts =
    List.map
      (fun (item : Eval_calibration.verdict_record) ->
        let hvr_decision, hvr_reason =
          harness_verdict_decision_and_reason item.verdict
        in
        {
          hvr_timestamp = item.timestamp;
          hvr_task_id = item.task_id;
          hvr_task_title = item.task_title;
          hvr_agent_name = item.agent_name;
          hvr_gate = harness_evaluation_gate_of item.gate;
          hvr_decision;
          hvr_reason;
          hvr_evaluator_runtime = item.evaluator_runtime;
          hvr_fallback_reason = item.fallback_reason;
          hvr_notes_hash = item.notes_hash;
        })
      trimmed_recent
  in
  {
    hhs_generated_at = now;
    hhs_scope_note = harness_scope_note;
    hhs_overview = overview;
    hhs_calibration = calibration;
    hhs_recent_verdicts = recent_verdicts;
    hhs_recent_verdicts_unreadable_count = recent_window.unreadable_rows;
  }

let harness_rail_status_typ =
  Schema.enum "HarnessRailStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_rail_status_name v) ~value:v)
         all_of_harness_rail_status)

let harness_verdict_decision_typ =
  Schema.enum "HarnessVerdictDecision"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_verdict_decision_name v) ~value:v)
         all_of_harness_verdict_decision)

let harness_model_identity_unobserved_causes_typ =
  Schema.obj "HarnessModelIdentityUnobservedCauses"
    ~fields:
      [ Schema.field "producer"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_producer)
      ; Schema.field "evaluator"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_evaluator)
      ; Schema.field "both"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_both)
      ]

let harness_model_identity_observation_typ =
  Schema.obj "HarnessModelIdentityObservation"
    ~fields:
      [ Schema.field "observedVerdictCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_observed_verdict_count)
      ; Schema.field "unobservedVerdictCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_unobserved_verdict_count)
      ; Schema.field "sameModelIdentityCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_same_model_identity_count)
      ; Schema.field "distinctModelIdentityCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_distinct_model_identity_count)
      ; Schema.field "distinctModelIdentityRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_distinct_model_identity_rate)
      ; Schema.field "unobservedCauses"
          ~typ:(Schema.non_null harness_model_identity_unobserved_causes_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_unobserved_causes)
      ]

let harness_gate_count_typ =
  Schema.obj "HarnessGateCount"
    ~fields:
      [ Schema.field "gate"
          ~typ:(Schema.non_null harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : harness_gate_count) -> g.hgc_gate)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (g : harness_gate_count) -> g.hgc_count)
      ]

let harness_calibration_stats_typ =
  Schema.obj "HarnessCalibrationStats"
    ~fields:
      [ Schema.field "totalVerdicts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_total_verdicts)
      ; Schema.field "approveCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_approve_count)
      ; Schema.field "rejectCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) -> c.hcs_reject_count)
      ; Schema.field "gateDistribution"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null harness_gate_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_gate_distribution)
      ; Schema.field "labeledCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_labeled_count)
      ; Schema.field "falsePositiveCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_false_positive_count)
      ; Schema.field "falseNegativeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_false_negative_count)
      ; Schema.field "agreementRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_agreement_rate)
      ; Schema.field "fallbackCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_fallback_count)
      ; Schema.field "verdictsWithGeneratorRuntime"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_verdicts_with_generator_runtime)
      ; Schema.field "distinctRuntimeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_distinct_runtime_count)
      ; Schema.field "distinctRuntimeRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_distinct_runtime_rate)
      ; Schema.field "modelIdentityObservation"
          ~typ:(Schema.non_null harness_model_identity_observation_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_model_identity_observation)
      ; Schema.field "recentFallbackReasons"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_recent_fallback_reasons)
      ; Schema.field "unreadableRecordCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_unreadable_record_count)
      ]

let harness_health_overview_typ =
  Schema.obj "HarnessHealthOverview"
    ~fields:
      [ Schema.field "evaluatorStatus"
          ~typ:(Schema.non_null harness_rail_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) ->
            o.hho_evaluator_status)
      ; Schema.field "lastSignalAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_last_signal_at)
      ; Schema.field "staleAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_stale_at)
      ; Schema.field "fallbackRatio"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_fallback_ratio)
      ]

let harness_verdict_row_typ =
  Schema.obj "HarnessVerdictRow"
    ~fields:
      [ Schema.field "timestamp"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_timestamp)
      ; Schema.field "taskId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_task_id)
      ; Schema.field "taskTitle"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_task_title)
      ; Schema.field "agentName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_agent_name)
      ; Schema.field "gate"
          ~typ:(Schema.non_null harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_gate)
      ; Schema.field "decision"
          ~typ:(Schema.non_null harness_verdict_decision_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_decision)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_reason)
      ; Schema.field "evaluatorRuntime"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_evaluator_runtime)
      ; Schema.field "fallbackReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_fallback_reason)
      ; Schema.field "notesHash"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) ->
            Agent_core_sha256.to_hex r.hvr_notes_hash)
      ]

let harness_verdict_key_codec :
    (float * string * Agent_core_sha256.t * string * string)
    Graphql_relay_connection.key_codec =
  {
    prefix = "HarnessVerdict";
    encode_key =
      (fun (ts, task_id, notes_hash, agent_name, evaluator_runtime) ->
        Yojson.Safe.to_string
          (`List
            [
              `String (Graphql_relay_connection.encode_float_bits_hex ts);
              `String task_id;
              `String (Agent_core_sha256.to_hex notes_hash);
              `String agent_name;
              `String evaluator_runtime;
            ]));
    decode_key =
      (fun raw ->
        match Yojson.Safe.from_string raw with
        | exception Yojson.Json_error _ ->
            Error "Invalid HarnessVerdict cursor JSON"
        | `List
            [
              `String ts_hex;
              `String task_id;
              `String notes_hash;
              `String agent_name;
              `String evaluator_runtime;
            ] ->
            (match Graphql_relay_connection.decode_float_bits_hex ts_hex with
             | Error _ as err -> err
             | Ok ts ->
                 (match Agent_core_sha256.of_hex notes_hash with
                  | Ok notes_hash ->
                      Ok (ts, task_id, notes_hash, agent_name, evaluator_runtime)
                  | Error (_ : Agent_core_sha256.hex_error) ->
                      Error "Invalid HarnessVerdict cursor tuple"))
        | _ -> Error "Invalid HarnessVerdict cursor tuple");
    equal_key = (fun k1 k2 -> compare_harness_verdict_key k1 k2 = 0);
    compare_key = compare_harness_verdict_key;
  }

let harness_verdict_key (r : harness_verdict_row) =
  ( r.hvr_timestamp,
    r.hvr_task_id,
    r.hvr_notes_hash,
    r.hvr_agent_name,
    r.hvr_evaluator_runtime )

let harness_verdict_connection_typ =
  Graphql_connections.make_connection_typ ~prefix:"HarnessVerdict"
    ~total_count_doc:
      "Count of recent verdicts in this snapshot's recentVerdicts window, \
       distinct from HarnessCalibrationStats.totalVerdicts across the full \
       scan window."
    harness_verdict_row_typ

let harness_health_snapshot_typ =
  Schema.obj "HarnessHealthSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_generated_at)
      ; Schema.field "scopeNote"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_scope_note)
      ; Schema.field "overview"
          ~typ:(Schema.non_null harness_health_overview_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_overview)
      ; Schema.field "calibration"
          ~typ:(Schema.non_null harness_calibration_stats_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_calibration)
      ; Schema.field "recentVerdicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null harness_verdict_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) ->
            s.hhs_recent_verdicts)
      ; Schema.field "recentVerdictsUnreadableCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) ->
            s.hhs_recent_verdicts_unreadable_count)
      ; Graphql_connections.keyset_connection_field
          ~doc:
            "Relay cursor connection over this snapshot's recentVerdicts \
             window, ordered deterministically newest-first with keyset \
             cursors; totalCount reflects the recentVerdicts window, not \
             HarnessCalibrationStats.totalVerdicts."
          ~name:"recentVerdictsConnection" ~codec:harness_verdict_key_codec
          ~key_of:harness_verdict_key ~map_node:Fun.id
          ~conn_typ:harness_verdict_connection_typ
          ~items:(fun (s : harness_health_snapshot) -> s.hhs_recent_verdicts)
      ]
