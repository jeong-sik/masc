open Test_keeper_memory_write_fixture

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current

let recall_history config ~keeper =
  Dated_jsonl.open_store
    (Dated_jsonl.Store.keeper
       (Masc.Workspace.dated_store_root config)
       ~keeper
       Memory_recall_artifacts)

let test_demand_recall_does_not_materialize_or_verify_all_memory () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "demand-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let claim = "Remember the deployment decision only when it is relevant." in
  let memory_id = seed_current ~config ~meta claim in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "deployment.txt" in
  let host_path = Filename.concat sandbox_root source_path in
  Fs_compat.save_file host_path "old bytes";
  let source_claim = "The source-bound deployment claim is not a standing instruction." in
  let write = write_tool ~config ~meta
      ~args:(make_source_args ~title:"" ~content:source_claim ~source_path) in
  Alcotest.(check bool) "source write succeeds" true
    (json_field "ok" (Yojson.Safe.from_string write.raw_output) = `Bool true);
  let source_file = Masc.Keeper_memory_source_current.path_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name in
  let before = Fs_compat.load_file source_file in
  Fs_compat.save_file host_path "changed bytes";
  let render ~search ~reader ~now =
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_search_route:(if search then Direct else Unavailable) ~artifact_reader_available:reader
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get in
  let prompt = render ~search:true ~reader:true ~now:100. in
  Alcotest.(check bool) "notice injects frozen-epoch Tier-1 ordinary digest" true
    (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" prompt
     && contains ~needle:("memory_id=" ^ memory_id) prompt
     && contains ~needle:claim prompt
     && not (contains ~needle:"bodies omitted" prompt));
  List.iter (fun text -> Alcotest.(check bool) "notice omits deferred source claim bodies and paths" false
      (contains ~needle:text prompt)) [source_claim; source_path];
  Alcotest.(check string) "prompt preparation performs no source invalidation write"
    before (Fs_compat.load_file source_file);
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
  Alcotest.(check bool) "default recall publishes no current artifact pin" false
    (Sys.file_exists (Filename.concat keeper_dir "memory-recall-current.json"));
  Alcotest.(check bool) "default recall creates no complete blob store" false
    (Sys.file_exists (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path)));
  Alcotest.(check string) "reader availability does not change a search notice" prompt
    (render ~search:true ~reader:false ~now:200.);
  let no_tools = render ~search:false ~reader:false ~now:200. in
  Alcotest.(check bool) "retrieval-less fallback keeps frozen-epoch Tier-1 ordinary digest" true
    (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" no_tools
     && contains ~needle:claim no_tools
     && not (contains ~needle:"bodies omitted" no_tools));
  List.iter (fun text -> Alcotest.(check bool) "retrieval-less fallback omits deferred source claims" false
      (contains ~needle:text no_tools)) [source_claim; source_path];
  Alcotest.(check bool) "inline identity remains available without an unusable search tool" true
    (contains ~needle:memory_id no_tools
     && not (contains ~needle:"keeper_memory_search" no_tools));
  Alcotest.(check string) "notice is independent of wall clock" prompt
    (render ~search:true ~reader:true ~now:300.);
  let cache_path =
    Masc.Keeper_memory_digest.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name
  in
  let fields = match Yojson.Safe.from_string (Fs_compat.load_file cache_path) with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "expected a digest cache object"
  in
  let previous_format =
    `Assoc (("rendered", `String "digest without fact identities")
            :: List.remove_assoc "format_version" (List.remove_assoc "rendered" fields))
  in
  Fs_compat.save_file cache_path (Yojson.Safe.to_string previous_format);
  Alcotest.(check string) "an old digest cache is rebuilt for the same snapshot" prompt
    (render ~search:true ~reader:true ~now:400.);
  (* Construct request access from the offered surface: a deferred name alone
     cannot promise that selection can be loaded. None of these notice requests
     should inspect the changed source or materialize its stored claim. *)
  let tool name = Agent_core.Tool.create ~name ~description:"notice fixture"
      ~parameters:[] (fun _ -> Alcotest.fail "notice must not execute a tool") in
  let select = tool "keeper_memory_select" in
  let loader = tool "keeper_tool_search" in
  let key = "MASC_TEST_MEMORY_NOTICE_KEY" in
  let with_policy ?(available = true) ~enabled ~excluded f =
    let selection_key = "MASC_TEST_MEMORY_SELECTION_KEY" in
    Masc_test_deps.with_process_env key (Some "synthetic-notice-key") @@ fun () ->
    Masc_test_deps.with_process_env selection_key
      (if available then Some "synthetic-selection-key" else None) @@ fun () ->
    Masc_test_deps.with_system_one_policy
      {(Masc_test_deps.shipped_system_one ()) with
       lane_enabled=true; workspace_memory_selection_enabled=enabled;
       excluded_keepers=(if excluded then [meta.name] else []);
       routes=[Workspace_memory_selection, Decision_servers
         ({Runtime_schema.endpoint="http://127.0.0.1:1";
           model="memory-only"; api_key_env=selection_key},[])];
       default_route=Some (Decision_servers
         ({Runtime_schema.endpoint="http://127.0.0.1:1";
           model="notice-only"; api_key_env=key},[]))} f in
  let offers_selection () =
    let authority =
      Masc.Keeper_turn_tool_authority.capture_with_exports
        ~config ~keeper_name:meta.name ~exports:[]
    in
    List.exists
      (fun (descriptor : Masc.Keeper_tool_descriptor.t) ->
        descriptor.runtime_handler = Masc.Keeper_tool_descriptor.Tool_memory_select)
      authority.descriptors
  in
  let notice ~offered ~loader_alive ~search ~reader =
    let access = Masc.Keeper_request_tool_access.create ~offered
        ~deferred_names:["keeper_memory_select"] ~loader_alive in
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_select_route:(Masc.Keeper_request_tool_access.route access
        ~name:"keeper_memory_select")
      ~memory_search_route:(if search then Direct else Unavailable) ~artifact_reader_available:reader
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:300. () |> Option.get in
  with_policy ~enabled:true ~excluded:false (fun () ->
    Alcotest.(check bool) "an admitted selector is callable on this turn" true (offers_selection ());
    let direct = notice ~offered:[select] ~loader_alive:false ~search:false ~reader:true in
    Alcotest.(check bool) "select-only request offers purpose-scoped selection" true
      (contains ~needle:"Use keeper_memory_select" direct
       && contains ~needle:"current_decision versus comparison" direct);
    Alcotest.(check bool) "select-only request does not invent lexical access" false
      (contains ~needle:"keeper_memory_search" direct);
    let both = notice ~offered:[select] ~loader_alive:false ~search:true ~reader:false in
    Alcotest.(check bool) "selection also describes available lexical history" true
      (contains ~needle:"keeper_memory_search" both);
    let discoverable = notice ~offered:[loader] ~loader_alive:true ~search:false ~reader:true in
    Alcotest.(check bool) "live offered loader gives truthful discovery instruction" true
      (contains ~needle:"load keeper_memory_select, then call it" discoverable);
    List.iter (fun (offered, loader_alive) ->
      Alcotest.(check string) "unloadable selection preserves lexical notice" prompt
        (notice ~offered ~loader_alive ~search:true ~reader:true);
      Alcotest.(check string) "unloadable selection preserves no-tool notice" no_tools
        (notice ~offered ~loader_alive ~search:false ~reader:false))
      [([loader],false); ([],true); ([],false)];
    List.iter (fun body ->
      Alcotest.(check bool) "selection notice injects frozen-epoch Tier-1 ordinary digest" true
        (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" body
         && contains ~needle:claim body
         && not (contains ~needle:"bodies omitted" body));
      List.iter (fun text ->
        Alcotest.(check bool) "selection notice omits deferred source bodies and paths" false
          (contains ~needle:text body)) [source_claim; source_path])
      [direct; both; discoverable]);
  with_policy ~available:false ~enabled:true ~excluded:false (fun () ->
    Alcotest.(check bool) "a common key cannot offer the unavailable private selector"
      false (offers_selection ()));
  List.iter (fun (enabled, excluded) ->
    with_policy ~enabled ~excluded (fun () ->
      Alcotest.(check bool) "a disabled or excluded selector is absent from turn authority"
        false (offers_selection ());
      let module Recall = Masc.Keeper_workspace_memory_host_recall in
      let prepared = Recall.prepare ~config ~keeper_id:meta.name ~purpose:`Null in
      let projection = Recall.render_prepared_with_evidence prepared in
      Alcotest.(check bool) "host recall supplies no evidence for denied selection"
        true (List.is_empty projection.world_facts);
      Alcotest.(check string) "policy denial preserves lexical fallback" prompt
        (notice ~offered:[select] ~loader_alive:false ~search:true ~reader:true);
      Alcotest.(check string) "policy denial cannot advertise selection without other tools" no_tools
        (notice ~offered:[loader] ~loader_alive:true ~search:false ~reader:false)))
    [(false,false);(true,true)];
  let discovery = Masc.Keeper_request_tool_access.create ~offered:[loader]
      ~deferred_names:["keeper_memory_search"] ~loader_alive:true in
  let deferred = Masc.Keeper_memory_os_recall.render_if_enabled_with_delivered
      ~memory_search_route:(Masc.Keeper_request_tool_access.route discovery
        ~name:"keeper_memory_search")
      ~artifact_reader_available:true ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:300. ()
      |> Option.get in
  Alcotest.(check (list string)) "loadable search takes the digest path without publishing an artifact"
    [memory_id] deferred.inline_memory_ids;
  Alcotest.(check string) "all selection notices leave changed-source state untouched"
    before (Fs_compat.load_file source_file);
  List.iter (fun path -> Alcotest.(check bool) "notice creates no artifact or evaluation journal"
      false (Sys.file_exists path))
    [Filename.concat keeper_dir "memory-recall-current.json";
     Filename.concat keeper_dir "memory-selection-evaluations.jsonl";
     Tool_blob_store.root_dir (Tool_blob_store.create ~base_path)];
  let ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
  let query = "query", `String "deployment" in
  List.iter (fun fields ->
    let rejected =
      Runtime.keeper_memory_search_with_outcome ~config ~meta ~ctx_work ~args:(`Assoc fields) ()
    in
    Alcotest.(check bool) "malformed lookup is refused without changing memory" true
      (rejected.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && rejected.failure_effect_disposition = Tool_result.Proven_pre_effect))
    [ []; ["query", `List []]; [query; query]; [query; "source", `Null];
      [query; "cursor", `Null]; [query; "limit", `String "5"]; [query; "limit", `Int 0];
      [query; "limit", `Int 11] ];
  Alcotest.(check string) "invalid lookups never revoke changed file claims"
    before (Fs_compat.load_file source_file);
  let search = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
      ~args:(`Assoc [query; "limit", `Int 10]) |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "demand search withholds changed source and keeps ordinary fact"
    [claim] (match_texts search);
  Alcotest.(check bool) "lookup revalidates and updates the changed source" false
    (String.equal before (Fs_compat.load_file source_file));
  with_policy ~enabled:false ~excluded:false (fun () ->
    let artifact_notice = notice ~offered:[select] ~loader_alive:false
        ~search:false ~reader:true in
    Alcotest.(check bool) "denied selection retains the offered artifact fallback" true
      (contains ~needle:"Use keeper_artifact_read" artifact_notice);
    let reference = List.hd (List.rev (String.split_on_char '\n' artifact_notice))
        |> Yojson.Safe.from_string |> Tool_output.normalized_artifact_ref_of_json in
    match reference with
    | Tool_output.Decoded_normalized_artifact_ref artifact ->
      let _, page = Masc.Keeper_artifact_read.handle_with_page
        ~base_path ~args:(`Assoc ["sha256", `String (Agent_core_sha256.to_hex artifact.sha256)]) in
      let body = match page with
        | Some page -> page.Masc.Keeper_artifact_read.content
        | None -> Alcotest.fail "expected readable memory recall artifact"
      in
      Alcotest.(check bool) "artifact shows the same ordinary identity" true
        (contains ~needle:("memory_id=" ^ memory_id) body)
    | _ -> Alcotest.fail "artifact-only fallback must publish a real artifact reference")
