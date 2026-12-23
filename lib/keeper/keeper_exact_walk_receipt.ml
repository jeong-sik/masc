module Exact = Agent_core.Exact_output
module Responses = Agent_core.Llm_provider.Backend_openai_responses
module Responses_status = Agent_core.Llm_provider.Responses_stop_reason
module Failure = Keeper_exact_walk_failure
open Result.Syntax

type binding = { candidate_id:string; catalog_generation:string; catalog_evidence:string; target:string }
[@@deriving yojson]
type visit = { ordinal:int; candidate_id:string } [@@deriving yojson]
type generation_phase = Fresh | Before_wire | Wire_started | Response_received | Terminal
[@@deriving yojson]
type attempt = { visit:visit; call_id:string; phase:generation_phase; dispatch_count:int;
  generation_sent:bool; plan:string; body:string }
[@@deriving yojson]
type failed =
  | Rejected of { visit:visit; disposition:Failure.local_rejection; detail:string }
  | Execution_failed of { visit:visit; cause:Failure.api_observation; raw_sha:string option }
[@@deriving yojson]
type advance = { failed:failed; next:visit } [@@deriving yojson]
type semantic = { visit:visit; raw_sha:string; detail:string } [@@deriving yojson]
type local_stop = Already_started | Attempt_start | Measurement_start | Before_measurement
  | Measurement_terminal | Before_dispatch | Before_advance of failed
[@@deriving yojson]
type terminal = Accepted of visit | Execution_exhausted of failed
  | Candidates_exhausted of failed | Execution_stopped of failed | Semantic_exhausted | Locally_stopped of local_stop
[@@deriving yojson]
type http_walk = { flow_id:string; declared:binding list; visited:int;
  admissions:visit list; attempts:attempt list; measurements:string list;
  advances:advance list; semantic:semantic list; terminal:terminal; generation_sent:bool }
[@@deriving yojson]
type response_family = Responses_codec | Other_codec [@@deriving yojson]
type observed_status = Queued | In_progress | Completed | Failed | Incomplete | Cancelled
  | Other_digest of string [@@deriving yojson]
type lifecycle = Observed_status of observed_status | Ambiguous_envelope | Unreadable_json
[@@deriving yojson]
type response_observation = { visit:visit; call_id:string; family:response_family;
  http_status:int option; body_sha256:string option; lifecycle:lifecycle option }
[@@deriving yojson]
type response_observations = response_observation list [@@deriving yojson]
type http = { http_walk:http_walk; response_observations:response_observations }
type slot_kind = Http | Cli [@@deriving yojson]
type declared_slot = { id:string; kind:slot_kind } [@@deriving yojson]
(* One slot the walk passed or ended on. A [Held] or [Seats_full] slot was
   not called. A flow step keeps the slot's one-candidate flow. A
   [Stopped_before_visit] slot is where the walk stopped because the lane
   failed to record its visit or the move to it: nothing was sent to it. *)
type step =
  | Held of { slot_id:string; until:float }
  | Seats_full of string
  | Http_unfit of { slot_id:string; detail:string }
  | Http_unstartable of { slot_id:string; detail:string }
  | Http_flow of { slot_id:string; flow:http_walk; observations:response_observations }
  | Cli_failed of Failure.cli_observation
  | Cli_rerouted of Failure.cli_observation
  | Cli_unfit of string
  | Cli_seats_unpublished of { runtime_id:string; provider_id:string }
  | Cli_answered of string
  | Stopped_before_visit of string
[@@deriving yojson]
type ending = Answered of string | Exhausted | Stopped of string | Not_walked of string
[@@deriving yojson]
type t = { version:int; declared:declared_slot list; excluded:string list; steps:step list; ending:ending }
[@@deriving yojson]

let visit (v : Exact.flow_candidate_visit) =
  {ordinal=Exact.flow_visit_ordinal_to_int v.ordinal;candidate_id=v.identity.candidate_id}
let binding (identity : Exact.flow_candidate_identity) =
  {candidate_id=identity.candidate_id;
   catalog_generation=Exact.catalog_generation_fingerprint identity.catalog_generation;
   catalog_evidence=Exact.catalog_evidence_sha256 identity.catalog_evidence;
   target=Exact.target_identity_fingerprint identity.target_identity}
let phase = function
  | Exact.Not_started -> Fresh | Before_dispatch -> Before_wire
  | Dispatch_started -> Wire_started | Response_received -> Response_received | Terminal -> Terminal
let rejected receipt = Rejected {visit=visit (Exact.candidate_rejection_visit receipt);
  disposition=Failure.local_rejection (Exact.candidate_rejection_disposition receipt);
  detail=Exact.candidate_rejection_reason receipt}
