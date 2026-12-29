open Keeper_fork_workload
open Result.Syntax

module Trial = Keeper_fork_evidence_trial
module D = Json_decode_fields

let ensure ok why = if ok then Ok () else Error why

let distinct label keys =
  ensure (List.length keys = List.length (List.sort_uniq Stdlib.compare keys))
    ("duplicate " ^ label)
;;

let name row key =
  let* s = D.required_string_field row key in
  let* () = ensure (String.trim s <> "") ("empty " ^ key) in
  Ok s
;;

let number row key =
  let* value = D.required_nullable_float_field row key in
  match value with
  | Some n when Float.is_finite n && n >= 0. -> Ok n
  | None | Some _ -> Error ("invalid " ^ key)
;;

let entries row key decode =
  let* rows = D.required_list_field row key in
  D.decode_list key decode rows
;;

let sum values =
  List.fold_left (fun acc n ->
    let* total = acc in
    let* () = ensure (n <= max_int - total) "token total overflow" in
    Ok (total + n)) (Ok 0) values
;;

type attempt = { provider_id : string; model : string; input : int; output : int }
type receipt = { attempts : attempt list; complete : bool }

let attempt row =
  let fields = ["uncached_input_tokens"; "cache_read_tokens"; "cache_write_tokens"] in
  let* _ = D.object_fields ~context:"attempt"
      ~required:("provider_request_id" :: "model" :: "output_tokens" :: fields) row in
  let* provider_id = name row "provider_request_id" in
  let* model = name row "model" in
  let* counts = D.decode_list "token counts" (D.required_nonnegative_int_field row) fields in
  let* input = sum counts in
  let* output = D.required_nonnegative_int_field row "output_tokens" in
  Ok {provider_id; model; input; output}
;;

let receipt row =
  let* _ = D.object_fields ~context:"usage"
      ~required:["request_id";"receipt_ref";"attempt_count";"attempts"] row in
  let* id = name row "request_id" in
  let* _ = name row "receipt_ref" in
  let* expected = D.required_nonnegative_int_field row "attempt_count" in
  let* attempts = entries row "attempts" attempt in
  let n = List.length attempts in
  let* () = ensure (n <= expected) "more provider attempts than declared" in
  Ok (id, {attempts; complete = n = expected})
;;

type review =
  { decision_id : string; accepted : bool; at : float; digest : string; rubric : string }

let review case_id row =
  let* _ = D.object_fields ~context:"review"
      ~required:["case_id";"candidate_id";"candidate_sha256";"review_id";"reviewer";"rubric";
                 "evidence_ref";"blind";"decision";"decided_at"] row in
  let* case = name row "case_id" in
  let* () = ensure (case = case_id) "review belongs to another case" in
  let* id = name row "candidate_id" in
  let* digest = name row "candidate_sha256" in
  let* decision_id = name row "review_id" in
  let* _ = name row "reviewer" in
  let* rubric = name row "rubric" in
  let* _ = name row "evidence_ref" in
  let* blind = D.required_bool_field row "blind" in
  let* () = ensure blind "review was not blind" in
  let* at = number row "decided_at" in
  let* decision = name row "decision" in
  let* accepted = match decision with
    | "accepted" -> Ok true
    | "rejected" -> Ok false
    | _ -> Error "unrecognized review decision" in
  Ok (id, {decision_id; accepted; at; digest; rubric})
;;

type request = { key : string option * string; id : string; ms : float }

let validate_answer receipts id row =
  let* input = D.required_nullable_int_field row "reported_input_tokens" in
  let* output = D.required_nullable_int_field row "reported_output_tokens" in
  let covered total = function None -> true | Some n -> n >= 0 && n <= total in
  match List.assoc_opt id receipts with
  | None | Some {complete=false; _} -> Ok ()
  | Some {complete=true; attempts} ->
    let* inputs = sum (List.map (fun a -> a.input) attempts) in
    let* outputs = sum (List.map (fun a -> a.output) attempts) in
    ensure (attempts <> [] && covered inputs input && covered outputs output)
      "usage contradicts a delivered answer"
;;

let request time row =
  let* stage = D.required_nullable_string_field row "stage_id" in
  let* call = name row "call_id" in
  let* id = name row "request_id" in
  let* ms = number row time in
  Ok {key=stage,call; id; ms}
