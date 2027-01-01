open Test_keeper_vision_tool_fixture

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))

module Vt = Masc.Keeper_vision_tool
module Vi = Masc.Keeper_vision_ingest

module Store = Multimodal.Vision_artifact_store

let substring_index s needle =
  let s_len = String.length s in
  let n_len = String.length needle in
  let rec loop i =
    if i + n_len > s_len then None
    else if String.sub s i n_len = needle then Some i
    else loop (i + 1)
  in
  if n_len = 0 then Some 0 else loop 0

let artifact_handle_of_placeholder text =
  let marker = "artifact:" in
  match substring_index text marker with
  | None -> failwith ("missing artifact marker: " ^ text)
  | Some marker_pos ->
    let start = marker_pos + String.length marker in
    let rec stop i =
      if i >= String.length text || text.[i] = ' ' || text.[i] = ']'
      then i
      else stop (i + 1)
    in
    Result.get_ok (Agent_core_sha256.of_hex (String.sub text start (stop start - start)))

let test_eager_eviction_reason_preserves_typed_outcome () =
  let reason = Vi.eager_read_eviction_reason_of_outcome in
  assert (reason (Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test" (ok_response "text")) = None);
  assert (reason Vt.Vo_empty = Some "eager_empty");
  assert (reason Vt.Vo_truncated = Some "eager_truncated");
  assert (reason Vt.Vo_timeout = Some "eager_timeout");
  assert (reason (Vt.Vo_no_runtime "missing") = Some "eager_no_runtime");
  assert (reason (Vt.Vo_runtimes_held { until = 0.0 }) = Some "eager_runtimes_held");
  assert (reason (Vt.Vo_invalid_request "bad") = Some "eager_invalid_request");
  assert
    (reason (Vt.Vo_invalid_structured_response "bad json")
     = Some "eager_invalid_structured_response");
  assert
    (reason
       (Vt.Vo_provider { failure_class = Tool_result.Runtime_failure; detail = "boom" })
     = Some "eager_provider_error")

let test_delegate_eager_eviction_stores_image_and_removes_inline_block () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-ingest-delegate" in
    let bytes = "\x89PNG\r\n\x1a\ninline-image" in
    let metric_labels =
      [ "mode", "eager"; "result", "ok"; "reason", "stored_unread" ]
    in
    let before =
      metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels
    in
    let media_store = Agent_core.History.Memory_store.create () in
    let stored =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored -> stored
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let blocks =
      [ Agent_core.Types.Text "before"
      ; Agent_core.Types.Image
          { media_type = "image/png"; source = Agent_core.Types.Stored stored }
      ; Agent_core.Types.Text "after"
      ]
    in
    match
      (Vi.fallback_projector ~media_store ~keeper_name () ~mode:Vi.Eager blocks).blocks
    with
    | [ Agent_core.Types.Text "before"
      ; Agent_core.Types.Text placeholder
      ; Agent_core.Types.Text "after"
      ] ->
      assert (String_util.contains_substring placeholder "[image artifact:");
      assert (String_util.contains_substring placeholder "media_type:image/png");
      assert (String_util.contains_substring placeholder "not yet read");
      assert
        (String_util.contains_substring placeholder
           "call keeper_analyze_image to read it");
      let handle = artifact_handle_of_placeholder placeholder in
      (match
         Vt.load_artifact
           ~dir:(Vt.vision_store_dir ~keeper_name ())
           handle
       with
       | Ok stored -> assert (String.equal stored bytes)
       | Error msg -> failwith (Store.load_error_to_string msg));
      assert_metric_increment
        "vision_ingest stored_unread"
        before
        (metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels)
    | _ -> failwith "delegate eviction should replace the image with text")

let test_fallback_projection_preserves_artifacts_and_caches_each_mode () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-projection" in
    let bytes = "\x89PNG\r\n\x1a\noriginal-image" in
    let media_store = Agent_core.History.Memory_store.create () in
    let image =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored ->
        Agent_core.Types.Image { media_type = "image/png"; source = Agent_core.Types.Stored stored }
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let nested =
      Agent_core.Types.ToolResult
        { tool_use_id = "read-screen"; content = "screenshot"
        ; outcome = Agent_core.Types.Tool_succeeded; json = None
        ; content_blocks = Some [ image ] }
    in
    let original = [ Agent_core.Types.Text "inspect"; image; nested ] in
    let canonical_before = original in
    let project = Vi.fallback_projector ~media_store ~keeper_name () in
    let labels = [ "mode", "eager"; "result", "ok"; "reason", "stored_unread" ] in
    let before = metric_value Keeper_metrics.VisionIngestEvictions ~labels in
    let projected = project ~mode:Vi.Eager original in
    assert (projected.delegated_images = 2);
    assert (project ~mode:Vi.Eager original = projected);
    assert_metric_increment "repeated and nested image reads cached" before
      (metric_value Keeper_metrics.VisionIngestEvictions ~labels);
    let assert_stored = function
      | Agent_core.Types.Text placeholder ->
        let handle = artifact_handle_of_placeholder placeholder in
        (match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
         | Ok stored -> assert (stored = bytes)
         | Error error -> failwith (Store.load_error_to_string error))
      | _ -> failwith "fallback image must carry its durable artifact"
    in
    (match projected.blocks with
     | [ Agent_core.Types.Text "inspect"; direct
       ; Agent_core.Types.ToolResult
           { content_blocks = Some [ nested ]; content = "screenshot"; _ } ] ->
       assert_stored direct;
       assert (direct = nested)
     | _ -> failwith "fallback must preserve nested tool result structure");
    let labels = [ "mode", "store_only"; "result", "ok"; "reason", "stored" ] in
    let before = metric_value Keeper_metrics.VisionIngestEvictions ~labels in
    let historical = project ~mode:Vi.Store_only [ image; nested ] in
    assert (project ~mode:Vi.Store_only [ image; nested ] = historical);
    assert_metric_increment "historical duplicate image stored once" before
      (metric_value Keeper_metrics.VisionIngestEvictions ~labels);
    (match historical.blocks with
     | direct :: _ -> assert_stored direct
     | [] -> failwith "historical image lost");
    assert (original = canonical_before);
    assert
      (Runtime_agent.For_testing.required_modalities_of_content_blocks original
       = [ "image" ]))

