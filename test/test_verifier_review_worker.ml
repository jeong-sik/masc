module AR = Masc.Task.Anti_rationalization
module V = Masc.Verifier_review_original
module O = Masc.Verifier_review_owner
module W = Masc.Verifier_review_worker
module A = Masc.Verification_authority_tools
module Store = Workspace_verification_store
module Workspace = Masc.Workspace
module Verification = Masc.Verification
module R = Masc.Verification_run_registry
module P = Masc.Lane_addon_request_progress
module Publication = Masc.Verifier_review_publication
module Host = Masc.Completion_authority_agent.For_testing
let host_installation = "masc.completion-authority"
let host_package = "masc.completion-authority.review"
let get = function Ok x -> x | Error detail -> Alcotest.fail detail
let retained = function Ok x -> x | Error _ -> Alcotest.fail "original retain failed"
let expect_superseded ~authority = function
  | Error detail -> Alcotest.(check string) "private helper preserves superseded refusal"
      ("original superseded by " ^ authority) detail
  | Ok () -> Alcotest.fail "superseded original was reported as committed"
let loaded = function Ok x -> x | Error _ -> Alcotest.fail "original load failed"
let installation_id = "masc.verifier"
let package_id = "masc.verifier.review"
let verification_id = "vrf-retained-review"
let producer = "review-fixture"
let task_id = "task-001"
let image : AR.evidence_image =
  { image_reference="artifact:shot.png";image_sha256="abc";image_bytes=1;
    image_media_type="image/png";image_body_base64="aGk=" }
let request : AR.review_request =
  {task_title="T";task_description="D";completion_notes="N";agent_name=producer;
   task_id;evidence_refs=[];evidence_images=[image]}
let question : AR.verdict_question =
  {completion_contract=None;required_evidence=[];evidence_posture=AR.Note_only;few_shot_block=""; confirmation = None}

let with_workspace_env f =
  let base_path = Filename.temp_dir "verifier-worker-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.clear_fs ();Fs_compat.remove_tree base_path;
    Config_dir_resolver.reset ()) (fun () ->
  Masc_test_deps.with_workspace base_path (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Workspace_core.default_config base_path in
      let store = Masc.Lane_addon_store.create ~root:(Filename.concat (Workspace_core.masc_dir config) "lane-addons") in
      f env config store)))

let with_workspace_runtime f =
  with_workspace_env (fun env config store -> f config store (Eio.Stdenv.clock env))

let with_workspace f = with_workspace_runtime (fun config store _clock -> f config store)

let authority ?(worker=producer) ?(items=[]) ?(verification_id=verification_id) config =
  let evidence_access = Store.Evidence_available {
    request={id=verification_id;task_id;worker;created_at=1.};items} in
  get (A.create_task_review ~config ~verification_id ~task_id ~producer:worker ~evidence_access
    |> Result.map_error Masc.Keeper_sandbox_remote_lane.unavailable_text)

let original ?(question=question) ?lookup_root authority attempt =
  let current = V.lookup_of_authority authority in
  let lookup = match lookup_root with
    | Some root -> {current with V.granted_root=root}
    | None -> current in
  get (V.prepare ~generator_runtime:None ~verification_id ~attempt ~question ~lookup request)

let retain store original = retained (O.retain ~store ~verification_id
  ~attempt:(V.attempt original) ~installation_id ~package_id original)
(* Only a new attempt identity prepares lookup authority, so a wake that
   restores the frontier fails here if it reaches for it. *)
let no_successor_lookup () = Error "this wake must not prepare lookup authority"
let next_attempt ?(lookup=no_successor_lookup) store =
  O.next_attempt ~store ~verification_id ~installation_id ~package_id ~lookup
let domain_notes result =
  Masc.Completion_authority_agent.For_testing.review_notes
    ~request:{Verification.id=verification_id;task_id;worker=producer;created_at=1.;output=`Null;criteria=[];origin_turn_ref=None;causal_origin=None}
    ~evidence_access:(Store.Evidence_available {
      request={id=verification_id;task_id;worker=producer;created_at=1.};items=[]})
    ~unread_images:[] ~result
    ~authority:(Masc_domain.System_llm_agent {
      agent_run_id=Masc.Completion_authority_agent.For_testing.authority_actor})

let run ?(package=package_id) ?on_execution store authority attempt =
  W.run_attempt ?on_execution ~prepare_notes:domain_notes ~store ~verification_id ~attempt ~installation_id ~package_id:package
    ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority) ~provider_rest:(fun _ -> AR.No_stated_rest) ()
  |> Result.map snd

(* What a sweep recovers. *)
let pending ~store ~installation_id ~package_id =
  Result.bind (O.all_pending_commits ~terminal_pending:Publication.needs_publication
    ~store ~installation_id ~package_id) (fun (recovery,malformed) ->
    Alcotest.(check int) "every retained record can be read" 0 malformed;
    match recovery with
    | O.{pending; unreadable=[]} -> Ok pending
    | {pending=_; unreadable=(_,error)::_} -> Error error)

let execution_observer ~clock ~started_at ~before ~original result =
  let outcome=match result.AR.verdict with
    | Some (Approve reason) -> R.Approved {reason}
    | Some (Reject { reason; flaws = _ }) -> R.Rejected {reason}
    | None -> Alcotest.fail "observed fixture must produce a verdict" in
  let request=V.review_request original in
  let expected : R.run = {
    verification_id=V.verification_id original;task_id=request.task_id;producer=request.agent_name;
    authority_kind=Masc.Verification_run_registry.authority_kind_of_completion_authority Publication.authority;
    authority_actor=Masc_domain.completion_authority_actor Publication.authority;
    started_at;status=R.Completed {outcome;evaluator_runtime=Some result.evaluator_runtime;
      elapsed_s=Eio.Time.now clock -. started_at;tools=[]}} in
  Publication.execution_receipt ~original ~result ~before ~expected

let run_observed ?on_verdict ~clock ~task ~store ~installation_id ~package_id original authority =
  let started_at=Eio.Time.now clock in
  W.run_attempt ?on_verdict ~prepare_notes:domain_notes
    ~prepare_observer_registration:(execution_observer ~clock ~started_at
      ~before:task.Masc_domain.task_status ~original)
    ~store ~verification_id:(V.verification_id original) ~attempt:(V.attempt original)
    ~installation_id ~package_id ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority) ~provider_rest:(fun _ -> AR.No_stated_rest) ()
  |> Result.map snd

let with_reviewer reviewer f =
  let previous = Atomic.get AR.run_llm_reviewer_fn in
  let slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
  Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous;
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn slots) (fun () ->
    Atomic.set AR.run_llm_reviewer_fn reviewer;
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Ok ["fixture-reviewer",Types_core.Catalog_slot]); f ())

let test_worker_returns_its_loaded_original () = with_workspace (fun config store ->
  let a=authority config in
  let first=original a 0 in
  retain store first;
  let earlier=loaded (O.load_for_destination ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
  let second=get (V.prepare ~generator_runtime:None ~verification_id ~attempt:0 ~question
    ~lookup:(V.lookup_of_authority a) {request with task_title="replacement original"}) in
  let replacement_store=Masc.Lane_addon_store.create
    ~root:(Filename.concat (Workspace_core.masc_dir config) "replacement-lane-addons") in
  retain replacement_store second;
  let request_id=get (O.attempt_request_id ~verification_id ~attempt:0) in
  let scope="verifier-reviews" in
  let replacement=match get (Masc.Lane_addon_store.load_tool_request_owner
      replacement_store ~scope ~request_id) with
    | Some value -> value | None -> Alcotest.fail "replacement owner missing" in
  let digest=get (V.digest second) in
  let body=match get (Masc.Lane_addon_store.load_tool_request_body
      replacement_store ~scope ~request_digest:digest) with
    | Some value -> value | None -> Alcotest.fail "replacement body missing" in
  (* A private fixture replaces the owner after a separate read. This exercises
     the identity returned by the worker; it does not claim an owner swap is a
     supported production transition. *)
  get (Masc.Lane_addon_store.save_tool_request_body store ~scope ~request_digest:digest body);
  get (Masc.Lane_addon_store.save_tool_request_owner store ~scope ~request_id replacement);
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    Alcotest.(check string) "worker sends its own loaded prompt" (V.system_prompt_text second) prompt;
    Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "checked replacement")}) (fun () ->
    match W.run_attempt ~prepare_notes:domain_notes ~store ~verification_id ~attempt:0
      ~installation_id ~package_id ~base_path:config.base_path ~prepare_authority:(fun () -> Ok a)
      ~provider_rest:(fun _ -> AR.No_stated_rest) () with
    | Error _ -> Alcotest.fail "replacement original did not run"
    | Ok (reviewed,result) ->
      Alcotest.(check bool) "separate earlier read names a different original" true
        (get (V.digest earlier) <> get (V.digest reviewed));
      Alcotest.(check bool) "worker returns exactly the original it reviewed" true
        (Yojson.Safe.equal (V.to_json second) (V.to_json reviewed));
      let saved=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
      (match P.phase (O.progress saved) with
       | Judged judgment ->
         let retained_result,_=get (O.judgment_of_json ~original:reviewed judgment) in
         Alcotest.(check bool) "returned result is bound to that retained judgment" true
           (Yojson.Safe.equal (O.result_to_json result) (O.result_to_json retained_result))
       | Captured | Admission_wait _ | Dispatch_pending _ | Committing _ | Commit_unknown _
       | Finished _ | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ ->
         Alcotest.fail "worker did not retain its judgment")))

let test_frozen_prompt_media_and_lookup () = with_workspace (fun config store ->
  let a = authority config in
  (* A frozen inventory observation remains valid after admission stops doing
     that inventory. Grants are bound by the complete authority digest. *)
  let first = original ~lookup_root:(AR.Producer_tree ["old-observed-checkout"]) a 0 in
  retain store first;
  let before = Prompt_registry.resolve_prompt Prompt_names.verification in
  let system_before=Prompt_registry.resolve_prompt Prompt_names.verification_system in
  let restore name before = match before.Prompt_registry.override_value with
    | None -> Prompt_registry.clear_prompt_override name
    | Some text -> ignore (get (Prompt_registry.set_override name text)) in
  Fun.protect ~finally:(fun () -> restore Prompt_names.verification before;
    restore Prompt_names.verification_system system_before) (fun () ->
    get (Prompt_registry.set_override Prompt_names.verification (before.effective ^ "\nChanged after retention."));
    get (Prompt_registry.set_override Prompt_names.verification_system (system_before.effective ^ "\nSystem changed after retention."));
    let root = Store.producer_host_root ~base_path:config.Workspace.base_path ~producer in
    Fs_compat.mkdir_p root;
    Out_channel.with_open_bin (Filename.concat root "receipt.txt") (fun out -> output_string out "retained evidence");
    let identity = get (Runtime_response_identity.make ~execution_id:"retained-execution"
      ~actor:"reviewer" ~runtime_id:"fixture-reviewer" ~response_id:"accepted-response"
      ~provider_id:"fixture-provider" ~model_id:"fixture-model" ~tool_use_id:"verdict-call"
      ~provider_turn:2 ~source_tool_use_ordinal:0) in
    let calls = ref 0 in
    let verdicts = ref [] in
    Otel_spans.with_test_event_emitter ~enabled:true ~emit_event:(fun ~name:_ ~attrs:_ -> ())
      ~emit_attrs:(fun ~attrs ->
        match List.assoc_opt "masc.verification.verdict" attrs with
        | Some (`String verdict) -> verdicts := verdict :: !verdicts
        | Some _ | None -> ()) @@ fun () ->
    with_reviewer (fun ~base_path ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
        ?system_prompt ?goal_blocks ~report_tool_schema:_ ~lookup ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
      incr calls;
      Alcotest.(check string) "original workspace reaches reviewer" config.base_path base_path;
      Alcotest.(check string) "exact stored prompt reaches reviewer" (V.system_prompt_text first) prompt;
      Alcotest.(check (option string)) "exact original system instructions reach reviewer"
        (Some (V.system_instructions first)) system_prompt;
      let expected = Agent_core.Types.image_block ~media_type:image.image_media_type
        ~source:(Agent_core.Types.Stored
          (Agent_core.History.stored_of_raw (Base64.decode_exn image.image_body_base64))) in
      Alcotest.(check bool) "original media reaches reviewer" true (goal_blocks=Some [Agent_core.Types.text_block prompt;expected]);
      (match lookup.AR.dispatch ~name:"tool_read_file" ~args:(`Assoc ["file_path",`String "receipt.txt"]) with
       | Tool_result.Completed payload ->
         Alcotest.(check bool) "successful owned lookup retains shared evidence projection" true
           (Yojson.Safe.Util.member "evidence_lookup_succeeded" payload.data = `Bool true)
       | Tool_result.Failed _ | Tool_result.Deferred _ -> Alcotest.fail "owned evidence read failed");
      Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=Some identity;verdict=Some (AR.Approve "checked")})
      (fun () -> match run store a 0 with
       | Ok {AR.verdict=Some (Approve "checked");evaluator_execution;_} ->
         Alcotest.(check bool) "actual winning response identity survives fresh review" true
           (evaluator_execution=Some identity);
         (match run store a 0 with
          | Ok result -> Alcotest.(check bool) "retained result preserves exact winning response" true
              (result.evaluator_execution=Some identity)
          | Error _ -> Alcotest.fail "retained winner did not restore");
         Alcotest.(check int) "restore does not replay provider" 1 !calls;
         Alcotest.(check (list string)) "only the actual review reports a verdict"
           [AR.verdict_constructor_name (AR.Approve "checked")] !verdicts
       | Ok _ | Error _ -> Alcotest.fail "retained review did not return the structured verdict")))

let test_refusals_dispatch_nothing () = with_workspace (fun config store ->
  let a = authority config in
  let calls = ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
      incr calls;Alcotest.fail "refused review dispatched") (fun () ->
    (match run store a 0 with Error W.Original_not_found -> () | _ -> Alcotest.fail "missing original accepted");
    retain store (original a 0);
    (match run ~package:"another-package" store a 0 with
     | Error (W.Original_corrupt _) -> () | _ -> Alcotest.fail "different destination accepted");
    let changed = authority ~items:[Store.Evidence_note "different captured evidence"] config in
    (match run store changed 0 with
     | Error W.Question_changed -> () | _ -> Alcotest.fail "changed snapshot accepted");
    let another = authority ~worker:"another-producer" config in
    (match run store another 0 with
     | Error W.Question_changed -> () | _ -> Alcotest.fail "another producer accepted");
    with_workspace (fun other_config _ ->
      let elsewhere = authority other_config in
      match run store elsewhere 0 with
      | Error (W.Grants_mismatch _) -> () | _ -> Alcotest.fail "another workspace accepted");
    Alcotest.(check int) "no refused path dispatches a reviewer" 0 !calls;
    (* Another question is not an authority change: nothing is refused and no
       next attempt may ask it. *)
    (match P.phase (O.progress (loaded (O.load_retained ~store ~verification_id ~attempt:0
       ~installation_id ~package_id))) with
     | P.Captured -> () | _ -> Alcotest.fail "another question left a refusal");
    Alcotest.(check int) "another question opens no next attempt" 0 (loaded (next_attempt store))))

module Change = Masc.Verifier_review_authority_change

(* An attempt retained for the same question under another lookup authority
   or answer format, as an earlier build or tool description left it. *)
let stale_digest = String.make 64 'b'
let with_output_contract contract original =
  match V.to_json original with
  | `Assoc fields -> get (V.of_json (`Assoc (List.map (fun (key,value) ->
      if String.equal key "output_contract" then key,`String contract else key,value) fields)))
  | _ -> Alcotest.fail "original fixture is not an object"
let stale_original ?(authority_moved=true) ?contract a =
  let current = V.lookup_of_authority a in
  let lookup = if authority_moved then {current with V.authority_digest=stale_digest} else current in
  let first = get (V.prepare ~generator_runtime:None ~verification_id ~attempt:0 ~question ~lookup request) in
  match contract with None -> first | Some contract -> with_output_contract contract first
let before_dispatch_refusal store attempt =
  match P.phase (O.progress (loaded (O.load_retained ~store ~verification_id ~attempt
    ~installation_id ~package_id))) with
  | P.Rejected {stage=P.Before_dispatch;evidence} -> get (Change.of_json evidence)
  | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _ | Commit_unknown _
  | Finished _ | Conflicted _ | Rejected {stage=P.Execution;_} | Subdividing _ | Subdivided _ ->
    Alcotest.fail "the moved attempt left no before-dispatch refusal"
(* The change a retained attempt holding [retained_authority] and
   [retained_format] meets under the current authority. *)
let expected_change ~retained_authority ~retained_format (current : V.lookup) =
  match Change.between ~retained_authority ~current_authority:current.V.authority_digest
      ~retained_format ~current_format:(V.canonical_output_contract ()) with
  | Ok (Some change) -> change
  | Ok None | Error _ -> Alcotest.fail "the change fixture moved nothing"