;;

type outcome = Reviewed of review | Pending | Failed | Timed_out | Harness_error

type delivery = { request : request; receipt : string; answered : bool }

(* Wall timestamps give the three parts of the observed decision clock.
   The independent monotonic clock measures the run and its admissions. *)
type timing =
  { ready : float; finished : float; released : float
  ; duration_ms : float; last_parent_ms : float option }

type arm =
  { trial : int; position : int; mode : comparison_mode; arm_id : string
  ; setup : string * string * int * float; timing : timing; peak : int option
  ; started : string list; arrivals : string list; outcome : outcome }

let milliseconds first last = (last -. first) *. 1000.

let timing row =
  let* ready = number row "input_ready_at" in
  let* finished = number row "run_finished_at" in
  let* released = number row "batch_released_at" in
  let* duration_ms = number row "run_elapsed_ms" in
  let* last_parent_ms = D.required_nullable_float_field row "last_parent_intake_ms" in
  let* () = ensure (ready <= finished && finished <= released
                    && Float.is_finite (milliseconds ready released))
      "invalid input, finish or blind release time" in
  Ok {ready; finished; released; duration_ms; last_parent_ms}
;;

let validate_order arms =
  let order a b = Stdlib.compare (a.trial, a.position) (b.trial, b.position) in
  let rec visit = function
    | a :: (b :: _ as rest) ->
      let* () =
        if a.trial = b.trial then
          ensure (a.timing.released = b.timing.released && a.timing.finished <= b.timing.ready)
            "overlapping arms or different release times for one trial"
        else ensure (a.timing.released <= b.timing.ready) "trials overlap or run out of order"
      in
      visit rest
    | [] | [_] -> Ok ()
  in
  visit (List.sort order arms)
;;

let validate_peak mode outcome starts peak =
  let width r =
    let same_stage other = fst other.key = fst r.key in
    List.length (List.filter same_stage starts) in
  match outcome, peak with
  | (Timed_out | Harness_error), None -> Ok ()
  | (Reviewed _ | Pending | Failed), Some n ->
    let possible = match mode with
      | Single_request | Serial_forks -> n = 1
      | Independent_forks -> n > 0 && List.exists (fun r -> width r >= n) starts in
    ensure possible "worker peak exceeds stage concurrency"
  | (Timed_out | Harness_error), Some _ | (Reviewed _ | Pending | Failed), None ->
    Error "worker peak does not match completion state"
;;

(* The manifest orders stages, even when workers within one stage overlap.
   A partial run can end at any call but cannot consume an absent answer. *)
let validate_handoffs expected starts deliveries =
  let completion key =
    List.find_map (fun d ->
      if d.request.key = key && d.answered then Some d.request.ms else None) deliveries in
  let plan = List.map (fun key -> fst key, completion key) expected in
  let reachable start =
    let rec prior = function
      | [] -> false
      | (stage, _) :: _ when stage = fst start.key -> true
      | (_, Some at) :: rest -> at <= start.ms && prior rest
      | (_, None) :: _ -> false in
    prior plan in
  ensure (List.for_all reachable starts) "stage started before all prior answers reached the parent"
;;