(* Each delegation must avoid the candidates this walk already tried (#34829). *)
let test_fallback_read_receives_the_walks_excluded_runtimes () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-exclusion" in
    let bytes = "\x89PNG\r\n\x1a\nexclusion-fixture" in
    let media_store = Agent_core.History.Memory_store.create () in
    let image =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored ->
        Agent_core.Types.image_block ~media_type:"image/png" ~source:(Agent_core.Types.Stored stored)
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let seen = ref [] in
    let read ~exclude_runtime_ids (_ : Vt.readable_image) =
      seen := exclude_runtime_ids :: !seen;
      Some (Ok "reading")
    in
    let project =
      Vi.For_testing.fallback_projector ~media_store
        ~exclude_runtime_ids:[ "glm-coding.glm-5.3"; "deepseek.deepseek-v4-flash" ]
        ~read ~keeper_name ()
    in
    ignore (project ~mode:Vi.Eager [ image ]);
    match !seen with
    | [ ids ] ->
      assert (ids = [ "glm-coding.glm-5.3"; "deepseek.deepseek-v4-flash" ])
    | other ->
      failwith
        (Printf.sprintf "expected one delegated read, got %d" (List.length other)))

let test_fallback_semantic_read_is_cached_after_completion () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-read" in
    let bytes = "\x89PNG\r\n\x1a\nsemantic-reading-fixture" in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" bytes)) in
    let calls = ref 0 in
    let read ~exclude_runtime_ids:_ (image : Vt.readable_image) =
      incr calls;
      assert (String.equal image.bytes bytes);
      Some (Ok "The screenshot says deployment failed, code 413.")
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store ~read ~keeper_name () in
    let first = project ~mode:Vi.Eager [ image; image ] in
    assert (!calls = 1 && first.delegated_images = 2);
    assert (project ~mode:Vi.Eager [ image; image ] = first);
    assert (!calls = 1);
    (match first.blocks with
     | [ Agent_core.Types.Text reading; repeated ] ->
       assert (repeated = Agent_core.Types.Text reading);
       assert (String_util.contains_substring reading "deployment failed, code 413");
       let handle = artifact_handle_of_placeholder reading in
       (match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
        | Ok original -> assert (original = bytes)
        | Error detail -> failwith (Store.load_error_to_string detail))
     | _ -> failwith "semantic fallback lost its reading or artifact");
    let history = project ~mode:Vi.Store_only [ image ] in
    assert (!calls = 1);
    (match history.blocks with
     | [ Agent_core.Types.Text reference ] ->
       assert (String_util.contains_substring reference "artifact:");
       assert (not (String_util.contains_substring reference "image read:"))
     | _ -> failwith "checkpoint projection must preserve an unread artifact"))

