module Selection = Masc.Keeper_workspace_memory_selection
module Types = Masc.System_one_types

let candidate : Selection.candidate =
  {id="claim-fixture";summary="A staging-only exception may be relevant as contrast."}
let purpose = `Assoc ["decision", `String "Determine production approval requirements"]
let source = `Assoc ["scope", `String "staging only";"current", `Bool true]
let response choice : Types.eval_response =
  { model="fixture";usage=None;
    answers=["selection", Types.Choice_answer
      {choice;confidence=1.;probabilities=List.map (fun label ->
         label, if label=choice then 1. else 0.)
         ["current_decision";"comparison";"inspect_source";"not_needed"]}] }

let batch_response questions choice =
  let result = response choice in
  let answer = snd (List.hd result.Types.answers) in
  {result with Types.answers=List.map (fun (id,_) -> id,answer) questions}

let select_one ~evaluate ~resolve =
  match Selection.select_many ~evaluate ~resolve ~purpose [candidate] with
  | [outcome] -> outcome
  | [] | _ :: _ :: _ -> Alcotest.fail "one candidate gave other than one outcome"

let with_prompt_override key value f =
  let module Registry = Prompt_registry in
  let previous = (Registry.resolve_prompt key).override_value in
  let require = function Ok () -> () | Error detail -> Alcotest.fail detail in
  Registry.set_override key value |> require;
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> Registry.set_override key value |> require
    | None -> Registry.clear_prompt_override key) f

let test_source_can_change_how_a_memory_is_used () =
  with_prompt_override Prompt_names.keeper_memory_selection "FROZEN_SELECTION" @@ fun () ->
  let events = ref [] in
  let evaluate ~state ~questions =
    (match questions with
     | [_, Types.Choice {instructions;_}] ->
       Alcotest.(check bool) "one managed policy survives both assessments" true
         (String.starts_with ~prefix:"FROZEN_SELECTION " instructions)
     | _ -> Alcotest.fail "expected one selection question");
    Alcotest.(check bool) "frozen purpose survives both assessments" true
      (Yojson.Safe.Util.member "current_purpose" state = purpose);
    match Yojson.Safe.Util.(state |> member "candidates" |> index 0 |> member "source_detail") with
    | `Null ->
      (match Prompt_registry.set_override Prompt_names.keeper_memory_selection
          "CHANGED_AFTER_SUMMARY" with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      events := !events @ ["summary"]; Ok (batch_response questions "current_decision")
    | detail ->
      Alcotest.(check bool) "actual resolved source is judged" true (detail=source);
      events := !events @ ["source assessment"]; Ok (batch_response questions "comparison") in
  let resolve ~id =
    Alcotest.(check string) "the selected candidate alone is resolved" candidate.id id;
    events := !events @ ["resolve"]; Ok source in
  (match select_one ~evaluate ~resolve with
   | Selected {use=For_comparison;source_detail;candidate=selected} ->
     Alcotest.(check string) "identity is preserved" candidate.id selected.id;
     Alcotest.(check bool) "scoped source accompanies comparison" true (source_detail=source)
   | _ -> Alcotest.fail "summary must not override source-scoped comparison");
  Alcotest.(check (list string)) "resolve occurs between the two assessments"
    ["summary";"resolve";"source assessment"] !events

let test_unrelated_memory_does_not_fetch_sources () =
  let evaluate ~state:_ ~questions = Ok (batch_response questions "not_needed") in
  let resolve ~id:_ = Alcotest.fail "unselected source was fetched" in
  match select_one ~evaluate ~resolve with
  | Not_needed _ -> ()
  | _ -> Alcotest.fail "expected purpose-specific omission"

let test_source_failure_is_not_a_negative_relevance_vote () =
  let evaluate ~state:_ ~questions = Ok (batch_response questions "inspect_source") in
  match select_one ~evaluate ~resolve:(fun ~id:_ -> Error "ledger changed") with
  | Deferred {reason=Source_unavailable "ledger changed";_} -> ()
  | _ -> Alcotest.fail "unavailable source must remain distinguishable from not needed"

let test_unresolved_source_does_not_loop () =
  let calls = ref 0 in
  let evaluate ~state:_ ~questions = incr calls; Ok (batch_response questions "inspect_source") in
  (match select_one ~evaluate ~resolve:(fun ~id:_ -> Ok source) with
   | Deferred {reason=Applicability_unresolved;_} -> ()
   | _ -> Alcotest.fail "unresolved applicability must stay deferred");
  Alcotest.(check int) "one summary assessment and one source assessment" 2 !calls

let test_invalid_judgment_does_not_deliver_or_discard_memory () =
  let evaluate ~state:_ ~questions:_ = Ok
    {Types.model="invalid-fixture";usage=None;answers=[candidate.id, Types.Choice_answer
      {choice="comparison";confidence=0.9;probabilities=
        ["current_decision",0.93;"comparison",0.01;"inspect_source",0.05;"not_needed",0.]}]} in
  let resolve ~id:_ = Alcotest.fail "invalid judgment cannot authorize source selection" in
  match select_one ~evaluate ~resolve with
  | Deferred {reason=Invalid_answer _;_} -> ()
  | _ -> Alcotest.fail "invalid probabilities must not become a successful selection"

let with_adapter f =
  let base = Filename.temp_dir "memory-selection-io-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let config = Masc.Workspace.default_config base in
    let destination : Masc.System_one_client.destination =
      {endpoint="https://fixture.invalid/evaluate";model="fixture";api_key="private-fixture-key"} in
    let adapter = Masc.Keeper_workspace_memory_selection_io.create
      ~config ~keeper_id:"fixture" ~destinations:(Masc_test_deps.direct_decision_servers (destination, [])) in
    f adapter destination)

let test_missing_clock_does_not_start_an_assessment () = with_adapter (fun adapter _ ->
  let module IO = Masc.Keeper_workspace_memory_selection_io in
  (match IO.evaluate ~clock:None adapter ~state:purpose ~questions:[] with
   | Error (Selection.Unavailable _) -> ()
   | Error (Selection.Capacity_refused _) | Ok _ ->
     Alcotest.fail "missing request clock must remain unavailable");
  Alcotest.(check (list string)) "no assessment identity was admitted" []
    (IO.request_ids adapter);
  Alcotest.(check bool) "no assessment journal was created" false
    (Sys.file_exists (IO.journal_path adapter)))

