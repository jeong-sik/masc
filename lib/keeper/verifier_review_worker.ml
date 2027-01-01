(** Execute the exact retained review; authority and commitment stay on host. *)
module AR = Task.Anti_rationalization
module O = Verifier_review_owner
module V = Verifier_review_original
module Authority = Verification_authority_tools
module Progress = Lane_addon_request_progress
module Walk_result = Verifier_review_walk_result
module Change = Verifier_review_authority_change
open Result.Syntax

type error =
  | Original_not_found
  | Original_corrupt of string
  | Authority_unavailable of string
  | Grants_mismatch of string
  | Question_changed
  | Authority_changed of Change.t
  | Execution_pending of string
  | Execution_repair_required of string
  | Attempt_closed
  | Persistence_unavailable of string

type pending_diagnosis =
  | Pending_awaiting
  | Pending_observation_unavailable of string
  | Pending_repair_required of string
  | Pending_no_verdict
  | Pending_verdict

type pending_inspection =
  | Inspected_awaiting
  | Inspected_observation_unavailable of string
  | Inspected_repair_required of string
  | Inspected_no_reviewer_reached
  | Inspected_no_verdict of
      { endings : (string * Verifier_review_ending.t) list
      ; candidate_observations : Yojson.Safe.t list
      ; result : AR.review_result
      }
  | Inspected_verdict of AR.review_result

let distinct runtime_ids =
  List.fold_left
    (fun runtimes runtime_id ->
       if List.mem runtime_id runtimes then runtimes else runtimes @ [ runtime_id ])
    []
    runtime_ids

let candidate_observation (candidate : Walk_result.candidate) =
  `Assoc
    [ "fact", `String (Walk_result.certainty_label candidate.certainty)
    ; "runtime_id", `String candidate.runtime_id
    ; "error_category", `String candidate.error_category
    ]

(* The attempt's executions have ended ([endings], none when it recorded none)
   and hold no verdict to read. What its walk left says which runtimes may
   review the same original again. *)
let inspect_without_verdict ~original ~progress ~cause endings =
  match Walk_result.read progress, List.rev endings with
  | Error detail, _ -> Inspected_repair_required detail
  | Ok Walk_result.No_walk_result, [] -> Inspected_no_reviewer_reached
  | Ok Walk_result.No_walk_result, (last, _) :: _ ->
    Inspected_no_verdict
      { endings
      ; candidate_observations = []
      ; result =
          { AR.verdict = None
          ; evaluator_runtime = last
          ; generator_runtime = V.generator_runtime original
          ; evaluator_execution = None
          ; gate = AR.Evaluator_unavailable
          ; fallback_reason =
              Some
                (match cause with
                 | Verifier_review_execution.No_settled_report ->
                   "the review walk ended before it retained a result, and no execution reported a verdict"
                 | Answer_format_moved ->
                   "the review walk ended before it retained a result, and the original asked for an answer \
                    format this build no longer reads")
          ; retryable_runtimes = distinct (List.map fst endings)
          ; model_absent_runtimes = []
          }
      }
  | Ok (Walk_result.Walk_result { candidates; replies_without_report; result }), _ ->
    (match O.result_of_json result with
     | Error detail -> Inspected_repair_required detail
     | Ok walked ->
       (match walked.AR.verdict, walked.gate, walked.retryable_runtimes with
        | None, AR.Evaluator_unavailable, [] ->
          (* An execution can end or have no journal without having
             answered. Only a reply observation names a serving slot. *)
          let reply_observations =
            List.map (fun runtime_id ->
              Walk_result.reply_observation ~runtime_id AR.No_report_call)
              replies_without_report
          in
          let reviews_again =
            List.filter_map
              (fun (candidate : Walk_result.candidate) ->
                 match candidate.failure with
                 | AR.Reviews_again -> Some candidate.runtime_id
                 | Model_absent | Producer_must_act -> None)
              candidates
          in
          (* How an execution ended is recorded already. A candidate whose
             outcome is unknown and that left no execution has only this. *)
          let candidate_observations =
            List.filter_map
              (fun (candidate : Walk_result.candidate) ->
                 match candidate.certainty with
                 | AR.Outcome_unknown when List.mem_assoc candidate.runtime_id endings -> None
                 | Dispatch_unobserved | Outcome_unknown | Before_dispatch | Definite_refusal ->
                   Some (candidate_observation candidate))
              candidates
          in
          let candidate_observations = reply_observations @ candidate_observations in
          let retryable = replies_without_report @ reviews_again in
          let fallback_reason =
            match cause with
            | Verifier_review_execution.No_settled_report -> walked.AR.fallback_reason
            | Answer_format_moved ->
              Some
                "the original asked for an answer format this build no longer reads, so its reports were not read"
          in
          Inspected_no_verdict
            { endings
            ; candidate_observations
            ; result = { walked with AR.retryable_runtimes = distinct retryable; fallback_reason }
            }
        | (None | Some _), (AR.Evaluator_unavailable | Structured_tool | Invalid_verdict), _ ->
          Inspected_repair_required
            "retained walk result is not the refusal an unknown outcome leaves"))

