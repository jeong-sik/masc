(** Durable owner of one verifier review original. *)

module V = Verifier_review_original
module Owner = Lane_addon_tool_request_owner

open Result.Syntax

type store = Lane_addon_store.t

let scope = "verifier-reviews"
let tool_name = "verifier_review"

let attempt_request_id ~verification_id ~attempt =
  if attempt < 0
  then Error "verifier review attempt must be a non-negative integer"
  else Ok (Printf.sprintf "%s:attempt-%d" verification_id attempt)

(* The owner record requires a summary. It must be a short canonical digest of
   the fixed subject and lookup grants, never a mutable pointer to current
   state, so the stored record names the same original the caller prepared.
   The digest is canonical, so equal originals have equal summaries. *)
let summary_of (original : V.t) : (Yojson.Safe.t, string) result =
  let* digest = V.digest original in
  Ok
    (`Assoc
      [ "schema", `String V.schema
      ; "verification_id", `String (V.verification_id original)
      ; "attempt", `Int (V.attempt original)
      ; "original_digest", `String digest
      ])

type retain_error =
  | Original_invalid of string
  | Identity_mismatch of string
  | Retain_store_unavailable of string
  | Already_retained of string

(* [load_error] deliberately names its store failure differently from
   [retain_error]'s [Retain_store_unavailable]: the two error types are not a
   recursion group, and sharing a constructor name here made the type-checker
   merge them, hiding [Already_retained] from [retain]'s mapping. *)
type load_error =
  | Load_store_unavailable of string
  | Not_found
  | Corrupt_original of string

type verification_scope = All_verifications | Verification of string

(* [Load_store_unavailable] is a store that may come back. A binding, a key or
   an input the store refuses is refused again the next time, so it is the
   original that is wrong. A record file that does not decode still comes from
   the store as [Store_unavailable]. *)
let load_error_of_owner (error : Owner.error) =
  match error with
  | Owner.Store_unavailable _ -> Load_store_unavailable (Owner.error_to_string error)
  | Owner.Binding_conflict | Owner.Invalid_identity _ | Owner.Invalid_request _ ->
    Corrupt_original (Owner.error_to_string error)

let load_error_of_update (error : Owner.update_error) =
  match error with
  | Owner.Ownership_error error -> load_error_of_owner error
  (* The record moved on: the next look reads what it holds by then. *)
  | Owner.State_conflict -> Load_store_unavailable (Owner.update_error_to_string error)
  | Owner.Invalid_transition _ -> Corrupt_original (Owner.update_error_to_string error)

let map_retain_error ~request_id (err : Owner.error) : retain_error =
  match err with
  | Owner.Binding_conflict -> Already_retained request_id
  | Owner.Store_unavailable detail -> Retain_store_unavailable detail
  | Owner.Invalid_identity detail -> Identity_mismatch detail
  | Owner.Invalid_request detail -> Original_invalid detail

let retain ~store ~verification_id ~attempt ~installation_id ~package_id original =
  let* request_id =
    attempt_request_id ~verification_id ~attempt
    |> Result.map_error (fun detail -> Identity_mismatch detail)
  in
  (* The original's internal identity must match the key it is stored under,
     so a value prepared for one verification cannot be applied to a different
     attempt's slot. *)
  let* () =
    if String.equal (V.verification_id original) verification_id
       && V.attempt original = attempt
    then Ok ()
    else
      Error
        (Identity_mismatch
           (Printf.sprintf
              "original identity %s:%d does not match key %s:%d"
              (V.verification_id original)
              (V.attempt original)
              verification_id
              attempt))
  in
  let* request_json =
    (match V.to_json original with
     | json -> Ok json
     | exception exn -> Error (Printexc.to_string exn))
    |> Result.map_error (fun detail -> Original_invalid detail)
  in
  let* summary =
    summary_of original |> Result.map_error (fun detail -> Original_invalid detail)
  in
  (* Delegate the keep-exactly-one guarantee to [Owner.retain]: it compares the
     whole record (scope, request_id, installation, package, tool, digest,
     summary and body) and is idempotent only when every destination field
     matches, so a retain aimed at a different installation, package or tool
     is a [Binding_conflict], never an overwrite. We add nothing on top. *)
  Owner.retain
    ~store
    ~scope
    ~request_id
    ~installation_id
    ~package_id
    ~tool:tool_name
    ~summary
    ~request:request_json
  |> Result.map_error (map_retain_error ~request_id)

let load ~store ~verification_id ~attempt =
  (* No original has a negative attempt, so such a key is wrong and reading
     again cannot help. [retain] refuses the same key as [Identity_mismatch];
     a read must not report it as a store that may come back. *)
  let* request_id =
    attempt_request_id ~verification_id ~attempt
    |> Result.map_error (fun detail -> Corrupt_original detail)
  in
  let* existing =
    Owner.load ~store ~scope ~request_id |> Result.map_error load_error_of_owner
  in
  match existing with
  | None -> Error Not_found
  | Some record ->
    (match V.of_json record.Owner.request with
     | Ok original ->
       if String.equal (V.verification_id original) verification_id
          && V.attempt original = attempt
       then Ok original
       else
         Error
           (Corrupt_original
              (Printf.sprintf
                 "stored original identity %s:%d does not match key %s:%d"
                 (V.verification_id original)
                 (V.attempt original)
                 verification_id
                 attempt))
     | Error detail -> Error (Corrupt_original detail))

(* The tool, request digest and summary an owner record keeps for this
   original. The destination is the caller's to compare. *)
let bound_to (record : Owner.retained) original =
  let* expected_summary = summary_of original in
  let+ expected_digest = V.digest original in
  String.equal record.tool tool_name
  && String.equal record.request_digest expected_digest
  && Yojson.Safe.equal record.summary expected_summary

let load_for_destination ~store ~verification_id ~attempt ~installation_id ~package_id =
  let* original = load ~store ~verification_id ~attempt in
  let* request_id = attempt_request_id ~verification_id ~attempt
    |> Result.map_error (fun detail -> Corrupt_original detail) in
  let* existing = Owner.load ~store ~scope ~request_id
    |> Result.map_error load_error_of_owner in
  match existing with
  | None -> Error Not_found
  | Some record ->
    let* bound = bound_to record original
      |> Result.map_error (fun detail -> Corrupt_original detail) in
    if String.equal record.installation_id installation_id
      && String.equal record.package_id package_id && bound
    then Ok original
    else Error (Corrupt_original "retained verifier destination or summary does not match")

let check_retained (record : Owner.retained) =
  let* original = V.of_json record.request in
  let* request_id = attempt_request_id ~verification_id:(V.verification_id original)
      ~attempt:(V.attempt original) in
  let* bound = bound_to record original in
  if String.equal record.request_id request_id && bound then Ok ()
  else Error "retained verifier original differs from the owner record it is stored under"

module Progress = Lane_addon_request_progress
module AR = Task.Anti_rationalization
type retained = { record : Owner.retained; original : V.t }
let original retained = retained.original
let progress retained = retained.record.progress
let load_retained ~store ~verification_id ~attempt ~installation_id ~package_id =
  let* original = load_for_destination ~store ~verification_id ~attempt ~installation_id ~package_id in
  let* request_id = attempt_request_id ~verification_id ~attempt
    |> Result.map_error (fun d -> Corrupt_original d) in
  let* record = Owner.load ~store ~scope ~request_id
    |> Result.map_error load_error_of_owner in
  match record with
  | None -> Error Not_found
  | Some record ->
    let* digest = V.digest original |> Result.map_error (fun d -> Corrupt_original d) in
    if record.request_digest = digest then Ok {record;original}
    else Error (Corrupt_original "verifier original changed during restore")

let advance_events_with ~publish ~store retained events =
  match publish ~store ~expected:retained.record ~events with
  | Error error -> Error (load_error_of_update error)
  | Ok (Owner.Unconfirmed detail) -> Error (Load_store_unavailable
      ("verifier progress publication unconfirmed; restore original before any effect: " ^ detail))
  | Ok (Owner.Already_stored _) when List.exists (function Progress.Dispatch_intended -> true
      | Transport_observed _ | Approval_intended _ | Approval_wait_retained _
      | Admission_declined _ | Execution_observed _ | Judgment_retained _
      | Preparation_intended _ | Preparation_observed _ | Replacement_intended _
      | Replacement_observed _ | Commit_intended _ | Commit_uncertain _
      | Commit_retry_observed _ | Commit_observed _ | Commit_conflicted _ | Refused _
      | Refusal_settled _ | Successor_intended _ | Successor_observed _ | Observer _ -> false) events ->
    Error (Load_store_unavailable "dispatch intention was already retained; dispatch outcome must be restored")
  | Ok (Owner.Stored record | Owner.Already_stored record) -> Ok {retained with record}

let advance_events = advance_events_with ~publish:Owner.advance_events
let advance ~store retained event = advance_events ~store retained [event]
module For_testing = struct
  let advance_events = advance_events_with
end

let result_to_json (result:AR.review_result) =
  let optional = function None -> `Null | Some value -> `String value in
  let verdict = match result.verdict with None -> `Null
    | Some (AR.Approve reason) -> `Assoc ["decision",`String "approve";"reason",`String reason]
    | Some (AR.Reject {reason; flaws=None}) ->
      `Assoc ["decision",`String "reject";"reason",`String reason]
    (* The key is there only with flaws, so a result without them reads as
       an earlier build wrote it. *)
    | Some (AR.Reject {reason; flaws=Some flaws}) ->
      `Assoc ["decision",`String "reject";"reason",`String reason;
        "flaws",Rejection_flaws.to_yojson flaws] in
  `Assoc ["schema",`String "verifier_review_result/v2";"verdict",verdict;
    "evaluator_runtime",`String result.evaluator_runtime;
    "generator_runtime",optional result.generator_runtime;
    "evaluator_execution",(match result.evaluator_execution with None -> `Null
      | Some identity -> Runtime_response_identity.to_yojson identity);
    "gate",`String (AR.gate_to_string result.gate);
    "fallback_reason",optional result.fallback_reason;
    "retryable_runtimes",`List (List.map (fun x -> `String x) result.retryable_runtimes);
    "model_absent_runtimes",`List (List.map (fun x -> `String x) result.model_absent_runtimes)]