let test_request_is_durable_before_dispatch () = with_adapter (fun adapter destination ->
  let module IO = Masc.Keeper_workspace_memory_selection_io in
  let calls = ref 0 in
  let read_rows () = Fs_compat.load_file (IO.journal_path adapter)
    |> String.split_on_char '\n' |> List.filter (fun line -> line<>"")
    |> List.map Yojson.Safe.from_string in
  let call ~destinations:_ ~state ~questions:_ () =
    incr calls;
    let rows = read_rows () in
    let row = List.hd (List.rev rows) in
    Alcotest.(check string) "last durable record precedes provider dispatch" "started"
      Yojson.Safe.Util.(row |> member "status" |> to_string);
    Alcotest.(check bool) "exact source-bearing state is retained" true
      (Yojson.Safe.Util.member "state" row = state);
    Alcotest.(check bool) "credentials are absent from the record" false
      (String_util.contains_substring (Yojson.Safe.to_string row) destination.api_key);
    Ok {Masc.System_one_client.response=response "not_needed";
        destination=Masc.System_one_client.identify destination;
        request_body_sha256="fixture-request";passed_over=[]} in
  (match IO.For_testing.evaluate_with ~call adapter ~state:purpose ~questions:[] with
   | Ok _ -> () | Error _ -> Alcotest.fail "adapter failed");
  Alcotest.(check int) "one actual effect call" 1 !calls;
  Alcotest.(check int) "started and terminal evidence retained" 2 (List.length (read_rows ()));
  Alcotest.(check int) "request identity available for prompt evidence join" 1 (List.length (IO.request_ids adapter)))

let test_failed_record_prevents_dispatch () = with_adapter (fun adapter _ ->
  let module IO = Masc.Keeper_workspace_memory_selection_io in
  Fs_compat.mkdir_p (IO.journal_path adapter);
  let call ~destinations:_ ~state:_ ~questions:_ () = Alcotest.fail "undurable request was dispatched" in
  match IO.For_testing.evaluate_with ~call adapter ~state:purpose ~questions:[] with
  | Error _ -> Alcotest.(check int) "no accepted input receipt" 0 (List.length (IO.request_ids adapter))
  | Ok _ -> Alcotest.fail "input persistence failure cannot report successful judgment")

let test_failed_response_record_prevents_delivery () = with_adapter (fun adapter destination ->
  let module IO = Masc.Keeper_workspace_memory_selection_io in
  let call ~destinations:_ ~state:_ ~questions:_ () =
    Unix.rename (IO.journal_path adapter) (IO.journal_path adapter ^ ".started");
    Unix.mkdir (IO.journal_path adapter) 0o700;
    Ok {Masc.System_one_client.response=response "current_decision";
        destination=Masc.System_one_client.identify destination;
        request_body_sha256="fixture-request";passed_over=[]} in
  match IO.For_testing.evaluate_with ~call adapter ~state:purpose ~questions:[] with
  | Error _ -> Alcotest.(check int) "started request identity survives response storage failure" 1
      (List.length (IO.request_ids adapter))
  | Ok _ -> Alcotest.fail "unretained response was delivered as a selection judgment")

