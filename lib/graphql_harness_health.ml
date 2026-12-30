module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let harness_health_cache_ttl_s = 60.0
let harness_health_cache_max_entries = 64

type harness_evaluation_gate =
  | Heg_structured_tool
  | Heg_invalid_verdict
  | Heg_evaluator_unavailable
[@@deriving enumerate]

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

let harness_scope_note =
  "The safety harness tracks supporting evaluator and long-running continuity \
   rails, so these signals are not a direct keep/discard judge for generator \
   iterations."

type harness_calibration_stats = {
  hcs_total_verdicts : int;
  hcs_approve_count : int;
  hcs_reject_count : int;
  hcs_labeled_count : int;
  hcs_false_positive_count : int;
  hcs_false_negative_count : int;
  hcs_agreement_rate : float option;
  hcs_verdicts_with_generator_runtime : int;
  hcs_distinct_runtime_count : int;
  hcs_distinct_runtime_rate : float option;
  hcs_unreadable_record_count : int;
}

type harness_health_overview = { hho_last_signal_at : float option }

type harness_verdict_row = {
  hvr_timestamp : float;
  hvr_task_id : string;
  hvr_task_title : string;
  hvr_agent_name : string;
  hvr_decision : harness_verdict_decision;
  hvr_reason : string;
  hvr_evaluator_runtime : string;
  hvr_notes_hash : string;
  hvr_verification_id : string option;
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

let harness_calibration_stats (window : Eval_calibration.window) : harness_calibration_stats =
  let ( approve_count,
        reject_count,
        verdicts_with_generator,
        distinct_runtime_count ) =
    List.fold_left
      (fun (ac, rc, vwg, drc) (record : Eval_calibration.verdict_record) ->
        let ac', rc' =
          match record.verdict with
          | Task.Anti_rationalization.Approve _ -> (ac + 1, rc)
          | Task.Anti_rationalization.Reject _ -> (ac, rc + 1)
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
        (ac', rc', vwg', drc'))
      (0, 0, 0, 0)
      window.verdicts
  in
  let total_verdicts = List.length window.verdicts in
  let false_pos, false_neg, agree =
    List.fold_left
      (fun (fp, fn, ag) ((verdict : Eval_calibration.verdict_record), label) ->
        match label with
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
      (0, 0, 0) (Eval_calibration.latest_judgments window)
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
  {
    hcs_total_verdicts = total_verdicts;
    hcs_approve_count = approve_count;
    hcs_reject_count = reject_count;
    hcs_labeled_count = labeled_total;
    hcs_false_positive_count = false_pos;
    hcs_false_negative_count = false_neg;
    hcs_agreement_rate = agreement_rate;
    hcs_verdicts_with_generator_runtime = verdicts_with_generator;
    hcs_distinct_runtime_count = distinct_runtime_count;
    hcs_distinct_runtime_rate = distinct_runtime_rate;
    hcs_unreadable_record_count = window.unreadable_rows;
  }

let compare_harness_verdict_key
    (ts1, task1, notes1, agent1, runtime1)
    (ts2, task2, notes2, agent2, runtime2) =
  match Float.compare ts2 ts1 with
  | 0 ->
      (match String.compare task1 task2 with
       | 0 ->
           (match String.compare notes1 notes2 with
            | 0 ->
                (match String.compare agent1 agent2 with
                 | 0 -> String.compare runtime1 runtime2
                 | order -> order)
            | order -> order)
       | order -> order)
  | order -> order

let recent_first get_verdict rows =
  let key (item : Eval_calibration.verdict_record) =
    item.timestamp, item.task_id, (item.notes_hash :> string), item.agent_name, item.evaluator_runtime
  in
  List.sort
    (fun left right -> compare_harness_verdict_key (key (get_verdict left)) (key (get_verdict right)))
    rows
  |> List.take harness_max_recent_verdicts

let verdict_row (item : Eval_calibration.verdict_record) =
  let hvr_decision, hvr_reason = harness_verdict_decision_and_reason item.verdict in
  {
    hvr_timestamp = item.timestamp;
    hvr_task_id = item.task_id;
    hvr_task_title = Harness_note.mask_for_review item.task_title;
    hvr_agent_name = item.agent_name;
    hvr_decision;
    hvr_reason = Harness_note.mask_for_review hvr_reason;
    hvr_evaluator_runtime = item.evaluator_runtime;
    hvr_notes_hash = (item.notes_hash :> string);
    hvr_verification_id =
      Option.map (fun (source : Eval_calibration.review_source) -> source.verification_id)
        item.review_source;
  }

let load_harness_health_snapshot ?since ?until ~base_path () =
  let open Result.Syntax in
  let* history =
    Eval_calibration.read_history ?since ?until ~base_path
      ~max_rows:harness_calibration_scan_rows ()
  in
  let calibration = harness_calibration_stats (Eval_calibration.window history) in
  let recent_window = Eval_calibration.window ~max_rows:harness_max_signal_scan history in
  let trimmed_recent = recent_first Fun.id recent_window.verdicts in
  let now = Time_compat.now () in
  let verdict_last =
    match trimmed_recent with
    | (item : Eval_calibration.verdict_record) :: _ -> Some item.timestamp
    | [] -> None
  in
  let overview = { hho_last_signal_at = verdict_last } in
  let recent_verdicts = List.map verdict_row trimmed_recent in
  Ok {
    hhs_generated_at = now;
    hhs_scope_note = harness_scope_note;
    hhs_overview = overview;
    hhs_calibration = calibration;
    hhs_recent_verdicts = recent_verdicts;
    hhs_recent_verdicts_unreadable_count = recent_window.unreadable_rows;
  }

let harness_verdict_decision_typ =
  Schema.enum "HarnessVerdictDecision"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_verdict_decision_name v) ~value:v)
         all_of_harness_verdict_decision)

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
      ; Schema.field "unreadableRecordCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_unreadable_record_count)
      ]