let result_of_json json =
  let open Yojson.Safe.Util in
  let decode () =
    let fields = to_assoc json in
    let* () = if List.sort String.compare (List.map fst fields) =
      ["evaluator_execution";"evaluator_runtime";"fallback_reason";"gate";"generator_runtime";
       "model_absent_runtimes";"retryable_runtimes";"schema";"verdict"]
      && member "schema" json = `String "verifier_review_result/v2"
      then Ok () else Error "invalid retained verifier result fields" in
    let optional = function `Null -> None | value -> Some (to_string value) in
    let verdict = match member "verdict" json with
      | `Null -> Ok None
      | `Assoc fields ->
        (match List.sort (fun (left,_) (right,_) -> String.compare left right) fields with
         | ["decision",`String "approve";"reason",`String reason] -> Ok (Some (AR.Approve reason))
         | ["decision",`String "reject";"reason",`String reason] when String.trim reason <> "" ->
           Ok (Some (AR.Reject {reason; flaws=None}))
         | ["decision",`String "reject";"flaws",flaws;"reason",`String reason]
           when String.trim reason <> "" ->
           Rejection_flaws.of_yojson flaws
           |> Result.map (fun flaws -> Some (AR.Reject {reason; flaws=Some flaws}))
         | _ -> Error "invalid retained verifier decision")
      | _ -> Error "invalid retained verifier verdict" in
    let* verdict = verdict in
    let* gate = match member "gate" json with
      | `String "structured_tool" -> Ok AR.Structured_tool
      | `String "invalid_verdict" -> Ok AR.Invalid_verdict
      | `String "evaluator_unavailable" -> Ok AR.Evaluator_unavailable
      | _ -> Error "invalid retained verifier result gate" in
    let* () = match verdict,gate with
      | Some _,AR.Structured_tool | None,(AR.Invalid_verdict | AR.Evaluator_unavailable) -> Ok ()
      | Some _,(AR.Invalid_verdict | AR.Evaluator_unavailable) | None,AR.Structured_tool ->
        Error "retained verifier decision and gate disagree" in
    let* evaluator_execution = match member "evaluator_execution" json with
      | `Null -> Ok None
      | json -> Runtime_response_identity.of_yojson json |> Result.map Option.some in
    let strings key = member key json |> to_list |> List.map to_string in
    Ok {AR.verdict;evaluator_runtime=member "evaluator_runtime" json |> to_string;
      generator_runtime=optional (member "generator_runtime" json);evaluator_execution;gate;
      fallback_reason=optional (member "fallback_reason" json);
      retryable_runtimes=strings "retryable_runtimes";
      model_absent_runtimes=strings "model_absent_runtimes"} in
  try decode () with Type_error _ | Undefined _ | Not_found -> Error "malformed retained verifier result"

