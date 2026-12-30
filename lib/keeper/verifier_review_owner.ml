(** Durable owner of one verifier review original. *)

module V = Verifier_review_original
module Owner = Lane_addon_tool_request_owner

open Result.Syntax

type store = Lane_addon_store.t

let scope = "verifier-reviews"
let tool_name = "verifier_review"

let attempt_key ~verification_id attempt = Printf.sprintf "%s:attempt-%d" verification_id attempt

let attempt_request_id ~verification_id ~attempt =
  if attempt < 0
  then Error "verifier review attempt must be a non-negative integer"
  else Ok (attempt_key ~verification_id attempt)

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

(* [Load_store_unavailable] is a store that may come back. A binding, a key or
   an input the store refuses is refused again the next time, so it is the
   original that is wrong. Execution reads keep their [Store_unavailable]
   classification for a chain they cannot restore. History inspection can
   distinguish invalid records from a failed read. *)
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

module Progress = Lane_addon_request_progress
module AR = Task.Anti_rationalization

type retained = { record : Owner.retained; original : V.t }
let original retained = retained.original
let progress retained = retained.record.progress

let as_corrupt result = Result.map_error (fun detail -> Corrupt_original detail) result
let as_load_error result = Result.map_error load_error_of_owner result

(* A record read whole with its body, as the attempt it holds: the body decodes
   to an original, the record sits at that original's own key and names it by
   digest and summary, and the destination is the caller's. *)
let retained_of_record ~installation_id ~package_id (record : Owner.retained) =
  let* original = V.of_json record.request in
  let* digest = V.digest original in
  let* summary = summary_of original in
  let key = attempt_key ~verification_id:(V.verification_id original) (V.attempt original) in
  if not (String.equal record.request_id key)
  then Error (Printf.sprintf "the record at key %s holds the original of %s" record.request_id key)
  else if not (String.equal record.tool tool_name
    && String.equal record.request_digest digest
    && Yojson.Safe.equal record.summary summary)
  then Error (Printf.sprintf "the record at key %s does not describe the original it holds" key)
  else if not (String.equal record.installation_id installation_id
    && String.equal record.package_id package_id)
  then Error (Printf.sprintf "the record at key %s belongs to another destination" key)
  else Ok { record; original }

let own_destination (record : Owner.retained) =
  retained_of_record ~installation_id:record.installation_id ~package_id:record.package_id record

let check_retained record = Result.map (fun (_ : retained) -> ()) (own_destination record)

(* No original has a negative attempt, so such a key is wrong and reading again
   cannot help. [retain] refuses the same key as [Identity_mismatch]; a read
   must not report it as a store that may come back. *)
let load_record ~store ~verification_id ~attempt =
  let* request_id = as_corrupt (attempt_request_id ~verification_id ~attempt) in
  let* record = as_load_error (Owner.load ~store ~scope ~request_id) in
  Option.to_result record ~none:Not_found

let load ~store ~verification_id ~attempt =
  let* record = load_record ~store ~verification_id ~attempt in
  let+ retained = as_corrupt (own_destination record) in
  retained.original

let load_retained ~store ~verification_id ~attempt ~installation_id ~package_id =
  let* record = load_record ~store ~verification_id ~attempt in
  as_corrupt (retained_of_record ~installation_id ~package_id record)

let load_for_destination ~store ~verification_id ~attempt ~installation_id ~package_id =
  load_retained ~store ~verification_id ~attempt ~installation_id ~package_id
  |> Result.map original

(* The attempts of one verification, first to last, in one read of the store. A
   successor takes its parent's number plus one and only [remove_over] removes
   the record of an attempt, with all of a review whose Task has left it, so
   they are read by name, from 0 up to the first number that has no record. A
   record that is there and cannot be read
   is an error, never the end. Another verification's record is not read: what
   it holds, or whether it can be read at all, says nothing about this one.
   Should a record be taken out by hand, the review starts again at the missing
   number: a judgment that a later attempt holds is not applied, and [retain]
   refuses to write over that attempt. *)
let read_attempts read_chain ~store ~verification_id ~installation_id ~package_id =
  if String.trim verification_id = ""
  then Error (Corrupt_original "the attempts of a review are looked up by a non-blank verification_id")
  else
    let* records =
      as_load_error (read_chain ~store ~scope ~request_id_at:(attempt_key ~verification_id)) in
    as_corrupt (Masc_result_list.map (retained_of_record ~installation_id ~package_id) records)

let attempts = read_attempts Owner.load_chain

let advance_events_with ~publish ~store retained events =
  match publish ~store ~expected:retained.record ~events with
  | Error error -> Error (load_error_of_update error)
  | Ok (Owner.Unconfirmed detail) -> Error (Load_store_unavailable
      ("verifier progress publication unconfirmed; restore original before any effect: " ^ detail))
  | Ok (Owner.Already_stored _) when List.exists (function Progress.Dispatch_intended -> true
      | Transport_observed _ | Approval_intended _ | Approval_wait_retained _
      | Admission_declined _ | Execution_observed _ | Judgment_retained _
      | Commit_intended _ | Commit_uncertain _
      | Commit_retry_observed _ | Commit_observed _ | Commit_conflicted _ | Refused _
      | Successor_intended _ | Successor_observed _ | Observer _ -> false) events ->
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
    let* fields = Json_decode_fields.object_fields ~context:"retained verifier result"
        ~required:["schema";"verdict";"evaluator_runtime";"generator_runtime";"evaluator_execution";
          "gate";"fallback_reason";"retryable_runtimes";"model_absent_runtimes"] json in
    let* () = if List.assoc "schema" fields = `String "verifier_review_result/v2"
      then Ok () else Error "unknown retained verifier result schema" in
    let optional = function `Null -> None | value -> Some (to_string value) in
    let verdict = match member "verdict" json with
      | `Null -> Ok None
      | json ->
        let* fields = Json_decode_fields.object_fields ~context:"retained verifier verdict"
            ~required:["decision";"reason"] ~optional:["flaws"] json in
        (match List.assoc "decision" fields,List.assoc "reason" fields,List.assoc_opt "flaws" fields with
         | `String "approve",`String reason,None -> Ok (Some (AR.Approve reason))
         | `String "reject",`String reason,None when String.trim reason <> "" ->
           Ok (Some (AR.Reject {reason; flaws=None}))
         | `String "reject",`String reason,Some flaws when String.trim reason <> "" ->
           Rejection_flaws.of_yojson flaws
           |> Result.map (fun flaws -> Some (AR.Reject {reason; flaws=Some flaws}))
         | _ -> Error "invalid retained verifier decision") in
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
  let* fields=Json_decode_fields.object_fields ~context:"retained host judgment"
      ~required:["schema";"original_digest";"result";"notes"] json in
  let* ()=if List.assoc "schema" fields=`String "verifier_host_judgment/v1"
      && List.assoc "original_digest" fields=`String digest
    then Ok () else Error "retained host judgment differs from its complete original" in
  let* result=result_of_json (List.assoc "result" fields) in
  match result.AR.verdict,List.assoc "notes" fields with
  | Some _,`String notes when String.trim notes<>"" -> Ok (result,notes)
  | None,_ | Some _,_ -> Error "retained host judgment lacks a verdict or its complete domain notes"

let known_observations = function
  | `List (_::_ as observations) ->
    List.fold_left (fun state observation ->
      let* execution_possible,failed=state in
      match Verifier_review_ending.of_observation observation with
      (* An execution that ended without a settled report: its record says how. *)
      | Some (id,(Verifier_review_ending.Succeeded | Failed | Cancelled | Owner_lost | Unrecorded)) ->
        Ok (true,id::failed)
      | None ->
        let* fields=Json_decode_fields.object_fields ~context:"retained reviewer execution observation"
            ~required:["fact"] ~optional:["runtime_id";"error_category"] observation in
        (match List.assoc "fact" fields,List.assoc_opt "runtime_id" fields,
               List.assoc_opt "error_category" fields with
         | `String "admission_refused",None,None -> Ok (execution_possible,failed)
         | `String "reply_received",Some (`String id),None when String.trim id<>"" -> Ok (true,failed)
         | `String "reply_without_report",Some (`String id),None when String.trim id<>"" ->
           Ok (true,id::failed)
         | `String "before_dispatch",Some (`String id),Some (`String category)
           when String.trim id<>"" && String.trim category<>"" ->
           Ok (execution_possible,id::failed)
         (* Missing dispatch evidence cannot establish that an attempt
            stopped in preparation. A terminal result says only that no
            verdict remains to be read, not that a provider was reached. *)
         | `String ("definite_refusal" | "outcome_unknown" | "dispatch_unobserved"),
           Some (`String id),Some (`String category)
           when String.trim id<>"" && String.trim category<>"" ->
           Ok (true,id::failed)
         | _,_,Some _ -> Error "retained reviewer failure is not definitely resolved"
         | _,_,None -> Error "invalid retained reviewer reply or cancellation observation"))
      (Ok (false,[])) observations
  | _ -> Error "retained reviewer disposition has no concrete admission observations"