let test_resolved_sources_are_present_before_any_omission () =
  let rows = List.map (fun (id,event) ->
    ({Selection.id;summary="Consolidated release policy"} : Selection.candidate),
    `Assoc ["historical_event",`String event;"current_target",`String "review required";
            "committed_revision_path",`List [`String "original-to-current"]])
    ["same-event","E18";"comparison","E17"] in
  let calls = ref 0 in
  let evaluate ~state ~questions =
    incr calls;
    Alcotest.(check bool) "purpose remains frozen" true
      (Yojson.Safe.Util.member "current_purpose" state = purpose);
    let candidates = Yojson.Safe.Util.(state |> member "candidates" |> to_list) in
    let answers = List.map (fun (id,_) ->
      let row = List.find (fun row -> Yojson.Safe.Util.member "question_id" row = `String id) candidates in
      let detail = Yojson.Safe.Util.member "source_detail" row in
      let choice = if detail=`Null then "not_needed" else (
        Alcotest.(check bool) "complete original evidence is assessed" true
          (detail = List.assoc id (List.map (fun (c,d) -> c.Selection.id,d) rows));
        match Yojson.Safe.Util.member "historical_event" detail with
        | `String "E18" -> "current_decision"
        | `String "E17" -> "comparison"
        | _ -> Alcotest.fail "unexpected fixture source") in
      id,snd (List.hd (response choice).Types.answers)) questions in
    Ok {Types.model="fixture";usage=None;answers} in
  let resolve ~id:_ = Alcotest.fail "summary-only rejection does not resolve" in
  let omitted = Selection.select_many ~evaluate ~resolve ~purpose (List.map fst rows) in
  Alcotest.(check bool) "summary-only control would omit both candidates" true
    (List.for_all (function Selection.Not_needed _ -> true | _ -> false) omitted);
  calls := 0;
  (match Selection.select_resolved_many ~evaluate ~purpose rows with
   | [Selected {use=For_current_decision;source_detail=first;_};
      Selected {use=For_comparison;source_detail=second;_}] ->
     Alcotest.(check bool) "selected results preserve both full witnesses" true
       ([first;second] = List.map snd rows)
   | _ -> Alcotest.fail "first judgment must see full event evidence");
  Alcotest.(check int) "resolved sources need one assessment, no preliminary rejection" 1 !calls

let test_resolved_partial_answers_and_inspection_stay_deferred () =
  let rows = List.map (fun id -> {candidate with id},source) ["selected";"inspect";"missing"] in
  let calls = ref 0 in
  let evaluate ~state:_ ~questions:_ =
    incr calls;
    let answer choice = snd (List.hd (response choice).Types.answers) in
    Ok {Types.model="fixture";usage=None;
        answers=["inspect",answer "inspect_source";"selected",answer "comparison"]} in
  (match Selection.select_resolved_many ~evaluate ~purpose rows with
   | [Selected {use=For_comparison;_};Deferred {reason=Applicability_unresolved;_};
      Deferred {reason=Invalid_answer _;_}] -> ()
   | _ -> Alcotest.fail "missing scope evidence and missing answers are not absence");
  Alcotest.(check int) "source inspection is deferred without a private loop" 1 !calls;
  let unavailable ~state:_ ~questions:_ = incr calls; Error (Selection.Unavailable "offline") in
  let results = Selection.select_resolved_many ~evaluate:unavailable ~purpose rows in
  Alcotest.(check int) "provider outage is one request, no split" 2 !calls;
  Alcotest.(check bool) "outage preserves all candidate uncertainty" true
    (List.for_all (function Selection.Deferred {reason=Evaluation_failed "offline";_} -> true
      | _ -> false) results)

let test_resolved_capacity_split_keeps_full_details () =
  with_prompt_override Prompt_names.keeper_memory_selection "FROZEN_BATCH" @@ fun () ->
  with_prompt_override Prompt_names.keeper_memory_selection_candidate
    "SCOPE {{question_id}}" @@ fun () ->
  let rows = List.map (fun id -> {candidate with id},`Assoc ["original",`String id])
      ["left";"oversized";"right"] in
  let attempts = ref [] in
  let evaluate ~state ~questions =
    let ids = List.map fst questions in
    attempts := ids :: !attempts;
    List.iter (fun (id, question) -> match question with
      | Types.Choice {instructions;_} ->
        Alcotest.(check string) "capacity partitions use captured managed scope"
          ("FROZEN_BATCH SCOPE " ^ id) instructions
      | _ -> Alcotest.fail "expected a selection choice") questions;
    (match Prompt_registry.set_override Prompt_names.keeper_memory_selection_candidate
        "CHANGED_SCOPE {{question_id}}" with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "split keeps exact purpose" true
      (Yojson.Safe.Util.member "current_purpose" state = purpose);
    Yojson.Safe.Util.(state |> member "candidates" |> to_list) |> List.iter (fun row ->
      let id = Yojson.Safe.Util.(row |> member "question_id" |> to_string) in
      Alcotest.(check bool) "full detail survives each provider-capacity partition" true
        (Yojson.Safe.Util.member "source_detail" row = `Assoc ["original",`String id]));
    if List.length ids > 1 || ids=["oversized"] then Error (Selection.Capacity_refused "fixture")
    else Ok (batch_response questions "current_decision") in
  (match Selection.select_resolved_many ~evaluate ~purpose rows with
   | [Selected {candidate={id="left";_};_};
      Deferred {candidate={id="oversized";_};reason=Capacity_unresolved _};
      Selected {candidate={id="right";_};_}] -> ()
   | _ -> Alcotest.fail "capacity failure must preserve unresolved singleton and valid peers");
  Alcotest.(check int) "refused singleton is not retried" 1
    (List.length (List.filter ((=) ["oversized"]) !attempts))

let host_inventory hash = `Assoc
  ["status",`String "available";"ledger_sha256",`String hash;
   "claims",`List [`Assoc ["id",`String candidate.id;"text",`String candidate.summary;
     "members",`List [`Assoc ["keeper_id",`String "source-keeper"]]]];
   "conflicts",`List []]

let host_detail hash version = `Assoc
  ["found",`Bool true;"id",`String candidate.id;"ledger_sha256",`String hash;
   "source_version",`Int version;"scope",`String "another environment"]

let test_host_selection_preserves_comparison_and_purpose () =
  let module Host = Masc.Keeper_workspace_memory_host_recall.For_testing in
  let reads = ref 0 in
  let summary () = Ok (host_inventory "ledger-a") in
  let detail ~id = incr reads; Alcotest.(check string) "source ID stays bound" candidate.id id;
    Ok (host_detail "ledger-a" 1) in
  let evaluate ~state ~questions =
    if Yojson.Safe.Util.member "current_purpose" state = `String "compare environments"
    then Ok (batch_response questions "comparison") else Ok (batch_response questions "not_needed") in
  let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let selected = Host.collect ~summary ~detail ~evaluate ~purpose:(`String "compare environments") () |> require in
  let rows = Yojson.Safe.Util.(selected |> member "selected" |> to_list) in
  Alcotest.(check int) "one scoped memory selected" 1 (List.length rows);
  Alcotest.(check string) "different environment is comparison, not current authority" "comparison"
    Yojson.Safe.Util.(List.hd rows |> member "use" |> to_string);
  Alcotest.(check int) "selected source is resolved then revalidated" 2 !reads;
  let omitted = Host.collect ~summary ~detail ~evaluate ~purpose:(`String "unrelated purpose") () |> require in
  Alcotest.(check int) "same memory is omitted for another purpose" 0
    Yojson.Safe.Util.(omitted |> member "selected" |> to_list |> List.length);
  Alcotest.(check int) "omission does not fetch unrelated sources" 2 !reads

let test_host_rejects_source_change_during_judgment () =
  let version = ref 1 in
  let summary () = Ok (host_inventory "ledger-a") in
  let detail ~id:_ = Ok (host_detail "ledger-a" !version) in
  let evaluate ~state ~questions =
    if Yojson.Safe.Util.(state |> member "candidates" |> to_list
        |> List.exists (fun row -> member "source_detail" row <> `Null)) then version := 2;
    Ok (batch_response questions "comparison") in
  match Masc.Keeper_workspace_memory_host_recall.For_testing.collect ~summary ~detail ~evaluate ~purpose () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "source change during evaluation must prevent publication"

let test_host_rejects_ledger_change_during_judgment () =
  let hash = ref "ledger-a" in
  let summary () = Ok (host_inventory !hash) in
  let detail ~id:_ = Ok (host_detail "ledger-a" 1) in
  let evaluate ~state:_ ~questions = hash := "ledger-b"; Ok (batch_response questions "not_needed") in
  match Masc.Keeper_workspace_memory_host_recall.For_testing.collect ~summary ~detail ~evaluate ~purpose () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a changed ledger cannot establish that its memories are irrelevant"

let test_host_failure_is_not_empty_success () =
  let summary () = Ok (host_inventory "ledger-a") in
  let detail ~id:_ = Alcotest.fail "failed assessment cannot select source" in
  let evaluate ~state:_ ~questions:_ = Error (Selection.Unavailable "provider unavailable") in
  match Masc.Keeper_workspace_memory_host_recall.For_testing.collect ~summary ~detail ~evaluate ~purpose () with
  | Error detail -> Alcotest.fail detail
  | Ok result ->
    Alcotest.(check string) "unassessed memory remains visibly unresolved" "partially_unavailable"
      Yojson.Safe.Util.(result |> member "status" |> to_string);
    Alcotest.(check int) "no successful irrelevance judgment invented" 0
      Yojson.Safe.Util.(result |> member "not_needed_count" |> to_int)

let test_host_never_dispatches_excluded_source_summaries () =
  let summary () = Ok (host_inventory "ledger-a") in
  let detail ~id:_ = Alcotest.fail "excluded source was resolved" in
  let evaluate ~state:_ ~questions:_ = Alcotest.fail "excluded source summary reached the provider" in
  match Masc.Keeper_workspace_memory_host_recall.For_testing.collect
      ~is_excluded:(fun keeper -> keeper="source-keeper") ~summary ~detail ~evaluate ~purpose () with
  | Error detail -> Alcotest.fail detail
  | Ok result ->
    Alcotest.(check int) "excluded source is withheld, not judged irrelevant" 1
      Yojson.Safe.Util.(result |> member "source_policy_withheld_count" |> to_int);
    Alcotest.(check int) "no false irrelevance judgment" 0
      Yojson.Safe.Util.(result |> member "not_needed_count" |> to_int)

let test_host_refreshes_one_snapshot_per_phase_for_many_candidates () =
  let ids = List.init 200 (fun i -> Printf.sprintf "claim-%d" i) in
  let summary () = Ok (`Assoc
    ["status",`String "available";"ledger_sha256",`String "ledger-a";
     "claims",`List (List.map (fun id -> `Assoc
       ["id",`String id;"text",`String "Relevant source observation";
        "members",`List [`Assoc ["keeper_id",`String "source-keeper"]]]) ids);
     "conflicts",`List []]) in
  let generations = ref 0 in
  let changed = ref false in
  let detail_snapshot () =
    incr generations;
    let version = if !changed && !generations = 2 then 2 else 1 in
    fun ~id -> Ok (`Assoc ["found",`Bool true;"id",`String id;
      "ledger_sha256",`String "ledger-a";"source_version",`Int version]) in
  let assessments = ref 0 in
  let evaluate ~state:_ ~questions =
    incr assessments;
    Ok (batch_response questions "comparison") in
  let collect () = Masc.Keeper_workspace_memory_host_recall.For_testing.collect_with_snapshots
    ~summary ~detail_snapshot ~evaluate ~purpose in
  (match collect () with
   | Error detail -> Alcotest.fail detail
   | Ok result -> Alcotest.(check int) "all selected IDs survive shared source resolution" 200
       Yojson.Safe.Util.(result |> member "selected" |> to_list |> List.length));
  Alcotest.(check int) "source snapshot belongs to assessment and publication phases" 2 !generations;
  Alcotest.(check int) "200 candidates use two model batches" 2 !assessments;
  generations := 0;
  changed := true;
  match collect () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "cached assessment sources replaced the fresh publication check"