;;

let test_same_count_replacement_updates_notice_and_demand_search () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "revision-demand-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let old =
    { (fact "Deployment A17 remains under investigation.") with
      origin = { kind = Injected; trace_id = "librarian-write" }
    }
  in
  let old_id = Masc.Keeper_memory_os_types.memory_id old in
  let current = fact "Deployment A17 was investigated and is now resolved." in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [old];
  let read () = match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some value) -> value
    | Ok None -> Alcotest.fail "current snapshot missing"
    | Error detail -> Alcotest.fail detail in
  let render now = Masc.Keeper_memory_os_recall.render_if_enabled
    ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get in
  let before = read () in
  let first_notice = render 100. in
  Alcotest.(check string) "unchanged store does not change with time" first_notice (render 200.);
  Alcotest.(check bool) "initial frozen-epoch digest includes prior claim only" true
    (contains ~needle:(Printf.sprintf "revision=%d" before.revision) first_notice
     && contains ~needle:old.claim first_notice
     && contains ~needle:("memory_id=" ^ old_id) first_notice
     && not (contains ~needle:current.claim first_notice)
     && not (contains ~needle:"bodies omitted" first_notice));
  let execution = write_tool ~config ~meta
    ~args:(`Assoc ["content", `String current.claim; "supersedes", `String old_id]) in
  Alcotest.(check bool) "Keeper can supersede a Librarian fact using the recall ID" true
    (json_field "ok" (Yojson.Safe.from_string execution.raw_output) = `Bool true);
  let after = read () in
  let next_notice = render 400. in
  Alcotest.(check int) "replacement preserves count" (List.length before.facts) (List.length after.facts);
  Alcotest.(check bool) "same-count transition changes notice" true (first_notice <> next_notice);
  Alcotest.(check string) "successor epoch digest stays byte-stable across turns" next_notice (render 500.);
  Alcotest.(check bool) "notice identifies actual stored revision" true
    (contains ~needle:(Printf.sprintf "revision=%d" after.revision) next_notice);
  Alcotest.(check bool) "successor digest drops historical claim and renders current claim" true
    (not (contains ~needle:old.claim next_notice)
     && contains ~needle:current.claim next_notice
     && not (contains ~needle:"bodies omitted" next_notice));
  let search = Runtime.keeper_memory_search_json ~config ~meta
    ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
    ~args:(`Assoc ["query", `String "deployment"]) |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "demand lookup returns only the successor" [current.claim]
    (match_texts search)