let test_failed_read_keeps_its_artifact_and_the_next_image_is_read () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-independent-readings" in
    let before = "\x89PNG\r\n\x1a\nbefore" and after = "\x89PNG\r\n\x1a\nafter" in
    let image bytes =
      let media_type = "image/png" in
      Agent_core.Types.image_block ~media_type ~source:(stored_source ~media_type bytes)
    in
    let reads = ref [] in
    let excluded = [ "primary.text_model" ] in
    let observation = "After: build 412 is running." in
    let read ~exclude_runtime_ids (source : Vt.readable_image) =
      assert (exclude_runtime_ids = excluded);
      reads := source.bytes :: !reads;
      if String.equal source.bytes before then Some (Error "eager_timeout")
      else Some (Ok observation)
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store
        ~exclude_runtime_ids:excluded ~read ~keeper_name () in
    let subject = [image before; image after; image before] in
    let result = project ~mode:Vi.Eager subject in
    assert (project ~mode:Vi.Eager subject = result);
    assert (List.rev !reads = [before; after]);
    let original text =
      let handle = artifact_handle_of_placeholder text in
      match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
      | Ok bytes -> bytes
      | Error error -> failwith (Store.load_error_to_string error)
    in
    match result.blocks with
    | [Agent_core.Types.Text failed; Agent_core.Types.Text read; repeated] ->
      assert (String.equal (original failed) before);
      assert (String.equal (original read) after);
      assert (String_util.contains_substring read observation);
      assert (not (String_util.contains_substring failed observation));
      assert (repeated = Agent_core.Types.Text failed)
    | _ -> failwith "one unread image suppressed the other image or lost its reference")

let test_cancelled_fallback_read_can_retry_without_cached_failure () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-cancellation" in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" "\x89PNG\r\n\x1a\nretry-fixture")) in
    let cancelled = Eio.Cancel.Cancelled (Failure "cancel image reading") in
    let calls = ref 0 in
    let read ~exclude_runtime_ids:_ (_ : Vt.readable_image) =
      incr calls;
      if !calls = 1 then raise cancelled;
      Some (Ok "The retried image contains a green checkmark.")
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store ~read ~keeper_name () in
    (try
       ignore (project ~mode:Vi.Eager [ image ]);
       failwith "cancelled reading unexpectedly produced a projection"
     with
     | Eio.Cancel.Cancelled _ as observed -> assert (observed == cancelled));
    let retried = project ~mode:Vi.Eager [ image ] in
    assert (!calls = 2);
    (match retried.blocks with
     | [ Agent_core.Types.Text reading ] ->
       assert (String_util.contains_substring reading "green checkmark")
     | _ -> failwith "retry did not complete the semantic reading");
    assert (project ~mode:Vi.Eager [ image ] = retried);
    assert (!calls = 2))