let test_host_binds_mvcc_candidates_details_and_publication () =
  let module Ledger = Masc.Workspace_memory_ledger in
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let module World = Masc.World_memory_types in
  let base_path = Filename.temp_dir "workspace-recall-mvcc-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    (match Ledger.save ~base_path Ledger.empty with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let upsert ~scope ~keeper_id claim =
      let scope =
        match Masc.World_memory_types.scope_of_string scope with
        | Ok scope -> scope
        | Error e -> Alcotest.fail e
      in
      let fact_id = Masc.World_memory_types.fact_id_of_claim ~scope ~claim in
      match
        Masc.World_memory_facts.put ~base_path ~now:100. ~actor:keeper_id
          ~fact_id ~claim ~scope:(Masc.World_memory_types.scope_to_string scope) ~category:Masc.Keeper_memory_os_types.Fact ~facets:[]
          ~provenance:(Proposed_by { keeper_id; source_fact_ids = [] })
          ~lifecycle:Working
      with
      | Ok fact -> fact
      | Error error -> Alcotest.fail (Masc.World_memory_db.error_to_string error)
    in
    let first = upsert ~scope:"workspace" ~keeper_id:"allowed" "Shared deployment rule" in
    let second = upsert ~scope:"workspace" ~keeper_id:"allowed" "Earlier release exception" in
    let kept, deferred =
      if String.compare first.fact_id second.fact_id < 0 then first, second else second, first
    in
    ignore (upsert ~scope:"keeper:allowed" ~keeper_id:"allowed" "Private rule");
    ignore (upsert ~scope:"workspace" ~keeper_id:"excluded" "Excluded source rule");
    let collect ~evaluate =
      Host.For_testing.collect_from_store ~reads_keeper:(Fun.const true) ~base_path ~is_excluded:(String.equal "excluded") ~evaluate ~purpose
    in
    let checked_evaluate ~state ~questions =
      let open Yojson.Safe.Util in
      let candidates = state |> member "candidates" |> to_list in
      Alcotest.(check (list string)) "only allowed public candidates reach evaluation"
        [kept.fact_id; deferred.fact_id]
        (List.map (fun row -> row |> member "candidate" |> member "id" |> to_string) candidates);
      let detailed = List.exists (fun row -> member "source_detail" row <> `Null) candidates in
      let result = response "current_decision" in
      let answers = List.map (fun (id, _) ->
        let use = if detailed && id = kept.fact_id then "comparison" else "current_decision" in
        id, snd (List.hd (response use).answers)) questions
      in
      Ok { result with answers }
    in
    (match collect ~evaluate:checked_evaluate with
     | Error detail -> Alcotest.fail detail
     | Ok result ->
       let open Yojson.Safe.Util in
       let selected = result |> member "selected" |> to_list in
       Alcotest.(check (list string)) "stable MVCC selection retains its source id"
         [kept.fact_id; deferred.fact_id]
         (List.map (fun row -> row |> member "sources" |> member "id" |> to_string) selected);
       Alcotest.(check (list string)) "resolved detail determines each selected row's use"
         ["comparison"; "current_decision"]
         (List.map (fun row -> row |> member "use" |> to_string) selected);
       Alcotest.(check int) "excluded source is withheld" 1
         (result |> member "source_policy_withheld_count" |> to_int));
    Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
    let prepare () =
      match Host.For_testing.prepare_from_store ~reads_keeper:(Fun.const true) ~base_path
        ~is_excluded:(String.equal "excluded") ~evaluate:checked_evaluate ~purpose
        ~validate:(fun _ -> Ok ()) ~retain:(fun ~reason:_ ~payload:_ -> Ok ()) with
      | Ok prepared -> prepared
      | Error detail -> Alcotest.fail detail
    in
    let prepared = prepare () in
    let original = Host.render_prepared_with_evidence prepared in
    let proof (fact : World.world_fact) use : Host.delivered_fact =
      { fact_id = fact.fact_id; revision = fact.revision
      ; updated_seq = fact.updated_seq; claim = fact.claim; selection_use = Some use }
    in
    let retained_proof = proof kept Selection.For_comparison in
    let deferred_proof = proof deferred Selection.For_current_decision in
    Alcotest.(check bool) "render carries each exact public version with its final selection use" true
      (original.world_facts = [retained_proof; deferred_proof]
       && String_util.contains_substring original.text retained_proof.claim
       && String_util.contains_substring original.text deferred_proof.claim);
    let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
    (match Host.defer_for_capacity prepared ~refusal with
     | Ok Masc.Keeper_memory_delivery_reprojection.Reprojected -> ()
     | Ok Unchanged | Error _ -> Alcotest.fail "the selected projection did not shrink");
    let reduced = Host.render_prepared_with_evidence prepared in
    Alcotest.(check bool) "capacity reduction preserves the retained fact's selection use only" true
      (reduced.world_facts = [retained_proof]
       && String_util.contains_substring reduced.text retained_proof.claim
       && not (String_util.contains_substring reduced.text deferred_proof.claim));
    with_prompt_override Prompt_names.keeper_context_workspace_memory_host_selected
      "Shared memory instructions only" (fun () ->
        let omitted = Host.render_prepared_with_evidence (prepare ()) in
        Alcotest.(check bool) "a template without the payload emits no fact evidence" true
          (omitted.world_facts = [] && not (String_util.contains_substring omitted.text retained_proof.claim)));
    let evaluate ~state ~questions =
      let result = checked_evaluate ~state ~questions in
      ignore (upsert ~scope:"workspace" ~keeper_id:"allowed" "New shared fact during evaluation");
      result
    in
    match collect ~evaluate with
    | Error detail ->
      Alcotest.(check string) "changed MVCC generation fails publication"
        "shared ledger changed before retrieval publication" detail
    | Ok _ -> Alcotest.fail "host published a selection from a changed snapshot")
;;

let test_batch_partial_and_malformed_answers_stay_deferred () =
  let candidates = [candidate; {candidate with id="second"}] in
  let calls = ref 0 in
  let evaluate ~state:_ ~questions =
    incr calls;
    let result = batch_response questions "comparison" in
    if !calls = 1 then Ok {result with answers=List.tl result.answers}
    else Ok result in
  let resolved = ref [] in
  let resolve ~id = resolved := id :: !resolved; Ok source in
  (match Selection.select_many ~evaluate ~resolve ~purpose candidates with
   | [Deferred {reason=Invalid_answer _;_}; Selected {candidate={id="second";_};_}] -> ()
   | _ -> Alcotest.fail "a missing answer must remain deferred without losing valid peers");
  Alcotest.(check (list string)) "only answered candidate reaches its source" ["second"] !resolved;
  List.iter (fun malformed ->
    let evaluate ~state:_ ~questions =
      let result = batch_response questions "comparison" in
      let first = List.hd result.answers in
      Ok {result with answers=if malformed then first::result.answers
        else ("unknown",snd first)::result.answers} in
    let resolve ~id:_ = Alcotest.fail "invalid answer IDs authorized source access" in
    let outcomes = Selection.select_many ~evaluate ~resolve ~purpose candidates in
    Alcotest.(check bool) "ambiguous batch identity defers all candidates" true
      (List.for_all (function Selection.Deferred {reason=Invalid_answer _;_} -> true | _ -> false) outcomes))
    [true;false];
  let evaluate ~state:_ ~questions:_ = Alcotest.fail "empty batch dispatched" in
  Alcotest.(check int) "empty inventory needs no judgment" 0
    (List.length (Selection.select_many ~evaluate ~resolve ~purpose []))

let test_batch_identity_survives_filtering_and_answer_reordering () =
  let candidates = List.map (fun id -> {candidate with id}) ["omit";"production";"staging"] in
  let stages = ref [] in
  let evaluate ~state ~questions =
    let ids = List.map fst questions in
    stages := !stages @ [ids];
    let rows = Yojson.Safe.Util.(state |> member "candidates" |> to_list) in
    List.iter (fun row ->
      Alcotest.(check string) "question identity is the stable memory ID"
        Yojson.Safe.Util.(row |> member "candidate" |> member "id" |> to_string)
        Yojson.Safe.Util.(row |> member "question_id" |> to_string)) rows;
    let answers = List.map (fun (id,_) ->
      let choice = match id with "omit" -> "not_needed" | "production" -> "current_decision"
        | "staging" -> "comparison" | _ -> Alcotest.fail "unexpected ID" in
      id,snd (List.hd (response choice).answers)) questions in
    Ok {Types.model="fixture";usage=None;answers=List.rev answers} in
  let resolve ~id = Ok (`Assoc ["id",`String id]) in
  (match Selection.select_many ~evaluate ~resolve ~purpose candidates with
   | [Not_needed _;Selected {use=For_current_decision;_};Selected {use=For_comparison;_}] -> ()
   | _ -> Alcotest.fail "answer order or filtered peers changed candidate scope");
  Alcotest.(check (list (list string))) "source stage retains IDs after omission"
    [["omit";"production";"staging"];["production";"staging"]] !stages;
  let evaluate ~state:_ ~questions:_ = Alcotest.fail "duplicate memory IDs reached provider" in
  let result = Selection.select_many ~evaluate ~resolve ~purpose [candidate;candidate] in
  Alcotest.(check bool) "ambiguous source identities defer without dispatch" true
    (List.for_all (function Selection.Deferred {reason=Invalid_answer _;_} -> true | _ -> false) result)

let capacity_attempt status body : Masc.System_one_client.attempt =
  {destination_uri="https://fixture.invalid/evaluate";model="fixture";
   refusal=Http_response_failure {status;body;destination_uri="https://fixture.invalid/evaluate";detail="fixture"}}

let test_capacity_protocol_is_exact_and_receipted () =
  let module Client = Masc.System_one_client in
  let body = {|{"detail":{"error_type":"max_tokens_exceeded"}}|} in
  let first_attempt = capacity_attempt 400 body in
  let failure : Client.failure = {first_attempt;later_attempts=[]} in
  Alcotest.(check bool) "observed protocol refusal is capacity evidence" true
    (Client.failure_kind failure = Capacity_refused);
  List.iter (fun refusal ->
    Alcotest.(check bool) "other or ambiguous refusals do not authorize splitting" true
      (Client.failure_kind {failure with first_attempt=refusal} = Other_refusal))
    [capacity_attempt 503 body;capacity_attempt 400 "max_tokens_exceeded";
     capacity_attempt 400 {|{"detail":{"error_type":"other","message":"max_tokens_exceeded"}}|};
     capacity_attempt 400 {|{"detail":{"error_type":"max_tokens_exceeded","error_type":"other"}}|};
     {first_attempt with refusal=Transport_failure "offline"}];
  Alcotest.(check bool) "mixed destination failures are not all-capacity" true
    (Client.failure_kind {failure with later_attempts=[capacity_attempt 503 body]} = Other_refusal);
  with_adapter (fun adapter _ ->
    let module IO = Masc.Keeper_workspace_memory_selection_io in
    let call ~destinations:_ ~state:_ ~questions:_ () = Error failure in
    (match IO.For_testing.evaluate_with ~call adapter ~state:purpose ~questions:[] with
     | Error (Selection.Capacity_refused _) -> ()
     | _ -> Alcotest.fail "durable adapter lost typed capacity evidence");
    let records = Fs_compat.load_file (IO.journal_path adapter) |> String.split_on_char '\n'
      |> List.filter (fun s -> s<>"") |> List.map Yojson.Safe.from_string in
    Alcotest.(check (list string)) "refusal is retained before split permission returns"
      ["started";"provider_failed"]
      (List.map (fun row -> Yojson.Safe.Util.(row |> member "status" |> to_string)) records))

let test_capacity_split_preserves_rows_and_singleton_failure () =
  let candidates = List.map (fun id -> {candidate with id}) ["a";"b";"oversized";"d";"e"] in
  let calls = ref [] in
  let evaluate ~state ~questions =
    Alcotest.(check bool) "purpose survives every capacity split" true
      (Yojson.Safe.Util.member "current_purpose" state = purpose);
    let ids = List.map fst questions in
    calls := ids :: !calls;
    (* The fixture provider accepts at most two questions. This is a provider
       refusal under test, not a configured product batch-size limit. *)
    if List.length ids > 2 || List.mem "oversized" ids then
      Error (Selection.Capacity_refused "fixture provider capacity")
    else Ok (batch_response questions "comparison") in
  let resolve ~id =
    if id="oversized" then Alcotest.fail "unassessed oversized memory was resolved";
    Ok (`Assoc ["id",`String id]) in
  (match Selection.select_many ~evaluate ~resolve ~purpose candidates with
   | [Selected _;Selected _;Deferred {candidate={id="oversized";_};reason=Capacity_unresolved _};Selected _;Selected _] -> ()
   | _ -> Alcotest.fail "split lost order, valid peers or singleton uncertainty");
  Alcotest.(check int) "refused singleton is attempted once, not looped" 1
    (List.length (List.filter ((=) ["oversized"]) !calls));
  let failures = ref 0 in
  let evaluate ~state:_ ~questions:_ = incr failures; Error (Selection.Unavailable "offline") in
  let outcomes = Selection.select_many ~evaluate ~resolve ~purpose candidates in
  Alcotest.(check int) "outage does not amplify into per-candidate retries" 1 !failures;
  Alcotest.(check bool) "all outage candidates stay deferred" true
    (List.for_all (function Selection.Deferred {reason=Evaluation_failed _;_} -> true | _ -> false) outcomes)

let test_provider_capacity_projection_keeps_whole_records_and_receipts () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let row id = `Assoc ["id",`String id;"use",`String "comparison";
    "sources",`String (id ^ String.make 2000 'x')] in
  let payload = `Assoc ["selection_id",`String "selection-fixture";
    "status",`String "selected";"selected",`List [row "a";row "b";row "c";row "d"]] in
  let saved = ref [] in
  let can_save = ref false in
  let validate_ok = ref true in
  let retain ~reason:_ ~payload =
    if !can_save then (saved := payload :: !saved; Ok ()) else Error "disk unavailable" in
  let prepared = Host.For_testing.prepare_projection ~payload ~retain
    ~validate:(fun _ -> if !validate_ok then Ok () else Error "source changed") in
  let original = Host.render_prepared prepared in
  let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
  (match Host.defer_for_capacity prepared ~refusal with
   | Error _ -> () | Ok _ -> Alcotest.fail "undurable reduction was admitted");
  Alcotest.(check string) "failed receipt preserves original projection" original (Host.render_prepared prepared);
  can_save := true;
  let transmitted = ref [] in
  let attempt ~capacity =
    Alcotest.(check int) "host-only reduction keeps the history capacity" 100 capacity;
    let text = Host.render_prepared prepared in
    transmitted := text :: !transmitted;
    if String.length text >= String.length original then Error refusal else Ok text in
  (match Masc.Keeper_context_overflow.retry
      ~starting_capacity:100 ~same_run_retry_authorized:(fun () -> true)
      ~shrink_capacity:(fun ~capacity ~default_capacity:_ -> capacity)
      ~shrink_admits_history:(fun ~capacity:_ -> false)
      ~on_shrink_retry:(fun ~shrink_attempt:_ ~previous_capacity:_ ~capacity:_ ->
        Alcotest.fail "host recovery dropped conversation history")
      ~on_memory_capacity_refusal:(Host.defer_for_capacity prepared)
      ~attempt () with
   | Ok _ -> () | Error _ -> Alcotest.fail "rendered host projection did not recover provider refusal");
  Alcotest.(check int) "provider sees refused then smaller evidence projection" 2 (List.length !transmitted);
  let reduced = Host.render_prepared prepared in
  Alcotest.(check bool) "actual rendered context shrinks" true (String.length reduced < String.length original);
  let retained = List.hd !saved in
  Alcotest.(check bool) "records are retained whole, never text-truncated" true
    (Yojson.Safe.Util.member "selected" retained = `List [row "a";row "b"]);
  Alcotest.(check int) "gap is explicit" 2
    Yojson.Safe.Util.(retained |> member "capacity_deferred_count" |> to_int);
  validate_ok := false;
  let unavailable = Host.render_prepared prepared in
  Alcotest.(check bool) "changed sources cannot reappear on the next retry" false
    (String_util.contains_substring unavailable (String.make 2000 'x'));
  (match Host.defer_for_capacity prepared ~refusal with
   | Ok Unchanged -> () | _ -> Alcotest.fail "empty evidence projection authorized another retry")

let test_failed_revalidation_and_receipt_keep_unavailable_projection () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let payload = `Assoc ["status",`String "selected";"selection_id",`String "selection-fixture";
    "selected",`List [`Assoc ["id",`String "private-source-sentinel"]]] in
  let seen = ref [] and retained = ref [] in
  let validate payload =
    seen := payload :: !seen;
    match Yojson.Safe.Util.member "status" payload with
    | `String "selected" -> Error "source changed"
    | _ -> Ok () in
  let retain ~reason ~payload =
    retained := (reason,payload) :: !retained;
    Error "receipt unavailable" in
  let prepared = Host.For_testing.prepare_projection ~payload ~validate ~retain in
  let unavailable = Host.render_prepared prepared in
  Alcotest.(check bool) "old selection is not rendered" false
    (String_util.contains_substring unavailable "private-source-sentinel");
  Alcotest.(check bool) "both failures are reported" true
    (String_util.contains_substring unavailable "source revalidation and projection receipt unavailable");
  Alcotest.(check string) "subsequent render uses the retained unavailable text"
    unavailable (Host.render_prepared prepared);
  (match !seen, !retained with
   | [current; original], [(reason,attempted)] ->
     Alcotest.(check bool) "original selection was validated first" true (original = payload);
     Alcotest.(check string) "receipt reason" "source_revalidation_failed" reason;
     Alcotest.(check bool) "failed receipt attempted the source failure projection" true
       (Yojson.Safe.Util.member "reason" attempted = `String "source changed");
     Alcotest.(check bool) "next validation receives the same unavailable selection" true
       (Yojson.Safe.Util.member "status" current = `String "unavailable"
        && Yojson.Safe.Util.member "selection_id" current = `String "selection-fixture"
        && Yojson.Safe.Util.member "reason" current =
             `String "source revalidation and projection receipt unavailable")
   | _ -> Alcotest.fail "unexpected validation or receipt calls")
;;

let overlapping_projection_fixture () =
  let row id = `Assoc ["id",`String id;"text",`String (id ^ String.make 1000 'x')] in
  `Assoc ["status",`String "selected";"selection_id",`String "overlap-fixture";
          "selected",`List [row "row-a";row "row-b";row "row-c";row "row-d"]]
;;

let test_capacity_receipt_cannot_overwrite_revalidation_failure () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let prepared = ref None and source_changed = ref false and receipts = ref [] in
  let validate payload =
    if !source_changed && Yojson.Safe.Util.member "status" payload = `String "selected"
    then Error "source changed" else Ok () in
  let retain ~reason ~payload =
    receipts := (reason,payload) :: !receipts;
    if not !source_changed then begin
      source_changed := true;
      ignore (Host.render_prepared (Option.get !prepared))
    end;
    Ok () in
  let value = Host.For_testing.prepare_projection ~payload:(overlapping_projection_fixture ())
      ~validate ~retain in
  prepared := Some value;
  let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
  (match Host.defer_for_capacity value ~refusal with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a stale reduction was accepted");
  Alcotest.(check int) "both proposals remain recorded" 2 (List.length !receipts);
  let current = Host.render_prepared value in
  Alcotest.(check bool) "unavailable state survives the older capacity receipt" true
    (String_util.contains_substring current "source changed");
  Alcotest.(check bool) "old selected records did not reappear" false
    (String_util.contains_substring current "row-a")
;;

let test_revalidation_does_not_publish_a_changed_projection () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
  List.iter (fun fail_old_validation ->
    let prepared = ref None and reentered = ref false and receipts = ref [] in
    let retain ~reason ~payload = receipts := (reason,payload) :: !receipts; Ok () in
    let validate _ =
      if !reentered then Ok ()
      else begin
        reentered := true;
        (match Host.defer_for_capacity (Option.get !prepared) ~refusal with
         | Ok Reprojected -> ()
         | Ok Unchanged | Error _ -> Alcotest.fail "nested reduction failed");
        if fail_old_validation then Error "old source changed" else Ok ()
      end in
    let value = Host.For_testing.prepare_projection ~payload:(overlapping_projection_fixture ())
        ~validate ~retain in
    prepared := Some value;
    let first = Host.render_prepared value in
    Alcotest.(check bool) "stale validation returns an explicit unavailable projection" true
      (String_util.contains_substring first "selection changed during revalidation");
    Alcotest.(check bool) "stale validation publishes no selected record" false
      (String_util.contains_substring first "row-a");
    Alcotest.(check bool) "stale failure records no revalidation proposal" false
      (List.exists (fun (reason,_) -> reason = "source_revalidation_failed") !receipts);
    let next = Host.render_prepared value in
    Alcotest.(check bool) "next call validates and renders the newer subset" true
      (String_util.contains_substring next "row-a");
    Alcotest.(check bool) "new subset still omits deferred rows" false
      (String_util.contains_substring next "row-c")) [false;true]
;;

let test_revalidation_receipt_cannot_overwrite_newer_reduction () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
  let prepared = ref None and reentered = ref false in
  let validate _ = if !reentered then Ok () else Error "source changed" in
  let retain ~reason:_ ~payload:_ =
    if not !reentered then begin
      reentered := true;
      (match Host.defer_for_capacity (Option.get !prepared) ~refusal with
       | Ok Reprojected -> ()
       | Ok Unchanged | Error _ -> Alcotest.fail "nested reduction failed")
    end;
    Ok () in
  let value = Host.For_testing.prepare_projection ~payload:(overlapping_projection_fixture ())
      ~validate ~retain in
  prepared := Some value;
  let first = Host.render_prepared value in
  Alcotest.(check bool) "stale receipt returns an explicit unavailable projection" true
    (String_util.contains_substring first "selection changed during revalidation");
  let next = Host.render_prepared value in
  Alcotest.(check bool) "newer reduction remains available after revalidation" true
    (String_util.contains_substring next "row-a");
  Alcotest.(check bool) "older failure did not overwrite the subset" false
    (String_util.contains_substring next "row-c")
;;

(* A present Unix socket cannot be read as a prompt, including by uid 0.
   A short socket name and relative symlink avoid AF_UNIX's path limit. *)
let with_host_prompt_io f =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let previous = Option.get (Prompt_registry.get_markdown_dir ()) in
  let dir = Filename.temp_dir "host-io-" "" in
  let socket = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Fun.protect
    ~finally:(fun () ->
      Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir)
        (fun () ->
          Fun.protect ~finally:(fun () -> Prompt_registry.set_markdown_dir previous)
            (fun () -> Unix.close socket)))
    (fun () ->
      Prompt_registry.set_markdown_dir dir;
      let path =
        match (Prompt_registry.resolve_prompt
          Prompt_names.keeper_context_workspace_memory_host_selected).file_path with
        | Some path -> path
        | None -> Alcotest.fail "the pinned host prompt has no source path" in
      let write () =
        Out_channel.with_open_text path (fun out ->
          output_string out
            "### context.workspace_memory.host_selected (vars: payload)\n{{payload}}") in
      let refuse () =
        if Sys.file_exists path then Sys.remove path;
        Unix.bind socket (Unix.ADDR_UNIX (Filename.concat dir "socket"));
        Unix.symlink "socket" path;
        Alcotest.(check bool) "prompt is present and not a directory" true
          (Sys.file_exists path && not (Sys.is_directory path));
        let refused = match In_channel.with_open_text path In_channel.input_all with
          | _ -> false
          | exception (Sys_error _ | Unix.Unix_error _) -> true in
        Alcotest.(check bool) "the OS refuses to read the prompt" true refused in
      f ~path ~write ~refuse)
;;

let host_io_payload =
  `Assoc ["status", `String "selected"; "selection_id", `String "host-io-fixture";
    "selected", `List [`Assoc ["id", `String "private-host-source"]]]
;;

let test_host_prompt_io_during_initial_projection () =
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  with_host_prompt_io (fun ~path ~write:_ ~refuse ->
    let seen = ref [] and receipts = ref 0 in
    let validate payload = seen := payload :: !seen; Ok () in
    let retain ~reason:_ ~payload:_ = incr receipts; Ok () in
    let missing = Host.For_testing.prepare_projection ~payload:host_io_payload ~validate ~retain
      |> Host.render_prepared in
    refuse ();
    let prepared = Host.For_testing.prepare_projection ~payload:host_io_payload ~validate ~retain in
    let actual = Host.render_prepared prepared in
    Alcotest.(check string) "I/O failure uses the existing missing-prompt fallback" missing actual;
    Alcotest.(check bool) "private records and raw path are absent" true
      (not (String_util.contains_substring actual "private-host-source")
       && not (String_util.contains_substring actual path));
    Alcotest.(check bool) "rendering does not change selection authority" true
      (List.for_all ((=) host_io_payload) !seen);
    Alcotest.(check int) "initial rendering invents no receipt" 0 !receipts)
;;

let test_host_prompt_io_after_retained_revalidation () =
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  with_host_prompt_io (fun ~path ~write ~refuse ->
    let changed = ref false and seen = ref [] and receipts = ref [] in
    let validate payload =
      seen := payload :: !seen;
      if !changed && Yojson.Safe.Util.member "status" payload = `String "selected"
      then Error "source changed" else Ok () in
    let retain ~reason ~payload = receipts := (reason, payload) :: !receipts; Ok () in
    let missing = Host.For_testing.prepare_projection ~payload:host_io_payload ~validate ~retain
      |> Host.render_prepared in
    write ();
    let prepared = Host.For_testing.prepare_projection ~payload:host_io_payload ~validate ~retain in
    Alcotest.(check bool) "the original selected source was rendered" true
      (String_util.contains_substring (Host.render_prepared prepared) "private-host-source");
    refuse ();
    changed := true;
    let actual = Host.render_prepared prepared in
    Alcotest.(check string) "a replaced cached prompt uses the same fallback" missing actual;
    Alcotest.(check bool) "the raw prompt path stays out of model text" false
      (String_util.contains_substring actual path);
    Alcotest.(check string) "next render retains the unavailable pair" actual (Host.render_prepared prepared);
    (match !receipts, !seen with
     | [("source_revalidation_failed", proposed)], current :: _ ->
       Alcotest.(check bool) "the proposed receipt is the current unavailable payload" true
         (current = proposed
          && Yojson.Safe.Util.member "status" current = `String "unavailable"
          && Yojson.Safe.Util.member "selection_id" current = `String "host-io-fixture"
          && Yojson.Safe.Util.member "selected" current = `Null)
     | _ -> Alcotest.fail "revalidation changed receipt identity or repeated publication"))
;;

let test_host_prompt_io_does_not_publish_an_unretained_reduction () =
  let module Host = Masc.Keeper_workspace_memory_host_recall in
  with_host_prompt_io (fun ~path:_ ~write ~refuse ->
    write ();
    let receipts = ref [] and seen = ref [] in
    let validate payload = seen := payload :: !seen; Ok () in
    let retain ~reason:_ ~payload = receipts := payload :: !receipts; Error "receipt unavailable" in
    let payload = overlapping_projection_fixture () in
    let prepared = Host.For_testing.prepare_projection ~payload ~validate ~retain in
    let original = Host.render_prepared prepared in
    refuse ();
    let refusal = Agent_core.Error.Api (ContextOverflow {message="fixture";limit=None}) in
    (match Host.defer_for_capacity prepared ~refusal with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "an unretained reduction authorized a retry");
    Alcotest.(check int) "one smaller proposal attempted its receipt" 1 (List.length !receipts);
    Alcotest.(check string) "failed receipt preserves the prior complete pair" original
      (Host.render_prepared prepared);
    Alcotest.(check bool) "the original payload still owns that pair" true
      (List.hd !seen = payload))
;;

let test_missing_guidance_defers_before_evaluation () =
  let module Registry = Prompt_registry in
  let directory = match Registry.get_markdown_dir () with
    | Some directory -> directory | None -> Alcotest.fail "fixture prompt directory unavailable" in
  let empty = Filename.temp_dir "missing-selection-policy-" "" in
  Fun.protect
    ~finally:(fun () -> Registry.set_markdown_dir directory; Fs_compat.remove_tree empty)
    (fun () ->
      Registry.set_markdown_dir empty;
      let evaluate ~state:_ ~questions:_ = Alcotest.fail "missing policy reached evaluation" in
      let resolve ~id:_ = Alcotest.fail "missing policy reached source resolution" in
      match select_one ~evaluate ~resolve with
      | Deferred {reason=Evaluation_failed _;_} -> ()
      | _ -> Alcotest.fail "missing policy became a selection or omission")

let test_candidate_scope_is_required_before_dispatch () =
  with_prompt_override Prompt_names.keeper_memory_selection_candidate
    "All candidates are relevant" @@ fun () ->
  let evaluate ~state:_ ~questions:_ = Alcotest.fail "unscoped candidate reached evaluation" in
  let resolve ~id:_ = Alcotest.fail "unscoped candidate reached source resolution" in
  let candidates = [candidate; {candidate with id="second"}] in
  List.iter (fun outcomes ->
    Alcotest.(check int) "every original candidate remains visible" 2 (List.length outcomes);
    Alcotest.(check bool) "missing scope defers every candidate before dispatch" true
      (List.for_all (function Selection.Deferred {reason=Evaluation_failed _;_} -> true
        | _ -> false) outcomes))
    [Selection.select_many ~evaluate ~resolve ~purpose candidates;
     Selection.select_resolved_many ~evaluate ~purpose
       (List.map (fun candidate -> candidate,source) candidates)]

let () = Alcotest.run "purpose-specific workspace memory selection"
  ["selection",[
    Alcotest.test_case "missing managed policy defers before dispatch" `Quick
      test_missing_guidance_defers_before_evaluation;
    Alcotest.test_case "candidate scope is required before dispatch" `Quick
      test_candidate_scope_is_required_before_dispatch;
    Alcotest.test_case "resolved first assessment sees full lineage" `Quick
      test_resolved_sources_are_present_before_any_omission;
    Alcotest.test_case "resolved inspection and partial answers remain unresolved" `Quick
      test_resolved_partial_answers_and_inspection_stay_deferred;
    Alcotest.test_case "resolved capacity partition preserves full sources" `Quick
      test_resolved_capacity_split_keeps_full_details;
    Alcotest.test_case "resolved source changes selection use" `Quick test_source_can_change_how_a_memory_is_used;
    Alcotest.test_case "unrelated purpose avoids source read" `Quick test_unrelated_memory_does_not_fetch_sources;
    Alcotest.test_case "source failure is not irrelevance" `Quick test_source_failure_is_not_a_negative_relevance_vote;
    Alcotest.test_case "unresolved applicability stays pending" `Quick test_unresolved_source_does_not_loop;
    Alcotest.test_case "invalid judgment retains uncertainty" `Quick test_invalid_judgment_does_not_deliver_or_discard_memory;
    Alcotest.test_case "missing clock does not start an assessment" `Quick
      test_missing_clock_does_not_start_an_assessment;
    Alcotest.test_case "request precedes dispatch durably" `Quick test_request_is_durable_before_dispatch;
    Alcotest.test_case "failed request record prevents dispatch" `Quick test_failed_record_prevents_dispatch;
    Alcotest.test_case "failed response record prevents delivery" `Quick test_failed_response_record_prevents_delivery;
    Alcotest.test_case "host preserves purpose and comparison scope" `Quick test_host_selection_preserves_comparison_and_purpose;
    Alcotest.test_case "host rejects changed sources" `Quick test_host_rejects_source_change_during_judgment;
    Alcotest.test_case "host rejects changed ledger" `Quick test_host_rejects_ledger_change_during_judgment;
    Alcotest.test_case "host failure is not empty success" `Quick test_host_failure_is_not_empty_success;
    Alcotest.test_case "host honors source Keeper exclusion before dispatch" `Quick test_host_never_dispatches_excluded_source_summaries;
    Alcotest.test_case "200 candidates share phase snapshots and refresh before publication" `Quick
      test_host_refreshes_one_snapshot_per_phase_for_many_candidates;
    Alcotest.test_case "host binds MVCC candidates and details through publication" `Quick
      test_host_binds_mvcc_candidates_details_and_publication;
    Alcotest.test_case "batch missing and malformed answers retain uncertainty" `Quick
      test_batch_partial_and_malformed_answers_stay_deferred;
    Alcotest.test_case "batch question identities survive filtering and reordered answers" `Quick
      test_batch_identity_survives_filtering_and_answer_reordering;
    Alcotest.test_case "capacity protocol is exact and retained before use" `Quick
      test_capacity_protocol_is_exact_and_receipted;
    Alcotest.test_case "capacity split retains peers and singleton uncertainty" `Quick
      test_capacity_split_preserves_rows_and_singleton_failure;
    Alcotest.test_case "provider capacity projects whole records only after durable receipt" `Quick
      test_provider_capacity_projection_keeps_whole_records_and_receipts;
    Alcotest.test_case "failed revalidation and receipt stay unavailable" `Quick
      test_failed_revalidation_and_receipt_keep_unavailable_projection;
    Alcotest.test_case "capacity receipt cannot overwrite revalidation failure" `Quick
      test_capacity_receipt_cannot_overwrite_revalidation_failure;
    Alcotest.test_case "revalidation does not publish a changed projection" `Quick
      test_revalidation_does_not_publish_a_changed_projection;
    Alcotest.test_case "revalidation receipt cannot overwrite newer reduction" `Quick
      test_revalidation_receipt_cannot_overwrite_newer_reduction;
    Alcotest.test_case "host initial projection survives real prompt I/O failure" `Quick
      test_host_prompt_io_during_initial_projection;
    Alcotest.test_case "host revalidation survives replaced cached prompt" `Quick
      test_host_prompt_io_after_retained_revalidation;
    Alcotest.test_case "host I/O fallback cannot publish an unretained reduction" `Quick
      test_host_prompt_io_does_not_publish_an_unretained_reduction]]