let observation case reviews receipts row =
  let* _ = D.object_fields ~context:"observation" ~optional:["harness_error"]
      ~required:["run_id";"loopback_runtime";"requested_max_output_tokens";"case_id";
                 "manifest_json_sha256";"trial";"position";"mode";"arm_id";"input_ready_at";
                 "run_finished_at";"batch_released_at";"peak_active";"worker_starts";
                 "status";"planned_requests";"budget_ms";
                 "run_elapsed_ms";"last_parent_intake_ms";"candidate_id";"candidate_sha256";
                 "deliveries"] row in
  let case_id, digest = Trial.identity case in
  let* actual_case = name row "case_id" in
  let* actual_digest = name row "manifest_json_sha256" in
  let* () = ensure (actual_case = case_id && actual_digest = digest) "wrong case or manifest" in
  let* run_id = name row "run_id" in
  let* runtime = name row "loopback_runtime" in
  let* limit = D.required_int_field row "requested_max_output_tokens" in
  let* budget = number row "budget_ms" in
  let* () = ensure (limit > 0 && budget > 0.) "invalid output limit or time budget" in
  let* trial = D.required_int_field row "trial" in
  let* position = D.required_int_field row "position" in
  let* () = ensure (trial >= 1 && trial <= Array.length comparison_orders) "unexpected trial" in
  let order = comparison_order ~trial in
  let* () = ensure (position >= 1 && position <= List.length order) "unexpected position" in
  let mode = List.nth order (position - 1) in
  let* actual_mode = name row "mode" in
  let* () = ensure (actual_mode = mode_name mode) "unexpected comparison order" in
  let* arm_id = name row "arm_id" in
  let* timing = timing row in
  let* peak = D.required_nullable_int_field row "peak_active" in
  let* planned = D.required_int_field row "planned_requests" in
  let expected = Trial.requests case mode in
  let* () = ensure (planned = List.length expected) "wrong request plan" in
  let start json =
    let* _ = D.object_fields ~context:"worker start"
        ~required:["stage_id";"call_id";"request_id";"worker_start_ms"] json in
    request "worker_start_ms" json in
  let* starts = entries row "worker_starts" start in
  let* () = distinct "worker call" (List.map (fun r -> r.key) starts) in
  let* () = ensure (List.for_all (fun r ->
      let stage, call = r.key in
      List.mem r.key expected && r.ms <= timing.duration_ms
      && r.id = Trial.request_id ~arm_id ~stage ~call) starts)
      "worker does not match the scheduled arm, stage and call" in
  let delivery json =
    let* _ = D.object_fields ~context:"delivery" ~optional:["runtime";"reason"]
        ~required:["stage_id";"call_id";"request_id";"parent_intake_ms";"parent_queue_receipt";
                   "status";"reported_input_tokens";"reported_output_tokens"] json in
    let* d = request "parent_intake_ms" json in
    let* () = ensure (d.ms <= timing.duration_ms && List.exists (fun r ->
        r.id = d.id && r.key = d.key && r.ms <= d.ms) starts)
        "delivery has no matching worker start" in
    let* receipt = name json "parent_queue_receipt" in
    let* status = name json "status" in
    match status with
    | "answered" ->
      let* actual = name json "runtime" in
      let* () = ensure (actual = runtime) "answer came from another runtime" in
      let* () = validate_answer receipts d.id json in
      Ok {request=d; receipt; answered=true}
    | "failed" -> Ok {request=d; receipt; answered=false}
    | _ -> Error "unexpected delivery outcome" in
  let* deliveries = entries row "deliveries" delivery in
  let* () = distinct "delivery" (List.map (fun d -> d.request.id) deliveries) in
  let* () = validate_handoffs expected starts deliveries in
  let last = match deliveries with
    | [] -> None
    | first :: rest ->
      Some (List.fold_left (fun t d -> max t d.request.ms) first.request.ms rest) in
  let* () = ensure (last = timing.last_parent_ms)
      "last parent intake disagrees with the recorded deliveries" in
  let* candidate = D.required_nullable_string_field row "candidate_id" in
  let* content = D.required_nullable_string_field row "candidate_sha256" in
  let* state = name row "status" in
  let all_answered = List.for_all (fun d -> d.answered) deliveries in
  let* outcome = match state, candidate, content with
    | "awaiting-blind-score", Some id, Some hash ->
      let* () = ensure (id = arm_id && String.length hash = 64 && all_answered
                       && List.length deliveries = planned) "incomplete or mismatched candidate" in
      (match List.assoc_opt id reviews with
       | None -> Ok Pending
       | Some review ->
         let* () = ensure (review.digest = hash) "review names a different answer" in
         let* () = ensure (review.at >= timing.released
                          && review.at >= timing.ready +. timing.duration_ms /. 1000.
                          && Float.is_finite (milliseconds timing.ready review.at))
             "invalid review time or review predates the answer" in
         Ok (Reviewed review))
    | "failed", None, None when not all_answered -> Ok Failed
    | "timed-out", None, None -> Ok Timed_out
    | "harness-error", None, None -> Ok Harness_error
    | _ -> Error "inconsistent candidate and outcome" in
  let* () = validate_peak mode outcome starts peak in
  let started = List.map (fun r -> r.id) starts in
  let arrivals = List.map (fun d -> d.receipt) deliveries in
  Ok {trial; position; mode; arm_id; setup=(run_id, runtime, limit, budget);
      timing; peak; started; arrivals; outcome}