let inspect_pending ~base_path retained =
  let original = O.original retained in
  let progress = O.progress retained in
  match Verifier_review_execution.references ~original progress with
  | Error detail -> Inspected_repair_required detail
  | Ok _ ->
    (match Verifier_review_execution.observe ~base_path ~original progress with
     | Error detail -> Inspected_observation_unavailable detail
     | Ok Verifier_review_execution.Awaiting -> Inspected_awaiting
     | Ok (Repair_required detail) -> Inspected_repair_required detail
     | Ok (Verdict result) -> Inspected_verdict result
     | Ok No_execution ->
       inspect_without_verdict ~original ~progress ~cause:Verifier_review_execution.No_settled_report []
     | Ok (No_verdict { first; later; cause }) ->
       inspect_without_verdict ~original ~progress ~cause (first :: later))

let diagnose_pending ~base_path retained =
  match inspect_pending ~base_path retained with
  | Inspected_awaiting -> Pending_awaiting
  | Inspected_observation_unavailable detail -> Pending_observation_unavailable detail
  | Inspected_repair_required detail -> Pending_repair_required detail
  | Inspected_no_reviewer_reached | Inspected_no_verdict _ -> Pending_no_verdict
  | Inspected_verdict _ -> Pending_verdict

let map_load_error = function
  | O.Not_found -> Original_not_found
  | O.Load_store_unavailable detail -> Persistence_unavailable detail
  | O.Corrupt_original detail -> Original_corrupt detail