let test_moved_authority_is_refused_and_asked_again () = with_workspace (fun config store ->
  let a=authority config in
  let current=V.lookup_of_authority a in
  retain store (stale_original a);
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;
    Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "asked again")}) (fun () ->
    let moved=expected_change ~retained_authority:stale_digest
      ~retained_format:(V.canonical_output_contract ()) current in
    (match run store a 0 with
     | Error (W.Authority_changed change) ->
       Alcotest.(check bool) "the refusal names the moved authority" true (change=moved)
     | Ok _ | Error _ -> Alcotest.fail "a moved authority reached the retained attempt");
    Alcotest.(check int) "the refused attempt reaches no reviewer" 0 !calls;
    Alcotest.(check bool) "the refusal keeps only what moved" true (before_dispatch_refusal store 0=moved);
    (match run store a 0 with
     | Error (W.Authority_changed change) ->
       Alcotest.(check bool) "a restored refusal names the same change" true (change=moved)
     | Ok _ | Error _ -> Alcotest.fail "a restored refusal dispatched");
    Alcotest.(check int) "the walk opens the next attempt" 1
      (loaded (next_attempt ~lookup:(fun () -> Ok current) store));
    (match run store a 1 with
     | Ok {AR.verdict=Some (Approve "asked again");_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "the next attempt did not ask with the current authority");
    Alcotest.(check int) "only the next attempt reaches a reviewer" 1 !calls))

let test_moved_answer_format_takes_the_same_path () =
  let old_contract="Answer with the report format of an earlier build." in
  List.iter (fun (authority_moved,label) -> with_workspace (fun config store ->
    let a=authority config in
    let current=V.lookup_of_authority a in
    retain store (stale_original ~authority_moved ~contract:old_contract a);
    let expected=expected_change ~retained_format:old_contract current
      ~retained_authority:(if authority_moved then stale_digest else current.V.authority_digest) in
    let calls=ref 0 in
    with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
        ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
      incr calls;
      Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;
        verdict=Some (AR.Approve "asked in the current format")}) (fun () ->
      (match run store a 0 with
       | Error (W.Authority_changed change) -> Alcotest.(check bool) label true (change=expected)
       | Ok _ | Error _ -> Alcotest.fail "a moved answer format reached the retained attempt");
      Alcotest.(check int) "the refused attempt reaches no reviewer" 0 !calls;
      Alcotest.(check bool) "the refusal keeps the same change" true (before_dispatch_refusal store 0=expected);
      Alcotest.(check int) "the walk opens the next attempt" 1
        (loaded (next_attempt ~lookup:(fun () -> Ok current) store));
      let next=loaded (O.load_for_destination ~store ~verification_id ~attempt:1 ~installation_id ~package_id) in
      Alcotest.(check string) "the next attempt asks for the current answer format"
        (V.canonical_output_contract ()) (V.output_contract next);
      (match run store a 1 with
       | Ok {AR.verdict=Some (Approve "asked in the current format");_} -> ()
       | Ok _ | Error _ -> Alcotest.fail "the next attempt did not ask in the current answer format");
      Alcotest.(check int) "only the next attempt reaches a reviewer" 1 !calls)))
    [false,"only the answer format moved";true,"the authority and the answer format moved"]

let test_known_retry_asks_the_same_question_again () = with_workspace (fun config store ->
  let a=authority config in
  let current ()=Ok (V.lookup_of_authority a) in
  let next ()=loaded (next_attempt ~lookup:current store) in
  (* Attempt 0 keeps a lookup root the host no longer grants, so a successor
     that copied its parent would carry that root and its prompt. *)
  let first=original ~lookup_root:(AR.Producer_tree ["old-observed-checkout"]) a (next ()) in
  retain store first;
  Alcotest.(check int) "wake without terminal retry keeps original" 0 (next ());
  let prompts=ref [] in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error () ->
    prompts := prompt :: !prompts;
    if List.length !prompts=1 then (
      let error=Agent_core.Error.Api (Agent_core.Error.Retry.RateLimited
        {retry_after=None;message="definite complete HTTP refusal"}) in
      on_runtime_attempt_error ~runtime_id:"fixture-reviewer" ~attempt:0
        ~dispatch:Runtime_attempt_dispatch.Dispatched error; Error error)
    else Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "retry checked")}) (fun () ->
    (match run store a 0 with Ok {AR.verdict=None;retryable_runtimes=_::_;_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "known transient did not retain retry authority");
    let retry=next () in
    Alcotest.(check int) "explicit terminal transition produces one linked successor" 1 retry;
    Alcotest.(check int) "another wake reuses the same successor" retry (next ());
    let second=loaded (O.load_for_destination ~store ~verification_id ~attempt:retry ~installation_id ~package_id) in
    Alcotest.(check bool) "the successor asks the first question" true (V.is_successor_of ~parent:first second);
    Alcotest.(check bool) "the successor takes the root granted now" true
      (V.lookup_root second=(V.lookup_of_authority a).V.granted_root);
    let expected=match V.successor ~lookup:(V.lookup_of_authority a) first with
      | Ok child -> child | Error _ -> Alcotest.fail "successor fixture failed" in
    Alcotest.(check bool) "the successor asks the first question with the current authority" true
      (V.to_json second=V.to_json expected);
    (match run store a retry with Ok {AR.verdict=Some (Approve "retry checked");_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "safe linked retry failed");
    ignore (loaded (run store a retry));
    Alcotest.(check (list string)) "each attempt sends its own prompt and a restored judgment sends none"
      [V.system_prompt_text first;V.system_prompt_text second] (List.rev !prompts);
    Alcotest.(check bool) "the retry prompt is rendered again for the current root" false
      (String.equal (V.system_prompt_text first) (V.system_prompt_text second));
    Alcotest.(check int) "judgment is not another retry authorization" retry (next ())))

let test_bound_scope_before_dispatch_failure_has_safe_retry () = with_workspace (fun config store ->
  let a=authority config in
  retain store (original a 0);
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error () ->
    let owner=match execution_owner with Some owner -> owner | None -> Alcotest.fail "original owner missing" in
    get (owner.AR.on_execution_ready ~runtime_id:"fixture-reviewer" ~execution:Types_core.Official_session);
    let error=Agent_core.Error.Api (Agent_core.Error.Retry.NetworkError
      {message="connection failed before dispatch";kind=Llm_provider.Http_error.Connection_refused}) in
    on_runtime_attempt_error ~runtime_id:"fixture-reviewer" ~attempt:0
      ~dispatch:Runtime_attempt_dispatch.Rejected_before_dispatch error;
    Error error) (fun () ->
    (match run store a 0 with
     | Ok {AR.verdict=None;retryable_runtimes=_::_;_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "confirmed scope plus known no-effect refusal was stranded");
    let next=loaded (next_attempt ~lookup:(fun () -> Ok (V.lookup_of_authority a)) store) in
    Alcotest.(check int) "only a definite typed refusal authorizes the linked successor" 1 next))

(* task-4954 (2026-12-14): a slot that answered without calling the report
   tool was dropped from the retry, so the review waited for another slot's
   reset. The retained refusal now names it and keeps how it ended. *)
let test_an_answer_without_a_report_opens_a_linked_retry () = with_workspace (fun config store ->
  let a=authority config in
  retain store (original a 0);
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;
    Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;
      verdict=(if !calls=1 then None else Some (AR.Approve "second look"))}) (fun () ->
    (match run store a 0 with
     | Ok {AR.verdict=None;retryable_runtimes=["fixture-reviewer"];_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "an answer without a report left no retry");
    let next=loaded (next_attempt ~lookup:(fun () -> Ok (V.lookup_of_authority a)) store) in
    Alcotest.(check int) "the retained refusal authorizes one linked successor" 1 next;
    (match run store a next with
     | Ok {AR.verdict=Some (Approve "second look");_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "the linked retry did not reach the slot again");
    Alcotest.(check int) "the same slot was asked twice" 2 !calls))

(* The walk records a call before its request goes out. A walk without an owner
   records nothing. *)
let record_call ~execution_owner ~runtime_id execution =
  Option.iter (fun owner -> get (owner.AR.on_execution_ready ~runtime_id ~execution)) execution_owner

(* An official client goes away in the middle of its review. Its session reports
   to nobody any more, so there is nothing to wait for. *)
let with_lost_client ~slots f = with_workspace (fun config store ->
  let a=authority config in retain store (original a 0);
  let calls=ref [] in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error () ->
    calls:=evaluator_runtime :: !calls;
    record_call ~execution_owner ~runtime_id:evaluator_runtime Types_core.Official_session;
    if String.equal evaluator_runtime "lost-client" then (
      let error=Keeper_internal_error.core_error_of_masc_internal_error
        (Runtime_connection_closed {runtime_id=evaluator_runtime;detail="stdout closed";turn_accepted=true}) in
      on_runtime_attempt_error ~runtime_id:evaluator_runtime ~attempt:0
        ~dispatch:Runtime_attempt_dispatch.Dispatched error;
      Error error)
    else Ok {AR.selected_runtime_id=evaluator_runtime;evaluator_execution=None;
      verdict=Some (AR.Approve "checked by the next slot")}) (fun () ->
      Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
        (fun () -> Ok (List.map (fun slot -> slot,Types_core.Cli_slot) slots));
      f a store calls))

let test_a_lost_client_hands_over_to_the_next_slot () =
  with_lost_client ~slots:["lost-client";"next-client"] (fun a store calls ->
    (match run store a 0 with
     | Ok {AR.verdict=Some (Approve "checked by the next slot");evaluator_runtime="next-client";_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "the next slot did not answer the review the client left");
    Alcotest.(check (list string)) "both slots are asked once, in one attempt"
      ["lost-client";"next-client"] (List.rev !calls))

let test_a_lone_lost_client_is_named_for_a_retry () =
  with_lost_client ~slots:["lost-client"] (fun a store calls ->
    (match run store a 0 with
     | Ok {AR.verdict=None;retryable_runtimes=["lost-client"];_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "no retry follows a client that went away");
    (match run store a 0 with Error W.Attempt_closed -> ()
     | Ok _ | Error _ -> Alcotest.fail "a closed attempt answered a later wake");
    Alcotest.(check int) "the later wake asks no reviewer for the closed attempt" 1 (List.length !calls);
    Alcotest.(check int) "the next attempt asks" 1
      (loaded (next_attempt ~lookup:(fun () -> Ok (V.lookup_of_authority a)) store)))

let test_a_cancelled_review_is_closed_by_the_next_wake () = with_workspace (fun config store ->
  let a=authority config in retain store (original a 0);
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;
    raise (Eio.Cancel.Cancelled Exit)) (fun () ->
      (try ignore (run store a 0);Alcotest.fail "cancellation swallowed"
       with Eio.Cancel.Cancelled _ -> ());
      (match run store a 0 with Error W.Attempt_closed -> ()
       | Ok _ | Error _ -> Alcotest.fail "a cancelled attempt answered a later wake");
      Alcotest.(check int) "closing the attempt asks no reviewer" 1 !calls;
      Alcotest.(check int) "the next attempt asks" 1
        (loaded (next_attempt ~lookup:(fun () -> Ok (V.lookup_of_authority a)) store))))

let task_in_backlog config =
  let backlog=get (Workspace_backlog.read_backlog_r config) in
  match List.find_opt (fun (task:Masc_domain.task) -> task.id=task_id) backlog.tasks with
  | Some task -> task | None -> Alcotest.fail "domain fixture task missing"

let prepare_domain config =
  ignore (Workspace_core.init config ~agent_name:None);
  ignore (Masc_test_deps.add_task config ~title:"T" ~description:"D" ~priority:1);
  let backlog=get (Workspace_backlog.read_backlog_r config) in
  Workspace_core.write_backlog config {backlog with tasks=List.map (fun (task:Masc_domain.task) ->
    {task with task_status=Masc_domain.AwaitingVerification {assignee=producer;
      started_at="2026-10-23T00:00:00Z";submitted_at="2026-10-23T00:01:00Z";verification_id}}) backlog.tasks};
  task_in_backlog config

let test_wrapped_cancellation_closes_actual_host_run () =
  with_workspace_runtime (fun config store clock ->
    Eio.Switch.run (fun sw ->
      let task = prepare_domain config in
      let output =
        `Assoc
          [ "completion_note", `String "review cancellation fixture"
          ; "evidence_refs", `List []
          ; "required_artifacts", `List []
          ; ( "submitted_evidence"
            , `List
                [ Store.submitted_evidence_item_to_yojson
                    (Store.Evidence_note "fixture evidence") ] )
          ]
      in
      ignore (get (Verification.create_request ~base_path:config.base_path ~task_id
        ~worker:producer ~request_id:verification_id ~criteria:[] ~output ()));
      let path = Filename.concat (Workspace_core.masc_dir config) "wrapped-cancel-runs.jsonl" in
      let registry = R.replay path in
      let cancelled = Fun.Finally_raised (Eio.Cancel.Cancelled Exit) in
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error:_ () -> raise cancelled)
        (fun () ->
          match Host.process_original_once ~registry ~config ~sw ~clock ~task
            ~assignee:producer ~verification_id with
          | exception exn when exn == cancelled -> ()
          | exception exn -> raise exn
          | Ok () | Error _ -> Alcotest.fail "wrapped cancellation did not propagate");
      (match R.get (R.replay path) ~verification_id with
       | Some { status = R.Completed { outcome = Review_cancelled _; _ }; _ } -> ()
       | Some _ | None -> Alcotest.fail "wrapped cancellation did not close the durable run");
      let saved = loaded (O.load_retained ~store ~verification_id ~attempt:0
        ~installation_id:host_installation ~package_id:host_package) in
      Alcotest.(check bool) "retained dispatch records uncertainty" true
        (List.exists
           (function P.Execution_observed (P.Outcome_unknown _) -> true | _ -> false)
           (P.events (O.progress saved)))))
;;

(* A Task rejected with flaws a and b, then with a and c, which did not
   shrink: the review site asks the next review to confirm the baseline a, b,
   with a in its newest words, and the new flaw c. The retained question and
   the prompt the reviewer is sent both carry them. *)
let test_the_review_site_asks_to_confirm_the_task_flaws () =
  with_workspace_runtime (fun config store clock ->
    Eio.Switch.run (fun sw ->
      ignore (prepare_domain config);
      let flaws named =
        match
          Rejection_flaws.of_list
            (List.map (fun (id, description) -> { Rejection_flaws.id; description }) named)
        with
        | Ok flaws -> flaws
        | Error refusal -> Alcotest.fail (Rejection_flaws.refusal_to_string refusal)
      in
      let reject rows verification_id named =
        fst
          (get
             (Flaw_rejection_chain.append rows ~verification_id
                ~authority:(Masc_domain.System_llm_agent { agent_run_id = Host.authority_actor })
                ~flaws:(flaws named) ~rejected_at:"2026-12-17T00:00:00Z"))
      in
      let rows =
        reject
          (reject [] "vrf-earlier-1"
             [ "a", "the title covers the figure"; "b", "the table has no source" ])
          "vrf-earlier-2"
          [ "a", "the title still covers the figure"; "c", "a number has no unit" ]
      in
      let backlog = get (Workspace_backlog.read_backlog_r config) in
      Workspace_core.write_backlog config
        { backlog with
          tasks =
            List.map
              (fun (task : Masc_domain.task) -> { task with flaw_rejections = rows })
              backlog.tasks
        };
      let task = task_in_backlog config in
      let output =
        `Assoc
          [ "completion_note", `String "confirmation fixture"
          ; "evidence_refs", `List []
          ; "required_artifacts", `List []
          ; ( "submitted_evidence"
            , `List
                [ Store.submitted_evidence_item_to_yojson
                    (Store.Evidence_note "fixture evidence") ] )
          ]
      in
      ignore (get (Verification.create_request ~base_path:config.base_path ~task_id
        ~worker:producer ~request_id:verification_id ~criteria:[] ~output ()));
      let registry =
        R.replay (Filename.concat (Workspace_core.masc_dir config) "confirmation-runs.jsonl")
      in
      let prompts = ref [] in
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
           prompts := prompt :: !prompts;
           Ok { AR.selected_runtime_id = "fixture-reviewer"; evaluator_execution = None;
                verdict = Some (AR.Approve "checked") })
        (fun () ->
           get (Host.process_original_once ~registry ~config ~sw ~clock ~task
             ~assignee:producer ~verification_id));
      let expected_baseline =
        [ "a", "the title still covers the figure"; "b", "the table has no source" ]
      in
      let expected_new = [ "c", "a number has no unit" ] in
      let named flaws =
        List.map (fun (flaw : Rejection_flaws.flaw) -> flaw.id, flaw.description) flaws
      in
      let saved = loaded (O.load_retained ~store ~verification_id ~attempt:0
        ~installation_id:host_installation ~package_id:host_package) in
      (match (V.question (O.original saved)).confirmation with
       | None -> Alcotest.fail "the review site asked nothing to confirm"
       | Some { Flaw_rejection_chain.baseline; new_flaws } ->
         Alcotest.(check (list (pair string string))) "the baseline" expected_baseline
           (named (Rejection_flaws.to_list baseline));
         Alcotest.(check (list (pair string string))) "the new flaws" expected_new
           (named new_flaws));
      match !prompts with
      | [ prompt ] ->
        List.iter
          (fun (id, description) ->
             let line =
               Yojson.Safe.to_string
                 (Rejection_flaws.flaw_to_yojson { Rejection_flaws.id; description })
             in
             Alcotest.(check bool) ("the reviewer reads flaw " ^ id) true
               (Astring.String.is_infix ~affix:line prompt))
          (expected_baseline @ expected_new)
      | prompts -> Alcotest.failf "the reviewer was asked %d times" (List.length prompts)))