let validate_admission evidence =
  let* fields=Json_decode_fields.object_fields ~context:"retained reviewer admission refusal"
      ~required:["schema";"observations";"result"] evidence in
  let* ()=if List.assoc "schema" fields=`String "verifier_admission_refusal/v1"
    then Ok () else Error "invalid retained reviewer admission refusal" in
  let* execution_possible,_failed=known_observations (List.assoc "observations" fields) in
  let* result=result_of_json (List.assoc "result" fields) in
  match execution_possible,result.AR.verdict,result.gate with
  | false,None,AR.Evaluator_unavailable -> Ok ()
  | true,_,_ | false,Some _,_ | false,None,(Structured_tool | Invalid_verdict) ->
    Error "retained admission refusal includes execution or a model reply"

let terminal_review_result evidence =
  let* fields=Json_decode_fields.object_fields ~context:"retained reviewer refusal"
      ~required:["schema";"certainty";"observations";"result"] evidence in
  let* ()=if List.assoc "schema" fields = `String "verifier_review_refusal/v1"
      && List.assoc "certainty" fields = `String "definite"
    then Ok () else Error "original refusal does not establish a definite terminal retry" in
  let* execution_possible,failed=known_observations (List.assoc "observations" fields) in
  let* result = result_of_json (List.assoc "result" fields) in
  match result.AR.verdict with
  | None when (execution_possible || (failed<>[] && result.gate=AR.Evaluator_unavailable))
      && List.for_all (fun id -> List.mem id failed) result.retryable_runtimes -> Ok result
  | None | Some _ -> Error "terminal reviewer retry lacks its definite execution observations"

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
  let* fields =
    Json_decode_fields.object_fields
      ~context:"operator reconciliation refusal"
      ~required:
        [ "schema"; "operator_actor"; "reason"; "repair_detail"; "reconciled_at"; "result" ]
      json
  in
  let* () =
    if List.assoc "schema" fields = `String operator_reconciliation_schema
    then Ok ()
    else Error "invalid operator reconciliation refusal"
  in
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
  match result.AR.verdict, result.gate with
  | None, AR.Evaluator_unavailable ->
    Ok ({ operator_actor; reason; repair_detail; reconciled_at }, result)
  | Some _, (AR.Structured_tool | AR.Invalid_verdict | AR.Evaluator_unavailable)
  | None, (AR.Structured_tool | AR.Invalid_verdict) ->
    Error "operator reconciliation cannot hold a verdict or non-unavailable gate"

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

