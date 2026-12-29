open Test_keeper_memory_write_fixture

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current
module Render = Masc.Keeper_memory_os_render

let test_source_locator_finds_claim_and_revalidates_only_named_files () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "locator-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let first = "west/service.toml" and second = "east/service.toml" in
  let nearby = "old/service.toml.bak" and spaced = "docs/Release Notes.txt" in
  let set path bytes = Fs_compat.save_file (Filename.concat root path) bytes in
  let bind path claim =
    Fs_compat.mkdir_p (Filename.dirname (Filename.concat root path));
    set path "original";
    let result = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    Alcotest.(check bool) "file claim was written" true
      (json_field "ok" (Yojson.Safe.from_string result.raw_output) = `Bool true) in
  bind first "배포 리전은 서쪽이다.";
  bind second "다른 서비스의 설정이다.";
  bind nearby "An archived claim.";
  bind spaced "Reviewed.";
  set nearby "changed";
  let search ?(limit=10) scope query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String query; "source", `String scope; "limit", `Int limit])
    |> Yojson.Safe.from_string |> json_field "matches" |> Yojson.Safe.Util.to_list
    |> List.map (string_field "source_path") in
  List.iter (fun scope ->
    Alcotest.(check (list string)) "full path distinguishes files of the same name"
      [first] (search scope first);
    Alcotest.(check (list string)) "basename inside a multi-term query"
      [first;second] (search scope "service.toml region");
    Alcotest.(check (list string)) "whole filename can contain spaces"
      [spaced] (search scope "Release Notes.txt");
    Alcotest.(check (list string)) "an interior path component does not name a file"
      [] (search scope "old");
    Alcotest.(check (list string)) "case belongs to the file identity"
      [] (search scope "SERVICE.TOML"))
    ["current"; "all"];
  set first "changed";
  Alcotest.(check (list string)) "stale first file cannot crowd out verified second file"
    [second] (search ~limit:1 "all" "service.toml");
  let snapshot = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot | Ok None -> Alcotest.fail "missing source snapshot"
    | Error detail -> Alcotest.fail detail in
  Alcotest.(check (list string)) "directory and filename prefixes did not select the backup"
    [first] (List.map (fun (row : Source.invalidation) -> row.source_path) snapshot.invalidations)
;;

let test_search_retains_only_this_lookup_invalidations () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "file-invalidation-receipts" in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let on_disk path = Filename.concat root path in
  let changed = "a/service.toml" and missing = "b/service.toml" in
  let current = "c/service.toml" and unrelated = "ignored.toml" in
  let bind path claim =
    Fs_compat.mkdir_p (Filename.dirname (on_disk path));
    Fs_compat.save_file (on_disk path) ("initial bytes of " ^ path);
    let result = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    string_field "source_sha256" (Yojson.Safe.from_string result.raw_output) in
  let changed_sha = bind changed "Obsolete west." in
  let missing_sha = bind missing "Obsolete east." in
  let _ = bind current "Current north." in
  let _ = bind unrelated "Separate claim." in
  let search scope query =
    Runtime.keeper_memory_search_with_outcome ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["source", `String scope; "query", `String query; "limit", `Int 1]) () in
  let rows receipt =
    json_field "invalidated_sources" receipt |> Yojson.Safe.Util.to_list in
  let row_signature row =
    string_field "source_path" row,
    (string_field "reason" row, string_field "previous_sha256" row) in
  Fs_compat.save_file (on_disk unrelated) "replaced first";
  let previous = search "current" unrelated in
  let single = Yojson.Safe.from_string previous.raw_output |> json_field "source_verification" in
  Alcotest.(check (list string)) "one removal fits inline" [unrelated]
    (List.map (string_field "source_path") (rows single));
  Alcotest.(check int) "inline receipt needs no blob" 0 (List.length previous.retained_artifacts);
  Fs_compat.save_file (on_disk changed) "changed bytes";
  Unix.unlink (on_disk missing);
  let execution = search "all" "service.toml region" in
  let response = Yojson.Safe.from_string execution.raw_output in
  Alcotest.(check (list string)) "only the surviving claim is a match" ["Current north."]
    (match_texts response);
  let receipt = json_field "source_verification" response in
  Alcotest.(check string) "both sources gave definitive outcomes" "complete"
    (string_field "status" receipt);
  Alcotest.(check int) "only this lookup's removals count" 2
    (int_field "invalidated_sources_total" receipt);
  let expected = [changed, ("source_changed", changed_sha); missing, ("source_unavailable", missing_sha)] in
  let signature = Alcotest.(list (pair string (pair string string))) in
  Alcotest.check signature "inline page follows the requested limit" (List.take 1 expected)
    (List.map row_signature (rows receipt));
  let reference = match Tool_output.normalized_artifact_ref_of_json
      (json_field "invalidated_sources_artifact" receipt) with
    | Tool_output.Decoded_normalized_artifact_ref ref -> ref
    | _ -> Alcotest.fail "missing normalized invalidation artifact" in
  Alcotest.(check (list string)) "execution retains the advertised receipt"
    [Agent_core_sha256.to_hex reference.sha256]
    (List.map (fun (ref : Tool_output.artifact_ref) -> Agent_core_sha256.to_hex ref.sha256)
       execution.retained_artifacts);
  let bytes = match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256:reference.sha256 with
    | Ok (Some bytes) -> bytes
    | Ok None -> Alcotest.fail "invalidation receipt could not be retrieved"
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
  Alcotest.check signature "full receipt binds both prior versions and their reason" expected
    (Yojson.Safe.from_string bytes |> Yojson.Safe.Util.to_list |> List.map row_signature);
  Alcotest.(check bool) "removed claim text stays out of output and artifacts" false
    (contains ~needle:"Obsolete" (bytes ^ execution.raw_output));
  let repeated = search "current" "service.toml region" in
  Alcotest.(check bool) "pending old invalidations do not replay as fresh search evidence" true
    (Yojson.Safe.Util.member "source_verification" (Yojson.Safe.from_string repeated.raw_output) = `Null)
;;

let test_selected_source_rebound_digest_stays_unverified () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "rebound-source-query" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let path = "config.txt" in
  let host_path = Filename.concat sandbox_root path in
  Fs_compat.save_file host_path "first bytes";
  let write claim = write_tool ~config ~meta
      ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) |> ignore in
  let read () = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "missing snapshot"
    | Error detail -> Alcotest.fail detail in
  write "Original selected source claim.";
  let selected = (List.hd (read ()).facts).source in
  Fs_compat.save_file host_path "second bytes";
  write "Replacement source claim.";
  let file = Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let before = Fs_compat.load_file file in
  Fs_compat.save_file host_path "third bytes";
  let projection = match Source.revalidate ~scope:(Source.Selected_sources [selected])
      ~config ~meta ~keepers_dir ~now:200. () with
    | Ok projection -> projection
    | Error detail -> Alcotest.fail detail in
  Alcotest.(check (list string)) "old query cannot verify replacement identity" [path]
    projection.unverified_paths;
  Alcotest.(check string) "replacement identity is not read or invalidated" before
    (Fs_compat.load_file file);
  Alcotest.(check int) "replacement stays stored" 1 (List.length projection.facts)
;;

let test_source_bound_write_discards_stale_claim_and_recreates () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-bound-write" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "config/region.txt" in
  let host_source_path = Filename.concat sandbox_root source_path in
  Fs_compat.mkdir_p (Filename.dirname host_source_path);
  let write_source contents =
    match Fs_compat.save_file_atomic host_source_path contents with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let write_claim content =
    write_tool
      ~config
      ~meta
      ~args:(make_source_args ~title:"" ~content ~source_path)
    |> fun execution -> execution.Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let render_prompt ~now =
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_search_route:Unavailable
      ~config
      ~meta
      ~keepers_dir
      ~keeper_id:meta.name
      ~now
      ()
    |> Option.value ~default:""
  in
  let render_at ~now =
    let prompt = render_prompt ~now in
    match List.rev (String.split_on_char '\n' prompt) with
    | reference :: _ ->
      (match Yojson.Safe.from_string reference with
       | json ->
         (match Tool_output.normalized_artifact_ref_of_json json with
          | Tool_output.Decoded_normalized_artifact_ref artifact ->
            (match Tool_blob_store.fetch
               (Tool_blob_store.create ~base_path:config.base_path)
               ~sha256:artifact.sha256 with
             | Ok (Some body) -> body
             | Ok None -> Alcotest.fail "recall artifact is missing"
             | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error))
          | _ -> prompt)
       | exception Yojson.Json_error _ -> prompt)
    | [] -> prompt
  in
  let render () = render_at ~now:(Time_compat.now ()) in
  write_source "region=us-west-1\n";
  let first_write = write_claim "The deployment region is us-west-1." in
  Alcotest.(check string)
    "source-bound store is explicit"
    "source_bound_current_memory"
    (string_field "store" first_write);
  Alcotest.(check int)
    "ordinary current memory remains untouched"
    0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name));
  let source_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "us-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "a source-only read has no ordinary snapshot receipt" true
    (Yojson.Safe.Util.member "retrieval_id" source_search = `Null);
  (match json_field "matches" source_search with
   | `List [ (`Assoc fields as matched) ] ->
     Alcotest.(check string) "source search names its store"
       "source_bound_current_memory"
       (string_field "store" matched);
     Alcotest.(check bool) "source identity is not mislabeled as memory_id" true
       (Option.is_none (List.assoc_opt "memory_id" fields));
     Alcotest.(check bool) "source-bound matches carry no ordinary fact version" true
       (Option.is_none (List.assoc_opt "fact_version" fields));
     Alcotest.(check string) "source receipt and search share exact identity"
       (string_field "source_sha256" first_write)
       (string_field "source_sha256" matched);
     Alcotest.(check string) "source match shows when the claim was bound"
       (match Masc.Keeper_memory_source_current.read_for_keepers_dir
                ~keepers_dir ~keeper_id:meta.name with
        | Ok (Some { Masc.Keeper_memory_source_current.facts = [ stored ]; _ }) ->
          Masc_domain.iso8601_of_unix_seconds stored.first_seen
        | Ok _ -> Alcotest.fail "expected one stored source-bound fact"
        | Error detail -> Alcotest.fail detail)
       (string_field "first_seen" matched);
     Alcotest.(check bool) "a file-bound claim has no re-observation time" true
       (Option.is_none (List.assoc_opt "last_seen" fields))
   | _ -> Alcotest.fail "expected one source-bound memory match");
  let first_prompt = render () in
  let index_prompt = render_prompt ~now:(Time_compat.now ()) in
  Alcotest.(check bool) "stored claim is not copied into the model prompt" false
    (contains ~needle:"deployment region is us-west-1" index_prompt);
  Alcotest.(check bool) "complete memory is reachable through a paged reader" true
    (contains ~needle:"keeper_artifact_read" index_prompt);
  let no_reader = Masc.Keeper_memory_os_recall.render_if_enabled
    ~artifact_reader_available:false ~config ~meta ~keepers_dir
    ~keeper_id:meta.name ~now:(Time_compat.now ()) ()
    |> Option.value ~default:"" in
  Alcotest.(check bool) "search remains available without an artifact reader" true
    (contains ~needle:"keeper_memory_search" no_reader);
  Alcotest.(check bool) "missing reader does not fall back to full injection" false
    (contains ~needle:"deployment region is us-west-1" no_reader);
  let no_tools = Masc.Keeper_memory_os_recall.render_if_enabled
    ~artifact_reader_available:false ~memory_search_route:Unavailable
    ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:(Time_compat.now ()) ()
    |> Option.value ~default:"" in
  Alcotest.(check bool) "a tool-less runtime does not bulk-inject its snapshot" false
    (contains ~needle:"deployment region is us-west-1" no_tools);
  Alcotest.(check bool) "a tool-less runtime is not directed to absent tools" false
    (contains ~needle:"keeper_memory_search" no_tools
     || contains ~needle:"keeper_artifact_read" no_tools);
  Alcotest.(check bool)
    "unchanged source claim reaches recall"
    true
    (contains ~needle:"deployment region is us-west-1" first_prompt);
  Alcotest.(check bool)
    "source digest is visible"
    true
    (contains ~needle:"source_sha256=sha256:" first_prompt);
  Alcotest.(check string)
    "unchanged memory renders the same block at a later clock"
    first_prompt
    (render_at ~now:(Time_compat.now () +. 3600.0));
  with_env "MASC_KEEPER_MEMORY_OS_RECALL" "0" (fun () ->
    let disabled = render () in
    Alcotest.(check bool) "disabled recall suspends prior facts explicitly" true
      (contains ~needle:"Recall is disabled" disabled);
    Alcotest.(check string) "disabled state is stable" disabled (render ()));
  Alcotest.(check string) "re-enabling restores exact prior block" first_prompt (render ());
  let source_snapshot_path = Masc.Keeper_memory_source_current.path_for_keepers_dir
    ~keepers_dir ~keeper_id:meta.name in
  let saved_source_snapshot = Fs_compat.load_file source_snapshot_path in
  let source_before = match Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source snapshot missing"
    | Error detail -> Alcotest.fail detail in
  let recommitted_source = { source_before with revision = source_before.revision + 1;
    updated_at = source_before.updated_at +. 3600.0 } in
  Fs_compat.save_file source_snapshot_path
    (Yojson.Safe.to_string (Masc.Keeper_memory_source_current.to_json recommitted_source));
  Alcotest.(check string) "source commit metadata does not replay unchanged facts"
    first_prompt (render ());
  Fs_compat.save_file source_snapshot_path "{ not json";
  let source_unavailable = render () in
  Alcotest.(check bool) "source-store failure explicitly marks uncertainty" true
    (contains ~needle:"Source-bound memory is unavailable" source_unavailable);
  Alcotest.(check string) "source-store failure is stable" source_unavailable (render ());
  Fs_compat.save_file source_snapshot_path saved_source_snapshot;
  Alcotest.(check string) "source recovery restores the exact prior block" first_prompt (render ());
  let ordinary_snapshot_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  Fs_compat.save_file ordinary_snapshot_path "{ not json";
  let ordinary_unavailable = render () in
  Alcotest.(check bool) "ordinary failure is not rendered as empty" true
    (contains ~needle:"Ordinary memory is unavailable" ordinary_unavailable);
  Alcotest.(check bool) "readable source facts survive ordinary failure" true
    (contains ~needle:"deployment region is us-west-1" ordinary_unavailable);
  Sys.remove ordinary_snapshot_path;
  Alcotest.(check string) "ordinary absence recovery restores the prior block" first_prompt (render ());
  write_source "region=eu-west-1\n";
  let invalidated_prompt = render () in
  Alcotest.(check bool)
    "stale claim is absent after source change"
    false
    (contains ~needle:"deployment region is us-west-1" invalidated_prompt);
  Alcotest.(check bool)
    "typed invalidation persists in recall"
    true
    (contains ~needle:"reason=source_changed" invalidated_prompt);
  let without_reader_rendered = Masc.Keeper_memory_os_recall.render_if_enabled_with_delivered
    ~artifact_reader_available:false ~config ~meta ~keepers_dir
    ~keeper_id:meta.name ~now:(Time_compat.now ()) () |> Option.get in
  let without_reader = without_reader_rendered.text in
  Alcotest.(check bool) "search notice reports pending invalidations and delivers invalidated source" true
    (contains ~needle:"1 pending invalidations" without_reader
     && contains ~needle:source_path without_reader
     && contains ~needle:"reason=source_changed" without_reader);
  Alcotest.(check int) "search notice records exact delivered invalidations without retiring pre-commit" 1
    (List.length without_reader_rendered.delivered_invalidations);
  let blob_root = Tool_blob_store.root_dir
      (Tool_blob_store.create ~base_path) in
  let saved_blob_root = blob_root ^ ".saved" in
  Sys.rename blob_root saved_blob_root;
  Fs_compat.save_file blob_root "not a directory";
  Fun.protect ~finally:(fun () -> Sys.remove blob_root; Sys.rename saved_blob_root blob_root)
    (fun () ->
      let failed_publication = render_prompt ~now:(Time_compat.now ()) in
      Alcotest.(check bool) "publication failure does not report source-store failure" false
        (contains ~needle:"Source-bound memory is unavailable" failed_publication);
      Alcotest.(check bool) "publication failure retains the invalidation" true
        (contains ~needle:"reason=source_changed" failed_publication);
      Alcotest.(check bool) "artifact-only failure does not offer absent search" false
        (contains ~needle:"keeper_memory_search" failed_publication));
  Alcotest.(check string)
    "a retained invalidation renders the same block at a later clock"
    invalidated_prompt
    (render_at ~now:(Time_compat.now () +. 3600.0));
  let stale_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "us-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string))
    "memory search cannot recover the stale claim"
    []
    (match_texts stale_search);
  let status =
    (Runtime.keeper_context_status_with_outcome
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")).raw_output
    |> Yojson.Safe.from_string
  in
  Alcotest.(check int)
    "status exposes the pending invalidation"
    1
    (int_field "source_memory_invalidations_total" status);
  let source_snapshot =
    match
      Masc.Keeper_memory_source_current.read_for_keepers_dir
        ~keepers_dir
        ~keeper_id:meta.name
    with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source-bound snapshot disappeared"
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check int)
    "stale source fact removed"
    0
    (List.length source_snapshot.facts);
  Alcotest.(check int)
    "pending invalidation retained"
    1
    (List.length source_snapshot.invalidations);
  let replacement_write = write_claim "The deployment region is eu-west-1." in
  Alcotest.(check string)
    "replacement uses source-bound store"
    "source_bound_current_memory"
    (string_field "store" replacement_write);
  let replacement_prompt = render () in
  Alcotest.(check bool)
    "replacement claim reaches recall"
    true
    (contains ~needle:"deployment region is eu-west-1" replacement_prompt);
  Alcotest.(check bool)
    "replacement clears pending invalidation"
    false
    (contains ~needle:"reason=source_changed" replacement_prompt);
  let replacement_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "eu-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string))
    "memory search sees the recreated claim"
    [ "The deployment region is eu-west-1." ]
    (match_texts replacement_search)