;;

let test_actual_host_commit_restart () = with_workspace_runtime (fun config store clock ->
  let task=prepare_domain config in
  let a=authority config in let first=original a 0 in retain store first;
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "checked")}) (fun () ->
    let result=loaded (run_observed ~clock ~task ~store ~installation_id ~package_id first a) in
    let notes=domain_notes result in
    get (Masc.Completion_authority_agent.For_testing.commit_original ~config ~task ~store ~attempt:0
      ~installation_id ~package_id ~verification_id);
    ignore (loaded (run store a 0));
    get (Masc.Completion_authority_agent.For_testing.commit_original ~config ~task:(task_in_backlog config)
      ~store ~attempt:0 ~installation_id ~package_id ~verification_id);
    Alcotest.(check int) "success and full restart use one model" 1 !calls;
    match (task_in_backlog config).Masc_domain.task_status with
    | Done {notes=Some saved;_} -> Alcotest.(check string) "domain retained exact original notes" notes saved
    | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Done _ | Cancelled _ ->
      Alcotest.fail "actual host did not confirm the verdict"))

(* A rejection leaves the Task nonterminal and the producer edits its handoff
   right after. The commit must read back as applied from the rejection relation
   the domain commit wrote, not from handoff fields the producer may change. *)
let test_reject_commit_is_confirmed_by_its_relation () = with_workspace_runtime (fun config store clock ->
  let task=prepare_domain config in
  let a=authority config in let first=original a 0 in retain store first;
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Reject { reason = "repair needed"; flaws = None })}) (fun () ->
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id ~package_id first a));
    get (Host.commit_original ~config ~task ~store ~attempt:0 ~installation_id ~package_id
      ~verification_id);
    (match (task_in_backlog config).Masc_domain.task_status with
     | InProgress {assignee;_} -> Alcotest.(check string) "rejection returns the Task to its producer" producer assignee
     | Todo | Claimed _ | AwaitingVerification _ | Done _ | Cancelled _ -> Alcotest.fail "rejection was not applied");
    let backlog=get (Workspace_backlog.read_backlog_r config) in
    Workspace_core.write_backlog config {backlog with tasks=List.map (fun (task:Masc_domain.task) ->
      {task with handoff_context=Some (Masc_domain.Handoff_decoded {Masc_domain.summary="resumed the repair";reason=None;next_step=Some "fix it";
        failure_mode=None;evidence_refs=["board:p-1"];updated_at=None;updated_by=Some producer})})
      backlog.tasks};
    let finished=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
    match P.phase (O.progress finished) with
    | P.Finished commit ->
      Alcotest.(check bool) "producer handoff edit does not change what the commit read back" true
        (Yojson.Safe.equal commit.P.change.P.after
           (get (Host.observe_original ~config ~original:(O.original finished) ~judgment:commit.P.judgment
              ~authority:Publication.authority commit.P.change)))
    | _ -> Alcotest.fail "rejection commit was not confirmed"))

let test_actual_host_commit_cancel_after_domain_write () =
  with_workspace_runtime (fun config store clock -> Eio.Switch.run (fun sw ->
  let installation_id=host_installation and package_id=host_package in
  let task=prepare_domain config in let a=authority config in let first=original a 0 in
  retained (O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id first);
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "checked")}) (fun () ->
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id ~package_id first a));
    let hook=Atomic.get Workspace_hooks.task_terminal_committed_fn in
    Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.task_terminal_committed_fn hook) (fun () ->
      Atomic.set Workspace_hooks.task_terminal_committed_fn
        (fun _ ~actor:_ ~task:_ -> raise (Eio.Cancel.Cancelled Exit));
      (try
         ignore (Host.commit_original ~config ~task ~store ~attempt:0
           ~installation_id ~package_id ~verification_id);
         Alcotest.fail "post-write cancellation did not propagate"
       with Eio.Cancel.Cancelled _ -> ()));
    let unfinished=loaded (pending ~store ~installation_id ~package_id) in
    Alcotest.(check int) "boot finds pending commit after Task left awaiting" 1 (List.length unfinished);
    let restarted=task_in_backlog config in
    (match restarted.Masc_domain.task_status with Done _ -> ()
     | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Cancelled _ -> Alcotest.fail "domain commit not applied");
    let path=Filename.concat (Workspace_core.masc_dir config) "fixture-verification-runs.jsonl" in
    let registry=R.replay path in
    get (Host.process_original_once ~registry ~config ~sw ~clock ~task:restarted
      ~assignee:producer ~verification_id);
    Alcotest.(check int) "boot confirms domain receipt and terminal observer ACK" 0
      (List.length (loaded (pending ~store ~installation_id ~package_id)));
    (match R.get (R.replay path) ~verification_id with
     | Some {status=Completed {outcome=Approved {reason="checked"};_};_} -> ()
     | Some _ | None -> Alcotest.fail "actual durable registry lost the retained approval");
    let bytes=Fs_compat.load_file path in
    get (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock
      ~task ~assignee:producer ~verification_id);
    Alcotest.(check string) "stale Awaiting call preserves acknowledged Committed history" bytes (Fs_compat.load_file path);
    get (Host.commit_original_with_effects
       ~observe:(fun ~config:_ ~original:_ ~judgment:_ ~authority:_ _ ->
         Alcotest.fail "a verdict that reached its Task read the Task again")
       ~apply:(fun ~config:_ ~original:_ ~judgment:_ ~authority:_ ~evidence_reads:_ _ ->
         Alcotest.fail "a verdict that reached its Task was applied again")
       ~config ~task:restarted ~store ~attempt:0 ~installation_id ~package_id ~verification_id);
    Alcotest.(check int) "domain cancellation does not call another model" 1 !calls)))

let test_judgment_recovery_precedes_actual_preparation () =
  with_workspace_runtime (fun config store clock ->
    Eio.Switch.run (fun sw ->
      let task=prepare_domain config in
      let a=authority config in let first=original a 0 in
      let installation_id="masc.completion-authority" in
      let package_id="masc.completion-authority.review" in
      retained (O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id first);
      let calls=ref 0 in
      with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
          ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        incr calls;Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "checked")}) (fun () ->
        let result=loaded (run_observed ~clock ~task ~store ~installation_id ~package_id first a) in
        let saved=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
        (match Masc.Lane_addon_request_progress.phase (O.progress saved) with
         | Judged _ -> ()
         | Captured | Admission_wait _ | Dispatch_pending _ | Committing _ | Commit_unknown _ | Finished _
         | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ -> Alcotest.fail "fixture crossed commit boundary too early");
        (* This request was deliberately never published to Verification: real
           prepare_review would fail before it could rebuild a remote layout. *)
        (match Verification.load_request config.Workspace_core.base_path verification_id with
         | Error _ -> () | Ok _ -> Alcotest.fail "preparation refusal fixture is not real");
        let registry=R.replay (Filename.concat (Workspace_core.masc_dir config) "fixture-verification-runs.jsonl") in
        get (Masc.Completion_authority_agent.For_testing.process_original_once
          ~registry ~config ~sw ~clock ~task ~assignee:producer ~verification_id);
        Alcotest.(check int) "actual production restart never reaches another provider" 1 !calls;
        (match (task_in_backlog config).Masc_domain.task_status with
         | Done {notes=Some notes;_} -> Alcotest.(check string) "commit uses exact retained judgment notes"
             (domain_notes result) notes
         | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Done _ | Cancelled _ ->
           Alcotest.fail "production host did not recover Judged without preparation"))))

let test_commit_unknown_recovers_exact_original () = with_workspace (fun config store ->
  let a=authority config in let first=original a 0 in retain store first;
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Reject { reason = "repair"; flaws = None })}) (fun () ->
    let result=loaded (run store a 0) in
    let digest=get (V.digest first) in
    let before=`Assoc ["verification_id",`String verification_id;"phase",`String "awaiting"] in
    let after=`Assoc ["original_digest",`String digest;"review",O.result_to_json result;
      "notes",`String (domain_notes result);"verification_id",`String verification_id;"phase",`String "rejected"] in
    let domain=ref before and commits=ref 0 and readable=ref true in
    let observe (_:P.change)=if !readable then Ok !domain else Error "the Task store is closed" in
    (* The change arrives, its answer is lost, and nobody can look. *)
    let apply (_:P.change)=
      incr commits;domain:=after;readable:=false;Error "reply lost after domain commit" in
    let load ()=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
    let kept ()=List.length (P.events (O.progress (load ()))) in
    let settle ()=loaded (Masc.Lane_addon_request_commit.settle ~progress:O.progress
      ~save:(fun retained event -> O.advance ~store retained event)
      ~change:{P.before;after} ~observe ~apply ~told:Fun.id (load ())) |> snd in
    let expect_unread ()=match settle () with
      | Masc.Lane_addon_request_commit.Waiting (Not_read _) -> ()
      | Waiting (Not_applied _ | Not_shown) | Settled | Superseded _ | Another_change | Not_judged ->
        Alcotest.fail "a commit that nobody could look at was given an end" in
    expect_unread ();
    let held=kept () in
    expect_unread ();
    Alcotest.(check int) "a look that cannot be taken adds nothing to the record" held (kept ());
    ignore (loaded (run store a 0));
    readable:=true;
    (match settle () with
     | Settled -> ()
     | Waiting _ | Superseded _ | Another_change | Not_judged -> Alcotest.fail "the commit was not found again");
    Alcotest.(check int) "lost commit reply causes no duplicate domain effect" 1 !commits;
    Alcotest.(check int) "lost commit reply causes no new provider" 1 !calls))

let test_actual_inner_walk_respects_retained_disposition () =
  let exercise retained_request = with_workspace (fun config store ->
    let a=authority config in let first=original a 0 in retain store first;
    let calls=ref [] in
    with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime ~candidate_kind:_ ~prompt:_
        ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
        ~attempt_continuation ~on_runtime_attempt_error () ->
      Lane_walk_fixture.walk
        ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~runtime_id:evaluator_runtime ~runtime_id_of:Fun.id
        ~quota_scope_of:(fun _ -> None)
        ~candidate_backpressure_of:(fun _ -> None) ~candidate_dispatchable:(fun _ -> true)
        ~read_usage_after_account_refusal:(fun _ -> ())
        ~attempt_continuation:attempt_continuation.AR.after_failure ~on_attempt_error:on_runtime_attempt_error
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id _candidate ->
          calls:=runtime_id::!calls;
          record_call ~execution_owner ~runtime_id (Types_core.Native_execution {call_id="call-" ^ runtime_id});
          let result=if idx=0 then Error (Agent_core.Error.Api (Agent_core.Error.Retry.NetworkError
            {message="lost after dispatch";kind=Llm_provider.Http_error.Connection_reset}))
          else Ok {AR.selected_runtime_id=runtime_id;evaluator_execution=None;verdict=Some (AR.Approve "checked")} in
          result,None,Masc.Keeper_provider_attempt_effect.No_effect_observed,
          Masc.Keeper_attempt_dispatch.Dispatched)
        ["first-provider";"second-provider"]) (fun () ->
      if retained_request then (
        (* This fixture runs no execution store, so the recorded call cannot be
           read yet: its reply may still be there. *)
        let check_kept label = match run store a 0 with
          | Error (W.Persistence_unavailable _) -> ()
          | Ok _ | Error _ -> Alcotest.fail label in
        check_kept "the retained walk did not wait for the recorded call";
        Alcotest.(check (list string)) "actual inner admission blocks the second provider"
          ["first-provider"] (List.rev !calls);
        check_kept "a later wake did not wait for the recorded call";
        Alcotest.(check int) "a later wake enters no provider for it" 1 (List.length !calls))
      else (
        let result=AR.review ~question ~lookup:(A.task_review_lookup a) ~lookup_root:(A.task_review_root a)
          ~provider_rest:(fun _ -> AR.No_stated_rest) ~base_path:config.Workspace_core.base_path request in
        Alcotest.(check (list string)) "ordinary consumer keeps existing inner walk admission"
          ["first-provider";"second-provider"] (List.rev !calls);
        match result.AR.verdict with Some (Approve "checked") -> ()
        | Some (Approve _ | Reject _) | None -> Alcotest.fail "ordinary control did not reach its existing fallback"))) in
  exercise true;exercise false

let test_unreported_dispatch_keeps_recorded_call () =
  let exercise ?(other_replied=false) ~earlier error = with_workspace (fun config store ->
    let a=authority config in
    retain store (original a 0);
    let calls = ref [] and observed = ref [] in
    let on_execution = function
      | AR.Attempt_failed {runtime_id;certainty;_} ->
        observed := (runtime_id,certainty) :: !observed
      | AR.Admission_refused | Reply_received _ -> ()
    in
    with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime ~candidate_kind:_
        ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
        ~attempt_continuation:_ ~on_runtime_attempt_error () ->
      calls := evaluator_runtime :: !calls;
      if String.equal evaluator_runtime "answer" then
        Ok {AR.selected_runtime_id=evaluator_runtime;evaluator_execution=None;verdict=None}
      else (
        if earlier then
          on_runtime_attempt_error ~runtime_id:"rejected" ~attempt:0
            ~dispatch:Runtime_attempt_dispatch.Rejected_before_dispatch error;
        record_call ~execution_owner ~runtime_id:"bound-call"
          (Types_core.Native_execution {call_id="call-bound"});
        if other_replied then
          Ok {AR.selected_runtime_id="other";evaluator_execution=None;verdict=None}
        else Error error)) (fun () ->
      let prior = if earlier then ["answer"] else [] in
      let replies = if other_replied then prior @ ["other"] else prior in
      let slots = prior @ ["slot";"next"] in
      Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
        (fun () -> Ok (List.map (fun slot -> slot,Types_core.Catalog_slot) slots));
      let check_pending () =
        match run ~on_execution store a 0 with
        | Error (W.Persistence_unavailable _) -> ()
        | Ok _ | Error _ -> Alcotest.fail "the original report could still be read"
      in
      check_pending ();
      check_pending ();
      Alcotest.(check (list string)) "no replay and no next reviewer" (prior @ ["slot"])
        (List.rev !calls);
      let saved=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
      let module Walk = Masc.Verifier_review_walk_result in
      (match get (Walk.read (O.progress saved)) with
       | Walk.Walk_result {replies_without_report;_} ->
         Alcotest.(check (list string)) "keep only actual replies" replies replies_without_report
       | No_walk_result -> Alcotest.fail "the unknown result was not retained");
      let expected = ("bound-call",AR.Dispatch_unobserved) ::
        (if earlier then ["rejected",AR.Before_dispatch] else []) in
      Alcotest.(check bool) "only the bound call lacks dispatch evidence" true
        (!observed = expected)))
  in
  List.iter (fun earlier ->
    exercise ~earlier (Agent_core.Error.Config
      (InvalidConfig {field="fixture";detail="local configuration"}));
    exercise ~earlier (Agent_core.Error.Api
      (RateLimited {retry_after=Some 60.;message="rate limit"})))
    [false;true];
  exercise ~other_replied:true ~earlier:false (Agent_core.Error.Internal "no outcome")

let test_dispatch_without_an_observer_is_not_a_refusal () =
  with_workspace (fun config store ->
    let a=authority config in
    retain store (original a 0);
    let observed = ref [] in
    let on_execution obs = observed := obs :: !observed in
    with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_
        ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
        ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
      Error (Agent_core.Error.Api (RateLimited { retry_after=Some 60.; message="unobserved" })))
      (fun () ->
        (match run ~on_execution store a 0 with
         | Ok { AR.verdict=None; _ } -> ()
         | Ok _ | Error _ -> Alcotest.fail "the walk should retain an unavailable evaluator");
        (match !observed with
         | [ AR.Attempt_failed {certainty=AR.Dispatch_unobserved; _} ] -> ()
         | _ -> Alcotest.fail "the terminal category invented a dispatch");
        Alcotest.(check int) "the owner reads the retry classification" 1
          (loaded (next_attempt ~lookup:(fun () -> Ok (V.lookup_of_authority a)) store))))