let judgment_to_json ~original ~notes result =
  let* digest=V.digest original in
  Ok (`Assoc ["schema",`String "verifier_host_judgment/v1";
    "original_digest",`String digest;"result",result_to_json result;"notes",`String notes])

let judgment_of_json ~original json =
  let* digest=V.digest original in
  match json with
  | `Assoc fields when List.sort String.compare (List.map fst fields)=
      ["notes";"original_digest";"result";"schema"]
      && List.assoc "schema" fields=`String "verifier_host_judgment/v1"
      && List.assoc "original_digest" fields=`String digest ->
    let* result=result_of_json (List.assoc "result" fields) in
    (match result.AR.verdict,List.assoc "notes" fields with
     | Some _,`String notes when String.trim notes<>"" -> Ok (result,notes)
     | None,_ | Some _,_ -> Error "retained host judgment lacks a verdict or its complete domain notes")
  | _ -> Error "retained host judgment differs from its complete original"

let known_observations = function
  | `List (_::_ as observations) ->
    List.fold_left (fun state observation ->
      let* reached,failed=state in
      match Verifier_review_ending.of_observation observation,observation with
      (* An execution that ended without a settled report: its record says how. *)
      | Some (id,(Verifier_review_ending.Succeeded | Failed | Cancelled | Owner_lost | Unrecorded)),_ ->
        Ok (reached,id::failed)
      | None,`Assoc fields when List.sort String.compare (List.map fst fields)=["fact"]
          && List.assoc "fact" fields=`String "admission_refused" -> Ok (reached,failed)
      | None,`Assoc fields when List.sort String.compare (List.map fst fields)=["fact";"runtime_id"] ->
        (match List.assoc "fact" fields,List.assoc "runtime_id" fields with
         | `String "reply_received",`String id when String.trim id<>"" -> Ok (true,failed)
         | _ -> Error "invalid retained reviewer reply or cancellation observation")
      | None,`Assoc fields when List.sort String.compare (List.map fst fields)=["error_category";"fact";"runtime_id"] ->
        (match List.assoc "fact" fields,List.assoc "runtime_id" fields,List.assoc "error_category" fields with
         | `String "before_dispatch",`String id,`String category when String.trim id<>"" && String.trim category<>"" ->
           Ok (reached,id::failed)
         (* RFC-0489 §2.1: a lost reply is a typed refusal fact now — the run
            was dispatched, no verdict came back, and the candidate failure
            classification owns retryability. *)
         | `String ("definite_refusal" | "outcome_unknown"),`String id,`String category
           when String.trim id<>"" && String.trim category<>"" ->
           Ok (true,id::failed)
         | _ -> Error "retained reviewer failure is not definitely resolved")
      | None,_ -> Error "invalid retained reviewer execution observations") (Ok (false,[])) observations
  | _ -> Error "retained reviewer disposition has no concrete admission observations"

let validate_admission evidence =
  match evidence with
  | `Assoc fields when List.sort String.compare (List.map fst fields)=["observations";"result";"schema"]
      && List.assoc "schema" fields=`String "verifier_admission_refusal/v1" ->
    let* reached,_failed=known_observations (List.assoc "observations" fields) in
    let* result=result_of_json (List.assoc "result" fields) in
    (match reached,result.AR.verdict,result.gate with
     | false,None,AR.Evaluator_unavailable -> Ok ()
     | true,_,_ | false,Some _,_ | false,None,(Structured_tool | Invalid_verdict) ->
       Error "retained admission refusal includes execution or a model reply")
  | _ -> Error "invalid retained reviewer admission refusal"

let terminal_review_result evidence =
  match evidence with
  | `Assoc fields when List.sort String.compare (List.map fst fields)=
      ["certainty";"observations";"result";"schema"]
      && List.assoc "schema" fields = `String "verifier_review_refusal/v1"
      && List.assoc "certainty" fields = `String "definite" ->
    let* reached,failed=known_observations (List.assoc "observations" fields) in
    let* result = result_of_json (List.assoc "result" fields) in
    (match result.AR.verdict with
     | None when (reached || (failed<>[] && result.gate=AR.Evaluator_unavailable))
         && List.for_all (fun id -> List.mem id failed) result.retryable_runtimes -> Ok result
     | None | Some _ -> Error "terminal reviewer retry lacks its definite execution observations")
  | _ -> Error "original refusal does not establish a definite terminal retry"