let with_image_walk ?(settings = vision_failover_runtime_toml) f =
  with_temp_runtime_toml settings @@ fun () ->
  with_temp_base @@ fun base_path ->
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing @@ fun () ->
  List.iter (fun id ->
    let rt = vision_standing_runtime id in
    (* Earlier failover cases can leave a refusal on the same fixture account. *)
    let scope = Runtime_instance.quota_scope_of_runtime rt in
    Option.iter (Runtime_credential_refusal.probe_answered ~scope)
      (Runtime_credential_refusal.refused ~scope);
    Runtime_candidate_backpressure.For_testing.reset ~candidate:rt.candidate_backpressure)
    ["p1.vision-a"; "p2.vision-b"];
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
    (fun () -> f ~base_path ~sw ~clock ~net)

let walk_image n =
  let media_type = "image/png" in
  let bytes = Printf.sprintf "\x89PNG\r\n\x1a\nimage-%d" n in
  Agent_core.Types.image_block ~media_type ~source:(stored_source ~media_type bytes)

let respond_to_model respond : Vt.complete_fn =
  fun ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () ->
    respond config.Llm_provider.Provider_config.model_id

let test_answer_retries_share_only_this_walks_successes () =
  with_image_walk @@ fun ~base_path ~sw:_ ~clock:_ ~net:_ ->
  let calls = ref 0 in
  let complete = respond_to_model @@ fun _ ->
    incr calls;
    Ok (ok_response (Printf.sprintf "observation %d" !calls))
  in
  let walk keeper_name =
    Vi.projectors_for_walk ~base_path ~media_store:test_media_store ~keeper_name ~complete ()
  in
  let images = List.init 5 walk_image in
  let first_attempt = ["text.a"] in
  let retries = [["text.b"; "text.a"]; ["text.c"; "text.b"; "text.a"]] in
  let exclusions = first_attempt :: retries in
  let keeper = "image-walk" in
  (* Control: each candidate owns a new reader, as before. *)
  List.iter (fun exclude_runtime_ids ->
    ignore (walk keeper ~exclude_runtime_ids ~mode:Vi.Eager images)) exclusions;
  Alcotest.(check int) "independent readers each read every image"
    (List.length images * List.length exclusions) !calls;
  calls := 0;
  let attempt = walk keeper in
  let first = attempt ~exclude_runtime_ids:first_attempt ~mode:Vi.Eager images in
  List.iter (fun exclude_runtime_ids ->
    let retry = attempt ~exclude_runtime_ids ~mode:Vi.Eager (List.rev images) in
    Alcotest.(check bool) "each reading follows its image after reordering"
      true (retry.blocks = List.rev first.blocks)) retries;
  let past = attempt ~exclude_runtime_ids:[] ~mode:Vi.Store_only images in
  Alcotest.(check bool) "history gets references, never eager readings"
    true (past.blocks <> first.blocks);
  Alcotest.(check int) "one provider call per distinct current image"
    (List.length images) !calls;
  let next = walk keeper ~exclude_runtime_ids:[] ~mode:Vi.Eager images in
  Alcotest.(check bool) "another turn acquires new readings" true (next.blocks <> first.blocks);
  ignore (walk "another-keeper" ~exclude_runtime_ids:[] ~mode:Vi.Eager images);
  Alcotest.(check int) "each turn and Keeper has its own reader"
    (3 * List.length images) !calls

let test_partial_walk_retries_unfinished_images () =
  with_image_walk @@ fun ~base_path ~sw:_ ~clock:_ ~net:_ ->
  let calls = ref 0 in
  let complete = respond_to_model @@ fun _ ->
    incr calls;
    match !calls with
    | 2 -> Ok { (ok_response "partial") with stop_reason = Agent_core.Types.MaxTokens }
    | 3 -> raise (Eio.Cancel.Cancelled (Failure "cancelled read"))
    | _ -> Ok (ok_response (Printf.sprintf "reading %d" !calls))
  in
  let walk = Vi.projectors_for_walk ~base_path ~media_store:test_media_store
      ~keeper_name:"partial-walk" ~complete () in
  let project () =
    walk ~exclude_runtime_ids:["p2.vision-b"] ~mode:Vi.Eager [walk_image 0; walk_image 1]
  in
  let first = project () in
  (match project () with
   | exception Eio.Cancel.Cancelled _ -> ()
   | _ -> Alcotest.fail "cancellation was swallowed");
  let recovered = project () in
  Alcotest.(check int) "a cut and then a cancelled read both retry" 4 !calls;
  (match first.blocks, recovered.blocks with
   | [a; failed], [same_a; b] ->
     Alcotest.(check bool) "only the failed image is read again" true
       (a = same_a && failed <> b)
   | _ -> Alcotest.fail "a picture disappeared");
  Alcotest.(check bool) "recovered readings survive the next retry" true
    (project () = recovered);
  Alcotest.(check int) "no further call after recovery" 4 !calls