let run_attempt_with ~advance_events ?prepare_observer_registration ?on_verdict ?on_tool_result ?(on_execution : AR.execution_observation -> unit = fun _ -> ()) ?sw ~store ~verification_id ~attempt
    ~installation_id ~package_id ~prepare_notes ~base_path ~prepare_authority ~provider_rest () =
  let expected_store = Lane_addon_store.create
    ~root:(Lane_addon_store.directory ~masc_dir:(Common.masc_dir_from_base_path ~base_path)) in
  let* () = if Lane_addon_store.root store = Lane_addon_store.root expected_store
    then Ok () else Error (Grants_mismatch "review execution workspace differs from its original owner store") in
  let* retained = O.load_retained ~store ~verification_id ~attempt
    ~installation_id ~package_id |> Result.map_error map_load_error in
  let original = O.original retained in
  let restored json = O.judgment_of_json ~original json
    |> Result.map fst |> Result.map_error (fun detail -> Original_corrupt detail) in
  let save record event = advance_events ~store record [event] |> Result.map_error map_load_error in
  let retain_judgment retained result =
    let* judgment = O.judgment_to_json ~original ~notes:(prepare_notes result) result
      |> Result.map_error (fun detail -> Original_corrupt detail) in
    let* events = match prepare_observer_registration with
      | None -> Ok [Progress.Judgment_retained judgment]
      | Some prepare ->
        let* receipt = prepare result |> Result.map_error (fun detail -> Original_corrupt detail) in
        Ok [Progress.Judgment_retained judgment;Progress.Observer
          (Lane_addon_request_receipt.Intended (Registration,receipt))] in
    advance_events ~store retained events |> Result.map_error map_load_error in
  let observe_pending retained =
    match inspect_pending ~base_path retained with
    | Inspected_awaiting ->
      Error (Execution_pending "original execution has no terminal observation")
    | Inspected_observation_unavailable detail -> Error (Persistence_unavailable detail)
    | Inspected_repair_required detail -> Error (Execution_repair_required detail)
    | Inspected_no_reviewer_reached ->
      let* _ = save retained (Progress.Refused
        { stage = Progress.Execution; evidence = O.no_reviewer_reached }) in
      Error Attempt_closed
    | Inspected_no_verdict { endings; candidate_observations; result } ->
      (* No execution left an effect open (only read-only granted lookups may
         be) and no report is read: none settled, or the original's answer
         format is no longer the review protocol. So this attempt produced no
         verdict and the refusal is definite. *)
      let evidence =
        `Assoc
          [ "schema", `String "verifier_review_refusal/v1"
          ; "certainty", `String "definite"
          ; ( "observations"
            , `List
                (candidate_observations
                 @ List.map
                     (fun (runtime_id, ending) ->
                        Verifier_review_ending.observation ~runtime_id ending)
                     endings) )
          ; "result", O.result_to_json result
          ]
      in
      let* _ = save retained (Progress.Refused { stage = Progress.Execution; evidence }) in
      Ok result
    | Inspected_verdict result ->
      let* _ = retain_judgment retained result in
      Ok result
  in
  (* The stage says which evidence a refusal holds: an execution refusal keeps
     the reviewer's exact result, that no reviewer was reached, or an explicit
     operator reconciliation, and a before-dispatch refusal keeps only what
     moved. *)
  let restore_refusal (refusal : Progress.refusal) = match refusal.stage, refusal.evidence with
    | Progress.Before_dispatch, evidence ->
      (match Change.of_json evidence with
       | Ok change -> Error (Authority_changed change)
       | Error detail -> Error (Original_corrupt detail))
    | Progress.Execution, evidence ->
      (match O.execution_refusal_of_json evidence with
       | Ok (O.Reviewer_refusal _ | O.Operator_reconciled _ | O.No_reviewer_reached) ->
         Error Attempt_closed
       | Error detail -> Error (Original_corrupt detail)) in
  let* result = match Progress.phase (O.progress retained) with
  | Progress.Judged json -> restored json
  | Committing commit | Commit_unknown (commit,_) | Finished commit | Conflicted (commit,_) ->
    restored commit.judgment
  | Rejected refusal | Subdividing (refusal,_) | Subdivided (refusal,_) -> restore_refusal refusal
  | Dispatch_pending _ ->
    (* An earlier run dispatched this attempt and left it. A verdict it holds is
       the answer. Without one the attempt is closed, and no reviewer was asked
       by this call. *)
    let* settled = observe_pending retained in
    (match settled.AR.verdict with
     | Some _ -> Ok settled
     | None -> Error Attempt_closed)
  | Captured | Admission_wait _ ->
  let* ()=match Progress.phase (O.progress retained) with
    | Admission_wait evidence -> O.validate_admission evidence |> Result.map_error (fun d -> Original_corrupt d)
    | Captured -> Ok ()
    | Dispatch_pending _ | Judged _ | Committing _ | Commit_unknown _ | Finished _ | Conflicted _
    | Rejected _ | Subdividing _ | Subdivided _ -> Error (Original_corrupt "reviewer admission state changed") in
  let* authority = prepare_authority () |> Result.map_error (fun detail -> Authority_unavailable detail) in
  let* () = if Authority.task_review_base_path authority = base_path then Ok ()
    else Error (Grants_mismatch "prepared authority belongs to another execution workspace") in
  let subject = Authority.task_review_subject authority in
  let req = V.review_request original in
  let lookup = Authority.task_review_lookup authority in
  let current = V.lookup_of_authority authority in
  (* The question digest covers the subject, workspace and submitted evidence.
     The authority digest covers the host ownership root, route, read
     authority and tool schemas. A frozen inventory observation is not lookup
     authority. *)
  let* () =
    if String.equal subject.id verification_id
      && String.equal subject.task_id req.AR.task_id
      && String.equal subject.worker req.agent_name
      && String.equal (V.question_binding original) current.V.question_digest
    then Ok () else Error Question_changed in
  let* () = Authority.validate_task_review authority
    |> Result.map_error (fun detail -> Authority_unavailable detail) in
  (* A retained attempt whose lookup authority or answer
     format is not the current one is refused before dispatch. The refusal
     keeps only what moved; the next attempt asks the same question with the
     current authority, so the old grants never reach a reviewer. *)
  let* moved = Change.between ~retained_authority:(V.authority_binding original)
      ~current_authority:current.V.authority_digest
      ~retained_format:(V.output_contract original) ~current_format:(V.canonical_output_contract ())
    |> Result.map_error (fun detail -> Original_corrupt detail) in
  let* () =
    match moved with
    | Some change ->
      let* _ = save retained (Progress.Refused {stage=Progress.Before_dispatch;evidence=Change.to_json change}) in
      Error (Authority_changed change)
    | None ->
      (* The same authority digest names the same tools, so other names mean
         the retained original disagrees with its own digest. *)
      if V.lookup_schemas original = current.V.granted_tools then Ok ()
      else Error (Original_corrupt "retained lookup tools differ from their authority digest") in

    let* dispatching = save retained Progress.Dispatch_intended in
    let current = ref dispatching in
    let report_remains = ref false in
    let execution_possible = ref false in
    let replies_without_report = ref [] in
    let observations = ref [] in
    let failed_candidates = ref [] in
    let execution_bound = ref false in
    (* The walk asks this once for each call whose outcome is unknown and stops
       at the first yes, so its answer is also what this attempt goes by. *)
    let report_may_remain ~runtime_id =
      let remains = Verifier_review_execution.report_may_remain ~base_path ~original
        (O.progress !current) ~runtime_id in
      if remains then report_remains := true;
      remains in
    let on_execution_observer = on_execution in
    let on_execution obs =
      on_execution_observer obs;
      match obs with
      | AR.Admission_refused -> observations := `Assoc ["fact",`String "admission_refused"] :: !observations
      | Reply_received {runtime_id;report} ->
        execution_possible := true;
        observations := Walk_result.reply_observation ~runtime_id report :: !observations;
        (match report with
         | AR.No_report_call -> replies_without_report := runtime_id :: !replies_without_report
         | Verdict_reported -> ())
      | Attempt_failed {runtime_id;certainty;error;failure} ->
        (match certainty with
          | AR.Dispatch_unobserved | Outcome_unknown | Definite_refusal -> execution_possible:=true
          | Before_dispatch -> ());
        let candidate={Walk_result.runtime_id;certainty;failure;
          error_category=Agent_core.Error.(category error |> category_label)} in
        observations := candidate_observation candidate :: !observations;
        failed_candidates := candidate :: !failed_candidates in
    let exception Retention_failed of error in
    let* keeper_name = Verifier_review_execution.keeper_name original
      |> Result.map_error (fun detail -> Original_corrupt detail) in
    let* session_root = Verifier_review_execution.session_root ~base_path original
      |> Result.map_error (fun detail -> Original_corrupt detail) in
    let execution_owner : AR.execution_owner = {
      keeper_name=Keeper_id.Keeper_name.to_string keeper_name;session_root;report_may_remain;
      on_execution_ready=(fun ~runtime_id ~execution ->
        let* evidence = Verifier_review_execution.capture ~original ~runtime_id ~execution in
        match save !current (Progress.Execution_observed (Waiting evidence)) with
        | Ok saved -> current:=saved; execution_bound:=true; Ok ()
        | Error _ -> Error "original execution ownership publication was not confirmed")} in
    let retain_result result =
      let json = O.result_to_json result in
      let event = match result.AR.verdict with
        | Some _ ->
          let judgment=O.judgment_to_json ~original ~notes:(prepare_notes result) result in
          (match judgment with Ok judgment -> Progress.Judgment_retained judgment
           | Error detail -> raise (Retention_failed (Original_corrupt detail)))
        (* The walk stopped at a call whose report may still be read and
           emptied its retry list, so each failed candidate's classification is
           kept beside the result. *)
        | None when !report_remains -> Progress.Execution_observed (Progress.Outcome_unknown
            (Walk_result.to_json ~candidates:(List.rev !failed_candidates)
              ~replies_without_report:(List.rev !replies_without_report) ~result:json))
        | None when not !execution_possible && not !execution_bound -> Progress.Admission_declined (`Assoc [
            "schema",`String "verifier_admission_refusal/v1";
            "observations",`List (List.rev !observations);"result",json])
        | None -> Progress.Refused {stage=Progress.Execution;evidence=`Assoc [
            "schema",`String "verifier_review_refusal/v1";"certainty",`String "definite";
            "observations",`List (List.rev !observations);"result",json]} in
      let events = match event,prepare_observer_registration with
        | Progress.Judgment_retained _,Some prepare ->
          (match prepare result with
           | Ok receipt -> [event;Progress.Observer
               (Lane_addon_request_receipt.Intended (Registration,receipt))]
           | Error detail -> raise (Retention_failed (Original_corrupt detail)))
        | _,None | (Transport_observed _ | Approval_intended _ | Approval_wait_retained _
          | Dispatch_intended | Admission_declined _ | Execution_observed _
          | Commit_intended _ | Commit_uncertain _
          | Commit_retry_observed _ | Commit_observed _ | Commit_conflicted _ | Refused _
          | Successor_intended _ | Successor_observed _ | Observer _),Some _ -> [event] in
      (match advance_events ~store !current events |> Result.map_error map_load_error with
       | Error error -> raise (Retention_failed error)
       | Ok saved -> current := saved);
      Option.iter (fun callback -> callback result) on_verdict in
    try
      (* A restored verdict never reaches this dispatch. A rejection is a
         completed review. A pending report still has an unknown outcome. *)
      let result =
        Otel_spans.with_span ~name:"verifier.run"
          ~attrs:[ "masc.verification.attempt", `Int attempt ] @@ fun _ ->
        let result =
          AR.review_rendered ~execution_owner ~generator_runtime:(V.generator_runtime original)
            ~system_prompt:(V.system_instructions original) ~on_execution ~on_verdict:retain_result
            ?on_tool_result ?sw ~prompt:(V.system_prompt_text original)
            ~lookup ~provider_rest ~base_path:(Authority.task_review_base_path authority) req
        in
        (match result.AR.verdict with
         | Some verdict ->
           Otel_spans.add_attrs
             ~attrs:[ "masc.verification.verdict", `String (AR.verdict_constructor_name verdict) ] ()
         | None when !report_remains ->
           Otel_spans.add_attrs ~attrs:[ "masc.verification.pending", `Bool true ] ()
         | None -> Otel_spans.mark_error ~error_type:(AR.gate_to_string result.gate));
        result
      in
      (match result.AR.verdict with
       | None when !report_remains -> observe_pending !current
       | None | Some _ -> Ok result)
    with
    | Retention_failed error -> Error error
    | exn when Llm_provider.Reserved_exn.contains_cancellation exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      Eio.Cancel.protect (fun () ->
        (* Reread after possible save cancellation: a saved judgment is kept,
           while a retained dispatch can only acquire uncertainty, not replay. *)
        match O.load_retained ~store ~verification_id ~attempt ~installation_id ~package_id with
        | Ok saved -> (match Progress.phase (O.progress saved) with
            | Dispatch_pending _ -> ignore (save saved (Progress.Execution_observed
                (Progress.Outcome_unknown Walk_result.cancelled)))
            | Captured | Admission_wait _ | Judged _ | Committing _ | Commit_unknown _
            | Finished _ | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ -> ())
        | Error _ -> ());
      Printexc.raise_with_backtrace exn backtrace
  in
  Ok (original, result)

let run_attempt = run_attempt_with ~advance_events:O.advance_events
module For_testing = struct
  let run_attempt = run_attempt_with
end