let terminal_result evidence = Result.map (fun _ -> ()) (terminal_review_result evidence)
let retry_result evidence =
  let* result = terminal_review_result evidence in
  match result.AR.retryable_runtimes with
  | _::_ -> Ok ()
  | [] -> Error "original refusal has no typed safe retry"

type operator_reconciliation =
  { operator_actor : string
  ; reason : string
  ; repair_detail : string
  ; reconciled_at : float
  }

let operator_reconciliation_schema = "verifier_operator_reconciliation/v1"

let operator_reconciliation_of_json json =
  match json with
  | `Assoc fields
    when List.sort String.compare (List.map fst fields)
         = [ "operator_actor"; "reason"; "reconciled_at"; "repair_detail"; "result"; "schema" ]
         && List.assoc "schema" fields = `String operator_reconciliation_schema ->
    let nonblank key =
      match List.assoc key fields with
      | `String value when String.trim value <> "" -> Ok value
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
        Error ("invalid operator reconciliation field " ^ key)
    in
    let* operator_actor = nonblank "operator_actor" in
    let* reason = nonblank "reason" in
    let* repair_detail = nonblank "repair_detail" in
    let* reconciled_at =
      match List.assoc "reconciled_at" fields with
      | `Float value when Float.is_finite value -> Ok value
      | `Int value -> Ok (float_of_int value)
      | `Intlit text ->
        (match Float.of_string_opt text with
         | Some value when Float.is_finite value -> Ok value
         | Some _ | None -> Error "invalid operator reconciliation reconciled_at")
      | `Float _ | `Null | `Bool _ | `String _ | `List _ | `Assoc _ ->
        Error "invalid operator reconciliation reconciled_at"
    in
    let* result = result_of_json (List.assoc "result" fields) in
    (match result.AR.verdict, result.gate with
     | None, AR.Evaluator_unavailable ->
       Ok ({ operator_actor; reason; repair_detail; reconciled_at }, result)
     | Some _, (AR.Structured_tool | AR.Invalid_verdict | AR.Evaluator_unavailable)
     | None, (AR.Structured_tool | AR.Invalid_verdict) ->
       Error "operator reconciliation cannot hold a verdict or non-unavailable gate")
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "invalid operator reconciliation refusal"

let operator_reconciliation_to_json reconciliation ~result =
  let json =
    `Assoc
      [ "schema", `String operator_reconciliation_schema
      ; "operator_actor", `String reconciliation.operator_actor
      ; "reason", `String reconciliation.reason
      ; "repair_detail", `String reconciliation.repair_detail
      ; "reconciled_at", `Float reconciliation.reconciled_at
      ; "result", result_to_json result
      ]
  in
  let+ _ = operator_reconciliation_of_json json in
  json