;;

(* What a person corrects on the dashboard is what the model reads next. *)
let test_a_persons_correction_reaches_the_next_turn () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "corrected-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let wrong = "Releases go out every Friday." in
  let right = "Releases go out every Thursday." in
  let wrong_id = seed_current ~config ~meta wrong in
  let turn now = Masc.Keeper_memory_os_recall.render_if_enabled
    ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get in
  Alcotest.(check bool) "a turn before the correction reads the wrong text" true
    (contains ~needle:wrong (turn 100.));
  Masc_test_deps.Memory_tool_case.writer ~config meta.name;
  (match
     Server_dashboard_http_keeper_memory_cleanup.correct_through_writer
       ~base_path:config.base_path ~keeper:meta.name ~actor:"operator-1"
       { plan_id = "correct-1"; memory_id = wrong_id; claim = right }
   with
   | Corrected (_ : Masc.Librarian_log.commit) -> ()
   | Already_corrected | Not_current | Same_text | Claim_rests_on_fact | Not_written _
   | Unreadable _ -> Alcotest.fail "the correction was not written");
  let next = turn 200. in
  Alcotest.(check (list bool)) "the next turn reads the corrected text under its own ID"
    [ true; true; false; false ]
    (List.map (fun needle -> contains ~needle next)
       [ right; "memory_id=" ^ Masc.Keeper_memory_os_types.memory_id_of_claim right
       ; wrong; wrong_id ])
