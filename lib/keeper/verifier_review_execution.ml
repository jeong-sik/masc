module AR = Task.Anti_rationalization
module V = Verifier_review_original
module P = Lane_addon_request_progress
module Agent = Agent_core.Agent
open Result.Syntax

(* [keeper_name] is the name the run had, as its record says: the folder of its
   journal, also when a review is named otherwise today. *)
type reference = {keeper_name:string; runtime_id:string; execution:Types_core.verifier_execution_reference}
let reference_runtime_id reference = reference.runtime_id
let schema = "verifier_review_execution/v1"

(* A review runs where a Keeper's turn does, so its run has a Keeper name. The
   whole digest does not fit in one; these digits still tell the originals
   apart. *)
let digest_digits_in_name = 32

let keeper_name original =
  let* digest = V.digest original in
  Keeper_id.Keeper_name.of_string
    ("completion-review-" ^ String.sub digest 0 digest_digits_in_name)

let dirname = Masc_entry.(name Verifier_executions)

let session_root ~base_path original =
  let* digest = V.digest original in
  Ok (Filename.concat (Filename.concat
    (Common.masc_dir_from_base_path ~base_path) dirname) digest)

let is_result_store ~executions_root path =
  let session_root = Filename.dirname (Filename.dirname path) in
  String.equal (Filename.dirname session_root) executions_root
  && String_util.is_lowercase_sha256_hex (Filename.basename session_root)
  && String.equal path (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:session_root))