let no_reviewer_reached_schema = "verifier_review_no_reviewer_reached/v1"
let no_reviewer_reached = `Assoc [ "schema", `String no_reviewer_reached_schema ]

type execution_refusal =
  | Reviewer_refusal of AR.review_result
  | Operator_reconciled of operator_reconciliation * AR.review_result
  | No_reviewer_reached

let execution_refusal_of_json json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "schema" fields with
     | Some (`String schema) when String.equal schema no_reviewer_reached_schema ->
       if Yojson.Safe.equal json no_reviewer_reached
       then Ok No_reviewer_reached
       else Error "invalid refusal of an attempt that reached no reviewer"
     | Some (`String schema) when String.equal schema operator_reconciliation_schema ->
       let+ reconciliation, result = operator_reconciliation_of_json json in
       Operator_reconciled (reconciliation, result)
     | Some (`String "verifier_review_refusal/v1") ->
       let+ result = terminal_review_result json in
       Reviewer_refusal result
     | Some _ | None ->
       Error "original execution refusal has an unknown schema")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "original execution refusal must be an object"

(* A successor needs a refusal that authorizes one: closed execution evidence
   that says the attempt ended without a verdict, or a before-dispatch refusal
   whose closed evidence says what moved away from this original. The stage
   decides which evidence to read. *)
let successor_authorized original (refusal : Progress.refusal) =
  match refusal.stage with
  | Progress.Execution ->
    let* decoded = execution_refusal_of_json refusal.evidence in
    (match decoded with
     | Reviewer_refusal _ | Operator_reconciled _ | No_reviewer_reached -> Ok ())
  | Progress.Before_dispatch ->
    let* change = Verifier_review_authority_change.of_json refusal.evidence in
    if Verifier_review_authority_change.begins_at ~authority:(V.authority_binding original)
        ~answer_format:(V.output_contract original) change
    then Ok ()
    else Error "before-dispatch refusal names another original's authority or answer format"

(* Routing metadata proves only which verification owns these immutable bytes.
   It never constructs an Original or grants execution of an unsupported body. *)
type routing_summary =
  { schema : string
  ; verification_id : string
  ; attempt : int
  ; original_digest : string
  }

type body_routing =
  { body_schema : string
  ; body_verification_id : string
  ; body_attempt : int
  }

(* Content-addressed cache of verified canonical body routing headers, keyed by
   SHA-256 [request_digest]. Only consulted after [Owner.load_scope_matching]
   confirms the on-disk body hashes to [request_digest], and only populated
   after full [Owner.check_body] + routing-field parsing succeed. *)
let body_routing_cache_max_entries = 4096
let body_routing_cache_lock = Stdlib.Mutex.create ()
let body_routing_cache : (string, body_routing) Hashtbl.t = Hashtbl.create 256

let lookup_body_routing digest =
  Stdlib.Mutex.protect body_routing_cache_lock (fun () ->
    Hashtbl.find_opt body_routing_cache digest)

let remember_body_routing digest routing =
  Stdlib.Mutex.protect body_routing_cache_lock (fun () ->
    if not (Hashtbl.mem body_routing_cache digest) then (
      if Hashtbl.length body_routing_cache >= body_routing_cache_max_entries then
        Hashtbl.clear body_routing_cache;
      Hashtbl.replace body_routing_cache digest routing))

let routing_text fields key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some _ | None -> Error (Corrupt_original ("invalid verifier routing " ^ key))

let routing_attempt fields =
  match List.assoc_opt "attempt" fields with
  | Some (`Int value) when value >= 0 -> Ok value
  | Some _ | None -> Error (Corrupt_original "invalid verifier routing attempt")

let parse_routing_summary summary_json =
  let* fields = match summary_json with
    | `Assoc fields when List.sort String.compare (List.map fst fields) =
        ["attempt"; "original_digest"; "schema"; "verification_id"] -> Ok fields
    | _ -> Error (Corrupt_original "invalid verifier routing summary") in
  let* schema = routing_text fields "schema" in
  let* verification_id = routing_text fields "verification_id" in
  let* attempt = routing_attempt fields in
  let* original_digest = routing_text fields "original_digest" in
  Ok { schema; verification_id; attempt; original_digest }

let parse_body_routing body_json =
  let* fields = match body_json with
    | `Assoc fields when List.length fields =
        List.length (List.sort_uniq String.compare (List.map fst fields)) -> Ok fields
    | _ -> Error (Corrupt_original "invalid verifier routing body") in
  let* body_schema = routing_text fields "schema" in
  let* body_verification_id = routing_text fields "verification_id" in
  let* body_attempt = routing_attempt fields in
  Ok { body_schema; body_verification_id; body_attempt }