let test_reuse_respects_reader_choice_and_holds () =
  with_image_walk @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete = respond_to_model @@ fun model ->
    calls := model :: !calls;
    Ok (ok_response model)
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let image = readable "\x89PNG\r\n\x1a\nchoice" in
  let ask exclude_runtime_ids = read ~sw ~clock ~net ~query:"observe" ~image ~exclude_runtime_ids in
  let expect runtime_id excluded =
    match ask excluded with
    | Vt.Vo_ok reading -> Alcotest.(check string) "chosen reader" runtime_id reading.runtime_id
    | _ -> Alcotest.fail "eligible reader did not answer"
  in
  let a = "p1.vision-a" and b = "p2.vision-b" in
  (* An answer with no usable start must not supersede a later account hold. *)
  let first = vision_standing_runtime a in
  Runtime_candidate_standing.observe
    ~candidate:(Some first.candidate_backpressure)
    ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime first))
    (Runtime_candidate_standing.Answered { started_at = Some Float.infinity });
  expect a [];
  expect b [a];
  (match Vt.run_vision ~base_path ~complete ~sw ~clock ~net ~runtime_id:a
           ~query:"observe" ~image () with
   | Vt.Vo_ok _ -> ()
   | _ -> Alcotest.fail "standalone read was refused");
  (match ask [a; b] with
   | Vt.Vo_no_runtime _ -> ()
   | _ -> Alcotest.fail "a spent reader supplied an answer");
  let scope id = Runtime_instance.quota_scope_of_runtime (vision_standing_runtime id) in
  let refused_at = Eio.Time.now clock in
  let hold id =
    Runtime_quota_window.note_exhausted_at ~now:refused_at
      ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(scope id) ~resets_at:(refused_at +. 3600.)
  in
  hold a;
  expect b [];
  hold b;
  (match ask [] with
   | Vt.Vo_runtimes_held _ -> ()
   | _ -> Alcotest.fail "a held reader supplied an answer");
  (* Only a newer usage read opens the held reader again. Once eligible
     it can reuse this walk's earlier answer without another model call. *)
  Runtime_quota_window.note_read_room_left_at ~scope:(scope a) ~asked_at:(Float.succ refused_at);
  expect a [];
  Alcotest.(check (list string)) "eligible readers reuse only in their own walk"
    ["vision-a"; "vision-b"; "vision-a"] (List.rev !calls)

let test_failed_reader_still_precedes_saved_fallback () =
  with_image_walk @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete = respond_to_model @@ fun model ->
    calls := model :: !calls;
    if String.equal model "vision-a" then
      Ok { (ok_response "partial") with stop_reason = Agent_core.Types.MaxTokens }
    else Ok (ok_response "second reader")
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let ask () =
    match read ~sw ~clock ~net ~query:"observe" ~exclude_runtime_ids:[]
            ~image:(readable "\x89PNG\r\n\x1a\nordered") with
    | Vt.Vo_ok reading ->
      Alcotest.(check string) "the fallback answered" "p2.vision-b" reading.runtime_id
    | _ -> Alcotest.fail "fallback did not read"
  in
  ask ();
  ask ();
  Alcotest.(check (list string)) "the first reader retries before reuse of the second"
    ["vision-a"; "vision-b"; "vision-a"] (List.rev !calls)

let test_reuse_rechecks_pinned_account_and_prompt () =
  let pinned = vision_failover_runtime_toml ^ {|
[runtime.media]
vision_reader = { service = "p1", model = "vision-a" }
|} in
  let settings = pinned ^ {|
[providers.p1.credentials]
type = "env"
key = "MASC_TEST_VISION_WALK_KEY"
|} in
  with_env "MASC_TEST_VISION_WALK_KEY" "fixture-first" @@ fun () ->
  with_image_walk ~settings @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete = respond_to_model @@ fun model ->
    calls := model :: !calls;
    Ok (ok_response (string_of_int (List.length !calls)))
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let image = readable "\x89PNG\r\n\x1a\naccount" in
  let ask () = read ~sw ~clock ~net ~query:"observe" ~image ~exclude_runtime_ids:[] in
  let answer () = match ask () with
    | Vt.Vo_ok reading -> reading.text
    | _ -> Alcotest.fail "pinned reader did not answer"
  in
  let first = answer () in
  Alcotest.(check string) "same prompt and account" first (answer ());
  with_managed_prompt Prompt_names.keeper_vision_request_header "changed instructions" (fun () ->
    Alcotest.(check bool) "new guidance requires a new reading" true (answer () <> first));
  with_env "MASC_TEST_VISION_WALK_KEY" "fixture-second" (fun () ->
    reinit_vision_runtime_from_stack ();
    Alcotest.(check bool) "same runtime id with a new account" true (answer () <> first));
  let path = match !runtime_config_stack with
    | path :: _ -> path | [] -> Alcotest.fail "missing fixture config" in
  write_file path (pinned ^ {|
[providers.p1.credentials]
type = "file"
path = "/nowhere/no-such-key"
|});
  (match Runtime.init_default_degraded_report ~config_path:path with
   | Ok () -> () | Error detail -> Alcotest.fail detail);
  (match ask () with
   | Vt.Vo_no_runtime _ -> ()
   | _ -> Alcotest.fail "a pinned reader without its key supplied an answer");
  Alcotest.(check (list string)) "no old account result and no unchosen provider"
    ["vision-a"; "vision-a"; "vision-a"] (List.rev !calls)

let test_fallback_reference_projection_is_explicitly_unread () =
  let image source = Agent_core.Types.Image { source; media_type = "image/png" } in
  let original =
    [ image (Agent_core.Types.Url "https://example.invalid/screenshot.png")
    ; image (Agent_core.Types.File_id "file-screen-123") ]
  in
  let project = Vi.fallback_projector ~media_store:test_media_store ~keeper_name:"vision-reference-projection" () in
  let projected = project ~mode:Vi.Eager original in
  assert (projected.delegated_images = 2);
  (match projected.blocks with
   | [ Agent_core.Types.Text url; Agent_core.Types.Text file ] ->
     assert (String_util.contains_substring url "unread image URL:");
     assert (String_util.contains_substring url "https://example.invalid/screenshot.png");
     assert (String_util.contains_substring file "unread image file ID:");
     assert (String_util.contains_substring file "file-screen-123");
     assert (not (String_util.contains_substring url "artifact:"));
     assert (not (String_util.contains_substring file "artifact:"))
   | _ -> failwith "reference fallback must retain an honest unread reference");
  assert (Runtime_agent.For_testing.required_modalities_of_content_blocks original = [ "image" ])

let test_delegate_eviction_reads_the_bytes_not_the_declared_type () =
  with_temp_base (fun _ ->
    let evict bytes =
      (Vi.fallback_projector ~media_store:test_media_store
         ~keeper_name:"vision-ingest-declared-type" ()
         ~mode:Vi.Store_only
         [ Agent_core.Types.Image
             { media_type = "image/png"
             ; source = (stored_source ~media_type:"image/png" bytes)
             }
         ]).blocks
    in
    (match evict "\xff\xd8\xff\xe0inline-image" with
     | [ Agent_core.Types.Text placeholder ] ->
       assert (String_util.contains_substring placeholder "media_type:image/jpeg")
     | _ -> failwith "a JPEG must be kept whatever type the block declares");
    let metric_labels =
      [ "mode", "store_only"; "result", "error"; "reason", "invalid_media_type" ]
    in
    let before =
      metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels
    in
    match evict "not an image" with
    | [ Agent_core.Types.Text placeholder ] ->
      assert (not (String_util.contains_substring placeholder "artifact:"));
      assert_metric_increment
        "vision_ingest invalid_media_type"
        before
        (metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels)
    | _ -> failwith "bytes of no image format must surface as a text placeholder")

let test_delegate_eviction_rejects_oversize_before_store () =
  with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "8" (fun () ->
    with_temp_base (fun _ ->
      let keeper_name = "vision-ingest-oversize" in
      let bytes = "\x89PNG\r\n\x1a\ninline-image" in
      match
        (Vi.fallback_projector ~media_store:test_media_store ~keeper_name ()
           ~mode:Vi.Store_only
           [ Agent_core.Types.Image
               { media_type = "image/png"
               ; source = (stored_source ~media_type:"image/png" bytes)
               }
           ]).blocks
      with
      | [ Agent_core.Types.Text placeholder ] ->
        assert (String_util.contains_substring placeholder "image too large")
      | _ -> failwith "oversize image must surface as a text placeholder"))

let test_projected_blocks_have_no_image_modality () =
  with_temp_base (fun _ ->
    let bytes = "\x89PNG\r\n\x1a\nmodality-test" in
    let original =
      [ Agent_core.Types.Text "look at this"
      ; Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" bytes)
          }
      ]
    in
    let modalities = Runtime_agent.For_testing.required_modalities_of_content_blocks in
    let project blocks =
      (Vi.fallback_projector ~media_store:test_media_store
         ~keeper_name:"vision-ingest-modality" () ~mode:Vi.Store_only blocks).blocks
    in
    assert (List.mem "image" (modalities original));
    let projected = project original in
    assert (not (List.mem "image" (modalities projected)));
    assert (project projected = projected))