let test_provider_paths_waiting_keeps_retained_review_rotating () =
  let wait_error ~runtime_id =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Provider_paths_waiting
         { runtime_id; release_at = Unix.gettimeofday () +. 60. })
  in
  let sample_wait = wait_error ~runtime_id:"first-provider" in
  Alcotest.(check bool) "a later wait cannot retract a reported dispatch" true
    (AR.failure_certainty ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched sample_wait
     = AR.Outcome_unknown);
  let admission = Keeper_review_admission_error.core_error
      (Verifier_runtime_unsuitable { detail = "later input refused" }) in
  Alcotest.(check bool) "a later refusal cannot retract a reported dispatch" true
    (AR.failure_certainty ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched admission
     = AR.Outcome_unknown);
  Alcotest.(check bool) "a local projection limit can follow an earlier dispatch" true
    (AR.failure_certainty ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched
       (Agent_core.Error.Api (ContextOverflow {message="later projection";limit=Some 128}))
     = AR.Outcome_unknown);
  Alcotest.(check bool) "Provider_paths_waiting under Rejected_before_dispatch is Before_dispatch"
    true
    (AR.failure_certainty ~dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
       sample_wait
     = AR.Before_dispatch);
  List.iter (fun first_dispatch ->
    with_workspace (fun config store ->
      let a = authority config in
      let first = original a 0 in
      retain store first;
      let calls = ref [] in
      with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_
          ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation ~on_runtime_attempt_error () ->
        Lane_walk_fixture.walk
          ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
          ~runtime_id:evaluator_runtime ~runtime_id_of:Fun.id
          ~quota_scope_of:(fun _ -> None)
          ~candidate_backpressure_of:(fun _ -> None) ~candidate_dispatchable:(fun _ -> true)
          ~read_usage_after_account_refusal:(fun _ -> ())
          ~attempt_continuation:attempt_continuation.AR.after_failure ~on_attempt_error:on_runtime_attempt_error
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~contact_of:(fun ~attempt ->
            if attempt > 0 then Masc.Keeper_attempt_dispatch.Turn_request
            else match first_dispatch with
              | Masc.Keeper_attempt_dispatch.Dispatched -> Masc.Keeper_attempt_dispatch.Scope_probe
              | Rejected_before_dispatch -> Masc.Keeper_attempt_dispatch.Local)
          ~composed_request_of:(fun ~attempt ->
            if attempt = 0 then Masc.Keeper_composed_request.Scope_probe_only
            else Masc.Keeper_composed_request.Not_composed)
          ~run_attempt:(fun ~idx ~runtime_id _candidate ->
            calls := runtime_id :: !calls;
            let result, dispatch =
              if idx = 0 then (Error (wait_error ~runtime_id), first_dispatch)
              else
                ( Ok
                    { AR.selected_runtime_id = runtime_id
                    ; evaluator_execution = None
                    ; verdict = Some (AR.Approve "checked")
                    }
                , Masc.Keeper_attempt_dispatch.Dispatched )
            in
            result, None, Masc.Keeper_provider_attempt_effect.No_effect_observed, dispatch)
          [ "first-provider"; "second-provider" ]) (fun () ->
        (match run store a 0 with
         | Ok { AR.verdict = Some (AR.Approve "checked"); evaluator_runtime = "second-provider"; _ } -> ()
         | Ok _ | Error _ ->
           Alcotest.fail "Provider_paths_waiting must not freeze retained review failover");
        Alcotest.(check (list string)) "retained walk rotates past Provider_paths_waiting"
          [ "first-provider"; "second-provider" ] (List.rev !calls))))
    [ Masc.Keeper_attempt_dispatch.Dispatched
    ; Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    ]

(* Walk contract with the dispatch evidence the official-client adapter
   produces. [run_attempt] receives the [dispatch] value directly, so this test
   passes whichever way the adapter classifies a failure; it is not the
   regression test for that classification. The classification is exercised at
   the adapter boundary, where the runtime reports the failure:
   [test_keeper_codex_blank_system_prompt] ("admission timeout before
   turn/start is pre-dispatch", "exit before turn/start is pre-dispatch") and
   [test_keeper_claude_code_runtime]
   ([test_admission_timeout_before_the_user_write_is_pre_dispatch]).

   A slot that was never sent the turn lets the retained walk move on. The
   same time-out after a dispatch stays unknown and stops the walk (#59302). *)
let test_rejected_before_dispatch_keeps_retained_review_rotating () =
  let timeout =
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = "Claude Code did not finish an admission step within 300.000s"
         ; phase = None
         })
  in
  let walk ~first_dispatch =
    with_workspace (fun config store ->
      let a = authority config in
      let first = original a 0 in
      retain store first;
      let calls = ref [] in
      with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime ~candidate_kind:_
          ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation ~on_runtime_attempt_error () ->
        Lane_walk_fixture.walk
          ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
          ~runtime_id:evaluator_runtime ~runtime_id_of:Fun.id
          ~quota_scope_of:(fun _ -> None)
          ~candidate_backpressure_of:(fun _ -> None) ~candidate_dispatchable:(fun _ -> true)
          ~read_usage_after_account_refusal:(fun _ -> ())
          ~attempt_continuation:attempt_continuation.AR.after_failure ~on_attempt_error:on_runtime_attempt_error
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~composed_request_of:(fun ~attempt:_ -> Masc.Keeper_composed_request.Not_composed)
          ~run_attempt:(fun ~idx ~runtime_id _candidate ->
            calls := runtime_id :: !calls;
            record_call ~execution_owner ~runtime_id
              (Types_core.Native_execution { call_id = "call-" ^ runtime_id });
            let result, dispatch =
              if idx = 0 then (Error timeout, first_dispatch)
              else
                ( Ok
                    { AR.selected_runtime_id = runtime_id
                    ; evaluator_execution = None
                    ; verdict = Some (AR.Approve "checked")
                    }
                , Masc.Keeper_attempt_dispatch.Dispatched )
            in
            result, None, Masc.Keeper_provider_attempt_effect.No_effect_observed, dispatch)
          [ "first-provider"; "second-provider" ]) (fun () ->
        let approved =
          match run store a 0 with
          | Ok { AR.verdict = Some (AR.Approve "checked"); _ } -> true
          | Ok _ | Error _ -> false
        in
        approved, List.rev !calls))
  in
  Alcotest.(check (pair bool (list string))) "unsent timeout reaches the next slot"
    (true, [ "first-provider"; "second-provider" ])
    (walk ~first_dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch);
  Alcotest.(check (pair bool (list string))) "dispatched timeout stops the retained walk"
    (false, [ "first-provider" ])
    (walk ~first_dispatch:Masc.Keeper_attempt_dispatch.Dispatched)