;;

let test_source_bound_write_is_not_gated_by_recall_size () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  Fs_compat.mkdir_p sandbox_root;
  (match
     Fs_compat.save_file_atomic
       (Filename.concat sandbox_root source_path)
       "authoritative value\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let response =
    write_tool
      ~config
      ~meta
      ~args:
        (make_source_args
           ~title:""
           ~content:(String.make 512 'x')
           ~source_path)
    |> fun execution -> execution.Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "large source truth persists" true
    (Yojson.Safe.Util.member "ok" response |> Yojson.Safe.Util.to_bool);
  match
    Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir
      ~keeper_id:meta.name
  with
  | Ok (Some snapshot) -> Alcotest.(check int) "source fact persisted" 1 (List.length snapshot.facts)
  | Ok None -> Alcotest.fail "source fact was hidden by a size threshold"
  | Error detail -> Alcotest.fail detail
;;

let test_source_bound_rewrite_renews_first_seen () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-rewrite-time" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  Fs_compat.mkdir_p sandbox_root;
  (match
     Fs_compat.save_file_atomic (Filename.concat sandbox_root source_path) "value\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let write ~now ~claim =
    match
      Masc.Keeper_memory_source_current.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config
        ~meta
        ~keepers_dir
        ~now
        ~claim
        ~source_path
        ()
    with
    | Ok snapshot -> List.hd snapshot.facts
    | Error failure -> Alcotest.fail (Masc.Keeper_memory_source_current.write_error_to_string failure)
  in
  let first = write ~now:100.0 ~claim:"first wording" in
  let rewritten = write ~now:200.0 ~claim:"corrected wording" in
  Alcotest.(check (float 0.0)) "initial claim timestamp" 100.0 first.first_seen;
  Alcotest.(check (float 0.0))
    "corrected claim gets its own timestamp"
    200.0
    rewritten.first_seen
;;

let test_invalidation_rendering_is_monotone () =
  let module Source = Masc.Keeper_memory_source_current in
  let source_path = String.make 512 'p' in
  let fact : Source.fact =
    { claim = "x"
    ; first_seen = 100.0
    ; source =
        { path = source_path
        ; sha256 = "sha256:" ^ String.make 64 'a'
        }
    }
  in
  let fact_bytes = String.length (Source.render_fact fact) in
  List.iter
    (fun reason ->
       let invalidation : Source.invalidation =
         { source_path; invalidated_at = 200.0; reason }
       in
       Alcotest.(check bool)
         "invalidation never consumes more bytes than the removed fact"
         true
         (String.length (Source.render_invalidation invalidation) < fact_bytes))
    [ Source.Source_changed; Source.Source_unavailable ]
;;

let test_tools_isolate_workspace_base_path_from_ambient_decoy () =
  with_temp_dir
  @@ fun target_base ->
  with_temp_dir
  @@ fun other_base ->
  with_temp_dir
  @@ fun decoy_base ->
  let config = Masc.Workspace.default_config target_base in
  let meta = make_meta "base-path-isolated-tools" in
  let keepers_dir base_path =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  let target_keepers = keepers_dir target_base in
  let other_keepers = keepers_dir other_base in
  let decoy_keepers = keepers_dir decoy_base in
  replace_current_facts
    ~keepers_dir:other_keepers
    ~keeper_id:meta.name
    [ fact "workspace B only" ];
  replace_current_facts
    ~keepers_dir:decoy_keepers
    ~keeper_id:meta.name
    [ fact "ambient decoy workspace only" ];
  Masc_test_deps.with_workspace decoy_base (fun () ->
    let write_response =
      write_tool
        ~config
        ~meta
        ~args:(make_args ~title:"" ~content:"workspace A only")
      |> fun result -> result.Masc.Keeper_tool_execution.raw_output
      |> Yojson.Safe.from_string
    in
    Alcotest.(check bool)
      "write uses config base path"
      true
      (match json_field "ok" write_response with
       | `Bool value -> value
       | _ -> false);
    let claims_at keepers_dir =
      current_facts ~keepers_dir ~keeper_id:meta.name
      |> List.map (fun fact -> fact.Masc.Keeper_memory_os_types.claim)
    in
    Alcotest.(check (list string))
      "target receives only its write"
      [ "workspace A only" ]
      (claims_at target_keepers);
    Alcotest.(check (list string))
      "other workspace remains isolated"
      [ "workspace B only" ]
      (claims_at other_keepers);
    Alcotest.(check (list string))
      "ambient decoy remains untouched"
      [ "ambient decoy workspace only" ]
      (claims_at decoy_keepers);
    let search =
      Runtime.keeper_memory_search_json
        ~config
        ~meta
        ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
        ~args:
          (`Assoc
             [ "query", `String "workspace"
             ; "source", `String "current"
             ; "limit", `Int 10
             ])
      |> Yojson.Safe.from_string
    in
    Alcotest.(check (list string))
      "search sees only the target workspace"
      [ "workspace A only" ]
      (match_texts search);
    let status =
      (Runtime.keeper_context_status_with_outcome
        ~config
        ~meta
        ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")).raw_output
      |> Yojson.Safe.from_string
    in
    Alcotest.(check int)
      "context status counts only target facts"
      1
      (int_field "memory_facts_total" status);
    Alcotest.(check string)
      "context status leaves repository checkouts uninspected"
      "not_inspected"
      Yojson.Safe.Util.(
        status
        |> member "sandbox_live"
        |> member "repository_checkouts"
        |> member "state"
        |> to_string))
;;

let test_search_preserves_file_identity_when_contents_match () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "matching-file-contents" in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let first = "sources/first.toml" and second = "sources/second.toml" in
  let bytes = "region = \"east\"\n" and claim = "The deployment region is east." in
  Fs_compat.mkdir_p (Filename.concat root "sources");
  let write path bytes =
    match Fs_compat.save_file_atomic (Filename.concat root path) bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail in
  let bind source_path =
    write source_path bytes;
    let result = write_tool ~config ~meta ~args:(make_source_args ~title:"" ~content:claim ~source_path) in
    let receipt = Yojson.Safe.from_string result.Masc.Keeper_tool_execution.raw_output in
    string_field "source_path" receipt, string_field "source_sha256" receipt in
  let first_id = bind first in
  let second_id = bind second in
  Alcotest.(check string) "equal source bytes" (snd first_id) (snd second_id);
  let identities source =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String claim; "source", `String source])
    |> Yojson.Safe.from_string |> json_field "matches" |> Yojson.Safe.Util.to_list
    |> List.map (fun row -> string_field "source_path" row, string_field "source_sha256" row) in
  List.iter (fun scope -> Alcotest.(check (list (pair string string))) scope
    [first_id; second_id] (identities scope)) ["current"; "all"];
  write first "region = \"west\"\n";
  Alcotest.(check (list (pair string string))) "only the unchanged file still supports its claim"
    [second_id] (identities "current")
;;

let test_source_commit_budget_counts_ordinary_facts () =
  with_temp_dir @@ fun base_path ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-aggregate-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    [ fact (String.make 180 'o') ];
  Alcotest.(check int) "initial ordinary fact within threshold" 0 (List.length !signals);
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  (match Fs_compat.save_file_atomic
     (Filename.concat sandbox_root source_path) "source value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:(Time_compat.now ())
       ~claim:(String.make 180 's') ~source_path ()
   with
   | Ok snapshot ->
     Alcotest.(check int) "source fact committed without hard refusal" 1
       (List.length snapshot.facts)
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for source keeper" meta.name notified_keeper;
     Alcotest.(check bool) "combined ordinary + source exceeded soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 molt signal on combined source commit, got %d" (List.length other))
;;

let test_source_invalidation_committed_turn_retirement () =
  with_temp_dir @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let module Recall = Masc.Keeper_memory_os_recall in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "invalidation-retirement" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "deploy.env" in
  let host_path = Filename.concat sandbox_root source_path in
  let write_file content =
    match Fs_compat.save_file_atomic host_path content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let upsert ~now claim =
    match
      Source.upsert_file_fact
        ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
    with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let read_snapshot () =
    match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snap) -> snap
    | Ok None -> Alcotest.fail "expected source-bound snapshot"
    | Error detail -> Alcotest.fail detail
  in
  let render_demand ~now =
    match
      Recall.render_if_enabled_with_delivered
        ~memory_search_route:Direct ~artifact_reader_available:false
        ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now ()
    with
    | Some rendered -> rendered
    | None -> Alcotest.fail "expected recall block"
  in
  (* 1. Create a source-bound fact, mutate the file, and invalidate with a
     fractional float timestamp to exercise JSON float round-trip matching. *)
  write_file "env=prod-v1\n";
  upsert ~now:1700000000.125 "Deployment env is prod-v1.";
  write_file "env=prod-v2\n";
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000100.1234567 () with
   | Ok projection ->
     Alcotest.(check int) "revalidation produces one invalidation" 1
       (List.length projection.invalidations)
   | Error detail -> Alcotest.fail detail);
  let snap_before = read_snapshot () in
  Alcotest.(check int) "budget_lines counts the pending invalidation" 1
    (List.length (Source.budget_lines (Some snap_before)));
  (* 2. Demand notice delivers the invalidation once without mutating disk. *)
  let delivered_turn1 = render_demand ~now:1700000200.0 in
  Alcotest.(check bool) "demand notice renders invalidated source_path" true
    (contains ~needle:"1 pending invalidations" delivered_turn1.text
     && contains ~needle:source_path delivered_turn1.text
     && contains ~needle:"reason=source_changed" delivered_turn1.text);
  Alcotest.(check int) "delivered list captures exact invalidation" 1
    (List.length delivered_turn1.delivered_invalidations);
  (* 3. Failed / uncommitted turn retains 100% of invalidations (failure_keeps_evidence). *)
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_not_committed
       ~delivered:delivered_turn1.delivered_invalidations
       ()
   with
   | Ok retired -> Alcotest.(check int) "uncommitted turn retires nothing" 0 retired
   | Error detail -> Alcotest.fail detail);
  let settle invalidations turn_result receipt =
    let settled = Turn_fsm_laws.Finish.settle Fun.id turn_result receipt in
    Masc.Keeper_agent_run_receipt.retire_delivered ~keeper_name:meta.name
      ~turn_result ~settled
      (Some { Masc.Keeper_run_tools_hook_accumulator.keepers_dir; invalidations }) in
  let delivered = delivered_turn1.delivered_invalidations in
  settle delivered (Ok ()) (Error "receipt");
  settle delivered (Error "turn") (Ok ());
  settle delivered (Error "turn") (Error "receipt");
  let snap_after_fail = read_snapshot () in
  Alcotest.(check int) "revision unchanged on uncommitted turn"
    snap_before.revision snap_after_fail.revision;
  Alcotest.(check int) "invalidation retained on uncommitted turn" 1
    (List.length snap_after_fail.invalidations);
  (* 4. Crash between commit and retire self-heals on next committed turn:
     render again -> still delivered -> commit & retire -> 0 rows & shrunk budget. *)
  let delivered_turn2 = render_demand ~now:1700000300.0 in
  Alcotest.(check int) "next turn still receives unretired invalidation" 1
    (List.length delivered_turn2.delivered_invalidations);
  settle delivered_turn2.delivered_invalidations (Ok ()) (Ok ());
  let snap_after_commit = read_snapshot () in
  Alcotest.(check int) "revision bumps once on retirement"
    (snap_before.revision + 1) snap_after_commit.revision;
  Alcotest.(check int) "invalidations cleared after committed turn" 0
    (List.length snap_after_commit.invalidations);
  Alcotest.(check int) "budget_lines shrinks to zero after retirement" 0
    (List.length (Source.budget_lines (Some snap_after_commit)));
  let clean_turn = render_demand ~now:1700000400.0 in
  Alcotest.(check bool) "clean demand notice reports 0 pending invalidations and omits path" true
    (contains ~needle:"0 pending invalidations" clean_turn.text
     && not (contains ~needle:source_path clean_turn.text));
  Alcotest.(check int) "clean turn delivers zero invalidations" 0
    (List.length clean_turn.delivered_invalidations);
  (* Repeat retirement of already-retired rows is a no-op with no revision bump. *)
  (match
     Source.retire_delivered_invalidations
       ~keepers_dir ~keeper_id:meta.name
       ~delivered:delivered_turn2.delivered_invalidations
       ()
   with
   | Ok retired -> Alcotest.(check int) "repeat retirement is a no-op" 0 retired
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check int) "repeat retirement does not bump revision"
    snap_after_commit.revision (read_snapshot ()).revision;
  (* 5. Concurrent newer invalidation for the EXACT same source_path survives
     retirement of an earlier delivered invalidation. *)
  write_file "env=prod-v3\n";
  upsert ~now:1700000500.0 "Deployment env is prod-v3.";
  write_file "env=prod-v4\n";
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000600.25 () with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  let earlier_delivered = (render_demand ~now:1700000650.0).delivered_invalidations in
  Alcotest.(check int) "earlier invalidation delivered" 1 (List.length earlier_delivered);
  (* Concurrently re-bind and then remove the source file, producing a newer invalidation. *)
  upsert ~now:1700000700.0 "Deployment env is prod-v4.";
  Sys.remove host_path;
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000800.75 () with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  let snap_with_newer = read_snapshot () in
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered:earlier_delivered
       ()
   with
   | Ok retired ->
     Alcotest.(check int) "stale delivered invalidation cannot retire newer invalidation" 0 retired
   | Error detail -> Alcotest.fail detail);
  let snap_after_stale_retire = read_snapshot () in
  Alcotest.(check int) "newer invalidation keeps revision untouched"
    snap_with_newer.revision snap_after_stale_retire.revision;
  (match snap_after_stale_retire.invalidations with
   | [ (inv : Source.invalidation) ] ->
     Alcotest.(check string) "same source_path survives" source_path inv.source_path;
     Alcotest.(check bool) "newer reason survives" true (inv.reason = Source.Source_unavailable)
   | _ -> Alcotest.fail "expected newer invalidation to survive");
  (* Rebinding the same file can produce the same path, reason and
     timestamp. A late successful turn may only retire its own notice. *)
  let repeated = 1700000900.125 in
  let lose_source version =
    write_file version;
    upsert ~now:repeated "Rebind this file.";
    Sys.remove host_path;
    match Source.revalidate ~config ~meta ~keepers_dir ~now:repeated () with
    | Ok _ -> ()
    | Error reason -> Alcotest.fail reason in
  lose_source "first\n";
  let original = read_snapshot () in
  let stale = (render_demand ~now:repeated).delivered_invalidations in
  Alcotest.(check int) "first notice was delivered" 1 (List.length stale);
  lose_source "second\n";
  let replacement = read_snapshot () in
  Alcotest.(check bool) "the notice fields alone cannot identify the write" true
    (original.invalidations = replacement.invalidations);
  Alcotest.(check bool) "rebinding published another revision" true
    (original.revision < replacement.revision);
  settle stale (Ok ()) (Ok ());
  let after = read_snapshot () in
  Alcotest.(check int) "a stale success cannot retire the replacement"
    replacement.revision after.revision;
  Alcotest.(check int) "one replacement still pending" 1 (List.length after.invalidations);
  (* A second store can have identical bytes and revision. Change the
     directory binding between rendering and retirement. *)
  let alias = Filename.concat base_path "source-alias" in
  let clone = Filename.concat base_path "source-clone" in
  Fs_compat.mkdir_p clone;
  let clone_path = Source.path_for_keepers_dir ~keepers_dir:clone ~keeper_id:meta.name in
  let clone_bytes = Yojson.Safe.to_string (Source.to_json after) in
  Fs_compat.save_file clone_path clone_bytes;
  Unix.symlink keepers_dir alias;
  let latest =
    match Recall.render_if_enabled_with_delivered
      ~memory_search_route:Unavailable ~artifact_reader_available:true ~config ~meta
      ~keepers_dir:alias ~keeper_id:meta.name ~now:repeated () with
    | Some rendered -> rendered.delivered_invalidations
    | None -> Alcotest.fail "expected revalidated recall"
  in
  Alcotest.(check int) "revalidated recall issues a receipt" 1 (List.length latest);
  Unix.unlink alias;
  Unix.symlink clone alias;
  (match Source.retire_delivered_invalidations ~keepers_dir:alias ~keeper_id:meta.name
           ~delivered:latest () with
   | Ok removed -> Alcotest.(check int) "a different store retires nothing" 0 removed
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check string) "the other store is untouched" clone_bytes (Fs_compat.load_file clone_path);
  Unix.unlink alias;
  (* An unrelated save postpones retirement until the next delivery. *)
  let other_path = "other.txt" in
  Fs_compat.save_file (Filename.concat sandbox_root other_path) "still here";
  (match Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
           ~config ~meta ~keepers_dir ~now:repeated ~claim:"An unrelated claim."
           ~source_path:other_path () with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  let changed = read_snapshot () in
  settle latest (Ok ()) (Ok ());
  Alcotest.(check int) "unrelated save also invalidates delivery"
    changed.revision (read_snapshot ()).revision;
  let fresh = (render_demand ~now:repeated).delivered_invalidations in
  Alcotest.(check int) "pending notice is delivered again" 1 (List.length fresh);
  settle fresh (Ok ()) (Ok ());
  let retired = read_snapshot () in
  Alcotest.(check int) "fresh success retires the replacement" 0 (List.length retired.invalidations);
  Alcotest.(check int) "unrelated fact preserved" 1 (List.length retired.facts);
  (* 6. Filesystem / lock exceptions during post-commit retirement are caught
     as Error rather than aborting an already-committed turn. *)
  let not_a_dir = Filename.concat base_path "not-a-directory" in
  Fs_compat.save_file not_a_dir "blocker";
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir:not_a_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered:earlier_delivered
       ()
   with
   | Error detail ->
     Alcotest.(check bool) "caught error is non-empty" true (String.trim detail <> "")
   | Ok _ -> Alcotest.fail "non-directory keepers_dir must fail with Error");
  (* 7. Revalidation rejects out-of-range RFC 3339 timestamps before touching the store. *)
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1e18 () with
   | Error detail ->
     Alcotest.(check bool) "out-of-range revalidate error is non-empty" true
       (String.trim detail <> "")
   | Ok _ -> Alcotest.fail "out-of-range revalidate timestamp must fail with Error")