;;

let decision_ids arm =
  match arm.outcome with
  | Reviewed review -> [review.decision_id]
  | Pending | Failed | Timed_out | Harness_error -> []
;;

type decision =
  { total_ms : float; after_release_ms : float; excluding_wait_ms : float }

type measured =
  { arm : arm; known : int; complete : bool; attempts : int; decision : decision option }

let batch_wait clock = milliseconds clock.finished clock.released
let run_wall clock = milliseconds clock.ready clock.finished

let measure receipts arm =
  let reviewed = decision_ids arm in
  let ids = arm.started @ reviewed in
  let found = List.filter_map (fun id -> List.assoc_opt id receipts) ids in
  let attempts = List.concat_map (fun (r : receipt) -> r.attempts) found in
  let* known = sum (List.concat_map (fun a -> [a.input; a.output]) attempts) in
  let decision = match arm.outcome with
    | Reviewed review ->
      let clock = arm.timing in
      let after_release_ms = milliseconds clock.released review.at in
      Some {total_ms=milliseconds clock.ready review.at; after_release_ms;
            excluding_wait_ms=run_wall clock +. after_release_ms}
    | Pending | Failed | Timed_out | Harness_error -> None in
  let complete = ids <> [] && List.length found = List.length ids
      && List.for_all (fun (r : receipt) -> r.complete) found
      && arm.outcome <> Pending in
  Ok {arm; known; complete; attempts=List.length attempts; decision}
;;

let status = function
  | Reviewed review -> if review.accepted then "accepted" else "rejected"
  | Pending -> "unscored"
  | Failed -> "failed"
  | Timed_out -> "timed-out"
  | Harness_error -> "harness-error"
;;

let optional f = function None -> `Null | Some x -> f x
let float_json n = `Float n