let execution (candidate : Exact.flow_attempt_receipt) (error : Exact.execution_error) =
  Execution_failed {visit=visit candidate.visit;cause=Failure.api_observation error.cause;
    raw_sha=Option.map (fun (raw : Exact.raw_response) -> raw.body_sha256) error.raw_response}
let failed_snapshot = function
  | Exact.Flow_advance_candidate_rejected receipt -> rejected receipt
  | Flow_advance_execution_failed {candidate;cause;raw_response_sha256} ->
    Execution_failed {visit=visit candidate.visit;cause=Failure.api_observation cause;raw_sha=raw_response_sha256}
let failed_candidate = function
  | Exact.Flow_candidate_rejected receipt -> rejected receipt
  | Flow_candidate_execution_failed {candidate;cause} -> execution candidate cause
let semantic ~rejection_to_string (receipt : 'a Exact.semantic_rejection_receipt) =
  {visit=visit (Exact.flow_success_candidate receipt.transport_success).visit;
   raw_sha=(Exact.flow_success_output receipt.transport_success).raw_response.body_sha256;
   detail=rejection_to_string receipt.rejection}
let response_family = function
  | Exact.Openai_responses_codec -> Responses_codec | Other_http_codec -> Other_codec
let lifecycle = function
  | Responses.Ambiguous_envelope -> Ambiguous_envelope
  | Responses.Unreadable_json -> Unreadable_json
  | Responses.Observed_status status ->
    Observed_status (match status with
      | Responses_status.Queued -> Queued | In_progress -> In_progress | Completed -> Completed
      | Failed -> Failed | Incomplete -> Incomplete | Cancelled -> Cancelled
      | Other value -> Other_digest Agent_core_sha256.(to_hex (digest_string value)))
let capture evidence ~semantic ~terminal =
  let walk={flow_id=Exact.flow_id_to_string evidence.Exact.flow_id;
   declared=List.map binding evidence.declared_candidate_snapshot;
   visited=Exact.candidate_visit_count_to_int evidence.candidate_visit_count;
   admissions=List.map (function
     | Exact.Candidate_admitted admitted -> visit admitted.visit
     | Candidate_rejected receipt -> visit (Exact.candidate_rejection_visit receipt)) evidence.admissions;
   attempts=List.map (fun (a : Exact.flow_attempt_snapshot) ->
     {visit=visit a.visit;call_id=Exact.call_id_to_string (Exact.generation_receipt_snapshot_call_id a.receipt);
      phase=phase (Exact.generation_receipt_snapshot_phase a.receipt);
      dispatch_count=Exact.generation_receipt_snapshot_dispatch_count a.receipt;
      generation_sent=Exact.generation_receipt_snapshot_generation_dispatched a.receipt;
      plan=Exact.generation_receipt_snapshot_plan_fingerprint a.receipt;
      body=Exact.generation_receipt_snapshot_request_body_sha256 a.receipt}) evidence.attempts;
   measurements=List.map Exact.measurement_receipt_snapshot_to_string evidence.measurements;
   advances=List.map (fun (a : Exact.flow_advance_receipt) -> {failed=failed_snapshot a.failed;next=visit a.next}) evidence.advances;
   semantic;terminal;generation_sent=(Exact.flow_evidence_generation_dispatch evidence=Exact.Generation_dispatch_started)} in
  let observations=List.map (fun (a : Exact.flow_attempt_snapshot) ->
    {visit=visit a.visit;call_id=Exact.call_id_to_string (Exact.generation_receipt_snapshot_call_id a.receipt);
     family=response_family (Exact.generation_receipt_snapshot_response_family a.receipt);
     http_status=Exact.generation_receipt_snapshot_http_status a.receipt;
     body_sha256=Exact.generation_receipt_snapshot_response_body_sha256 a.receipt;
     lifecycle=Option.map lifecycle (Exact.generation_receipt_snapshot_responses_lifecycle a.receipt)}) evidence.attempts in
  {http_walk=walk;response_observations=observations}
let http_success (success : ('a,'b) Exact.validated_flow_success) ~rejection_to_string =
  capture (Exact.flow_success_evidence success.transport_success)
    ~semantic:(List.map (semantic ~rejection_to_string) success.prior_rejections)
    ~terminal:(Accepted (visit (Exact.flow_success_candidate success.transport_success).visit))
let http_failure ~callback_error_to_string ~rejection_to_string = function
  | Exact.Flow_semantic_candidates_exhausted {rejections;evidence} ->
    capture evidence ~semantic:(List.map (semantic ~rejection_to_string) (rejections.first::rejections.rest))
      ~terminal:Semantic_exhausted
  | Exact.Flow_execution_terminal {cause;prior_rejections} ->
    let evidence,terminal = match cause with
      | Exact.Flow_exact_execution_failed {candidate;cause=error;evidence} ->
        evidence,(match Exact.flow_execution_terminal_kind cause with
          | Exact.Advanceable_candidates_exhausted -> Execution_exhausted (execution candidate error)
          | Non_advanceable_terminal -> Execution_stopped (execution candidate error))
      | Flow_candidates_exhausted {rejection;evidence} -> evidence,Candidates_exhausted (rejected rejection)
      | Flow_attempt_already_started evidence -> evidence,Locally_stopped Already_started
      | Flow_attempt_start_failed {evidence;_} -> evidence,Locally_stopped Attempt_start
      | Flow_measurement_start_failed {evidence;_} -> evidence,Locally_stopped Measurement_start
      | Flow_before_measurement_dispatch_callback_failed {evidence;cause;_} ->
        ignore (callback_error_to_string cause); evidence,Locally_stopped Before_measurement
      | Flow_measurement_terminal_callback_failed {evidence;cause;_} ->
        ignore (callback_error_to_string cause); evidence,Locally_stopped Measurement_terminal
      | Flow_before_dispatch_callback_failed {evidence;cause;_} ->
        ignore (callback_error_to_string cause); evidence,Locally_stopped Before_dispatch
      | Flow_before_advance_callback_failed {evidence;cause;failed;_} ->
        ignore (callback_error_to_string cause); evidence,Locally_stopped (Before_advance (failed_candidate failed)) in
    capture evidence ~semantic:(List.map (semantic ~rejection_to_string) prior_rejections) ~terminal

let failed_visit = function Rejected {visit;_} | Execution_failed {visit;_} -> visit
let failure = function
  | Rejected {disposition;_} -> Failure.of_local_rejection disposition
  | Execution_failed {cause;_} -> Failure.of_api_observation cause
let terminal_failure = function
  | Execution_exhausted failed | Candidates_exhausted failed | Execution_stopped failed -> Some failed
  | Accepted _ | Semantic_exhausted | Locally_stopped _ -> None
(* What one flow's failed visits and rejected answers say about the input. *)
let flow_failure_evidence (h : http_walk) =
  let prior = List.fold_left (fun acc (advance : advance) -> Failure.combine acc (failure advance.failed))
    Failure.empty h.advances in
  let prior = Option.fold ~none:prior ~some:(fun last -> Failure.combine prior (failure last))
    (terminal_failure h.terminal) in
  if h.semantic=[] then prior else Failure.with_invalid_output prior
let step_failure_evidence = function
  | Held _ -> Failure.held
  | Seats_full _ -> Failure.of_local_rejection Failure.Seats_full
  | Http_flow {flow;_} -> flow_failure_evidence flow
  | Cli_failed observation | Cli_rerouted observation -> Failure.of_cli_observation observation
  | Http_unfit _ | Http_unstartable _ | Cli_unfit _ | Cli_seats_unpublished _ | Cli_answered _
  | Stopped_before_visit _ -> Failure.empty

let flow_step slot_id (http : http) =
  Http_flow {slot_id;flow=http.http_walk;observations=http.response_observations}
let failed_step ~callback_error_to_string ~rejection_to_string = function
  | Exact_lane_slots.Http_failed {slot_id;error} ->
    flow_step slot_id (http_failure ~callback_error_to_string ~rejection_to_string error)
  | Exact_lane_slots.Http_unfit {slot_id;reason} -> Http_unfit {slot_id;detail=reason}
  | Exact_lane_slots.Cli_failed {runtime_id=_;failure} -> Cli_failed (Failure.cli_observation failure)
  | Exact_lane_slots.Cli_rejected {runtime_id;rejection=_} ->
    Cli_failed (Failure.cli_invalid_domain_answer ~runtime_id)
  | Exact_lane_slots.Cli_unfit {runtime_id} -> Cli_unfit runtime_id
  | Exact_lane_slots.Cli_seats_unpublished {runtime_id;provider_id} ->
    Cli_seats_unpublished {runtime_id;provider_id}
let ruled_out_step ~callback_error_to_string ~rejection_to_string = function
  | Exact_lane_walk.Held {slot;until} -> Held {slot_id=Exact_lane_slots.id slot;until}
  | Exact_lane_walk.Failed {slot=_;failure} -> failed_step ~callback_error_to_string ~rejection_to_string failure
let passed_step ~callback_error_to_string ~rejection_to_string = function
  | Exact_lane_walk.Ruled_out slot -> ruled_out_step ~callback_error_to_string ~rejection_to_string slot
  | Exact_lane_walk.Seats_full slot -> Seats_full (Exact_lane_slots.id slot)

type http_slot = { slot_id:string; target_fingerprint:string }
type http_slot_answer = Input_size_refused | Other_answer
let flow_slot_answers (h : http_walk) =
  let bound (visit : visit) = List.find_map (fun (b : binding) ->
    if String.equal b.candidate_id visit.candidate_id
    then Some {slot_id=b.candidate_id;target_fingerprint=b.target} else None) h.declared in
  let answered visit = Option.map (fun slot -> slot,Other_answer) (bound visit) in
  let failed = function
    | Rejected _ -> None
    | Execution_failed {visit;cause;_} ->
      (match (Failure.of_api_observation cause).Failure.provider_input_refusals with
       | _::_ -> Option.map (fun slot -> slot,Input_size_refused) (bound visit)
       | [] -> if Failure.api_generation_dispatched cause then answered visit else None) in
  let terminal = match h.terminal with
    | Accepted visit -> Option.to_list (answered visit)
    | Execution_exhausted f | Candidates_exhausted f | Execution_stopped f
    | Locally_stopped (Before_advance f) -> Option.to_list (failed f)
    | Semantic_exhausted
    | Locally_stopped (Already_started | Attempt_start | Measurement_start | Before_measurement
                      | Measurement_terminal | Before_dispatch) -> [] in
  List.filter_map (fun (a : advance) -> failed a.failed) h.advances
  @ List.filter_map (fun (s : semantic) -> answered s.visit) h.semantic
  @ terminal
let http_slot_answers receipt = List.concat_map (function
  | Http_flow {flow;_} -> flow_slot_answers flow
  | Held _ | Seats_full _ | Http_unfit _ | Http_unstartable _ | Cli_failed _ | Cli_rerouted _ | Cli_unfit _
  | Cli_seats_unpublished _ | Cli_answered _ | Stopped_before_visit _ -> []) receipt.steps
let response_observations receipt = List.concat_map (function
  | Http_flow {observations;_} -> observations
  | Held _ | Seats_full _ | Http_unfit _ | Http_unstartable _ | Cli_failed _ | Cli_rerouted _ | Cli_unfit _
  | Cli_seats_unpublished _ | Cli_answered _ | Stopped_before_visit _ -> []) receipt.steps
let answered_slot receipt = match receipt.ending with
  | Answered slot -> Some slot
  | Exhausted | Stopped _ | Not_walked _ -> None
let rerouted receipt =
  List.exists (function
    | Cli_rerouted _ -> true
    | Held _ | Seats_full _ | Http_unfit _ | Http_unstartable _ | Http_flow _
    | Cli_failed _ | Cli_unfit _ | Cli_seats_unpublished _ | Cli_answered _
    | Stopped_before_visit _ -> false) receipt.steps
let failure_evidence receipt =
  List.fold_left (fun evidence step -> Failure.combine evidence (step_failure_evidence step))
    Failure.empty receipt.steps
(* A slot's flow has that slot as its one candidate, so its terminal is the
   slot's only ending. *)
let step_input_answer = function
  | Http_flow {flow;_} -> (match terminal_failure flow.terminal with
      | Some (Rejected {disposition;_}) -> Failure.local_input_answer disposition
      | Some (Execution_failed {cause;_}) -> Failure.api_input_answer cause
      | None -> Failure.Not_refused)
  | Cli_failed observation | Cli_rerouted observation -> Failure.cli_input_answer observation
  | Held _ | Seats_full _ | Http_unfit _ | Http_unstartable _ | Cli_unfit _
  | Cli_seats_unpublished _ | Cli_answered _ | Stopped_before_visit _ -> Failure.Not_refused
let input_answers receipt = List.map step_input_answer receipt.steps

let unique values = List.length values=List.length (List.sort_uniq String.compare values)
let valid_names values = unique values && List.for_all (fun value -> String.trim value<>"") values
let check condition detail = if condition then Ok () else Error detail
let receipt_version = 3
(* One slot's flow: it declared that slot alone. *)
let validate_flow ~slot_id (h : http_walk) =
  let ids=List.map (fun (b : binding) -> b.candidate_id) h.declared in
  let* ()=check (String.trim h.flow_id<>"" && ids=[slot_id]) "HTTP flow differs from its slot" in
  let valid_visit (v : visit) = v.ordinal>0 && v.ordinal<=h.visited && v.ordinal<=List.length ids
    && List.nth_opt ids (v.ordinal-1)=Some v.candidate_id in
  let* ()=check (h.visited>=0 && h.visited<=List.length ids && List.length h.admissions=h.visited
    && List.for_all Fun.id (List.mapi (fun i (v : visit) -> v.ordinal=i+1 && valid_visit v) h.admissions))
    "incomplete or reordered HTTP visits" in
  let* ()=check (List.for_all (fun (b : binding) -> String_util.is_lowercase_sha256_hex b.catalog_generation
    && String_util.is_lowercase_sha256_hex b.catalog_evidence && String_util.is_lowercase_sha256_hex b.target) h.declared) "invalid candidate fingerprints" in
  let valid_generation (a : attempt) = match a.phase with
    | Fresh | Before_wire -> a.dispatch_count=0 && not a.generation_sent
    | Wire_started | Response_received | Terminal -> a.dispatch_count=1 && a.generation_sent in
  let attempt_ids=List.map (fun (a : attempt) -> a.visit.candidate_id) h.attempts in
  let* ()=check (unique attempt_ids && List.for_all (fun (a : attempt) -> valid_visit a.visit
      && String.trim a.call_id<>"" && valid_generation a
      && String_util.is_lowercase_sha256_hex a.plan && String_util.is_lowercase_sha256_hex a.body) h.attempts) "invalid generation attempts" in
  let valid_failed failed = valid_visit (failed_visit failed) && match failed with
    | Rejected _ -> not (List.mem (failed_visit failed).candidate_id attempt_ids)
    | Execution_failed {raw_sha;_} -> List.mem (failed_visit failed).candidate_id attempt_ids
      && Option.fold ~none:true ~some:String_util.is_lowercase_sha256_hex raw_sha
      && (match List.find_opt (fun (a : attempt) -> a.visit=(failed_visit failed)) h.attempts,failed with
        | Some attempt,Execution_failed {cause;_} -> attempt.generation_sent=Failure.api_generation_dispatched cause
        | (Some _|None),Rejected _ | None,Execution_failed _ -> false) in
  let* ()=check (List.for_all (fun (a : advance) -> valid_failed a.failed && valid_visit a.next
      && (failed_visit a.failed).ordinal+1=a.next.ordinal) h.advances)
    "invalid or unbound advance" in
  let visit_was_sent visit = List.exists (fun (a : attempt) -> a.visit=visit && a.generation_sent) h.attempts in
  let* ()=check (List.for_all (fun (s : semantic) -> valid_visit s.visit
      && visit_was_sent s.visit && String_util.is_lowercase_sha256_hex s.raw_sha) h.semantic
      && unique (List.map (fun (s : semantic) -> s.visit.candidate_id) h.semantic)) "invalid semantic visits" in
  let terminal_valid = match h.terminal with
    | Accepted v -> valid_visit v && v.ordinal=h.visited && visit_was_sent v
    | Execution_exhausted failed | Candidates_exhausted failed ->
      valid_failed failed && (failed_visit failed).ordinal=h.visited && h.visited=List.length h.declared
    | Execution_stopped failed -> valid_failed failed
    | Semantic_exhausted -> h.visited=List.length h.declared
      && List.exists (fun (s : semantic) -> s.visit.ordinal=h.visited) h.semantic
    | Locally_stopped stop -> (match stop with
        | Before_advance failed -> valid_failed failed
        | Already_started | Attempt_start | Measurement_start | Before_measurement
        | Measurement_terminal | Before_dispatch -> true) in
  let* ()=check terminal_valid "invalid HTTP terminal" in
  let ordered_unique visits =
    List.map (fun (v : visit) -> v.ordinal) visits
    = List.sort_uniq Int.compare (List.map (fun (v : visit) -> v.ordinal) visits) in
  let* ()=check (ordered_unique (List.map (fun (a : advance) -> failed_visit a.failed) h.advances)
    && ordered_unique (List.map (fun (s : semantic) -> s.visit) h.semantic)
    && ordered_unique (List.map (fun (a : attempt) -> a.visit) h.attempts)) "reordered or duplicate flow evidence" in
  let terminal_visits,complete = match h.terminal with
    | Accepted v -> [v],true
    | Execution_exhausted failed | Candidates_exhausted failed -> [failed_visit failed],true
    | Semantic_exhausted -> [],true
    | Locally_stopped _ | Execution_stopped _ -> [],false in
  let outcome_visits=List.map (fun (a : advance) -> failed_visit a.failed) h.advances
    @ List.map (fun (s : semantic) -> s.visit) h.semantic @ terminal_visits in
  let* ()=check (not complete || List.sort Int.compare (List.map (fun (v : visit) -> v.ordinal) outcome_visits)
    = List.init h.visited (fun i -> i+1)) "missing or duplicated candidate outcomes" in
  let executed_visits=List.filter_map (fun (a : advance) -> match a.failed with
      | Execution_failed {visit;_} -> Some visit | Rejected _ -> None) h.advances
    @ List.map (fun (s : semantic) -> s.visit) h.semantic
    @ (match h.terminal with Accepted v | Execution_exhausted (Execution_failed {visit=v;_}) -> [v]
       | Execution_exhausted (Rejected _) | Candidates_exhausted _ | Semantic_exhausted
       | Execution_stopped _ | Locally_stopped _ -> []) in
  let* ()=check (not complete || List.sort Int.compare (List.map (fun (v : visit) -> v.ordinal) executed_visits)
    = List.map (fun (a : attempt) -> a.visit.ordinal) h.attempts) "generation attempts differ from executed outcomes" in
  let sent = List.exists (fun (s : semantic) -> valid_visit s.visit) h.semantic
    || (match h.terminal with Accepted _ -> true | Execution_exhausted _
        | Candidates_exhausted _ | Execution_stopped _ | Semantic_exhausted | Locally_stopped _ -> false)
    || List.exists (function Execution_failed {cause;_} -> Failure.dispatched_valid_output_failure cause
        | Rejected _ -> false) (List.map (fun (a : advance) -> a.failed) h.advances
          @ Option.to_list (terminal_failure h.terminal)) in
  let* ()=check ((not sent || h.generation_sent)
    && h.generation_sent=List.exists (fun (a : attempt) -> a.generation_sent) h.attempts)
    "generation fact contradicts original attempts" in
  List.fold_left (fun result raw -> let* ()=result in
    let* measurement=Exact.measurement_receipt_snapshot_of_string raw
      |> Result.map_error Exact.measurement_receipt_snapshot_decode_error_to_string in
    let v={ordinal=Exact.flow_visit_ordinal_to_int measurement.visit_ordinal;candidate_id=measurement.candidate_id} in
    let binding=List.nth_opt h.declared (v.ordinal-1) in
    check (valid_visit v && String.equal h.flow_id (Exact.flow_id_to_string measurement.flow_id)
      && (match binding with None -> false | Some binding ->
        measurement.catalog_generation_fingerprint=binding.catalog_generation
        && measurement.catalog_evidence_sha256=binding.catalog_evidence))
      "measurement belongs to another flow visit or catalog") (Ok ()) h.measurements

let validate_observations (h : http_walk) observations =
  let* ()=check (List.length h.attempts=List.length observations)
    "response observations differ from the original attempts" in
  let* ()=check (unique (List.map (fun (observation : response_observation) -> observation.call_id) observations))
    "response observations repeat an attempt identity" in
  let failures=List.map (fun (advance : advance) -> advance.failed) h.advances
    @ (match h.terminal with
      | Execution_exhausted f | Candidates_exhausted f | Execution_stopped f
      | Locally_stopped (Before_advance f) -> [f]
      | Accepted _ | Semantic_exhausted
      | Locally_stopped (Already_started | Attempt_start | Measurement_start | Before_measurement
                        | Measurement_terminal | Before_dispatch) -> []) in
  let original_raw = List.filter_map (function
    | Execution_failed {visit;raw_sha=Some raw;_} -> Some (visit,raw)
    | Execution_failed {raw_sha=None;_} | Rejected _ -> None) failures
    @ List.map (fun (semantic : semantic) -> semantic.visit,semantic.raw_sha) h.semantic in
  List.fold_left (fun state ((attempt : attempt),(observation : response_observation)) ->
    let* ()=state in
    let* ()=check (attempt.visit=observation.visit && String.equal attempt.call_id observation.call_id)
      "response observation belongs to another attempt" in
    let has_headers=match attempt.phase with Response_received | Terminal -> true
      | Fresh | Before_wire | Wire_started -> false in
    let* ()=check (has_headers || observation.http_status=None)
      "response status before response observation" in
    let* ()=check (attempt.phase<>Terminal || observation.http_status<>None)
      "terminal response has no observed status" in
    let* ()=check (Option.fold ~none:true ~some:String_util.is_lowercase_sha256_hex observation.body_sha256
      && (observation.body_sha256=None || observation.http_status<>None))
      "invalid response body digest or missing response status" in
    let* ()=check (match observation.lifecycle,observation.family,observation.http_status,observation.body_sha256 with
      | None,_,_,_ -> true
      | Some lifecycle,Responses_codec,Some status,Some _ when status>=200 && status<300 ->
        (match lifecycle with Observed_status (Other_digest digest) -> String_util.is_lowercase_sha256_hex digest
         | Observed_status (Queued | In_progress | Completed | Failed | Incomplete | Cancelled)
         | Ambiguous_envelope | Unreadable_json -> true)
      | Some _,(Responses_codec | Other_codec),_,_ -> false)
      "invalid Responses lifecycle observation" in
    let body_deadline=List.exists (function
      | Execution_failed {visit;cause;_} -> visit=observation.visit && Failure.api_observation_is_body_deadline cause
      | Rejected _ -> false) failures in
    let* ()=check (not body_deadline || (attempt.phase=Response_received && Option.fold ~none:false
      ~some:(fun status -> status>=200 && status<300) observation.http_status
      && observation.body_sha256=None && observation.lifecycle=None))
      "body deadline differs from its response observation" in
    let successful = List.exists (fun (semantic : semantic) -> semantic.visit=observation.visit) h.semantic
      || (match h.terminal with Accepted visit -> visit=observation.visit
          | Execution_exhausted _ | Candidates_exhausted _ | Execution_stopped _
          | Semantic_exhausted | Locally_stopped _ -> false) in
    let successful_lifecycle=match observation.family,observation.lifecycle with
      | Other_codec,None -> true
      | Responses_codec,Some (Observed_status Completed | Ambiguous_envelope) -> true
      | Other_codec,Some _ | Responses_codec,(None | Some (Unreadable_json
          | Observed_status (Queued | In_progress | Failed | Incomplete | Cancelled | Other_digest _))) -> false in
    let* ()=check (not successful || (attempt.phase=Terminal
      && Option.fold ~none:false ~some:(fun status -> status>=200 && status<300) observation.http_status
      && observation.body_sha256<>None
      && successful_lifecycle))
      "successful visit lacks its complete response observation" in
    check (List.for_all (fun (visit,original) -> visit<>observation.visit
      || observation.body_sha256=Some original) original_raw)
      "response digest differs from the original outcome") (Ok ()) (List.combine h.attempts observations)

let step_slot = function
  | Held {slot_id;_} | Seats_full slot_id | Http_unfit {slot_id;_} | Http_unstartable {slot_id;_}
  | Http_flow {slot_id;_} | Cli_unfit slot_id | Cli_answered slot_id
  | Stopped_before_visit slot_id -> slot_id
  | Cli_seats_unpublished {runtime_id;_} -> runtime_id
  | Cli_failed observation | Cli_rerouted observation -> Failure.cli_observation_slot observation
(* Whether the walk asked this slot: an HTTP flow that sent a generation
   request, or an official client it started. A slot passed as held, full or
   unfit, or failed before its client started, was asked nothing. *)
let step_dispatched = function
  | Http_flow {flow;_} -> flow.generation_sent
  | Cli_failed observation | Cli_rerouted observation -> Failure.cli_was_dispatched observation
  | Cli_answered _ -> true
  | Held _ | Seats_full _ | Http_unfit _ | Http_unstartable _ | Cli_unfit _
  | Cli_seats_unpublished _ | Stopped_before_visit _ -> false
let generation_dispatch receipt =
  if List.exists step_dispatched receipt.steps
  then Exact.Generation_dispatch_started else Exact.No_generation_dispatch
let last_dispatched_slot receipt =
  List.fold_left (fun last step -> if step_dispatched step then Some (step_slot step) else last)
    None receipt.steps
(* The kind of slot a step can belong to; a slot of either kind can be passed
   or stopped at without a call. *)
let step_kind = function
  | Held _ | Seats_full _ | Stopped_before_visit _ -> None
  | Http_unfit _ | Http_unstartable _ | Http_flow _ -> Some Http
  | Cli_failed _ | Cli_rerouted _ | Cli_unfit _ | Cli_seats_unpublished _ | Cli_answered _ -> Some Cli
type role = Passed | Answer | Stop
let step_role = function
  | Held _ | Seats_full _ | Http_unfit _ | Cli_failed _ | Cli_unfit _ | Cli_seats_unpublished _ -> Passed
  | Http_unstartable _ | Stopped_before_visit _ | Cli_rerouted _ -> Stop
  | Cli_answered _ -> Answer
  | Http_flow {flow;_} -> (match flow.terminal with
      | Accepted _ -> Answer
      | Execution_exhausted _ | Candidates_exhausted _ | Semantic_exhausted -> Passed
      | Execution_stopped _ | Locally_stopped _ -> Stop)
let validate_step = function
  | Http_flow {slot_id;flow;observations} ->
    let* ()=validate_flow ~slot_id flow in
    validate_observations flow observations
  | Held {slot_id=_;until} -> check (Float.is_finite until) "held slot without a finite time"
  | Http_unfit {detail;_} | Http_unstartable {detail;_} -> check (String.trim detail<>"") "HTTP step without detail"
  | Cli_seats_unpublished {provider_id;_} -> check (String.trim provider_id<>"") "CLI step without provider"
  | Cli_rerouted observation ->
    check (Failure.cli_was_dispatched observation) "a reroute requires a dispatched CLI turn"
  | Seats_full _ | Cli_failed _ | Cli_unfit _ | Cli_answered _ | Stopped_before_visit _ -> Ok ()
let validate receipt =
  let ids=List.map (fun slot -> slot.id) receipt.declared in
  let* ()=check (receipt.version=receipt_version && valid_names ids && valid_names receipt.excluded)
    "invalid walk version or declarations" in
  let* ()=check (List.for_all (fun id -> List.mem {id;kind=Http} receipt.declared) receipt.excluded)
    "excluded slot is not a declared HTTP slot" in
  let walked=List.filter (fun slot -> not (List.mem slot.id receipt.excluded)) receipt.declared in
  let step_ids=List.map step_slot receipt.steps in
  let* ()=check (unique step_ids && List.for_all (fun step ->
      List.exists (fun slot -> String.equal slot.id (step_slot step)
        && Option.fold ~none:true ~some:(fun kind -> kind=slot.kind) (step_kind step)) walked) receipt.steps)
    "steps differ from the walked slots" in
  let* ()=List.fold_left (fun result step -> let* ()=result in validate_step step) (Ok ()) receipt.steps in
  let ending_steps=List.filter (fun step -> step_role step<>Passed) receipt.steps in
  let last=match List.rev receipt.steps with last::_ -> Some last | [] -> None in
  let ends_on role slot = match last with
    | Some last -> ending_steps=[last] && step_role last=role && String.equal (step_slot last) slot
    | None -> false in
  check (match receipt.ending with
    | Answered slot -> ends_on Answer slot
    | Stopped slot -> ends_on Stop slot
    | Exhausted -> ending_steps=[]
      && List.sort String.compare step_ids=List.sort String.compare (List.map (fun slot -> slot.id) walked)
    | Not_walked detail -> receipt.steps=[] && String.trim detail<>"")
    "walk ending differs from its steps"

let declared_slot slot = {id=Exact_lane_slots.id slot;kind=match Exact_lane_slots.kind slot with
  | Exact_lane_walk.Http -> Http | Exact_lane_walk.Cli -> Cli}
let of_walk ~callback_error_to_string ~rejection_to_string ~declared ~excluded result =
  let passed=List.map (passed_step ~callback_error_to_string ~rejection_to_string) in
  let steps,ending=match result with
    | Exact_lane_walk.Answered {slot;value;passed=before} ->
      let answer=match value with
        | Exact_lane_slots.Http_answered {slot_id;success} ->
          flow_step slot_id (http_success success ~rejection_to_string)
        | Exact_lane_slots.Cli_answered {runtime_id;accepted=_} -> Cli_answered runtime_id in
      passed before@[answer],Answered (Exact_lane_slots.id slot)
    | Exact_lane_walk.Exhausted {passed=before;standing=_} ->
      List.map (ruled_out_step ~callback_error_to_string ~rejection_to_string) before,Exhausted
    | Exact_lane_walk.Stopped {slot;stop;passed=before} ->
      let stopped=match stop with
        | Exact_lane_slots.Cli_rerouted {runtime_id=_;failure} ->
          [Cli_rerouted (Failure.cli_observation failure)]
        | Exact_lane_slots.Http_unstartable {slot_id;reason} -> [Http_unstartable {slot_id;detail=reason}]
        | Exact_lane_slots.Http_stopped {slot_id;error} ->
          [flow_step slot_id (http_failure ~callback_error_to_string ~rejection_to_string error)]
        (* A record that failed before the visit or the move sent nothing to
           the slot, and neither did a wait that ended. The slot still ends
           the steps, so no later step can be read as visited after the
           stop. *)
        | Exact_lane_slots.Record_failed _ | Exact_lane_slots.Wait_ended _ ->
          [Stopped_before_visit (Exact_lane_slots.id slot)] in
      passed before@stopped,Stopped (Exact_lane_slots.id slot) in
  let receipt={version=receipt_version;declared=List.map declared_slot declared;excluded;steps;ending} in
  let* ()=validate receipt in
  Ok receipt
let not_walked ~declared ~excluded ~detail =
  {version=receipt_version;declared=List.map declared_slot declared;excluded;steps=[];ending=Not_walked detail}
let to_json=to_yojson
let of_json json =
  let* ()=match json with
    | `Assoc fields -> (match List.assoc_opt "version" fields with
      | Some (`Int version) when version=receipt_version -> Ok ()
      | Some _ | None -> Error (Printf.sprintf "an original walk receipt must be version %d" receipt_version))
    | _ -> Error "original walk evidence must be an object" in
  let* value=of_yojson json in
  let* original=Lane_addon_action.canonical json in
  let* encoded=Lane_addon_action.canonical (to_json value) in
  let* ()=check (original=encoded) "unknown or noncanonical original walk evidence" in
  let* ()=validate value in
  Ok value