;;

let suites =
  [ ( "sources"
    , [ tool_case
            "source commit budget counts ordinary facts"
            `Quick
            test_source_commit_budget_counts_ordinary_facts
      ; tool_case "equal file contents have distinct searchable source identities" `Quick
            test_search_preserves_file_identity_when_contents_match
      ; tool_case "exact source locators find only their verified file claims" `Quick
            test_source_locator_finds_claim_and_revalidates_only_named_files
      ; tool_case "search retains only this lookup's source invalidations" `Quick
            test_search_retains_only_this_lookup_invalidations
      ; tool_case "selected source replacement is not verified by an old query" `Quick
            test_selected_source_rebound_digest_stays_unverified
      ; tool_case
            "source change discards stale claim until recreation"
            `Quick
            test_source_bound_write_discards_stale_claim_and_recreates
      ; tool_case
            "committed turn retires delivered source invalidations"
            `Quick
            test_source_invalidation_committed_turn_retirement
      ; tool_case
            "source write has no recall size gate"
            `Quick
            test_source_bound_write_is_not_gated_by_recall_size
      ; tool_case
            "source rewrite renews the claim timestamp"
            `Quick
            test_source_bound_rewrite_renews_first_seen
      ; tool_case
            "invalidation rendering only shrinks payload"
            `Quick
            test_invalidation_rendering_is_monotone
      ; tool_case
            "tools isolate config BasePath from ambient decoy"
            `Quick
            test_tools_isolate_workspace_base_path_from_ambient_decoy
      ] )
  ]