let details trial mode row =
  let common = ["trial", `Int trial; "mode", `String (mode_name mode)] in
  match row with
  | None -> `Assoc (("status", `String "missing") :: common)
  | Some r ->
    let clock = r.arm.timing in
    let decided field = optional (fun d -> float_json (field d)) r.decision in
    `Assoc (common @ ["arm_id", `String r.arm.arm_id; "position", `Int r.arm.position;
        "status", `String (status r.arm.outcome);
        "started", `Int (List.length r.arm.started); "delivered", `Int (List.length r.arm.arrivals);
        "peak_active", optional (fun n -> `Int n) r.arm.peak;
        "last_parent_intake_ms", optional float_json clock.last_parent_ms;
        "run_elapsed_ms", `Float clock.duration_ms; "run_wall_ms", `Float (run_wall clock);
        "wall_minus_monotonic_ms", `Float (run_wall clock -. clock.duration_ms);
        "batch_wait_ms", `Float (batch_wait clock);
        "release_to_decision_ms", decided (fun d -> d.after_release_ms);
        "decision_excluding_batch_wait_ms", decided (fun d -> d.excluding_wait_ms);
        "reported_attempts", `Int r.attempts; "known_tokens", `Int r.known;
        "total_tokens", (if r.complete then `Int r.known else `Null);
        "decision_ms", decided (fun d -> d.total_ms)])
;;

let evaluate ~case ~observations ~reviews ~usage =
  let case_id, digest = Trial.identity case in
  let* reviews = D.decode_list "reviews" (review case_id) reviews in
  let* () = distinct "candidate review" (List.map fst reviews) in
  let* receipts = D.decode_list "usage" receipt usage in
  let* () = distinct "usage receipt" (List.map fst receipts) in
  let* arms = D.decode_list "observations" (observation case reviews receipts) observations in
  let* () = distinct "arm" (List.map (fun r -> r.arm_id) arms) in
  let* () = distinct "trial position" (List.map (fun r -> r.trial,r.mode) arms) in
  let* () = distinct "parent queue receipt" (List.concat_map (fun r -> r.arrivals) arms) in
  let starts = List.concat_map (fun r -> r.started) arms in
  let decisions = List.concat_map decision_ids arms in
  let ids = starts @ decisions in
  let* () = distinct "worker or review ID" ids in
  let* () = ensure (List.length decisions = List.length reviews) "review has no matching answer" in
  let* () = ensure (List.for_all (fun (id,_) -> List.mem id ids) receipts)
      "usage has no matching worker or review" in
  let providers = List.concat_map (fun (_, (r : receipt)) -> r.attempts) receipts in
  let* () = distinct "provider request" (List.map (fun a -> a.provider_id) providers) in
  let consistent keys message =
    ensure (List.length (List.sort_uniq Stdlib.compare keys) <= 1) message in
  let* () = consistent (List.map (fun r -> r.setup) arms) "mixed runs, runtimes or budgets" in
  let* () = consistent (List.map (fun (_, r) -> r.rubric) reviews) "mixed rubrics" in
  let worker_receipts = List.filter (fun (id,_) -> List.mem id starts) receipts in
  let models = List.concat_map (fun (_, (r : receipt)) ->
    List.map (fun a -> a.model) r.attempts) worker_receipts in
  let* () = consistent models "mixed worker models" in
  let* () = validate_order arms in
  let* rows = D.decode_list "measurements" (measure receipts) arms in
  (* Derive every position, including entirely absent trials, from the actual
     execution schedule. Never infer the denominator from successful answers. *)
  let trials = Array.length comparison_orders in
  let grid = List.init trials (fun i ->
    let trial = i + 1 in
    List.map (fun mode ->
      let row = List.find_opt (fun r -> r.arm.trial = trial && r.arm.mode = mode) rows in
      trial, mode, row) (comparison_order ~trial)) in
  let paired predicate =
    List.length (List.filter (List.for_all (fun (_,_,row) -> Option.exists predicate row)) grid) in
  let scored r = Option.is_some r.decision in
  let complete = paired (fun r -> scored r && r.complete) in
  let summarize mode =
    let selected = List.filter (fun r -> r.arm.mode = mode) rows in
    let count predicate = List.length (List.filter predicate selected) in
    let accepted = count (fun r -> match r.arm.outcome with
      | Reviewed review -> review.accepted
      | Pending | Failed | Timed_out | Harness_error -> false) in
    let unscored = count (fun r -> r.arm.outcome = Pending) in
    let reviewed = count scored in
    let* known = sum (List.map (fun r -> r.known) selected) in
    let decisions = List.filter_map (fun r -> r.decision) selected in
    let total field rows = List.fold_left (fun acc row -> acc +. field row) 0. rows in
    let ms = total (fun d -> d.total_ms) decisions in
    let* () = ensure (Float.is_finite ms) "decision time overflow" in
    let rate total =
      if complete = trials && accepted > 0 then `Float (total /. float accepted) else `Null in
    Ok (`Assoc ["mode", `String (mode_name mode); "planned", `Int trials;
        "missing", `Int (trials - List.length selected); "unscored", `Int unscored;
        "failed", `Int (List.length selected - unscored - reviewed);
        "accepted", `Int accepted; "rejected", `Int (reviewed - accepted);
        "usage_incomplete", `Int (count (fun r -> not r.complete)); "known_tokens", `Int known;
        "ms_per_accepted", rate ms; "tokens_per_accepted", rate (float known);
        "run_wall_ms_per_accepted", rate (total (fun r -> run_wall r.arm.timing) selected);
        "batch_wait_ms_per_accepted", rate (total (fun r -> batch_wait r.arm.timing) selected);
        "release_to_decision_ms_per_accepted", rate (total (fun d -> d.after_release_ms) decisions);
        "ms_excluding_batch_wait_per_accepted", rate (total (fun d -> d.excluding_wait_ms) decisions)]) in
  let* modes = D.decode_list "modes" summarize (comparison_order ~trial:1) in
  let ordered = List.concat_map (List.map (fun (i,m,row) -> details i m row)) grid in
  Ok (`Assoc ["case_id", `String case_id; "manifest_json_sha256", `String digest;
      "run_id", (match arms with [] -> `Null | arm :: _ ->
        let run,_,_,_ = arm.setup in `String run);
      "planned_triples", `Int trials; "reviewed_triples", `Int (paired scored);
      "complete_triples", `Int complete; "modes", `List modes; "arms", `List ordered])
;;