let test_pre_admission_configuration_reenters_same_original () = with_workspace (fun config store ->
  let a=authority config in let first=original a 0 in retain store first;
  let calls=ref 0 in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    incr calls;
    Alcotest.(check string) "re-admission preserves original prompt" (V.system_prompt_text first) prompt;
    Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some (AR.Approve "admitted")}) (fun () ->
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Error "fixture typed slot admission is unavailable");
    (match run store a 0 with Ok {AR.verdict=None;_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "pre-admission refusal did not remain recoverable");
    Alcotest.(check int) "slot refusal invokes no reviewer RPC" 0 !calls;
    let retained=loaded (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id) in
    (match Masc.Lane_addon_request_progress.phase (O.progress retained) with
     | Admission_wait evidence ->
       Alcotest.(check bool) "actual admission fact retained" true
         (Yojson.Safe.Util.member "observations" evidence <> `Null)
     | Captured | Dispatch_pending _ | Judged _ | Committing _ | Commit_unknown _ | Finished _
     | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ -> Alcotest.fail "pre-admission became execution terminal");
    Alcotest.(check int) "configuration repair cannot allocate a successor" 0
      (loaded (next_attempt store));
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Ok ["fixture-reviewer",Types_core.Catalog_slot]);
    (match run store a 0 with Ok {AR.verdict=Some (Approve "admitted");_} -> ()
     | Ok _ | Error _ -> Alcotest.fail "fixed configuration could not re-admit exact original");
    Alcotest.(check int) "one provider after real pre-admission repair" 1 !calls;
    Alcotest.(check int) "same original owns the answer" 0
      (loaded (next_attempt store))))

let with_observed_host ?(verdict=AR.Approve "checked") f =
  with_workspace_runtime (fun config store clock ->
  Eio.Switch.run (fun sw ->
    let task=prepare_domain config in let a=authority config in let first=original a 0 in
    retained (O.retain ~store ~verification_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package first);
    let calls=ref 0 in
    with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
        ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
        ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
      incr calls;Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=None;verdict=Some verdict})
      (fun () -> f ~config ~store ~clock ~sw ~task ~first ~authority:a ~calls)))

let load_host store = loaded (O.load_retained ~store ~verification_id ~attempt:0
  ~installation_id:host_installation ~package_id:host_package)

let read_history ?(keeper=false) ?(read_review=Publication.read_confirmed) config ~task_id limit =
  let ctx : Masc.Task.Tool.context = {config; agent_name="reader"; sw=None} in
  let name="masc_task_history" in
  let args=`Assoc ["task_id",`String task_id; "verification_id",`String verification_id;
                   "limit",`Int limit] in
  match (if keeper then
           Masc.Task.Tool.dispatch_for_keeper ~read_review ~created_by:"reader" ctx ~name ~args
         else Masc.Task.Tool.dispatch ~read_review ctx ~name ~args) with
  | Some result when Tool_result.is_success result -> Tool_result.data result
  | Some result -> Alcotest.fail (Tool_result.message result)
  | None -> Alcotest.fail "task history is not routed"

let history_state page =
  let open Yojson.Safe.Util in
  page |> member "verification" |> member "state" |> to_string

let retire_ledger config =
  (* The workspace belongs to this test. Remove only the dated task store,
     leaving the original reviewer records and the domain commit intact. *)
  Fs_compat.remove_tree (Dated_jsonl.Store.dir (Workspace.task_ledger config))

let retry_after_refusals ~store ~authority count =
  let lookup () = Ok (V.lookup_of_authority authority) in
  with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error () ->
    let failure=Agent_core.Error.Api (Agent_core.Error.Retry.RateLimited
        {retry_after=None;message="definite complete HTTP refusal"}) in
    on_runtime_attempt_error ~runtime_id:"fixture-reviewer" ~attempt:0
      ~dispatch:Runtime_attempt_dispatch.Dispatched failure;
    Error failure) (fun () ->
      for attempt=0 to count-1 do
        let _,result=loaded (W.run_attempt ~prepare_notes:domain_notes ~store ~verification_id
          ~attempt ~installation_id:host_installation ~package_id:host_package
          ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority)
          ~provider_rest:(fun _ -> AR.No_stated_rest) ()) in
        Alcotest.(check bool) "the refused attempt has no verdict" true (Option.is_none result.AR.verdict);
        let next=loaded (O.next_attempt ~store ~verification_id ~installation_id:host_installation
            ~package_id:host_package ~lookup) in
        Alcotest.(check int) "one linked successor after refusal" (attempt+1) next
      done);
  loaded (O.load_for_destination ~store ~verification_id ~attempt:count
    ~installation_id:host_installation ~package_id:host_package)

let check_unverifiable ?issue config =
  let open Yojson.Safe.Util in
  let page=read_history ~keeper:true config ~task_id 1 in
  Alcotest.(check string) "the uncertain record cannot settle this version"
    "indeterminate" (history_state page);
  Alcotest.(check (option string)) "review issue follows the observed failure"
    issue (page |> member "verification" |> member "review_issue" |> to_string_option);
  Alcotest.(check bool) "no unverified reason, authority or verdict source" true
    (List.for_all (fun key -> page |> member "verification" |> member key = `Null)
       ["reason"; "authority_actor"; "source"; "decided_at"])

(* Retain a well-formed completion from a different producer. Its own ACK
   and digest agree, but the original execution must still rule it out. *)
let check_mismatched_completion ~config ~store ~attempt ~load =
  let module Receipt = Masc.Lane_addon_request_receipt in
  let module Owners = Masc.Lane_addon_store in
  let request_id=get (O.attempt_request_id ~verification_id ~attempt) in
  let scope=O.scope in
  let owner=match get (Owners.load_tool_request_owner store ~scope ~request_id) with
    | Some (`Assoc fields) -> fields
    | Some _ | None -> Alcotest.fail "missing fixture owner" in
  let save fields=get (Owners.save_tool_request_owner store ~scope ~request_id (`Assoc fields)) in
  let progress=O.progress (load ()) in
  let receipt=match (P.observer progress).completion with
    | Receipt.Acknowledged r -> r
    | Pending _ | Unobserved -> Alcotest.fail "missing fixture ACK" in
  let row=get (R.completed_run_of_yojson receipt.payload) in
  let altered=get (Receipt.make ~observed_at:receipt.observed_at
    ~payload:(R.run_to_yojson {row with producer="another-producer"})) in
  let intent r=P.Observer (Receipt.Intended (Completion,r)) in
  let ack r=P.Observer (Receipt.Recorded (Completion,r.Receipt.digest)) in
  let replace state event =
    let event = if event=intent receipt then intent altered
      else if event=ack receipt then ack altered else event in
    get (P.append state event) in
  let changed=List.fold_left replace P.captured (P.events progress) in
  save (("progress",P.to_json changed)::List.remove_assoc "progress" owner);
  ignore (load ());
  check_unverifiable ~issue:"record_invalid" config;
  save (("summary",`Assoc [])::List.remove_assoc "summary" owner);
  check_unverifiable ~issue:"record_invalid" config;
  (* A well-formed reference with no body fails in the storage layer,
     before the verifier can check the original binding. *)
  let missing=String.make 64 '0' in
  Alcotest.(check bool) "the fixture has no body at the substituted key" true
    (Option.is_none (get (Owners.load_tool_request_body store ~scope ~request_digest:missing)));
  save (("request_digest",`String missing)::List.remove_assoc "request_digest" owner);
  check_unverifiable ~issue:"record_invalid" config;
  save owner

let submit_history_row config ~id ~time ~origin links =
  let ledger=Dated_jsonl.open_store (Workspace.task_ledger config) in
  Dated_jsonl.append_with_file_lock ledger (`Assoc (links @
    ["task",`String task_id; "type",`String "task_transition"; "ts",`String time;
     "from_status",`String origin; "to_status",`String "awaiting_verification";
     "verification_id",`String id]))

(* Replace one fixture file or directory while the Task ledger stays readable.
   No assumptions about permission bits or the UID running this test. *)
let with_unreadable_input ?(contents=Some "invalid fixture input") path f =
  let held=path ^ ".held" in
  Unix.rename path held;
  Fun.protect ~finally:(fun () ->
    if Sys.file_exists path then Sys.remove path;
    Unix.rename held path) (fun () ->
    Option.iter (fun text -> Out_channel.with_open_bin path (fun out -> output_string out text)) contents;
    f ())

let test_submission_outlives_review_read_failure () =
  let open Yojson.Safe.Util in
  with_observed_host (fun ~config ~store ~clock:_ ~sw:_ ~task:_ ~first:_ ~authority:_ ~calls ->
    let check_page ~issue ~limit ~submitted =
      let page=read_history ~keeper:(limit=0) config ~task_id limit in
      let info=member "verification" page in
      let observed=member "review_issue" info |> to_string in
      Alcotest.(check (triple string string string)) "the known correction survives a store failure"
        ("indeterminate",issue,"later")
        (history_state page, observed, member "followed_by_verification_id" info |> to_string);
      let time,previous = if submitted then Some "2026-10-23T00:01:00Z",Some "earlier" else None,None in
      Alcotest.(check (pair (option string) (option string))) "only the ledger supplies time and predecessor"
        (time,previous) (member "submitted_at" info |> to_string_option,
                        member "supersedes_verification_id" info |> to_string_option);
      let keys=List.map fst (to_assoc info) |> List.sort String.compare in
      let permitted=["task_id";"verification_id";"state";"review_issue";"followed_by_verification_id"]
        @ (if submitted then ["submitted_at";"supersedes_verification_id"] else []) in
      Alcotest.(check (list string)) "no raw error, reason, authority or private review"
        (List.sort String.compare permitted) keys;
      let own=if submitted then 1 else 0 in
      Alcotest.(check (pair int int)) "only the original submission contributes to pagination"
        (min limit own,max 0 (own-limit))
        (member "changes" page |> to_list |> List.length, member "older_changes" page |> to_int);
      observed
    in
    let module Owners=Masc.Lane_addon_store in
    let root=Owners.root store in
    let captured=load_host store in
    let before=P.events (O.progress captured) in
    let check_failure cause issue =
      let summary=check_page ~issue ~limit:0 ~submitted:true in
      let detail=check_page ~issue ~limit:1 ~submitted:true in
      (* The read-only diagnosis must not change how the worker recovers
         an unrestorable chain, or let it treat a broken link as absence. *)
      match O.frontier_retained ~store ~verification_id
              ~installation_id:host_installation ~package_id:host_package with
      | Error (O.Load_store_unavailable _) ->
        Printf.printf "history failure: %s summary=%s detail=%s recovery=unavailable\n%!"
          cause summary detail
      | Error (Not_found | Corrupt_original _) | Ok _ ->
        Alcotest.fail "inspection changed the execution frontier error"
    in
    submit_history_row config ~id:"later" ~time:"2026-10-23T00:04:00Z" ~origin:"in_progress"
      ["follows_rejected_verification_id",`String verification_id];
    with_unreadable_input root (fun () ->
      ignore (check_page ~issue:"store_unavailable" ~limit:0 ~submitted:false);
      submit_history_row config ~id:verification_id ~time:"2026-10-23T00:01:00Z"
        ~origin:"awaiting_verification" ["supersedes_verification_id",`String "earlier"];
      check_failure "store_blocked" "store_unavailable");
    let file directory name =
      Filename.concat root (Filename.concat directory
        (Filename.concat (Agent_core_sha256.hex O.scope) (name ^ ".json"))) in
    let request_id=get (O.attempt_request_id ~verification_id ~attempt:0) in
    let record=file Owners.tool_request_owners_directory (Agent_core_sha256.hex request_id) in
    let body=file Owners.tool_request_bodies_directory (get (V.digest (O.original captured))) in
    List.iter (fun (cause,path,contents) ->
      with_unreadable_input ~contents path (fun () -> check_failure cause "record_invalid"))
      ["malformed_json",record,Some "{";
       "invalid_metadata",record,Some "{}";
       "missing_body",body,None;
       "body_mismatch",body,Some "{}"];
    let page=read_history config ~task_id 0 in
    Alcotest.(check string) "the next read observes the restored store" "submission_only" (history_state page);
    Alcotest.(check bool) "no stale issue, new review or progress" true
      (member "review_issue" (member "verification" page)=`Null
       && !calls=0 && P.events (O.progress (load_host store))=before))

(* Record elapsed time for the same exact query at two scope sizes. No
   duration determines the result or serves as a performance threshold. *)
let test_unrelated_reviews_do_not_change_submission () =
  with_observed_host (fun ~config ~store ~clock:_ ~sw:_ ~task:_ ~first:_ ~authority:_ ~calls ->
    submit_history_row config ~id:verification_id ~time:"2026-10-23T00:01:00Z" ~origin:"in_progress" [];
    let read ()=read_history ~keeper:true config ~task_id 0 in
    let baseline=read () in
    Alcotest.(check string) "one captured request has no decision" "submission_only" (history_state baseline);
    let sample owners =
      let times=List.init 5 (fun _ ->
        let counter=Mtime_clock.counter () in
        let page=read () in
        let us=Mtime.Span.to_float_ns (Mtime_clock.count counter) /. 1e3 in
        Alcotest.(check bool) "unrelated reviews leave the same answer" true (Yojson.Safe.equal page baseline);
        Printf.sprintf "%.0f" us) in
      Printf.printf "submission lookup: owners=%d elapsed_us=%s\n%!" owners (String.concat "," times)
    in
    sample 1;
    for n=1 to 32 do
      let id=Printf.sprintf "vrf-other-%d" n in
      let lookup=V.lookup_of_authority (authority ~verification_id:id config) in
      let other=get (V.prepare ~generator_runtime:None ~verification_id:id ~attempt:0 ~question ~lookup request) in
      retained (O.retain ~store ~verification_id:id ~attempt:0
        ~installation_id:host_installation ~package_id:host_package other)
    done;
    sample 33;
    Alcotest.(check int) "the lookup never invokes a reviewer" 0 !calls)

let check_history_links config verdict reason =
  let open Yojson.Safe.Util in
  let submit=submit_history_row config ~origin:"in_progress" in
  submit ~id:"next-review" ~time:"2026-10-23T00:04:00Z"
    ["follows_rejected_verification_id",`String verification_id];
  match verdict with
  | AR.Approve _ -> check_unverifiable config
  | AR.Reject _ ->
    let linked=read_history config ~task_id 0 in
    Alcotest.(check (pair string string)) "only an explicit correction links the next submission"
      ("rejected","next-review") (history_state linked,
        linked |> member "verification" |> member "followed_by_verification_id" |> to_string);
    Alcotest.(check int) "the successor is never the original submission" 0
      (linked |> member "older_changes" |> to_int);
    (* Replay a missing submission after its successor. Its real row and
       timestamp survive alongside the receipt, with no invented verdict row. *)
    let time="2026-10-23T00:01:00Z" in
    submit ~id:verification_id ~time [];
    let replayed=read_history config ~task_id 1 in
    let info=member "verification" replayed in
    Alcotest.(check (triple string string (option string))) "ledger submission and confirmed rejection"
      ("rejected",time,reason)
      (history_state replayed, member "submitted_at" info |> to_string,
       member "reason" info |> to_string_option);
    Alcotest.(check (pair (list string) int)) "only the requested submission counts"
      ([verification_id],0)
      (member "changes" replayed |> to_list |> List.map (fun r -> member "verification_id" r |> to_string),
       member "older_changes" replayed |> to_int);
    ignore (get (Workspace.delete_task_r config ~task_id
      |> Result.map_error Masc_domain.masc_error_to_string));
    retire_ledger config;
    Alcotest.(check string) "a deleted Task cannot be read through a retained review"
      "not_observed" (history_state (read_history config ~task_id 0))

let test_retained_history verdict () =
  let open Yojson.Safe.Util in
  let expected=match verdict with AR.Approve _ -> "approved" | AR.Reject _ -> "rejected" in
  with_observed_host ~verdict (fun ~config ~store ~clock ~sw:_ ~task ~first ~authority ~calls ->
    let original=match verdict with
      | AR.Approve _ -> first
      | AR.Reject _ -> retry_after_refusals ~store ~authority 11 in
    let attempt=V.attempt original in
    let installation_id=host_installation and package_id=host_package in
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id ~package_id original authority));
    let load ()=loaded (O.load_retained ~store ~verification_id ~attempt ~installation_id ~package_id) in
    Alcotest.(check string) "a reviewer's judgment does not prove the Task commit"
      "not_observed" (history_state (read_history config ~task_id 0));
    get (Host.commit_original ~config ~task ~store ~attempt ~installation_id ~package_id ~verification_id);
    let unexpected _ ~task_id:_ ~verification_id:_ = Alcotest.fail "ledger hit consulted the verifier" in
    let direct=read_history ~read_review:unexpected config ~task_id 0 in
    Alcotest.(check string) "the ledger answers without an observer ACK" expected (history_state direct);
    Alcotest.(check bool) "a ledger decision keeps its timestamp" true
      (direct |> member "verification" |> member "decided_at" <> `Null);
    let reason=read_history ~read_review:unexpected config ~task_id 1
      |> member "changes" |> index 0 |> member "reason" |> to_string_option in
    (match verdict with
     | AR.Approve _ -> Alcotest.(check bool) "approval omits a rejection reason" true (Option.is_none reason)
     | AR.Reject {reason=raw;_} ->
       Alcotest.(check bool) "the ledger normalized the rejection before exposing it" true
         (Option.is_some reason && reason <> Some raw));
    retire_ledger config;
    let incomplete=read_history config ~task_id 0 in
    Alcotest.(check string) "an unfinished publication is not an acknowledged decision"
      "indeterminate" (history_state incomplete);
    Alcotest.(check string) "the commit still lacks a publication ACK" "publication_unconfirmed"
      (incomplete |> member "verification" |> member "review_issue" |> to_string);
    let path=Filename.concat (Workspace_core.masc_dir config) "retained-read-runs.jsonl" in
    let registry=R.replay path in
    ignore (get (Publication.recover_terminal ~store ~registry ~retained:(load ())));
    let published=Fs_compat.load_file path in
    (* A completed Task can have left the active backlog. *)
    (match verdict with
     | AR.Approve _ ->
       let backlog=get (Workspace_backlog.read_backlog_r config) in
       get (Workspace_task_id.append_archive_tasks config backlog.tasks);
       Workspace_core.write_backlog config {backlog with tasks=[]}
     | AR.Reject _ -> ());
    let separate=Masc_test_deps.add_task config ~title:"Independent" ~priority:1 ~description:"" in
    let before=get (Workspace_backlog.read_backlog_r config) in
    let progress=P.events (O.progress (load ())) in
    let summary=read_history ~keeper:true config ~task_id 0 in
    let detail=read_history config ~task_id 1 in
    List.iter (fun page ->
      let info=member "verification" page in
      Alcotest.(check (triple string string string)) "exact task, version and outcome"
        (task_id,verification_id,expected)
        (member "task_id" info |> to_string,member "verification_id" info |> to_string,history_state page);
      Alcotest.(check (pair string string)) "the retained source names its authority"
        ("verifier_commit",Masc_domain.completion_authority_actor Publication.authority)
        (member "source" info |> to_string,member "authority_actor" info |> to_string);
      Alcotest.(check bool) "no clocks, evidence or internal notes invented or exposed" true
        (List.for_all (fun key -> member key info = `Null)
          ["decided_at";"submitted_at";"notes";"review";"handoff_context";"evidence_reads"]);
      Alcotest.(check bool) "a confirmed receipt never becomes a ledger change" true
        (member "changes" page = `List [] && member "older_changes" page = `Int 0))
      [summary;detail];
    Alcotest.(check bool) "the summary never includes the reason" true
      (summary |> member "verification" |> member "reason" = `Null);
    Alcotest.(check (option string)) "an explicit detail read returns only a rejection reason"
      reason (detail |> member "verification" |> member "reason" |> to_string_option);
    let other=read_history config ~task_id:separate.task_id 1 in
    Alcotest.(check bool) "the same verification cannot expose an unrelated Task's review" true
      (member "verification" other = `Null && member "changes" other = `List []);
    Alcotest.(check string) "a second Keeper gets the same decision" expected
      (history_state (read_history ~keeper:true config ~task_id 0));
    Alcotest.(check int) "no additional reviewer dispatch" 1 !calls;
    Alcotest.(check bool) "no new publication, Task transition or Patchbay input" true
      (published=Fs_compat.load_file path && progress=P.events (O.progress (load ())) &&
       before=get (Workspace_backlog.read_backlog_r config));
    Printf.printf "retained read: %s attempts=%d summary=%d detail=%d\n%!"
      expected (attempt+1) (String.length (Yojson.Safe.to_string summary))
      (String.length (Yojson.Safe.to_string detail));
    check_mismatched_completion ~config ~store ~attempt ~load;
    with_unreadable_input (Workspace_backlog.backlog_path config) (fun () ->
      check_unverifiable ~issue:"task_read_failed" config);
    check_history_links config verdict reason)

(* What docs/guides/KEEPER-TASK-QUERIES.md says of a decision older than both
   its sources: the server start removed the review, and the ledger row is gone. *)
let test_removed_review_leaves_no_decision () =
  with_observed_host (fun ~config ~store ~clock ~sw:_ ~task ~first ~authority ~calls:_ ->
    let installation_id=host_installation and package_id=host_package in
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id ~package_id first authority));
    get (Host.commit_original ~config ~task ~store ~attempt:0 ~installation_id ~package_id ~verification_id);
    let registry=R.replay (Filename.concat (Workspace_core.masc_dir config) "removed-review-runs.jsonl") in
    let remove () = loaded (O.remove_over ~store ~written_before:(Unix.gettimeofday () +. 60.)) in
    Alcotest.(check int) "a review whose end was not published stays" 0
      (List.length (remove ()).O.removed_digests);
    ignore (get (Publication.recover_terminal ~store ~registry ~retained:(load_host store)));
    let state ()=history_state (read_history config ~task_id 0) in
    retire_ledger config;
    Alcotest.(check string) "the review outlives the ledger" "approved" (state ());
    Alcotest.(check int) "the finished review is removed" 1 (List.length (remove ()).O.removed_digests);
    Alcotest.(check string) "nothing names the decision any more" "not_observed" (state ());
    submit_history_row config ~id:verification_id ~time:"2026-10-23T00:01:00Z" ~origin:"in_progress" [];
    Alcotest.(check string) "the submission is there without its decision" "submission_only" (state ()))