let verify_routing_match ~record_scope ~record_tool ~record_request_id ~record_digest
    (summary : routing_summary) (body : body_routing) =
  let* request_id =
    attempt_request_id ~verification_id:summary.verification_id ~attempt:summary.attempt
    |> Result.map_error (fun detail -> Corrupt_original detail)
  in
  if record_scope = scope && record_tool = tool_name
    && record_request_id = request_id && summary.original_digest = record_digest
    && summary.schema = body.body_schema
    && summary.verification_id = body.body_verification_id
    && summary.attempt = body.body_attempt
  then Ok summary.verification_id
  else Error (Corrupt_original "verifier routing metadata differs from its original key or body")

let routing_verification (record : Owner.retained) =
  let* summary = parse_routing_summary record.summary in
  let* body = parse_body_routing record.request in
  remember_body_routing record.request_digest body;
  verify_routing_match
    ~record_scope:record.scope
    ~record_tool:record.tool
    ~record_request_id:record.request_id
    ~record_digest:record.request_digest
    summary
    body

let selected_records ~store ~selection =
  match selection with
  | All_verifications ->
    Owner.load_scope ~store ~scope
    |> Result.map_error load_error_of_owner
  | Verification verification_id when String.trim verification_id = "" ->
    Error (Corrupt_original "verifier selection requires a non-blank verification_id")
  | Verification verification_id ->
    let keep record =
      match parse_routing_summary (Owner.Record.summary record) with
      | Ok summary -> String.equal summary.verification_id verification_id
      | Error _ -> false
    in
    let verify_skipped record ~request_digest bytes =
      let* summary = parse_routing_summary (Owner.Record.summary record) in
      let* body =
        match lookup_body_routing request_digest with
        | Some cached -> Ok cached
        | None ->
          let* body_json =
            Owner.check_body ~request_digest bytes
            |> Result.map_error (fun detail ->
                 Load_store_unavailable (Owner.error_to_string (Owner.Store_unavailable detail)))
          in
          let* parsed = parse_body_routing body_json in
          remember_body_routing request_digest parsed;
          Ok parsed
      in
      let* owner =
        verify_routing_match
          ~record_scope:(Owner.Record.scope record)
          ~record_tool:(Owner.Record.tool record)
          ~record_request_id:(Owner.Record.request_id record)
          ~record_digest:(Owner.Record.request_digest record)
          summary
          body
      in
      if String.equal owner verification_id
      then Error (Corrupt_original "verifier routing metadata differs from its original key or body")
      else Ok ()
    in
    let* loaded =
      Owner.load_scope_matching ~store ~scope ~keep ~verify_skipped
      |> Result.map_error load_error_of_owner
    in
    let* records = loaded in
    let* selected = List.fold_left (fun acc record ->
      let* selected = acc in
      let* owner = routing_verification record in
      Ok (if owner = verification_id then record :: selected else selected)) (Ok []) records in
    Ok (List.rev selected)

type next_attempt_error =
  | Load of load_error
  | Lookup_unavailable of string
  | Question_changed

let related_attempts ~store ~verification_id ~installation_id ~package_id =
  let* records = selected_records ~store ~selection:(Verification verification_id) in
  let* related = List.fold_left (fun acc (record:Owner.retained) ->
    let* acc = acc in
    let* original = V.of_json record.request |> Result.map_error (fun d -> Corrupt_original d) in
    let* expected_summary = summary_of original |> Result.map_error (fun d -> Corrupt_original d) in
    let* expected_key = attempt_request_id ~verification_id:(V.verification_id original) ~attempt:(V.attempt original)
      |> Result.map_error (fun d -> Corrupt_original d) in
    let* () = if record.tool=tool_name && record.request_id=expected_key
      && Yojson.Safe.equal record.summary expected_summary then Ok ()
      else Error (Corrupt_original "verifier inventory differs from its full original") in
    if V.verification_id original <> verification_id then Ok acc
    else if record.installation_id<>installation_id || record.package_id<>package_id
      then Error (Corrupt_original "verifier inventory belongs to another destination")
    else Ok ({record;original}::acc)) (Ok []) records in
  Ok (List.sort (fun left right -> Int.compare (V.attempt left.original) (V.attempt right.original)) related)