let harness_health_overview_typ =
  Schema.obj "HarnessHealthOverview"
    ~fields:
      [ Schema.field "lastSignalAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_last_signal_at)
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
      ; Schema.field "notesHash"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_notes_hash)
      ; Schema.field "verificationId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_verification_id)
      ]

(* The member health query is cached across readers. Keep individual human
   decisions on the administrator read and expose neither the labeler nor
   their free-form reason. *)
let corrections_field =
  (* Opening the list does not load any review bodies. A preview names
     one of the same verdicts that produced this administrator response. *)
  let submitted_note =
    Schema.io_field "submittedNote" ~typ:Schema.string
      ~args:Arg.[ arg "notesHash" ~typ:(non_null string) ]
      ~resolve:(fun _ (config, rows, _) notes_hash ->
        let same ((verdict : Eval_calibration.verdict_record), _) =
          String.equal (verdict.notes_hash :> string) notes_hash
        in
        match List.find_opt same rows with
        | None -> Error (Gql_field_error.Failed "This submission is not in the recent verdicts")
        | Some (verdict, _) ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              match Harness_submission.read ~config verdict with
              | Ok note -> Ok (note : Harness_submission.t option :> string option)
              | Error Harness_submission.Original_missing ->
                  Error (Gql_field_error.Failed "The original review is missing. The server removes a finished one after maintenance.completion_review_retention_days")
              | Error (Harness_submission.Original_unreadable | Harness_submission.Note_unreadable) ->
                  Error (Gql_field_error.Failed "The submitted note could not be read")
              | Error Harness_submission.Original_mismatch ->
                  Error (Gql_field_error.Failed "The original review does not match this submission")))
  in
  let label_typ =
    Schema.obj "HarnessHumanLabel"
      ~fields:
        [ Schema.field "decision" ~typ:(Schema.non_null harness_verdict_decision_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (label : Eval_calibration.label_record) ->
              match label.human_verdict with
              | Eval_calibration.Approve_label -> Hvd_approve
              | Eval_calibration.Reject_label -> Hvd_reject)
        ; Schema.field "timestamp" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (label : Eval_calibration.label_record) -> label.timestamp)
        ; Schema.field "sharesSubmittedNote" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (label : Eval_calibration.label_record) -> Option.is_some label.shared_note)
        ]
  in
  let correction_typ =
    Schema.obj "HarnessCorrection"
      ~fields:
        [ Schema.field "verdict" ~typ:(Schema.non_null harness_verdict_row_typ)
            ~args:Arg.[] ~resolve:(fun _ (row, _) -> verdict_row row)
        ; Schema.field "latestReadableLabel" ~typ:label_typ
            ~args:Arg.[] ~resolve:(fun _ (_, label) -> label)
        ]
  in
  let corrections_typ =
    Schema.obj "HarnessCorrections"
      ~fields:
        [ Schema.field "recent" ~typ:(Schema.non_null (Schema.list (Schema.non_null correction_typ)))
            ~args:Arg.[] ~resolve:(fun _ (_, rows, _) -> rows)
        ; Schema.field "unreadableRecordCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[] ~resolve:(fun _ (_, _, count) -> count)
        ; submitted_note
        ]
  in
  let field = "harnessCorrections" in
  Schema.io_field field ~typ:(Schema.non_null corrections_typ) ~args:Arg.[]
    ~resolve:(fun info () ->
      let open Result.Syntax in
      let* live = Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field in
      Graphql_request_context.taint_response_cache live;
      let config = live.Graphql_request_context.workspace_config in
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        match Eval_calibration.read_evaluator_window ~base_path:config.base_path () with
        | Error error ->
          Log.Server.warn "harnessCorrections: %s" (Dated_jsonl.read_error_to_string error);
          Error (Gql_field_error.Failed "Check the verdict directory, date file names and read permissions")
        | Ok window ->
          let recent = Eval_calibration.latest_judgments window |> recent_first fst in
          Ok (config, recent, window.unreadable_rows)))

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
      ]