type next_attempt_error =
  | Load of load_error
  | Lookup_unavailable of string
  | Question_changed

let next_attempt ~store ~verification_id ~installation_id ~package_id ~lookup =
  let loaded result = Result.map_error (fun error -> Load error) result in
  let corrupt detail = Load (Corrupt_original detail) in
  let* related = attempts ~store ~verification_id ~installation_id ~package_id |> loaded in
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
          | Retain_store_unavailable d -> Load_store_unavailable d
          | Original_invalid d | Identity_mismatch d | Already_retained d -> Corrupt_original d) in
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
  | first::rest -> walk first rest

let read_frontier read_chain ~store ~verification_id ~installation_id ~package_id =
  let* related = read_attempts read_chain ~store ~verification_id ~installation_id ~package_id in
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
  | first :: rest -> walk first rest

let frontier_retained = read_frontier Owner.load_chain
let history_frontier = read_frontier Owner.inspect_chain

let retained_commits ~store ~verification_id ~installation_id ~package_id =
  let+ attempts = attempts ~store ~verification_id ~installation_id ~package_id in
  List.filter (fun retained -> match Progress.phase (progress retained) with
    | Judged _ | Committing _ | Commit_unknown _ | Finished _ | Conflicted _ -> true
    | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _
    | Subdividing _ | Subdivided _ -> false) attempts