;;

let test_search_revalidates_query_sources_only () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "selective-source-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let write path claim =
    Fs_compat.save_file (Filename.concat sandbox_root path) "original";
    let output = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    Alcotest.(check bool) "source write succeeds" true
      (json_field "ok" (Yojson.Safe.from_string output.raw_output) = `Bool true) in
  write "unrelated.txt" "The unrelated astronomy claim.";
  write "stale.txt" "Deployment stale candidate.";
  write "valid.txt" "Deployment valid candidate.";
  Fs_compat.save_file (Filename.concat sandbox_root "unrelated.txt") "changed";
  Fs_compat.save_file (Filename.concat sandbox_root "stale.txt") "changed";
  let read () = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source snapshot absent"
    | Error detail -> Alcotest.fail detail in
  let before = read () in
  let search query limit = Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["query", `String query; "limit", `Int limit])
      |> Yojson.Safe.from_string in
  let response = search "Deployment" 1 in
  Alcotest.(check (list string)) "stale match does not crowd out valid successor"
    ["Deployment valid candidate."] (match_texts response);
  check_current_search_selection ~source_changed:1 ~eligible:1 ~offset:0
    ~reasons:["whole_query"] response;
  let after = read () in
  Alcotest.(check (list string)) "only selected changed source is invalidated"
    ["stale.txt"] (List.map (fun (i : Source.invalidation) -> i.source_path) after.invalidations);
  Alcotest.(check bool) "unrelated stored claim survives without being read" true
    (List.exists (fun (fact : Source.fact) -> fact.source.path = "unrelated.txt") after.facts);
  let saved = Fs_compat.load_file (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name) in
  ignore (search "no matching celestial word" 5);
  Alcotest.(check string) "no-match search does not invalidate unrelated source"
    saved (Fs_compat.load_file (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name));
  Alcotest.(check int) "selected invalidation is one durable revision" (before.revision + 1) after.revision;
  ignore (search "astronomy" 5);
  Alcotest.(check bool) "later relevant lookup invalidates the unrelated changed source" true
    (List.exists (fun (i : Source.invalidation) -> i.source_path = "unrelated.txt") (read ()).invalidations)
;;

let test_recall_artifacts_follow_history_retention () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "recall-retention" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let store = Tool_blob_store.create ~base_path in
  let write content = ignore (seed_current ~config ~meta content) in
  let render now =
    Masc.Keeper_memory_os_recall.render_if_enabled ~memory_search_route:Unavailable
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get
  in
  let artifact prompt =
    let json = List.hd (List.rev (String.split_on_char '\n' prompt))
        |> Yojson.Safe.from_string in
    match Tool_output.normalized_artifact_ref_of_json json with
    | Tool_output.Decoded_normalized_artifact_ref reference -> reference
    | _ -> Alcotest.fail "expected published recall artifact"
  in
  let sweep mode =
    match Tool_blob_maintenance.run ~base_path
        ~scope:Server_tool_blob_scope.scope ~mode with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
  in
  let present (reference : Tool_output.artifact_ref) =
    match Tool_blob_store.fetch store ~sha256:reference.sha256 with
    | Ok value -> Option.is_some value
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
  in
  write "The first historical memory remains readable.";
  let first = artifact (render 1.) in
  write "A later decision changes the complete snapshot.";
  let latest = artifact (render 2.) in
  Alcotest.(check bool) "changed memory creates a distinct snapshot" false
    (Agent_core_sha256.equal first.sha256 latest.sha256);
  sweep Tool_blob_maintenance.Observe_only;
  sweep Tool_blob_maintenance.Delete_previous_candidates;
  Alcotest.(check bool) "historical snapshot survives GC" true (present first);
  Alcotest.(check bool) "latest snapshot survives GC" true (present latest);
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
  ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
  sweep Tool_blob_maintenance.Observe_only;
  sweep Tool_blob_maintenance.Delete_previous_candidates;
  Alcotest.(check bool) "expired historical snapshot becomes collectable" false (present first);
  Alcotest.(check bool) "current snapshot stays reachable" true (present latest);
  let current_pin = Filename.concat keeper_dir "memory-recall-current.json" in
  Sys.remove current_pin;
  Unix.mkdir current_pin 0o700;
  let failed = render (Time_compat.now ()) in
  Alcotest.(check bool) "failed retention does not publish an artifact" false
    (contains ~needle:"keeper_artifact_read" failed);
  Alcotest.(check bool) "failed retention preserves readable store availability" false
    (contains ~needle:"memory is unavailable" failed);
  Alcotest.(check bool) "artifact-only failure does not offer absent search" false
    (contains ~needle:"keeper_memory_search" failed);
  let search = Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["query", `String "later decision";
                    "source", `String "current"; "limit", `Int 10])
      |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "search still retrieves the readable snapshot"
    ["A later decision changes the complete snapshot."] (match_texts search)