let test_calibration_uses_original_on_readmission () =
  with_workspace_runtime (fun config store clock -> Eio.Switch.run (fun sw ->
    let module Cal = Masc.Eval_calibration in
    let base_path = config.Workspace_core.base_path in
    (
      let task=prepare_domain config in
      let identity ~actor ~runtime_id ~model_id suffix =
        get (Runtime_response_identity.make ~execution_id:("execution-" ^ suffix)
          ~actor ~runtime_id ~response_id:("response-" ^ suffix) ~provider_id:"fixture-provider"
          ~model_id ~tool_use_id:("call-" ^ suffix) ~provider_turn:1 ~source_tool_use_ordinal:0) in
      let original_producer=identity ~actor:producer ~runtime_id:"producer-runtime"
        ~model_id:"original-model" "original" in
      let wake_producer=identity ~actor:producer ~runtime_id:"producer-runtime"
        ~model_id:"replacement-model" "replacement" in
      let evaluator=identity ~actor:"fixture-reviewer" ~runtime_id:"fixture-reviewer"
        ~model_id:"evaluator-model" "evaluator" in
      let output note producer_execution = `Assoc [
        "completion_note", `String note;
        "producer_execution", Runtime_response_identity.to_yojson producer_execution;
        "evidence_refs", `List [`String "note:fixture"];
        "required_artifacts", `List [];
        "submitted_evidence", `List [Store.submitted_evidence_item_to_yojson
          (Store.Evidence_note "fixed submitted evidence")]] in
      let submitted=get (Verification.create_request ~base_path:config.base_path
        ~task_id ~worker:producer ~request_id:verification_id ~criteria:[]
        ~output:(output "original completion note" original_producer) ()) in
      (match get (Verification.producer_execution submitted) with
       | Some observed -> Alcotest.(check bool) "submission records the original producer execution" true
           (observed=original_producer)
       | None -> Alcotest.fail "fixture submission has no producer execution");
      let path=Filename.concat (Workspace_core.masc_dir config) "calibration-review-runs.jsonl" in
      let reviewer_calls=ref 0 and expected_prompt=ref None in
      with_reviewer (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
          ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        incr reviewer_calls;
        (match !expected_prompt with
         | Some expected -> Alcotest.(check string) "reviewer receives the retained original" expected prompt
         | None -> Alcotest.fail "reviewer ran before the original was captured");
        Ok {AR.selected_runtime_id="fixture-reviewer";evaluator_execution=Some evaluator;
          verdict=Some (AR.Approve "checked original")}) (fun () ->
        Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
          (fun () -> Error "fixture admission unavailable");
        (match Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock
           ~task ~assignee:producer ~verification_id with
         | Error _ -> () | Ok () -> Alcotest.fail "unavailable admission unexpectedly committed");
        Alcotest.(check int) "first wake did not dispatch a reviewer" 0 !reviewer_calls;
        Alcotest.(check int) "no verdict was calibrated before admission" 0
          (List.length (Dated_jsonl.read_recent (Cal.store ~base_path) 10));
        let captured=load_host store in
        (match P.phase (O.progress captured) with
         | Admission_wait _ -> ()
         | Captured | Dispatch_pending _ | Judged _ | Committing _ | Commit_unknown _
         | Finished _ | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ ->
           Alcotest.fail "first wake did not retain admission wait");
        let original=O.original captured in
        let frozen=V.review_request original in
        Alcotest.(check (option string)) "original generator runtime remains bound"
          (Some "producer-runtime") (V.generator_runtime original);
        expected_prompt:=Some (V.system_prompt_text original);
        Alcotest.(check string) "captured title" task.Masc_domain.title frozen.AR.task_title;
        let original_note=Yojson.Safe.Util.(Yojson.Safe.from_string frozen.completion_notes
          |> member "verification_request" |> member "output" |> member "completion_note" |> to_string) in
        Alcotest.(check string) "captured completion note" "original completion note" original_note;
        let backlog=get (Workspace_backlog.read_backlog_r config) in
        Workspace_core.write_backlog config {backlog with tasks=List.map (fun (task:Masc_domain.task) ->
          if task.id=task_id then {task with title="edited wake title"} else task) backlog.tasks};
        (* Replace only fixture input fields while preserving the saved subject
           and submitted snapshot. No producer or new submission is executed. *)
        let changed={submitted with output=output "edited wake completion note" wake_producer} in
        let request_path=Filename.concat (Store.verifications_dir config.base_path)
          (verification_id ^ ".json") in
        get (Fs_compat.save_file_atomic request_path
          (Yojson.Safe.pretty_to_string (Verification.request_to_yojson changed)));
        let wake_task=task_in_backlog config in
        Alcotest.(check string) "re-entry sees edited Task title" "edited wake title" wake_task.title;
        let wake_request=get (Verification.load_request config.base_path verification_id) in
        Alcotest.(check string) "re-entry sees edited completion note" "edited wake completion note"
          Yojson.Safe.Util.(wake_request.output |> member "completion_note" |> to_string);
        (match get (Verification.producer_execution wake_request) with
         | Some observed ->
           Alcotest.(check bool) "wake carries the different producer execution" true
             (observed=wake_producer && observed<>original_producer);
           Alcotest.(check string) "both producer executions use the same actor" original_producer.actor observed.actor;
           Alcotest.(check string) "both producer executions use the same runtime" original_producer.runtime_id observed.runtime_id
         | None -> Alcotest.fail "fixture wake has no producer execution");
        Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
          (fun () -> Ok ["fixture-reviewer",Types_core.Catalog_slot]);
        get (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock
          ~task:wake_task ~assignee:producer ~verification_id);
        Alcotest.(check int) "re-admission dispatches one reviewer" 1 !reviewer_calls;
        let rows ()=Dated_jsonl.read_recent (Cal.store ~base_path) 10 in
        let row=match rows () with [row] -> row
          | _ -> Alcotest.fail "expected exactly one actual calibration row" in
        let expected_hash=Agent_core_sha256.(digest_string
          (frozen.task_title ^ "\n" ^ frozen.completion_notes) |> to_hex) in
        Alcotest.(check string) "calibration title is the reviewed title" frozen.task_title
          Yojson.Safe.Util.(row |> member "task_title" |> to_string);
        Alcotest.(check string) "calibration hash binds reviewed title and notes" expected_hash
          Yojson.Safe.Util.(row |> member "notes_hash" |> to_string);
        Alcotest.(check string) "calibration row names the original Task" task_id
          Yojson.Safe.Util.(row |> member "task_id" |> to_string);
        Alcotest.(check string) "calibration row has the actual verdict" "approve:checked original"
          Yojson.Safe.Util.(row |> member "verdict" |> to_string);
        Alcotest.(check bool) "calibration does not attribute the wake producer execution" true
          (Yojson.Safe.Util.member "producer_execution" row = `Null);
        Alcotest.(check string) "calibration keeps the original generator runtime" "producer-runtime"
          Yojson.Safe.Util.(row |> member "generator_runtime" |> to_string);
        Alcotest.(check bool) "calibration retains the observed evaluator execution" true
          (Yojson.Safe.equal (Runtime_response_identity.to_yojson evaluator)
            (Yojson.Safe.Util.member "evaluator_execution" row));
        get (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock
          ~task:(task_in_backlog config) ~assignee:producer ~verification_id);
        Alcotest.(check int) "committed recovery does not dispatch another reviewer" 1 !reviewer_calls;
        Alcotest.(check bool) "committed recovery does not rewrite calibration" true (rows ()=[row])))))

let operator_act config = function
  | `Cancelled -> get (Workspace.cancel_task_as_operator_r config ~operator_id:"race-operator"
      ~task_id ~reason:"operator won before the retained verifier commit" ()
      |> Result.map_error Masc_domain.masc_error_to_string)
  | `Done | `Rejected as choice ->
    let verdict=match choice with `Done -> Masc_domain.Verdict_approved
      | `Rejected -> Masc_domain.Verdict_rejected { reason="operator requests repair"; flaws = None } in
    get (Workspace.commit_verdict_r config ~authority:(Masc_domain.Human_operator {operator_id="race-operator"})
      ~task_id ~verification_id ~verdict ~notes:"operator-owned decision" ()
      |> Result.map_error Masc_domain.masc_error_to_string)

let assert_terminal_ack store =
  let saved=load_host store in
  (match (P.observer (O.progress saved)).completion with
   | Masc.Lane_addon_request_receipt.Acknowledged _ -> ()
   | Unobserved | Pending _ -> Alcotest.fail "terminal publication was not acknowledged");
  Alcotest.(check int) "acknowledged original leaves pending discovery" 0
    (List.length (loaded (pending ~store ~installation_id:host_installation ~package_id:host_package)))

let test_judged_boot_respects_terminal_operator () =
  List.iter (fun terminal -> with_observed_host (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id:host_installation
      ~package_id:host_package first authority));
    ignore (operator_act config terminal);
    let current=task_in_backlog config in
    let before=Masc_domain.task_to_yojson current in
    let captured=get (Masc.Verifier_review_commit_intent.before_of_status ~original:first task.task_status) in
    let malformed_before=match captured with
      | `Assoc fields -> `Assoc (List.map (fun (key,value) ->
          if key="status" then key,(match value with `Assoc status -> `Assoc (("unknown_metadata",`Null)::status)
            | _ -> Alcotest.fail "captured Task status is not an object") else key,value) fields)
      | _ -> Alcotest.fail "captured before-state is not an object" in
    (match Masc.Verifier_review_commit_intent.before_status ~original:first malformed_before with
     | Error _ -> () | Ok _ -> Alcotest.fail "lossy status decoding accepted unknown captured metadata");
    let path=Filename.concat (Workspace_core.masc_dir config) "terminal-operator-runs.jsonl" in
    let registry=R.replay path in
    let outcome=Host.process_original_once ~registry ~config ~sw ~clock ~task:current
      ~assignee:producer ~verification_id in
    let authority=match R.get (R.replay path) ~verification_id with
     | Some {status=Completed {outcome=Superseded_by {authority};_};_} ->
       Alcotest.(check bool) "durable terminal authority is nonblank" true (String.length authority>0);
       authority
     | Some _ | None -> Alcotest.fail "actual durable publication was not superseded" in
    expect_superseded ~authority outcome;
    Alcotest.(check bool) "late verifier preserves actual operator state" true
      (Yojson.Safe.equal before (Masc_domain.task_to_yojson (task_in_backlog config)));
    (match P.phase (O.progress (load_host store)) with
     | Conflicted _ -> () | _ -> Alcotest.fail "third-state authority was not durably conflicted");
    assert_terminal_ack store;
    let bytes=Fs_compat.load_file path in
    expect_superseded ~authority (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock
      ~task ~assignee:producer ~verification_id);
    assert_terminal_ack store;
    Alcotest.(check string) "stale queued Awaiting call cannot reset acknowledged Superseded row"
      bytes (Fs_compat.load_file path);
    let malformed=match current.Masc_domain.task_status with
      | Done done_ -> {current with task_status=Done {done_ with assignee=""}}
      | Cancelled cancelled -> {current with task_status=Cancelled {cancelled with cancelled_by=""}}
      | _ -> Alcotest.fail "operator terminal fixture is not terminal" in
    (match Publication.superseding_state ~task_id ~verification_id
       (`Assoc ["conflicting_task",Masc_domain.task_to_yojson malformed]) with
     | Error _ -> () | Ok _ -> Alcotest.fail "blank terminal identity became quiet authority");
    retire_ledger config;
    check_unverifiable ~issue:"commit_conflict" config;
    Alcotest.(check int) "terminal boot never invokes another reviewer" 1 !calls)) [`Done;`Cancelled]

let test_a_task_that_still_awaits_is_not_superseded () = with_observed_host
  (fun ~config:_ ~store:_ ~clock:_ ~sw:_ ~task ~first:_ ~authority:_ ~calls:_ ->
    let edited_by_hand={task with Masc_domain.task_status=(match task.Masc_domain.task_status with
      | AwaitingVerification awaiting -> AwaitingVerification {awaiting with assignee="somebody-else"}
      | _ -> Alcotest.fail "the reviewed fixture does not await its verification")} in
    match Publication.superseding_state ~task_id ~verification_id
       (`Assoc ["conflicting_task",Masc_domain.task_to_yojson edited_by_hand]) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "a Task that still awaits this verification asks nobody to look")

let test_actual_before_apply_authority_race () =
  List.iter (fun terminal -> with_observed_host (fun ~config ~store ~clock ~sw:_ ~task ~first ~authority ~calls ->
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id:host_installation
      ~package_id:host_package first authority));
    let reads=ref 0 and applies=ref 0 in
    let observe ~config ~original ~judgment ~authority change = incr reads;
      Host.observe_original ~config ~original ~judgment ~authority change in
    let apply ~config ~original ~judgment ~authority ~evidence_reads change =
      incr applies;ignore (operator_act config terminal);
      let refused=Host.apply_original ~config ~original ~judgment ~authority ~evidence_reads change in
      (match refused with
       | Error (Host.Workspace_commit_refused (Masc_domain.Task (Masc_domain.Task_error.InvalidState _))) -> ()
       | _ -> Alcotest.fail "real operator race did not produce the actual typed InvalidState refusal");
      refused in
    let commit ~observe ~apply store =
      match Host.commit_original_with_effects ~observe ~apply ~config ~task ~store ~attempt:0
        ~installation_id:host_installation ~package_id:host_package ~verification_id with
      | Error detail -> detail
      | Ok () -> Alcotest.fail "a verdict that lost to the operator was reported as committed" in
    let told=commit ~observe ~apply store in
    let observed=match P.phase (O.progress (load_host store)) with
      | Conflicted (_,observed) -> observed
      | _ -> Alcotest.fail "actual before/apply race did not retain its authoritative conflict" in
    Alcotest.(check int) "one real apply; refusal never reapplies" 1 !applies;
    Alcotest.(check int) "one before-read and one refusal read" 2 !reads;
    expect_superseded ~authority:(get (Publication.superseding_state ~task_id ~verification_id observed))
      (Error told);
    let reopened=Masc.Lane_addon_store.create ~root:(Masc.Lane_addon_store.root store) in
    Alcotest.(check string) "a reopened original tells the same end without another look" told
      (commit reopened
         ~observe:(fun ~config:_ ~original:_ ~judgment:_ ~authority:_ _ ->
           Alcotest.fail "cached conflict reread the Task")
         ~apply:(fun ~config:_ ~original:_ ~judgment:_ ~authority:_ ~evidence_reads:_ _ ->
           Alcotest.fail "cached conflict reapplied"));
    Alcotest.(check int) "operator race and restart retain one review" 1 !calls)) [`Done;`Cancelled;`Rejected]

let test_atomic_judgment_observation_unconfirmed () = with_observed_host
  (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
    let started_at=Eio.Time.now clock in
    let path=Filename.concat (Workspace_core.masc_dir config) "unconfirmed-runs.jsonl" in
    let registry=R.replay path in
    R.register_running registry ~verification_id ~task_id ~producer
      ~authority_kind:(Masc.Verification_run_registry.authority_kind_of_completion_authority Publication.authority)
      ~authority_actor:(Masc_domain.completion_authority_actor Publication.authority) ~started_at;
    let before=Fs_compat.load_file path in
    let writes=ref 0 in
    let save_then_error store ~scope ~request_id json =
      incr writes;
      match Masc.Lane_addon_store.save_tool_request_owner store ~scope ~request_id json with
      | Ok () -> Error "lost owner publication reply after actual durable save"
      | Error detail -> Error detail in
    let advance_events ~store retained events = match events with
      | [P.Judgment_retained _; Observer (Masc.Lane_addon_request_receipt.Intended (Registration,_))] ->
        O.For_testing.advance_events
          ~publish:(Masc.Lane_addon_tool_request_owner.For_testing.advance_events ~save:save_then_error)
          ~store retained events
      | _ -> O.advance_events ~store retained events in
    let result=W.For_testing.run_attempt ~advance_events ~prepare_notes:domain_notes
      ~prepare_observer_registration:(execution_observer ~clock ~started_at
        ~before:task.Masc_domain.task_status ~original:first)
      ~store ~verification_id ~attempt:0 ~installation_id:host_installation ~package_id:host_package
      ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority) ~provider_rest:(fun _ -> AR.No_stated_rest) () in
    (match result with Error (W.Persistence_unavailable _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "actual unconfirmed save was not preserved as typed worker failure");
    Alcotest.(check int) "atomic judgment+registration uses one real final write" 1 !writes;
    let saved=load_host store in
    (match P.phase (O.progress saved),(P.observer (O.progress saved)).registration with
     | Judged _,Masc.Lane_addon_request_receipt.Pending _ -> ()
     | _ -> Alcotest.fail "durable atomic save split the judgment from actual observations");
    let overwritten=Host.unless_original_publication ~store ~verification_id ~task_id ~producer
      ~otherwise:(fun () -> R.mark_completed registry ~verification_id
        ~outcome:(R.Raised {detail="ordinary returned-error completion must not overwrite"})
        ~tools:[] ~elapsed_s:0. ()) in
    Alcotest.(check bool) "actual Caa returned-error guard preserves retained publication" false overwritten;
    Alcotest.(check string) "typed worker failure did not write a competing completion" before (Fs_compat.load_file path);
    get (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock ~task
      ~assignee:producer ~verification_id);
    assert_terminal_ack store;
    Alcotest.(check int) "unconfirmed reply never invokes another reviewer" 1 !calls)

let test_terminal_publication_cancel_then_boot_without_task () = with_observed_host
  (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
    ignore (loaded (run_observed ~clock ~task ~store ~installation_id:host_installation
      ~package_id:host_package first authority));
    ignore (operator_act config `Cancelled);
    let path=Filename.concat (Workspace_core.masc_dir config) "cancelled-publication-runs.jsonl" in
    let registry=R.replay path in
    let execution=match (P.observer (O.progress (load_host store))).registration with
      | Pending receipt -> get (R.completed_run_of_yojson (Yojson.Safe.Util.member "execution" receipt.payload))
      | _ -> Alcotest.fail "execution observations were not retained atomically" in
    (* Valid synthetic retention controls are newer than the actual target.
       The confirmed target therefore leaves the ordinary projection at once. *)
    for index=1 to R.max_completed_retained do
      let row={execution with verification_id=Printf.sprintf "retention-control-%d" index;
        task_id=Printf.sprintf "retention-task-%d" index;started_at=execution.started_at +. float_of_int (index+1000);
        status=R.Completed {outcome=R.Not_reviewed {gate="fixture";detail="retention control"};
          evaluator_runtime=None;elapsed_s=0.;tools=[]}} in
      get (R.publish_terminal_confirmed registry ~expected:row |> Result.map_error R.publication_error_to_string)
    done;
    let hook=Atomic.get R.change_observer_fn in
    Fun.protect ~finally:(fun () -> Atomic.set R.change_observer_fn hook) (fun () ->
      Atomic.set R.change_observer_fn (fun () -> raise (Eio.Cancel.Cancelled Exit));
      (try ignore (Host.process_original_once ~registry ~config ~sw ~clock
         ~task:(task_in_backlog config) ~assignee:producer ~verification_id);
         Alcotest.fail "post-confirmation cancellation did not propagate"
       with Eio.Cancel.Cancelled _ -> ()));
    (match R.get registry ~verification_id with None -> ()
     | Some _ -> Alcotest.fail "retention did not immediately prune the target projection");
    (match (P.observer (O.progress (load_host store))).completion with
     | Pending _ -> () | _ -> Alcotest.fail "cancelled completion must remain unacknowledged");
    let frozen=match (P.observer (O.progress (load_host store))).completion with
      | Pending receipt -> get (R.completed_run_of_yojson receipt.payload)
      | _ -> Alcotest.fail "pending exact completion disappeared" in
    ignore (get (Workspace.delete_task_r config ~task_id
      |> Result.map_error Masc_domain.masc_error_to_string));
    (match Workspace.read_task_inspection_r config ~task_id with
     | Ok (Task_unobserved | Task_deletion_recorded _) -> ()
     | Ok (Inspected_task _) | Error _ -> Alcotest.fail "actual deletion fixture still exposes a Task");
    let reopened=Masc.Lane_addon_store.create ~root:(Masc.Lane_addon_store.root store) in
    (* Actual registry replay compacts retained history. The absent original
       may therefore be reconstructed from its immutable pending receipt. *)
    let restarted_registry=R.replay path in
    let count,failures=Host.recover_original_publications ~registry:restarted_registry ~config ~sw ~clock in
    Alcotest.(check int) "actual production boot discovers terminal original without Task" 1 count;
    Alcotest.(check (list string)) "boot publication failures" [] failures;
    assert_terminal_ack reopened;
    let acknowledged=match (P.observer (O.progress (load_host reopened))).completion with
      | Acknowledged receipt -> get (R.completed_run_of_yojson receipt.payload)
      | _ -> Alcotest.fail "recovered completion was not acknowledged" in
    Alcotest.(check bool) "recovery preserves the entire original pending row" true (frozen=acknowledged);
    (match frozen.status,execution.status with
     | R.Completed actual,R.Completed original ->
       Alcotest.(check bool) "recovery preserves original clock, tools, runtime and elapsed" true
         (frozen.started_at=execution.started_at && actual.tools=original.tools
           && actual.evaluator_runtime=original.evaluator_runtime && actual.elapsed_s=original.elapsed_s);
       (match actual.outcome with Superseded_by _ -> ()
        | _ -> Alcotest.fail "recovery changed the actual terminal outcome")
     | _ -> Alcotest.fail "recovery row lacks completion facts");
    let after_recovery=Fs_compat.load_file path in
    get (R.publish_terminal_confirmed restarted_registry ~expected:frozen
      |> Result.map_error R.publication_error_to_string);
    Alcotest.(check string) "fresh exact durable confirmation appends no different completion"
      after_recovery (Fs_compat.load_file path);
    let compacted_registry=R.replay path in
    let after_compaction=Fs_compat.load_file path in
    let authority=match frozen.status with
      | R.Completed {outcome=R.Superseded_by {authority};_} -> authority
      | Running | Completed _ -> Alcotest.fail "frozen terminal receipt is not superseded" in
    expect_superseded ~authority (Host.process_original_once ~registry:compacted_registry ~config ~sw ~clock
      ~task ~assignee:producer ~verification_id);
    assert_terminal_ack reopened;
    Alcotest.(check string) "stale Awaiting call cannot resurrect an ACKed pruned original"
      after_compaction (Fs_compat.load_file path);
    (match R.get compacted_registry ~verification_id with
     | None -> () | Some _ -> Alcotest.fail "stale call recreated the pruned registry row");
    let count,failures=Host.recover_original_publications ~registry:compacted_registry ~config ~sw ~clock in
    Alcotest.(check int) "ACK prevents reactivation after registry compaction/pruning" 0 count;
    Alcotest.(check (list string)) "post-ACK boot failures" [] failures;
    Alcotest.(check string) "post-ACK discovery does not resurrect a pruned registry row"
      after_compaction (Fs_compat.load_file path);
    Alcotest.(check int) "publication boot never calls another model" 1 !calls)

let test_atomic_observation_cancel_then_actual_host () = with_observed_host
  (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
    let started_at=Eio.Time.now clock in
    let path=Filename.concat (Workspace_core.masc_dir config) "atomic-cancel-runs.jsonl" in
    let registry=R.replay path in
    R.register_running registry ~verification_id ~task_id ~producer
      ~authority_kind:(Masc.Verification_run_registry.authority_kind_of_completion_authority Publication.authority)
      ~authority_actor:(Masc_domain.completion_authority_actor Publication.authority) ~started_at;
    let before=Fs_compat.load_file path in
    (try ignore (W.run_attempt ~prepare_notes:domain_notes
       ~prepare_observer_registration:(execution_observer ~clock ~started_at
         ~before:task.Masc_domain.task_status ~original:first)
       ~on_verdict:(fun _ -> raise (Eio.Cancel.Cancelled Exit))
       ~store ~verification_id ~attempt:0 ~installation_id:host_installation ~package_id:host_package
       ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority) ~provider_rest:(fun _ -> AR.No_stated_rest) ());
       Alcotest.fail "post-atomic judgment cancellation did not propagate"
     with Eio.Cancel.Cancelled _ ->
       let overwritten=Host.unless_original_publication ~store ~verification_id ~task_id ~producer
         ~otherwise:(fun () -> R.mark_completed registry ~verification_id
           ~outcome:(R.Review_cancelled {detail="ordinary cancellation must not overwrite"})
           ~tools:[] ~elapsed_s:0. ()) in
       Alcotest.(check bool) "actual Caa cancellation guard preserves atomic original" false overwritten);
    Alcotest.(check string) "post-save cancellation does not publish competing completion" before (Fs_compat.load_file path);
    let saved=load_host store in
    (match List.rev (P.events (O.progress saved)) with
     | Observer (Masc.Lane_addon_request_receipt.Intended (Registration,_)) :: Judgment_retained _ :: _ -> ()
     | _ -> Alcotest.fail "actual judgment and observation were not one ordered owner publication");
    get (Host.process_original_once ~registry:(R.replay path) ~config ~sw ~clock ~task
      ~assignee:producer ~verification_id);
    assert_terminal_ack store;
    (match (task_in_backlog config).Masc_domain.task_status with
     | Done _ -> () | _ -> Alcotest.fail "fresh host did not commit the retained original");
    Alcotest.(check int) "post-save cancellation and fresh host retain one model call" 1 !calls)

let test_one_unpublishable_original_does_not_starve_boot () = with_observed_host
  (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
    let result=loaded (run_observed ~clock ~task ~store ~installation_id:host_installation
      ~package_id:host_package first authority) in
    get (Host.commit_original ~config ~task ~store ~attempt:0 ~installation_id:host_installation
      ~package_id:host_package ~verification_id);
    (* This deliberately unpublishable owned journal has no execution receipt.
       It is a negative recovery control, never claimed as actual Task proof. *)
    let bad_id="unpublishable-control-1" in
    let bad=get (V.prepare ~generator_runtime:None ~verification_id:bad_id ~attempt:0 ~question
      ~lookup:(V.lookup_of_authority authority) request) in
    retained (O.retain ~store ~verification_id:bad_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package bad);
    let record=loaded (O.load_retained ~store ~verification_id:bad_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package) in
    let judgment=get (O.judgment_to_json ~original:bad ~notes:"unpublishable control" result) in
    ignore (loaded (O.advance_events ~store record [P.Dispatch_intended;Judgment_retained judgment;
      Commit_intended {before=`Null;after=`Null};Commit_conflicted (`Assoc ["unobserved",`Bool true])]));
    let inventoried=loaded (pending ~store ~installation_id:host_installation ~package_id:host_package) in
    (match inventoried with
     | bad::_ when V.verification_id (O.original bad)=bad_id -> ()
     | _ -> Alcotest.fail "negative control must precede the healthy original in actual discovery");
    let path=Filename.concat (Workspace_core.masc_dir config) "independent-publications.jsonl" in
    let count,failures=Host.recover_original_publications ~registry:(R.replay path) ~config ~sw ~clock in
    Alcotest.(check int) "bad first key does not suppress actual healthy publication" 1 count;
    Alcotest.(check int) "unprovable original remains an explicit failure" 1 (List.length failures);
    (match (P.observer (O.progress (load_host store))).completion with
     | Masc.Lane_addon_request_receipt.Acknowledged _ -> ()
     | _ -> Alcotest.fail "healthy sibling did not reach its durable ACK");
    (match R.get (R.replay path) ~verification_id with
     | Some {status=Completed {outcome=Approved _;_};_} -> ()
     | _ -> Alcotest.fail "healthy sibling has no durable actual completion");
    Alcotest.(check int) "boot failures never cause a second review" 1 !calls)

let test_missing_observer_refuses_before_domain_mutation () =
  let exercise ~observed phase = with_observed_host
    (fun ~config ~store ~clock ~sw ~task ~first ~authority ~calls ->
      let result=loaded (if observed then
          run_observed ~clock ~task ~store ~installation_id:host_installation
            ~package_id:host_package first authority
        else (W.run_attempt ~prepare_notes:domain_notes ~store ~verification_id ~attempt:0
          ~installation_id:host_installation ~package_id:host_package
          ~base_path:(A.task_review_base_path authority) ~prepare_authority:(fun () -> Ok authority)
          ~provider_rest:(fun _ -> AR.No_stated_rest) () |> Result.map snd)) in
      Alcotest.(check int) "fixture actually ran its original reviewer" 1 !calls;
      let judged=load_host store in
      let judgment=match P.phase (O.progress judged) with
        | Judged judgment -> judgment
        | _ -> Alcotest.fail "actual worker did not retain its judgment" in
      let original=O.original judged in
      let before=get (Masc.Verifier_review_commit_intent.before_of_status
        ~original task.Masc_domain.task_status) in
      let change=get (Masc.Verifier_review_commit_intent.prepare
        ~original ~judgment ~authority:Publication.authority ~before) in
      let notes,_started_at,decoded,verdict=get (Masc.Verifier_review_commit_intent.decode
        ~original ~judgment ~authority:Publication.authority change) in
      Alcotest.(check string) "strict retained intent binds the actual host notes" (domain_notes result) notes;
      Alcotest.(check bool) "strict retained intent binds the actual review" true
        (Yojson.Safe.equal (O.result_to_json result) (O.result_to_json decoded));
      (match verdict with AR.Approve "checked" -> ()
       | _ -> Alcotest.fail "strict retained intent has no actual approval");
      Alcotest.(check bool) "actual host read confirms this valid intent could apply" true
        (Yojson.Safe.equal change.P.before (get (Host.observe_original ~config ~original
          ~judgment ~authority:Publication.authority change)));
      let staged=match phase with
        | `Judged -> judged
        | `Committing | `Commit_unknown -> loaded (O.advance ~store judged (P.Commit_intended change)) in
      let staged=match phase with
        | `Judged | `Committing -> staged
        | `Commit_unknown -> loaded (O.advance ~store staged
            (P.Commit_uncertain (`Assoc ["fixture",`String "retained commit reply unknown"]))) in
      (match phase,P.phase (O.progress staged) with
       | `Judged,Judged _ | `Committing,Committing _ | `Commit_unknown,Commit_unknown _ -> ()
       | _ -> Alcotest.fail "actual owner events did not reach the selected recovery phase");
      let events=P.events (O.progress staged) in
      (match phase with
       | `Judged -> ()
       | `Committing -> check_unverifiable ~issue:"commit_intended" config
       | `Commit_unknown -> check_unverifiable ~issue:"commit_unknown" config);
      let raw_task=Fs_compat.load_file (Workspace_backlog.backlog_path config) in
      let observations=ref 0 and applications=ref 0 in
      let observe ~config ~original ~judgment ~authority change =
        incr observations;Host.observe_original ~config ~original ~judgment ~authority change in
      let apply ~config ~original ~judgment ~authority ~evidence_reads change =
        incr applications;
        Host.apply_original ~config ~original ~judgment ~authority ~evidence_reads change in
      (* The verdict event carries what the review read, read from the execution
         journal at the commit. This fixture retained its judgment with no
         execution, so the event names why it lists no reads. *)
      let commit ()=
        let payloads=ref [] in
        let previous=Atomic.get Workspace_hooks.activity_emit_fn in
        Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous) (fun () ->
          Atomic.set Workspace_hooks.activity_emit_fn (fun config ~actor ?subject ~kind ~payload ~tags () ->
            payloads:=(kind,payload)::!payloads;previous config ~actor ?subject ~kind ~payload ~tags ());
          let result=Host.commit_original_with_effects ~observe ~apply ~config ~task ~store ~attempt:0
            ~installation_id:host_installation ~package_id:host_package ~verification_id in
          (match List.find_opt (fun (kind,_) -> String.equal kind "task.approved") !payloads with
           | Some (_,payload) ->
             Alcotest.(check bool) "the verdict event says why it lists no reads" true
               (Yojson.Safe.equal (Yojson.Safe.Util.member "evidence_reads" payload)
                  (`Assoc ["unavailable",`String "historical original has no durable execution locator"]))
           | None -> ());
          result) in
      let path=Filename.concat (Workspace_core.masc_dir config) "missing-observer-runs.jsonl" in
      let registry=R.replay path in
      let registry_bytes ()=if Fs_compat.file_exists path then Some (Fs_compat.load_file path) else None in
      let raw_registry=registry_bytes () in
      if observed then (
        get (commit ());
        Alcotest.(check int) "observed sibling executes exactly one real domain apply" 1 !applications;
        Alcotest.(check int) "observed sibling reads before and confirms after" 2 !observations;
        (match (task_in_backlog config).Masc_domain.task_status with
         | Done _ -> () | _ -> Alcotest.fail "observed valid sibling did not commit the actual Task");
        get (Host.process_original_once ~registry ~config ~sw ~clock ~task:(task_in_backlog config)
          ~assignee:producer ~verification_id);
        assert_terminal_ack store;
        (match R.get (R.replay path) ~verification_id with
         | Some {status=Completed {outcome=Approved {reason="checked"};_};_} -> ()
         | _ -> Alcotest.fail "observed sibling has no durable actual terminal publication"))
      else (
        (match (P.observer (O.progress staged)).registration with
         | Masc.Lane_addon_request_receipt.Unobserved -> ()
         | Pending _ | Acknowledged _ -> Alcotest.fail "negative control unexpectedly has observations");
        let missing="original execution observations were not retained; recovery cannot reconstruct tools or elapsed time" in
        let expect_missing = function
          | Error detail -> Alcotest.(check string) "exact missing observations cause the refusal" missing detail
          | Ok () -> Alcotest.fail "missing actual observations authorized a domain commit" in
        expect_missing (commit ());
        Alcotest.(check int) "missing observations refuse before actual host observation" 0 !observations;
        Alcotest.(check int) "missing observations refuse before actual domain apply call" 0 !applications;
        expect_missing (Host.process_original_once ~registry ~config ~sw ~clock ~task
          ~assignee:producer ~verification_id);
        Alcotest.(check string) "unprovable recovery preserves the raw actual Task"
          raw_task (Fs_compat.load_file (Workspace_backlog.backlog_path config));
        Alcotest.(check bool) "unprovable recovery preserves the exact owner phase and events" true
          (events=P.events (O.progress (load_host store)));
        Alcotest.(check (option string)) "unprovable recovery publishes no competing registry row"
          raw_registry (registry_bytes ()));
      Alcotest.(check int) "recovery never adds another reviewer call" 1 !calls) in
  List.iter (fun phase -> exercise ~observed:false phase;exercise ~observed:true phase)
    [`Judged;`Committing;`Commit_unknown]

let test_operator_reconciliation_unblocks_repair_required_task () =
  with_workspace_env (fun env config store ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      get (Runtime_agent_execution_runtime.initialize ~sw
             ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1
           |> Result.map_error Runtime_agent_execution_runtime.initialization_error_to_string);
      let task = prepare_domain config in
      let output =
        `Assoc
          [ "completion_note", `String "operator reconciliation fixture"
          ; "evidence_refs", `List []
          ; "required_artifacts", `List []
          ; ( "submitted_evidence"
            , `List
                [ Store.submitted_evidence_item_to_yojson
                    (Store.Evidence_note "fixture evidence") ] )
          ]
      in
      ignore (get (Verification.create_request ~base_path:config.base_path ~task_id
        ~worker:producer ~request_id:verification_id ~criteria:[] ~output ()));
      let path = Filename.concat (Workspace_core.masc_dir config) "operator-reconcile-runs.jsonl" in
      let registry = R.replay path in
      let attempt0_calls = ref 0 in
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
          incr attempt0_calls;
          (match execution_owner with
           | Some owner ->
             (* The execution is recorded and its journal is gone, so nobody
                can say what the reviewer reported. *)
             get (owner.AR.on_execution_ready ~runtime_id:"fixture-native"
               ~execution:(Types_core.Native_execution {call_id="lost-journal"}))
           | None -> Alcotest.fail "attempt 0 missing execution_owner");
          raise (Eio.Cancel.Cancelled Exit))
        (fun () ->
          match Host.process_original_once ~registry ~config ~sw ~clock ~task
                  ~assignee:producer ~verification_id with
          | exception Eio.Cancel.Cancelled Exit -> ()
          | exception exn -> raise exn
          | Ok () | Error _ -> Alcotest.fail "attempt 0 cancellation did not propagate");
      Alcotest.(check int) "attempt 0 invoked reviewer once before cancellation" 1 !attempt0_calls;
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
          Alcotest.fail "restart must not invoke a reviewer while original requires repair")
        (fun () ->
          match Host.process_original_once ~registry ~config ~sw ~clock ~task
                  ~assignee:producer ~verification_id with
          | Error _ -> ()
          | Ok () -> Alcotest.fail "a review without its journal unexpectedly committed");
      (match R.get (R.replay path) ~verification_id with
       | Some { status = R.Completed { outcome = R.Execution_repair_required _; _ }; _ } -> ()
       | Some _ | None -> Alcotest.fail "registry did not record Execution_repair_required");
      let version = (get (Workspace_backlog.read_backlog_r config)).version in
      (match Masc.Completion_authority_agent.reconcile_verification_original_r
               config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
               ~expected_version:(version + 1) ~expected_verification_id:verification_id
               ~reason:"stale version check" () with
       | Error (Masc_domain.Task (Masc_domain.Task_error.BacklogVersionConflict _)) -> ()
       | Ok _ | Error _ -> Alcotest.fail "stale backlog version was not rejected");
      (match Masc.Completion_authority_agent.reconcile_verification_original_r
               config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
               ~expected_version:version ~expected_verification_id:"vrf-other"
               ~reason:"wrong verification check" () with
       | Error (Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded _)) -> ()
       | Ok _ | Error _ -> Alcotest.fail "wrong verification_id was not rejected");
      (match Masc.Completion_authority_agent.reconcile_verification_original_r
               config ~operator_actor:"operator" ~task_id ~expected_assignee:"other-agent"
               ~expected_version:version ~expected_verification_id:verification_id
               ~reason:"wrong assignee check" () with
       | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
       | Ok _ | Error _ -> Alcotest.fail "wrong assignee was not rejected");
      let report =
        match Masc.Completion_authority_agent.reconcile_verification_original_r
                config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
                ~expected_version:version ~expected_verification_id:verification_id
                ~reason:"previous runtime exited without verdict" () with
        | Ok report -> report
        | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
      in
      Alcotest.(check int) "reconciled frontier attempt 0" 0 report.reconciled_attempt;
      Alcotest.(check bool) "offline runtime reports review_scheduled=false" false report.review_scheduled;
      (match (task_in_backlog config).Masc_domain.task_status with
       | Masc_domain.AwaitingVerification { verification_id = current_vid; _ } ->
         Alcotest.(check string) "reconciliation never silently marks Done" verification_id current_vid
       | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ ->
         Alcotest.fail "reconciliation mutated Task status before real re-verification");
      let closed_attempt = loaded (O.load_retained ~store ~verification_id ~attempt:0
        ~installation_id:host_installation ~package_id:host_package) in
      Alcotest.(check bool) "prior execution Waiting evidence is preserved" true
        (List.exists (function P.Execution_observed (P.Waiting _) -> true | _ -> false)
           (P.events (O.progress closed_attempt)));
      (match Masc.Completion_authority_agent.reconcile_verification_original_r
               config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
               ~expected_version:version ~expected_verification_id:verification_id
               ~reason:"duplicate reconciliation check" () with
       | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
       | Ok _ | Error _ -> Alcotest.fail "second reconciliation on already closed attempt succeeded");
      let calls = ref 0 in
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
          incr calls;
          Ok { AR.selected_runtime_id = "fixture-reviewer"
             ; evaluator_execution = None
             ; verdict = Some (AR.Approve "verified on attempt 1 after reconciliation") })
        (fun () ->
          get (Host.process_original_once ~registry ~config ~sw ~clock
                 ~task:(task_in_backlog config) ~assignee:producer ~verification_id);
          Alcotest.(check int) "fresh review ran once on attempt 1" 1 !calls;
          ignore (loaded (O.load_retained ~store ~verification_id ~attempt:1
            ~installation_id:host_installation ~package_id:host_package));
          (match (task_in_backlog config).Masc_domain.task_status with
           | Masc_domain.Done _ -> ()
           | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Cancelled _ ->
             Alcotest.fail "task did not leave awaiting_verification after fresh review");
          (match R.get (R.replay path) ~verification_id with
           | Some { status = R.Completed { outcome = R.Approved { reason }; _ }; _ } ->
             Alcotest.(check string) "approved reason recorded"
               "verified on attempt 1 after reconciliation" reason
           | Some _ | None -> Alcotest.fail "approved run was not recorded in registry"))))

let test_operator_reconciliation_refuses_non_repair_phases () =
  with_workspace_runtime (fun config store clock ->
    let task = prepare_domain config in
    let a = authority config in
    let first = original a 0 in
    retained (O.retain ~store ~verification_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package first);
    let version = (get (Workspace_backlog.read_backlog_r config)).version in
    (match Masc.Completion_authority_agent.reconcile_verification_original_r
             config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
             ~expected_version:version ~expected_verification_id:verification_id
             ~reason:"cannot reconcile undispatched original" () with
     | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
     | Ok _ | Error _ -> Alcotest.fail "undispatched Captured attempt was reconciled");
    with_reviewer
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
           ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
           ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        Ok { AR.selected_runtime_id = "fixture-reviewer"
           ; evaluator_execution = None
           ; verdict = Some (AR.Approve "already judged") })
      (fun () ->
        ignore (loaded (run_observed ~clock ~task ~store ~installation_id:host_installation
          ~package_id:host_package first a));
        (match Masc.Completion_authority_agent.reconcile_verification_original_r
                 config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
                 ~expected_version:version ~expected_verification_id:verification_id
                 ~reason:"cannot discard retained judgment" () with
         | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
         | Ok _ | Error _ -> Alcotest.fail "Judged original was reconciled")))

let test_operator_reconciliation_refuses_unavailable_observer_and_lock_contention () =
  (* 1. Uninitialized execution runtime: native execution cannot be observed, so
     reconciliation refuses with [StorageUnavailable] instead of closing a
     potentially live or verdict-settled execution. *)
  with_workspace_runtime (fun config store _clock ->
    ignore (prepare_domain config);
    let a = authority config in
    let first = original a 0 in
    retained (O.retain ~store ~verification_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package first);
    let loaded_first = loaded (O.load_retained ~store ~verification_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package) in
    let dispatched = loaded (O.advance ~store loaded_first P.Dispatch_intended) in
    let native_ref = get (Masc.Verifier_review_execution.capture ~original:first
      ~runtime_id:"fixture-native"
      ~execution:(Types_core.Native_execution { call_id = "unobservable-native-call" })) in
    let waiting = loaded (O.advance ~store dispatched (P.Execution_observed (P.Waiting native_ref))) in
    (match W.diagnose_pending ~base_path:config.base_path waiting with
     | W.Pending_observation_unavailable _ -> ()
     | Pending_awaiting | Pending_repair_required _ | Pending_no_verdict | Pending_verdict ->
       Alcotest.fail "uninitialized execution runtime was not classified as observation unavailable");
    let version = (get (Workspace_backlog.read_backlog_r config)).version in
    (match Masc.Completion_authority_agent.reconcile_verification_original_r
             config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
             ~expected_version:version ~expected_verification_id:verification_id
             ~reason:"offline observer must not close native execution" () with
     | Error (Masc_domain.System (Masc_domain.System_error.StorageUnavailable { store = store_name; _ })) ->
       Alcotest.(check string) "storage unavailable names execution journal"
         "verifier-execution-journal" store_name
     | Ok _ | Error _ ->
       Alcotest.fail "unavailable execution observer did not fail with StorageUnavailable");
    let still_pending = loaded (O.load_retained ~store ~verification_id ~attempt:0
      ~installation_id:host_installation ~package_id:host_package) in
    (match P.phase (O.progress still_pending) with
     | P.Dispatch_pending _ -> ()
     | Captured | Admission_wait _ | Judged _ | Committing _ | Commit_unknown _
     | Finished _ | Conflicted _ | Rejected _ | Subdividing _ | Subdivided _ ->
       Alcotest.fail "unavailable observer refusal unexpectedly mutated attempt phase"));
  (* 2. Active completion authority running the review: reconciliation returns
     [LockContention] while it runs. *)
  with_workspace_runtime (fun config _store clock ->
    ignore (prepare_domain config);
    let output =
      `Assoc
        [ "completion_note", `String "lock contention fixture"
        ; "evidence_refs", `List []
        ; "required_artifacts", `List []
        ; ( "submitted_evidence"
          , `List
              [ Store.submitted_evidence_item_to_yojson
                  (Store.Evidence_note "fixture evidence") ] )
        ]
    in
    ignore (get (Verification.create_request ~base_path:config.base_path ~task_id
      ~worker:producer ~request_id:verification_id ~criteria:[] ~output ()));
    let version = (get (Workspace_backlog.read_backlog_r config)).version in
    let entered, signal_entered = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    let released = ref false in
    let release_once () =
      if not !released then (
        released := true;
        Eio.Promise.resolve signal_release ())
    in
    with_reviewer
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
           ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
           ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        Eio.Promise.resolve signal_entered ();
        Eio.Promise.await release;
        Error (Agent_core.Error.Internal "lock contention fixture release"))
      (fun () ->
        Eio.Switch.run (fun sw ->
          Masc.Completion_authority_agent.start ~sw ~clock ~config;
          Fun.protect ~finally:release_once (fun () ->
            Eio.Time.with_timeout_exn clock 10.0 (fun () ->
              Eio.Promise.await entered);
            (match Masc.Completion_authority_agent.reconcile_verification_original_r
                     config ~operator_actor:"operator" ~task_id ~expected_assignee:producer
                     ~expected_version:version ~expected_verification_id:verification_id
                     ~reason:"cannot reconcile while active runtime holds review" () with
             | Error (Masc_domain.System (Masc_domain.System_error.LockContention _)) -> ()
             | Ok _ | Error _ ->
               Alcotest.fail "in-flight review did not refuse reconciliation with LockContention");
            release_once ()))))

let test_request_active_sweep_tracks_active_runtime () =
  with_workspace_runtime (fun config _store clock ->
    Alcotest.(check bool) "request_active_sweep returns false when offline" false
      (Masc.Completion_authority_agent.request_active_sweep ());
    Eio.Switch.run (fun sw ->
      Masc.Completion_authority_agent.start ~sw ~clock ~config;
      Alcotest.(check bool) "request_active_sweep wakes active runtime" true
        (Masc.Completion_authority_agent.request_active_sweep ()));
    Alcotest.(check bool) "request_active_sweep returns false after switch release" false
      (Masc.Completion_authority_agent.request_active_sweep ()))

let test_before_dispatch_auth_failure_records_no_official_session () =
  with_workspace_runtime (fun config store clock ->
    Eio.Switch.run (fun sw ->
      let task = prepare_domain config in
      let output =
        `Assoc
          [ "completion_note", `String "signed-out official client fixture"
          ; "evidence_refs", `List []
          ; "required_artifacts", `List []
          ; ( "submitted_evidence"
            , `List
                [ Store.submitted_evidence_item_to_yojson
                    (Store.Evidence_note "fixture evidence") ] )
          ]
      in
      ignore (get (Verification.create_request ~base_path:config.base_path ~task_id
        ~worker:producer ~request_id:verification_id ~criteria:[] ~output ()));
      let path = Filename.concat (Workspace_core.masc_dir config) "before-dispatch-auth-runs.jsonl" in
      let registry = R.replay path in
      with_reviewer
        (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error () ->
          let err =
            Agent_core.Error.Provider
              (Llm_provider.Error.AuthError
                 { provider = "claude_code"; detail = "not signed in" })
          in
          on_runtime_attempt_error
            ~runtime_id:evaluator_runtime
            ~attempt:1
            ~dispatch:Runtime_attempt_dispatch.Rejected_before_dispatch
            err;
          Error err)
        (fun () ->
          match Host.process_original_once ~registry ~config ~sw ~clock ~task
                  ~assignee:producer ~verification_id with
          | Ok () -> Alcotest.fail "signed-out refusal unexpectedly committed"
          | Error _ ->
            (match R.get (R.replay path) ~verification_id with
             | Some { status = R.Completed { outcome = R.Execution_repair_required _; _ }; _ } ->
               Alcotest.fail "pre-dispatch auth failure must not require original reconciliation"
             | Some { status = R.Completed { outcome = R.Not_reviewed _; _ }; _ } -> ()
             | Some _ | None -> Alcotest.fail "expected Not_reviewed outcome for auth failure");
            let attempt0 =
              loaded (O.load_retained ~store ~verification_id ~attempt:0
                ~installation_id:host_installation ~package_id:host_package)
            in
            Alcotest.(check bool) "no Official_session Waiting event recorded" false
              (List.exists (function P.Execution_observed (P.Waiting _) -> true | _ -> false)
                 (P.events (O.progress attempt0))))))

let () =
  let prompts = Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts" in
  Prompt_registry.set_markdown_dir prompts;
  Prompt_registry.load_prompts_from_directory prompts;
  Masc_test_deps.init_unified_tool_registry ();
  Alcotest.run "retained verifier execution" ["execution",[
    Alcotest.test_case "worker returns its loaded original after an owner replacement" `Quick test_worker_returns_its_loaded_original;
    Alcotest.test_case "frozen prompt, media, lookup and verdict" `Quick test_frozen_prompt_media_and_lookup;
    Alcotest.test_case "missing and changed authority refuse before dispatch" `Quick test_refusals_dispatch_nothing;
    Alcotest.test_case "a moved authority is refused and asked again" `Quick test_moved_authority_is_refused_and_asked_again;
    Alcotest.test_case "a moved answer format takes the same path" `Quick test_moved_answer_format_takes_the_same_path;
    Alcotest.test_case "retry asks the same question again" `Quick test_known_retry_asks_the_same_question_again;
    Alcotest.test_case "bound scope plus definite pre-dispatch failure can retry safely" `Quick test_bound_scope_before_dispatch_failure_has_safe_retry;
    Alcotest.test_case "an answer without a report opens a linked retry" `Quick test_an_answer_without_a_report_opens_a_linked_retry;
    Alcotest.test_case "a lost client hands over to the next slot" `Quick test_a_lost_client_hands_over_to_the_next_slot;
    Alcotest.test_case "a lone lost client is named for a retry" `Quick test_a_lone_lost_client_is_named_for_a_retry;
    Alcotest.test_case "a cancelled review is closed by the next wake" `Quick test_a_cancelled_review_is_closed_by_the_next_wake;
    Alcotest.test_case "wrapped cancellation closes the actual host run" `Quick
      test_wrapped_cancellation_closes_actual_host_run;
    Alcotest.test_case "the review site asks to confirm the Task's flaws" `Quick
      test_the_review_site_asks_to_confirm_the_task_flaws;
    Alcotest.test_case "actual host commit and restart" `Quick test_actual_host_commit_restart;
    Alcotest.test_case "submission and links survive a verifier store failure" `Quick
      test_submission_outlives_review_read_failure;
    Alcotest.test_case "unrelated reviews do not change a captured submission" `Quick
      test_unrelated_reviews_do_not_change_submission;
    Alcotest.test_case "read an archived approval after the ledger rolls away" `Quick
      (test_retained_history (AR.Approve "private reviewer explanation"));
    Alcotest.test_case "read the exact rejection after eleven refusals and ledger retirement" `Quick
      (test_retained_history (AR.Reject {reason="replace\x7fthe unverified citation";flaws=None}));
    Alcotest.test_case "a removed review leaves no decision to read" `Quick
      test_removed_review_leaves_no_decision;
    Alcotest.test_case "rejection commit is confirmed by its relation after a producer handoff edit" `Quick test_reject_commit_is_confirmed_by_its_relation;
    Alcotest.test_case "actual host recovers cancellation after domain write" `Quick test_actual_host_commit_cancel_after_domain_write;
    Alcotest.test_case "Judged recovery precedes actual preparation" `Quick test_judgment_recovery_precedes_actual_preparation;
    Alcotest.test_case "commit unknown recovers original" `Quick test_commit_unknown_recovers_exact_original;
    Alcotest.test_case "actual inner walk respects retained disposition" `Quick test_actual_inner_walk_respects_retained_disposition;
    Alcotest.test_case "a bound call without dispatch evidence keeps its original" `Quick test_unreported_dispatch_keeps_recorded_call;
    Alcotest.test_case "a rate-limit error alone cannot prove dispatch" `Quick test_dispatch_without_an_observer_is_not_a_refusal;
    Alcotest.test_case "Provider_paths_waiting keeps retained review rotating" `Quick test_provider_paths_waiting_keeps_retained_review_rotating;
    Alcotest.test_case "a slot never sent the turn keeps retained review rotating (walk contract)" `Quick test_rejected_before_dispatch_keeps_retained_review_rotating;
    Alcotest.test_case "pre-admission configuration repair reuses original" `Quick test_pre_admission_configuration_reenters_same_original;
    Alcotest.test_case "calibration uses the original on re-admission" `Quick test_calibration_uses_original_on_readmission;
    Alcotest.test_case "Judged boot preserves terminal operator authority" `Quick test_judged_boot_respects_terminal_operator;
    Alcotest.test_case "a Task that still awaits this verification is not superseded" `Quick
      test_a_task_that_still_awaits_is_not_superseded;
    Alcotest.test_case "actual typed refusal race never reapplies" `Quick test_actual_before_apply_authority_race;
    Alcotest.test_case "atomic judgment observation survives unconfirmed publication" `Quick test_atomic_judgment_observation_unconfirmed;
    Alcotest.test_case "terminal publication cancellation recovers without Task or retained projection" `Quick test_terminal_publication_cancel_then_boot_without_task;
    Alcotest.test_case "post-atomic observation cancellation recovers through actual host" `Quick test_atomic_observation_cancel_then_actual_host;
    Alcotest.test_case "unpublishable original cannot starve a healthy boot publication" `Quick test_one_unpublishable_original_does_not_starve_boot;
    Alcotest.test_case "missing actual observer facts refuse before domain mutation" `Quick test_missing_observer_refuses_before_domain_mutation;
    Alcotest.test_case "operator reconciliation unblocks repair-required awaiting_verification task" `Quick test_operator_reconciliation_unblocks_repair_required_task;
    Alcotest.test_case "operator reconciliation refuses non-repair and judged phases" `Quick test_operator_reconciliation_refuses_non_repair_phases;
    Alcotest.test_case "operator reconciliation refuses unavailable observer and lock contention" `Quick test_operator_reconciliation_refuses_unavailable_observer_and_lock_contention;
    Alcotest.test_case "request_active_sweep tracks active completion authority lifetime" `Quick test_request_active_sweep_tracks_active_runtime;
    Alcotest.test_case "pre-dispatch auth failure records no official session repair" `Quick test_before_dispatch_auth_failure_records_no_official_session]]