(* What a recovery keeps of the attempts it read. A judgment or a commit in
   flight is kept. A terminal fact is kept only while the host says that its
   publication is pending. The rest has no commit to recover. *)
let keep_pending ~terminal_pending attempts =
  let keep retained =
    let+ pending = match Progress.phase (progress retained) with
      | Finished _ | Conflicted _ -> terminal_pending retained
      | Judged _ | Committing _ | Commit_unknown _ -> Ok true
      | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _
      | Subdividing _ | Subdivided _ -> Ok false in
    if pending then Some retained else None
  in
  as_corrupt (Masc_result_list.map keep attempts) |> Result.map (List.filter_map Fun.id)

type recovery = { pending : retained list; unreadable : (string * load_error) list }

(* Each of [subjects] by itself: one that cannot be read holds back no other. *)
let recover_each ~name ~read ~terminal_pending subjects =
  let pending, unreadable =
    List.partition_map (fun subject ->
      match Result.bind (read subject) (keep_pending ~terminal_pending) with
      | Ok pending -> Either.Left pending
      | Error error -> Either.Right (name subject, error)) subjects
  in
  { pending = List.concat pending; unreadable }

let pending_commits ~terminal_pending ~store ~verification_ids ~installation_id ~package_id =
  List.sort_uniq String.compare verification_ids
  |> recover_each ~terminal_pending ~name:(( ^ ) "verification ")
       ~read:(fun verification_id -> attempts ~store ~verification_id ~installation_id ~package_id)

(* Whether a recovery may have something to do with a record, told by its
   progress alone. *)
let unsettled record =
  match Progress.owes (Owner.Record.progress record) with
  | The_change | The_report -> true
  | Nothing_owed -> false