let next_attempt ~store ~verification_id ~installation_id ~package_id ~lookup =
  let loaded result = Result.map_error (fun error -> Load error) result in
  let corrupt detail = Load (Corrupt_original detail) in
  let* related = related_attempts ~store ~verification_id ~installation_id ~package_id |> loaded in
  (* The parent's [Successor_intended] digest pins the child's whole body, so
     its lookup grants are the ones the successor was prepared with. Here the
     child must also ask the parent's question as its next attempt. *)
  let retain_child parent successor child =
    let* digest = V.digest child |> Result.map_error (fun d -> Corrupt_original d) in
    if not (V.is_successor_of ~parent:parent.original child)
      || successor.Progress.request_digest<>digest then
      Error (Corrupt_original "verifier successor changed its question or intended input")
    else
      let* () = retain ~store ~verification_id ~attempt:(V.attempt child)
        ~installation_id ~package_id child |> Result.map_error (function
          | Original_invalid d | Identity_mismatch d | Retain_store_unavailable d | Already_retained d -> Corrupt_original d) in
      let* _ = match Progress.phase parent.record.progress with
        | Progress.Subdividing _ -> advance ~store parent (Progress.Successor_observed successor.request_id)
        | Progress.Subdivided _ -> Ok parent
        | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
        | Commit_unknown _ | Finished _ | Conflicted _ | Rejected _ ->
          Error (Corrupt_original "verifier successor lacks original terminal authorization") in
      load_retained ~store ~verification_id ~attempt:(V.attempt child) ~installation_id ~package_id in
  (* A new attempt asks the parent's question with the
     lookup authority prepared now. [lookup] is forced only here, when a new
     identity is allocated; restoring an intended successor never prepares
     authority again. A changed question allocates nothing. *)
  let successor_of parent =
    let* current = lookup () |> Result.map_error (fun detail -> Lookup_unavailable detail) in
    V.successor ~lookup:current parent.original |> Result.map_error (function
      | V.Question_changed -> Question_changed
      | V.Prompt_unavailable detail -> Lookup_unavailable ("review prompt unavailable: " ^ detail)
      | V.Successor_unavailable detail -> corrupt detail) in
  let allocate parent =
    let* child=successor_of parent in
    let* request_id=attempt_request_id ~verification_id ~attempt:(V.attempt child)
      |> Result.map_error corrupt in
    let* successor=Owner.prepare_successor ~store ~scope ~request_id ~request:(V.to_json child)
      |> Result.map_error (fun error -> Load (load_error_of_owner error)) in
    let* parent=advance ~store parent (Progress.Successor_intended successor) |> loaded in
    let* child=retain_child parent successor child |> loaded in Ok (V.attempt child.original) in
  let rec walk parent rest =
    match Progress.phase parent.record.progress,rest with
    | (Progress.Subdividing (refusal,successor) | Subdivided (refusal,successor)),_ ->
      let* () = successor_authorized parent.original refusal |> Result.map_error corrupt in
      let* child = loaded (match rest with
        | child::_ -> Ok child.original
        | [] -> let* json = Owner.load_successor_request ~store ~scope successor
            |> Result.map_error load_error_of_owner in
          V.of_json json |> Result.map_error (fun d -> Corrupt_original d)) in
      let* expected_key=attempt_request_id ~verification_id ~attempt:(V.attempt child)
        |> Result.map_error corrupt in
      let* ()=if expected_key=successor.request_id then Ok ()
        else Error (corrupt "verifier successor key differs") in
      let* child=retain_child parent successor child |> loaded in
      walk child (match rest with [] -> [] | _::tail -> tail)
    | Progress.Rejected refusal,[] ->
      (* A refused attempt is over. Restoring it would answer this wake with
         what the lane said before, so the wake asks the question again as the
         next attempt, under the lookup authority current now. The runtimes a
         refusal names date the lane's own retry; they do not decide whether a
         wake may ask. A refusal that cannot be read is an error. *)
      let* () = successor_authorized parent.original refusal |> Result.map_error corrupt in
      allocate parent
    | (Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
      | Commit_unknown _ | Finished _ | Conflicted _),[] -> Ok (V.attempt parent.original)
    | (Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
      | Commit_unknown _ | Finished _ | Conflicted _
      | Rejected {stage=(Progress.Before_dispatch | Progress.Execution);_}),_::_ ->
      Error (corrupt "verifier child exists without its original successor intent") in
  match related with
  | [] -> Ok 0
  | first::rest when V.attempt first.original=0 -> walk first rest
  | _::_ -> Error (corrupt "verifier inventory is missing its original first attempt")

let frontier_retained ~store ~verification_id ~installation_id ~package_id =
  let* related = related_attempts ~store ~verification_id ~installation_id ~package_id in
  let rec walk parent rest =
    match Progress.phase parent.record.progress, rest with
    | (Progress.Subdividing (refusal, successor) | Progress.Subdivided (refusal, successor)),
      child :: tail ->
      let* () =
        successor_authorized parent.original refusal
        |> Result.map_error (fun d -> Corrupt_original d)
      in
      let* expected_key =
        attempt_request_id ~verification_id ~attempt:(V.attempt child.original)
        |> Result.map_error (fun d -> Corrupt_original d)
      in
      let* digest = V.digest child.original |> Result.map_error (fun d -> Corrupt_original d) in
      if String.equal expected_key successor.request_id
         && V.is_successor_of ~parent:parent.original child.original
         && String.equal successor.request_digest digest
      then walk child tail
      else Error (Corrupt_original "verifier successor changed its question or intended input")
    | Progress.Subdividing (refusal, _), [] ->
      let* () =
        successor_authorized parent.original refusal
        |> Result.map_error (fun d -> Corrupt_original d)
      in
      Ok (Some parent)
    | Progress.Subdivided _, [] ->
      Error (Corrupt_original "verifier successor original is missing after parent observed its intent")
    | (Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
      | Commit_unknown _ | Finished _ | Conflicted _ | Rejected _), [] ->
      Ok (Some parent)
    | (Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
      | Commit_unknown _ | Finished _ | Conflicted _
      | Rejected { stage = (Progress.Before_dispatch | Progress.Execution); _ }), _ :: _ ->
      Error (Corrupt_original "verifier child exists without its original successor intent")
  in
  match related with
  | [] -> Ok None
  | first :: rest when V.attempt first.original = 0 -> walk first rest
  | _ :: _ -> Error (Corrupt_original "verifier inventory is missing its original first attempt")

(* The checks [load_retained] makes of a record, made of a record the caller
   has just read whole with its body under the scope serializer. There is
   nothing to read again: the record is the one at its key, and a caller that
   acts on it reads it again first. *)
let retained_of_record ~installation_id ~package_id (record : Owner.retained) =
  let* original =
    V.of_json record.request |> Result.map_error (fun d -> Corrupt_original d) in
  let* request_id =
    attempt_request_id ~verification_id:(V.verification_id original) ~attempt:(V.attempt original)
    |> Result.map_error (fun detail -> Corrupt_original detail)
  in
  let* () =
    if String.equal record.Owner.request_id request_id
    then Ok ()
    else
      Error
        (Corrupt_original
           (Printf.sprintf "stored original %s:%d is not the record at key %s"
              (V.verification_id original) (V.attempt original) record.Owner.request_id))
  in
  let* bound =
    bound_to record original |> Result.map_error (fun detail -> Corrupt_original detail) in
  if String.equal record.installation_id installation_id
    && String.equal record.package_id package_id && bound
  then Ok {record; original}
  else Error (Corrupt_original "retained verifier destination or summary does not match")

let retained_commits ~store ~selection ~installation_id ~package_id =
  let* records = selected_records ~store ~selection in
  List.fold_left (fun acc (record:Owner.retained) ->
    let* acc=acc in
    let* retained=retained_of_record ~installation_id ~package_id record in
    match Progress.phase (progress retained) with
    | Judged _ | Committing _ | Commit_unknown _ | Finished _ | Conflicted _ -> Ok (retained::acc)
    | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _
    | Subdividing _ | Subdivided _ -> Ok acc) (Ok []) records

(* What a recovery keeps of the retained records it read. A judgment or an
   intent in flight is kept. A terminal fact is kept only while the host says
   its publication is pending. The rest has no commit to recover. The answer
   keeps the order of the records. *)
let keep_pending ~terminal_pending records =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | retained :: rest ->
      (match Progress.phase (progress retained) with
       | Finished _ | Conflicted _ ->
         let* pending =
           terminal_pending retained
           |> Result.map_error (fun detail -> Corrupt_original detail)
         in
         loop (if pending then retained :: acc else acc) rest
       | Judged _ | Committing _ | Commit_unknown _ ->
         loop (retained :: acc) rest
       | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _
       | Subdividing _ | Subdivided _ ->
         loop acc rest)
  in
  loop [] records

let pending_commits ~terminal_pending ~store ~selection ~installation_id ~package_id =
  let* records = retained_commits ~store ~selection ~installation_id ~package_id in
  keep_pending ~terminal_pending records

(* The attempts of one verification, read by name: attempt 0 first and then
   each next one until a name holds nothing. Every successor takes its
   parent's number plus one, and today nothing removes or moves the owner
   record of a live attempt: the settled-archive sweep deletes only under the
   archive directory. If a later change ever moves an attempt that is not the
   last, this lookup stops at that gap and answers for the attempts before it.
   The later ones then wait for a whole-scope read, which runs at boot and
   when the reviewers changed and reads every record. A record that is there
   and cannot be read is an error; it is never taken for the end. *)
let attempts_by_name ~store ~verification_id ~installation_id ~package_id =
  if String.trim verification_id = ""
  then Error (Corrupt_original "verifier selection requires a non-blank verification_id")
  else
    let rec read attempt acc =
      match load_retained ~store ~verification_id ~attempt ~installation_id ~package_id with
      | Error Not_found -> Ok (List.rev acc)
      | Error ((Load_store_unavailable _ | Corrupt_original _) as error) -> Error error
      | Ok retained -> read (attempt + 1) (retained :: acc)
    in
    read 0 []

(* [named_commits] answers for each verification on its own. The commits that
   were found come first. Each verification whose record is there and could
   not be read comes next, with why: that is not an empty answer for it, and
   it does not hold back the others. *)
let named_commits ~terminal_pending ~store ~verification_ids ~installation_id ~package_id =
  let kept, unreadable =
    List.fold_left
      (fun (kept, unreadable) verification_id ->
         match attempts_by_name ~store ~verification_id ~installation_id ~package_id with
         | Ok attempts -> (
             match keep_pending ~terminal_pending attempts with
             | Ok pending -> List.rev_append pending kept, unreadable
             | Error error -> kept, (verification_id, error) :: unreadable)
         | Error error -> kept, (verification_id, error) :: unreadable)
      ([], [])
      (List.sort_uniq String.compare verification_ids)
  in
  List.rev kept, List.rev unreadable