;;

let test_superseded_recall_pin_releases_only_after_history_retention () =
  List.iter (fun demand -> with_temp_dir @@ fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "pin-retirement" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let store = Tool_blob_store.create ~base_path in
    (* An ordinary write now waits for Librarian admission, so the fixture
       seeds the current fact the pin is rendered from. *)
    let memory_id = seed_current ~config ~meta "Memory later becomes historical." in
    let render search = Masc.Keeper_memory_os_recall.render_if_enabled
        ~memory_search_route:(if search then Direct else Unavailable) ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:1. ()
        |> Option.get in
    let prompt = render false in
    let reference = List.hd (List.rev (String.split_on_char '\n' prompt)) |> Yojson.Safe.from_string in
    let reference = match Tool_output.normalized_artifact_ref_of_json reference with
      | Tool_output.Decoded_normalized_artifact_ref reference -> reference
      | _ -> Alcotest.fail "expected artifact before retirement" in
    let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
    let pin = Filename.concat keeper_dir "memory-recall-current.json" in
    let prior_pin = Fs_compat.load_file pin in
    if not demand then begin
      let retracted = retract_tool ~config ~meta
          ~args:(make_retract_args ~memory_id
            ~reason:"The last current fact was retracted.") in
      Alcotest.(check bool) "last fact retracts" true
        (json_field "ok" (Yojson.Safe.from_string retracted.Masc.Keeper_tool_execution.raw_output) = `Bool true)
    end;
    (* Neither a failed demand read nor a failed artifact revalidation is an
       empty authority. They leave the last complete pin intact. *)
    let source_path = Masc.Keeper_memory_source_current.path_for_keepers_dir
        ~keepers_dir ~keeper_id:meta.name in
    Fs_compat.save_file source_path "not a source snapshot";
    ignore (render demand);
    Alcotest.(check string) "unavailable source preserves current pin" prior_pin (Fs_compat.load_file pin);
    Sys.remove source_path;
    let ordinary_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let ordinary = Fs_compat.load_file ordinary_path in
    Fs_compat.save_file ordinary_path "not an ordinary snapshot";
    ignore (render demand);
    Alcotest.(check string) "unavailable ordinary source preserves current pin" prior_pin (Fs_compat.load_file pin);
    Fs_compat.save_file ordinary_path ordinary;
    ignore (render demand);
    Alcotest.(check bool) "superseded current root is empty" true
      (Yojson.Safe.from_string (Fs_compat.load_file pin) = `Null);
    let sweep () = List.iter (fun mode -> match Tool_blob_maintenance.run ~base_path
          ~scope:Server_tool_blob_scope.scope ~mode with
      | Ok _ -> () | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error))
        [Tool_blob_maintenance.Observe_only; Delete_previous_candidates] in
    let present () = match Tool_blob_store.fetch store ~sha256:reference.sha256 with
      | Ok value -> Option.is_some value
      | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
    sweep ();
    Alcotest.(check bool) "retirement preserves dated historical artifact" true (present ());
    ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
    sweep ();
    Alcotest.(check bool) "normal history retention makes retired artifact collectable" false (present ()))
    [true; false]