(* The order [pending_commits] answers in. A listing is in the order of the
   record files' names, which are digests. *)
let by_verification_and_attempt left right =
  match String.compare (V.verification_id left.original) (V.verification_id right.original) with
  | 0 -> Int.compare (V.attempt left.original) (V.attempt right.original)
  | order -> order

(* The attempt a record is, by the summary [summary_of] wrote. The body is not
   read. *)
let attempt_of_record record =
  let request_id = Owner.Record.request_id record in
  let* fields =
    Json_decode_fields.object_fields ~context:"verifier review summary"
      ~required:[ "schema"; "verification_id"; "attempt"; "original_digest" ]
      (Owner.Record.summary record)
  in
  match
    ( List.assoc "schema" fields
    , List.assoc "verification_id" fields
    , List.assoc "attempt" fields
    , List.assoc "original_digest" fields )
  with
  | `String schema, `String verification_id, `Int attempt, `String digest
    when String.equal schema V.schema
         && String.equal request_id (attempt_key ~verification_id attempt)
         && String.equal digest (Owner.Record.request_digest record) ->
    Ok (verification_id, attempt)
  | _ -> Error (Printf.sprintf "the summary of the record at key %s does not name it" request_id)

(* [Finished] is written when the host saw the Task hold this review's verdict,
   and an acknowledged completion says that the registry was told. The Task has
   left the review, so no wake asks for it. [Conflicted] says only that the
   Task was somewhere else, and the other phases still wait for something. *)
let committed_and_told progress =
  match Progress.phase progress, Progress.owes progress with
  | Finished _, Nothing_owed -> true
  | Finished _, (The_change | The_report)
  | ( ( Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
      | Commit_unknown _ | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ )
    , (Nothing_owed | The_change | The_report) ) -> false

type removal = { removed_digests : string list; left : string list }

type listed_attempt =
  { attempt : int
  ; request_id : string
  ; request_digest : string
  ; committed_and_told : bool
  }

module By_verification = Map.Make (String)

let remove_over ~store ~written_before =
  let list_attempt (reviews, unnamed) record =
    match attempt_of_record record with
    | Error detail -> reviews, detail :: unnamed
    | Ok (verification_id, attempt) ->
      let listed =
        { attempt
        ; request_id = Owner.Record.request_id record
        ; request_digest = Owner.Record.request_digest record
        ; committed_and_told = committed_and_told (Owner.Record.progress record)
        }
      in
      By_verification.add_to_list verification_id listed reviews, unnamed
  in
  let* (reviews, unnamed), issues =
    as_load_error
      (Owner.fold_observed ~written_before ~store ~scope ~init:(By_verification.empty, [])
         ~f:list_attempt ())
  in
  let malformed = List.map (fun Owner.Malformed_owner_metadata -> "a record does not decode") issues in
  (* A review goes whole or stays whole. An attempt that was not listed is
     gone, or its record is newer or could not be read. First attempt first:
     what a stop leaves still ends in the attempt that says it is over. *)
  let whole verification_id attempts =
    let rec check number = function
      | [] -> Ok true
      | listed :: later when listed.attempt = number -> check (number + 1) later
      | _ :: _ as later ->
        (match
           Owner.load_record ~store ~scope ~request_id:(attempt_key ~verification_id number)
         with
         | Ok None -> check (number + 1) later
         | Ok (Some _) -> Ok false
         | Error error ->
           Error (Printf.sprintf "attempt %d of %s: %s" number verification_id
                    (Owner.error_to_string error)))
    in
    check 0 attempts
  in
  let over, unread =
    By_verification.fold
      (fun verification_id attempts ((over, unread) as seen) ->
         if not (List.exists (fun listed -> listed.committed_and_told) attempts)
         then seen
         else (
           let attempts =
             List.sort (fun left right -> Int.compare left.attempt right.attempt) attempts
           in
           match whole verification_id attempts with
           | Ok false -> seen
           | Error detail -> over, detail :: unread
           | Ok true ->
             let group = List.map (fun listed -> listed.request_id, listed.request_digest) attempts in
             group :: over, unread))
      reviews ([], [])
  in
  let+ removal = as_load_error (Owner.remove ~store ~scope over) in
  { removed_digests = removal.Lane_addon_store.removed_digests
  ; left = malformed @ List.rev unnamed @ List.rev unread @ removal.not_removed
  }

(* Nearly every record is of a review that ended and whose publication was
   acknowledged, so a sweep reads the bodies of the few that are left. *)
let all_pending_commits ~terminal_pending ~store ~installation_id ~package_id =
  let read record =
    let* record = as_load_error (Owner.load_listed ~store record) in
    as_corrupt (retained_of_record ~installation_id ~package_id record) |> Result.map (fun retained -> [retained])
  in
  let+ observation = as_load_error (Owner.observe ~store ~scope ~keep:unsettled) in
  let { pending; unreadable } =
    observation.Owner.records
    |> recover_each ~terminal_pending ~name:(fun record -> "record " ^ Owner.Record.request_id record) ~read in
  { pending = List.sort by_verification_and_attempt pending; unreadable }, List.length observation.issues