let execution_to_json = function
  | Types_core.Native_execution {call_id} ->
    `Assoc ["kind",`String "native";"call_id",`String call_id]
  | Official_session -> `Assoc ["kind",`String "official_session"]

let execution_of_json = function
  | `Assoc [("kind",`String "official_session")] -> Ok Types_core.Official_session
  | `Assoc fields ->
    let module J=Run_registry_core.Json in
    let* ()=Json_decode_fields.object_members ~context:"review execution"
      ~required:["kind";"call_id"] fields in
    let* kind=J.string_field "kind" fields in
    let* call_id=J.string_field "call_id" fields in
    let* _=Keeper_id.Trace_id.of_string call_id in
    if kind="native" then Ok (Types_core.Native_execution {call_id})
    else Error "unknown review execution kind"
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "review execution must be an object"

let capture ~original ~runtime_id ~execution =
  let* original_digest = V.digest original in
  let* keeper_name = keeper_name original in
  let* _ = execution_of_json (execution_to_json execution) in
  if String.trim runtime_id = "" then Error "review execution runtime is blank"
  else Ok (`Assoc ["schema",`String schema;"original_digest",`String original_digest;
    "keeper_name",`String (Keeper_id.Keeper_name.to_string keeper_name);"runtime_id",`String runtime_id;
    "execution",execution_to_json execution])

let decode ~original json =
  let module J = Run_registry_core.Json in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"review capture"
      ~required:["schema";"original_digest";"keeper_name";"runtime_id";"execution"]
      json
  in
  let* version = J.string_field "schema" fields in
  let* original_digest = J.string_field "original_digest" fields in
  let* keeper_name = J.string_field "keeper_name" fields in
  let* runtime_id = J.string_field "runtime_id" fields in
  let* execution = match List.assoc_opt "execution" fields with
    | Some value -> execution_of_json value
    | None -> Error "missing review execution" in
  let* _ = capture ~original ~runtime_id ~execution in
  let* expected_digest = V.digest original in
  if version <> schema || original_digest <> expected_digest
  then Error "review execution does not bind its exact original"
  else Ok {keeper_name;runtime_id;execution}

let same_call left right = match left.execution,right.execution with
  | Types_core.Native_execution a, Native_execution b -> a.call_id=b.call_id
  | Official_session, Official_session -> left.runtime_id=right.runtime_id
  | Native_execution _,Official_session | Official_session,Native_execution _ -> false

let references ~original progress =
  let* refs = List.fold_left (fun acc event ->
    let* refs = acc in
    match event with
    | P.Execution_observed (Waiting json) ->
      let* reference = decode ~original json in
      (match List.find_opt (fun previous -> same_call previous reference) refs with
       | Some previous when previous=reference -> Ok refs
       | Some _ -> Error "review execution call has conflicting ownership"
       | None -> Ok (reference::refs))
    | P.Execution_observed (Outcome_unknown _ | Absent _)
    | Transport_observed _ | Approval_intended _ | Approval_wait_retained _
    | Dispatch_intended | Admission_declined _ | Judgment_retained _
    | Commit_intended _ | Commit_uncertain _ | Commit_retry_observed _ | Commit_observed _
    | Commit_conflicted _ | Refused _ | Successor_intended _ | Successor_observed _ | Observer _ -> Ok refs) (Ok []) (P.events progress) in
  Ok (List.rev refs)

type no_verdict_cause = No_settled_report | Answer_format_moved

type observation =
  | Awaiting
  | Repair_required of string
  | No_execution
  | No_verdict of
      { first : string * Verifier_review_ending.t
      ; later : (string * Verifier_review_ending.t) list
      ; cause : no_verdict_cause
      }
  | Verdict of AR.review_result

type ended_call =
  { reference : reference
  ; ending : Verifier_review_ending.t
  ; settled : Agent.Execution_projection.settled_tool_invocation list
      (** Every tool call the execution settled, in settlement order. *)
  ; reports : Agent.Execution_projection.settled_tool_invocation list
  ; requested_reports : int
  }

type call_reading =
  | Call_awaiting
  | Call_unavailable of string
  | Call_repair of string
  | Call_ended of ended_call

(* Whether a settled call ran its tool and the tool answered successfully. A
   call the pre-execution gate refused, or one whose tool failed, did not. *)
let succeeded (call : Agent.Execution_projection.settled_tool_invocation) =
  call.attempt_admitted &&
  (match call.result with
   | Llm_provider.Types.ToolResult {outcome=Tool_succeeded;_} -> true
   | ToolResult {outcome=Tool_failed _;_} | Text _ | Thinking _ | ReasoningDetails _
   | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> false)

let is_read_only_lookup_attempt ~original
    (attempt : Agent.Execution_projection.unsettled_tool_attempt) =
  attempt.is_root_run
  && Option.is_some (Verification_authority_tools.of_tool_name attempt.tool_name)
  && List.mem attempt.tool_name (V.lookup_schemas original)

let classify_projection_error (error : Agent.Execution_projection.error) =
  let detail = Agent.Execution_projection.error_to_string error in
  match error with
  | Agent.Execution_projection.Locator_not_found _
  | Locator_not_top_level _
  | Semantic_failure _
  | Storage_failure
      ( Store_not_found
      | Corrupt_store _
      | Unsupported_store_version _ ) ->
    Call_repair detail
  | Invalid_limit _
  | Cursor_scope_mismatch
  | Cursor_ahead _
  | Storage_failure
      ( Invalid_store_argument _
      | Store_identity_failure _
      | Store_io_failure _
      | Store_codec_failure _
      | Store_initialization_incomplete
      | Store_initialization_conflict
      | Commit_authority_identity_changed
      | Commit_authority_regressed _
      | Unexpected_store_failure _ ) ->
    Call_unavailable detail

let classify_journal_error = function
  | Keeper_request_execution.Unavailable detail -> Call_unavailable detail
  | Locator_missing detail | Locator_corrupt detail -> Call_repair detail
  | Projection_error error -> classify_projection_error error

let read_call ~base_path ~original reference =
  match reference.execution with
  | Types_core.Official_session ->
    (* An official client's session runs inside the walk that opened it and
       reports only to that walk. It keeps no journal, so once the walk is over
       there is no report to read back and none can arrive. Its reviewer holds
       read-only lookups and the report tool, so it leaves no effect either. *)
    Call_ended {reference; ending = Verifier_review_ending.Unrecorded;
      settled = []; reports = []; requested_reports = 0}
  | Native_execution {call_id} ->
    match session_root ~base_path original with
    | Error detail -> Call_repair detail
    | Ok base_path ->
      (match
         Keeper_request_execution.reopen_typed
           ~base_path
           ~keeper_name:reference.keeper_name
           ~call_id
       with
       | Error error -> classify_journal_error error
       | Ok journal ->
         (match Keeper_request_execution.projection_typed journal with
          | Error error -> classify_journal_error error
          | Ok projection ->
            (* How the execution ended and which report calls it holds are read apart:
               a report the handler settled stays a report whatever ended the run.
               [Retire] means no admitted Tool attempt is left without a result, so a
               report call that was requested and holds no result never reached its
               handler. When an ended execution has [Operator_repair_required], it is
               non-effecting only if every unsettled admitted Tool attempt in the tree
               belongs directly to this root run and names a declared read-only lookup
               tool granted to this original ({!Verification_authority_tools.of_tool_name});
               an unsettled [report_review_verdict], ungranted tool, nested run, or empty
               unsettled list fails closed to [Call_repair]. The requests are counted
               from the recorded provider responses: an invocation is opened only when
               its tool is about to run, so a second report of the same response leaves
               no invocation when the run is cut after the first. *)
            let ended ~recovery ending =
              match Agent.Execution_projection.tool_invocations projection with
              | Error error -> classify_projection_error error
              | Ok invocations ->
                let settled_or_readonly =
                  match recovery, invocations.unsettled_attempts with
                  | Agent.Retire, [] -> true
                  | Agent.Retire, (_ :: _ as unsettled)
                  | Agent.Operator_repair_required Effect_outcome_unknown, (_ :: _ as unsettled) ->
                    List.for_all (is_read_only_lookup_attempt ~original) unsettled
                  | Agent.Operator_repair_required Effect_outcome_unknown, [] -> false
                in
                if not settled_or_readonly
                then Call_repair "original execution has an unsettled effect"
                else
                  let settled = invocations.settled in
                  let reports = List.filter
                    (fun (invocation : Agent.Execution_projection.settled_tool_invocation) ->
                       String.equal invocation.tool_name AR.report_tool_name) settled in
                  let requested_reports = List.length
                    (List.filter (String.equal AR.report_tool_name) invocations.requested_tool_names) in
                  Call_ended {reference; ending; settled; reports; requested_reports}
            in
            (match Agent.observe_execution projection with
             | Error error -> classify_projection_error error
             | Ok Agent.Execution_awaiting -> Call_awaiting
             | Ok (Execution_owner_lost recovery) ->
               ended ~recovery Verifier_review_ending.Owner_lost
             | Ok (Execution_terminal terminal) ->
               ended ~recovery:terminal.disposition.recovery
                 (match terminal.disposition.outcome with
                  | Agent.Terminal_succeeded -> Verifier_review_ending.Succeeded
                  | Terminal_failed -> Verifier_review_ending.Failed
                  | Terminal_cancelled -> Verifier_review_ending.Cancelled))))

let report_may_remain ~base_path ~original progress ~runtime_id =
  match references ~original progress with
  | Error _ -> true
  | Ok references ->
    List.exists
      (fun reference ->
         String.equal reference.runtime_id runtime_id
         &&
         match read_call ~base_path ~original reference with
         | Call_ended { reports = []; _ } -> false
         | Call_ended { reports = _ :: _; _ }
         | Call_awaiting | Call_unavailable _ | Call_repair _ -> true)
      references

let verdict_of_report (report : Agent.Execution_projection.settled_tool_invocation) =
  if not (succeeded report) then Error "report invocation has no successful handler settlement"
  else
    match AR.step_verdict_call AR.empty_verdict_call report.input with
    | _, AR.Verdict_recorded verdict -> Ok verdict
    | _, (Verdict_refused _ | Verdict_already_recorded _) ->
      Error "settled report does not satisfy the original verdict protocol"

(* What an attempt recorded before it reported. An official client's session
   keeps no call journal: what it read is not written anywhere, so it is
   counted and not listed. *)
type calls =
  { journaled : Agent.Execution_projection.settled_tool_invocation list list
      (** The settled calls of each recorded execution that keeps a journal, in
          the order the executions were recorded and the calls settled. *)
  ; unjournaled : int
      (** Recorded executions that keep no call journal. *)
  }

(* What the attempt read before it reported. An attempt with no recorded
   execution, one that has not ended and one that needs repair name their
   reason instead: a verdict is not described by the calls of a run that
   cannot be read whole. *)
let settled_calls ~base_path ~original progress =
  let* references = references ~original progress in
  match references with
  | [] -> Error "historical original has no durable execution locator"
  | _ :: _ ->
    List.fold_left (fun acc reference ->
      let* journaled, unjournaled = acc in
      match reference.execution with
      | Types_core.Official_session -> Ok (journaled, unjournaled + 1)
      | Native_execution _ ->
        (match read_call ~base_path ~original reference with
         | Call_ended call -> Ok (call.settled :: journaled, unjournaled)
         | Call_awaiting -> Error "original execution has not ended"
         | Call_unavailable detail -> Error detail
         | Call_repair detail -> Error detail)) (Ok ([], 0)) references
    |> Result.map (fun (journaled, unjournaled) ->
      { journaled = List.rev journaled; unjournaled })

let observe ~base_path ~original progress =
  let* references = references ~original progress in
  let readings = List.map (read_call ~base_path ~original) references in
  if List.exists
       (function Call_awaiting -> true | Call_unavailable _ | Call_repair _ | Call_ended _ -> false)
       readings
  then Ok Awaiting
  else
    match
      List.find_map
        (function
          | Call_unavailable detail -> Some detail
          | Call_awaiting | Call_repair _ | Call_ended _ -> None)
        readings
    with
    | Some detail -> Error detail
    | None ->
      (match
         List.find_map
           (function
             | Call_repair detail -> Some detail
             | Call_awaiting | Call_unavailable _ | Call_ended _ -> None)
           readings
       with
       | Some detail -> Ok (Repair_required detail)
       | None ->
         (match
            List.filter_map
              (function
                | Call_ended call -> Some call
                | Call_awaiting | Call_unavailable _ | Call_repair _ -> None)
              readings
          with
    | [] -> Ok No_execution
    | first :: later as ended ->
      let ending call = call.reference.runtime_id,call.ending in
      (* A report answers the answer format its original asked for. Once that
         format is no longer the review protocol, a report the run left
         behind is not read: the attempt ends as one without a verdict, and
         its next attempt asks with the current format. *)
      if not (String.equal (V.output_contract original) (V.canonical_output_contract ()))
      then Ok (No_verdict {first=ending first;later=List.map ending later;cause=Answer_format_moved})
      else
      (* A requested report that was never settled recorded nothing, and the
         walk asked the next slot after a call that settled none. So report
         calls are counted in the calls that settled one: there, another
         request shows the reviewer asked to report more than once. *)
      let reporting = List.filter (fun call ->
        match call.reports with [] -> false | _ :: _ -> true) ended in
      let settled = List.concat_map (fun call ->
        List.map (fun report -> call.reference,report) call.reports) reporting in
      let requested = List.fold_left (fun total call -> total + call.requested_reports) 0 reporting in
      match settled,requested with
      | [],_ -> Ok (No_verdict {first=ending first;later=List.map ending later;cause=No_settled_report})
      | [reference,report],1 ->
        (match verdict_of_report report with
         | Error detail -> Ok (Repair_required detail)
         | Ok verdict -> Ok (Verdict {
             AR.verdict=Some verdict;evaluator_runtime=reference.runtime_id;
             generator_runtime=V.generator_runtime original;evaluator_execution=None;
             gate=AR.Structured_tool;fallback_reason=None;retryable_runtimes=[];model_absent_runtimes=[]}))
      | [_],_ | _ :: _ :: _,_ ->
        Ok (Repair_required "original report history cannot establish one accepted verdict")))