;;

let test_late_pin_retirement_preserves_new_same_artifact_publication () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let module Pin = Masc.Keeper_recall_artifact in
  let ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let store = Tool_blob_store.create ~base_path in
  let artifact = Tool_blob_store.put_durable_reuse store
      ~bytes:"same memory snapshot" ~mime:"text/plain" in
  let retain () = ok (Pin.retain ~config ~keeper_id:"keeper" ~kind:Memory_os ~now:1. artifact) in
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) "keeper" in
  let pin = Filename.concat keeper_dir "memory-recall-current.json" in
  let generation () = string_field "generation" (Yojson.Safe.from_string (Fs_compat.load_file pin)) in
  retain ();
  let first_generation = generation () in
  let observed = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  retain ();
  let second_generation = generation () in
  retain ();
  let third_generation = generation () in
  Alcotest.(check bool) "identical publications have independent persisted generations" true
    (first_generation <> second_generation && second_generation <> third_generation
     && first_generation <> third_generation);
  let newer = Fs_compat.load_file pin in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os observed);
  Alcotest.(check string) "late retirement cannot release newer same-hash publication" newer (Fs_compat.load_file pin);
  ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
  let sweep () = List.iter (fun mode -> match Tool_blob_maintenance.run ~base_path
        ~scope:Server_tool_blob_scope.scope ~mode with
    | Ok _ -> () | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error))
      [Tool_blob_maintenance.Observe_only; Delete_previous_candidates] in
  let present () = match Tool_blob_store.fetch store ~sha256:artifact.sha256 with
    | Ok value -> Option.is_some value
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
  sweep ();
  Alcotest.(check bool) "actual maintenance sees nested current artifact without dated history" true (present ());
  let current = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os current);
  Alcotest.(check bool) "current owner can retire its exact generation" true
    (Yojson.Safe.from_string (Fs_compat.load_file pin) = `Null);
  let snapshot () = match Fs_compat.load_owned_regular_file_with_snapshot
      ~ownership_root:(Masc.Workspace.keepers_runtime_dir config) pin with
    | Ok (Some contents) -> contents.snapshot
    | Ok None -> Alcotest.fail "retired pin is absent"
    | Error error -> Alcotest.fail (Fs_compat.owned_regular_file_read_error_to_string error) in
  let retired_snapshot = snapshot () in
  let retired = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os retired);
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os current);
  Alcotest.(check bool) "retired observation and stale generation never rewrite null" true
    (Fs_compat.equal_owned_regular_file_snapshot retired_snapshot (snapshot ()));
  sweep ();
  Alcotest.(check bool) "retired generation becomes collectable through normal maintenance" false (present ());
  (* Unversioned roots do not carry publication identity. No observation
     fabricates a generation or rewrites these roots as a hidden migration. *)
  let unversioned = Yojson.Safe.to_string (Tool_output.normalized_artifact_ref_to_json artifact) in
  Fs_compat.save_file pin unversioned;
  Alcotest.(check bool) "unversioned pin is a conservative read error" true
    (Result.is_error (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os));
  let meta = make_meta "keeper" in
  ignore (Masc.Keeper_memory_os_recall.render_if_enabled ~config ~meta
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      ~keeper_id:meta.name ~now:1. ());
  Alcotest.(check string) "authoritative demand does not silently stamp or retire unversioned roots"
    unversioned (Fs_compat.load_file pin)
;;

let test_source_write_checks_observed_bytes_before_commit () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "observed-source-write" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "config/region.txt" in
  let target = Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta) source_path in
  Fs_compat.mkdir_p (Filename.dirname target);
  let set_bytes bytes =
    match Fs_compat.save_file_atomic target bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail in
  let write fields = write_tool ~config ~meta ~args:(`Assoc fields) in
  let claim text = "content", `String text in
  let path = "source_path", `String source_path in
  let sha value = "source_sha256", `String value in
  let receipt result = Yojson.Safe.from_string result.Masc.Keeper_tool_execution.raw_output in
  set_bytes "region=east\n";
  let original = write [claim "region east"; path] |> receipt in
  let old_digest = string_field "source_sha256" original in
  let new_bytes = "region=west\n" in
  set_bytes new_bytes;
  let snapshot_path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let snapshot_bytes () = Fs_compat.load_file snapshot_path in
  let wakes = ref [] in
  let unsubscribe = Notifications.subscribe (fun event ->
    if event.Notifications.store = Source_bound && String.equal event.keeper_id meta.name then
      wakes := event.revision :: !wakes) in
  Fun.protect ~finally:unsubscribe (fun () ->
    let reject ~kind ~class_ fields =
      let before = snapshot_bytes () and previous_wakes = !wakes in
      let result = write fields in
      check_failure_class kind class_ result;
      Alcotest.(check string) "typed refusal" kind (string_field "error_kind" (receipt result));
      Alcotest.(check bool) "no domain effect" true
        (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
      Alcotest.(check string) "persisted bytes and revision preserved" before (snapshot_bytes ());
      Alcotest.(check (list int)) "no commit notification" previous_wakes !wakes in
    let stale () = reject ~kind:"source_changed_since_read" ~class_:Tool_result.Workflow_rejection
      [claim "region east"; path; sha old_digest] in
    stale ();
    List.iter (fun digests -> reject ~kind:"source_sha256_invalid" ~class_:Tool_result.Policy_rejection
      (claim "region east" :: path :: digests))
      [[sha "invalid"]; ["source_sha256", `Null]; [sha old_digest; sha old_digest]];
    reject ~kind:"source_sha256_without_path" ~class_:Tool_result.Policy_rejection
      [claim "region east"; sha old_digest];
    let invalidated = match Source.revalidate ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) () with
      | Ok projection -> projection | Error detail -> Alcotest.fail detail in
    Alcotest.(check (list string)) "change is awaiting a fresh observation" [source_path]
      (List.map (fun (i : Source.invalidation) -> i.source_path) invalidated.invalidations);
    stale ();
    let current_digest = "sha256:" ^ Agent_core_sha256.hex new_bytes in
    let current = write [claim "region west"; path; sha current_digest] |> receipt in
    Alcotest.(check string) "receipt binds the new bytes" current_digest (string_field "source_sha256" current);
    match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) ->
      Alcotest.(check (list string)) "only the new claim survives" ["region west"]
        (List.map (fun (fact : Source.fact) -> fact.claim) snapshot.facts);
      Alcotest.(check int) "successful recreation clears invalidation" 0 (List.length snapshot.invalidations);
      Alcotest.(check (list int)) "only invalidation and recreation notify"
        [snapshot.revision; snapshot.revision - 1] !wakes
    | Ok None -> Alcotest.fail "source snapshot disappeared"
    | Error detail -> Alcotest.fail detail)