let suites =
  [ ( "images moved out of the transcript"
    , [ Alcotest.test_case "eager eviction reason preserves typed outcome" `Quick test_eager_eviction_reason_preserves_typed_outcome
      ; Alcotest.test_case "delegate eager eviction stores image and removes inline block" `Quick test_delegate_eager_eviction_stores_image_and_removes_inline_block
      ; Alcotest.test_case "delegate eviction reads the bytes not the declared type" `Quick test_delegate_eviction_reads_the_bytes_not_the_declared_type
      ; Alcotest.test_case "delegate eviction rejects oversize before store" `Quick test_delegate_eviction_rejects_oversize_before_store
      ; Alcotest.test_case "projected blocks have no image modality" `Quick test_projected_blocks_have_no_image_modality
      ; Alcotest.test_case "fallback projection preserves artifacts and caches each mode" `Quick test_fallback_projection_preserves_artifacts_and_caches_each_mode
      ; Alcotest.test_case "fallback reference projection is explicitly unread" `Quick test_fallback_reference_projection_is_explicitly_unread
      ; Alcotest.test_case "fallback semantic read is cached after completion" `Quick test_fallback_semantic_read_is_cached_after_completion
      ; Alcotest.test_case "failed read keeps its artifact and the next image is read" `Quick test_failed_read_keeps_its_artifact_and_the_next_image_is_read
      ; Alcotest.test_case "answer retries share only this walks successes" `Quick test_answer_retries_share_only_this_walks_successes
      ; Alcotest.test_case "partial walk retries unfinished images" `Quick test_partial_walk_retries_unfinished_images
      ; Alcotest.test_case "reuse respects reader choice and holds" `Quick test_reuse_respects_reader_choice_and_holds
      ; Alcotest.test_case "failed reader still precedes saved fallback" `Quick test_failed_reader_still_precedes_saved_fallback
      ; Alcotest.test_case "reuse rechecks pinned account and prompt" `Quick test_reuse_rechecks_pinned_account_and_prompt
      ; Alcotest.test_case "fallback read receives the walks excluded runtimes" `Quick test_fallback_read_receives_the_walks_excluded_runtimes
      ; Alcotest.test_case "cancelled fallback read can retry without cached failure" `Quick test_cancelled_fallback_read_can_retry_without_cached_failure
      ] )
  ]