;;

let test_automatic_recall_versions_only_the_ordinary_facts_that_fit () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Recall = Masc.Keeper_memory_os_recall in
  let module Digest = Masc.Keeper_memory_digest in
  let module Bytes_digest = Agent_core.Checkpoint_objects in
  let config = Masc.Workspace.default_config base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let keeper_id = "automatic-recall-proof" in
  let first =
    { (fact "deployment requires an amber database") with
      category = Code_change; first_seen = 100.125; last_seen = 100.125 }
  in
  let second =
    { (fact "rollout requires an overnight hold") with
      category = Constraint; first_seen = 100.0; last_seen = 100.0 }
  in
  let overflow = fact ("oversized claim " ^ String.make (Digest.max_rendered_bytes ()) 'x') in
  let personal =
    { (fact "personal deployment note") with basis = personal_memory_fixture_basis () }
  in
  let revision = 7 in
  let write facts =
    ignore
      (write_current_snapshot ~keepers_dir ~keeper_id ~revision ~now:101.0
         ~source:{ Current.kind = Current.Librarian; trace_id = "seed" } ~facts ()
        : Current.t);
    let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
    Bytes_digest.digest_of_bytes (Fs_compat.load_file path)
  in
  let render () =
    let observed = Masc.Keeper_recall_artifact.observe_current ~config ~keeper_id ~kind:Memory_os in
    Recall.render_demand_notice ~memory_select_route:Unavailable ~memory_search_route:Direct
      ~config ~keepers_dir ~keeper_id ~observed
  in
  let proof_for (rendered : Recall.rendered_recall) =
    match rendered.ordinary_digest with
    | Some proof -> proof
    | None -> Alcotest.fail "expected proof for the rendered ordinary facts"
  in
  let version fact =
    match Runtime.ordinary_fact_version fact with
    | Some version -> version
    | None -> Alcotest.fail "expected an ordinary fixture fact"
  in
  let initial_digest = write [ personal; overflow; second; first ] in
  let initial = render () in
  let omitted =
    Render.fragment Prompt_names.keeper_context_memory_os_recall_digest_more ["omitted", "1"]
  in
  Alcotest.(check bool) "both short ordinary claims appear and one ordinary fact is omitted" true
    (contains ~needle:first.claim initial.text
     && contains ~needle:second.claim initial.text
     && contains ~needle:omitted initial.text);
  Alcotest.(check bool) "the oversized and personal claims are absent" false
    (contains ~needle:"oversized claim" initial.text || contains ~needle:personal.claim initial.text);
  (match initial.memory_block with
   | None -> Alcotest.fail "expected the division of the rendered block"
   | Some block ->
     Alcotest.(check string) "the head, the rows and the tail are the text sent" initial.text
       (block.memory_head
        ^ String.concat "" (List.map snd block.memory_rows)
        ^ block.memory_tail);
     Alcotest.(check (list string)) "one row for each fact carried inline"
       initial.inline_memory_ids
       (List.map fst block.memory_rows));
  let touched = { first with last_seen = 100.875 } in
  let touched_digest = write [ personal; overflow; second; touched ] in
  let next = render () in
  Alcotest.(check string) "the same epoch still renders identical text" initial.text next.text;
  Alcotest.(check bool) "the subsecond touch changes the ordinary fact version" true
    (not (String.equal (version first) (version touched)));
  let check_proof rendered (digest : Bytes_digest.digest) first_at_read =
    let proof = proof_for rendered in
    Alcotest.(check int) "snapshot revision" revision proof.snapshot_revision;
    Alcotest.(check string) "deferred digest hashes the bytes of this read"
      (digest :> string) (proof.snapshot_digest () :> string);
    Alcotest.(check (list (pair string string))) "only emitted ordinary facts in render order"
      [ Types.memory_id first_at_read, version first_at_read; Types.memory_id second, version second ]
      (List.map (fun (row : Recall.ordinary_fact) -> row.memory_id, row.fact_version) proof.facts)
  in
  check_proof initial initial_digest first;
  check_proof next touched_digest touched;
  ignore (write [ personal; overflow ] : Bytes_digest.digest);
  let only_omitted = render () in
  Alcotest.(check bool) "an overflow notice without fact lines gives no proof" true
    (Option.is_none only_omitted.ordinary_digest)
;;

let suites =
  [ ( "recall"
    , [ tool_case
            "recall snapshots survive GC until history retention releases them"
            `Quick
            test_recall_artifacts_follow_history_retention
      ; tool_case "superseded recall pins keep history then permit collection" `Quick
            test_superseded_recall_pin_releases_only_after_history_retention
      ; tool_case "late recall retirement preserves same-hash publication" `Quick
            test_late_pin_retirement_preserves_new_same_artifact_publication
      ; tool_case "demand recall avoids bulk artifact and source work" `Quick
            test_demand_recall_does_not_materialize_or_verify_all_memory
      ; tool_case "same-count replacement updates notice and selective recall" `Quick
            test_same_count_replacement_updates_notice_and_demand_search
      ; tool_case "a person's correction reaches the next turn" `Quick
            test_a_persons_correction_reaches_the_next_turn
      ; tool_case "source search validates query candidates only" `Quick
            test_search_revalidates_query_sources_only
      ; tool_case "file claim is conditional on the observed whole-file digest" `Quick
            test_source_write_checks_observed_bytes_before_commit
      ; tool_case "automatic recall versions only the ordinary facts that fit" `Quick
            test_automatic_recall_versions_only_the_ordinary_facts_that_fit
      ] )
  ]
