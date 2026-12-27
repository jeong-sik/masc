open Test_keeper_turn_driver_failover_fixture

module Runtime_manifest = Masc.Keeper_runtime_manifest

module Keeper_turn_driver = Masc.Keeper_turn_driver

module Media = Masc.Keeper_turn_media

module Attempt_checkpoint = Masc.Keeper_attempt_checkpoint

module Keeper_carried_range = Masc.Keeper_carried_range
module Keeper_request_view = Masc.Keeper_request_view
module Keeper_turn_driver_try_provider = Masc.Keeper_turn_driver_try_provider

let test_text_only_lane_has_no_image_candidate () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match Runtime.resolve_assignment "resilient" with
    | `Missing ->
      Alcotest.fail "expected resilient assignment to resolve to a lane"
    | `Lane lane ->
      let first_candidate_id =
        match Runtime_lane.ordered_candidates lane with
        | first :: _ -> first
        | [] -> Alcotest.fail "expected non-empty lane candidates"
      in
      let first_candidate =
        match Runtime.get_runtime_by_id first_candidate_id with
        | Some runtime -> runtime
        | None ->
          Alcotest.failf
            "expected first candidate runtime %S to be configured"
            first_candidate_id
      in
      (* The whole lane, head included, so the assigned runtime is offered back to
         the decision as a candidate. It still must not be picked: a reroute to
         the runtime being rerouted away from is not an outcome the decision can
         produce. *)
      let remaining_runtimes =
        List.map
          (fun runtime_id ->
             match Runtime.get_runtime_by_id runtime_id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing lane candidate %s" runtime_id)
          (Runtime_lane.ordered_candidates lane)
      in
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      (* The decision is produced, not hand-built: [reroute_decision] is private,
         so a degrade floor value can only come from the decision function. No
         candidate in this lane takes images, so that is what it returns. *)
      let decision_for_image =
        Keeper_turn_driver.For_testing.lane_modality_reroute_decision
          ~checkpoint_messages:[]
          ~initial_messages:[]
          ~goal_blocks:[ image_block ]
          ~first_candidate
          ~candidates:remaining_runtimes
      in
      (match decision_for_image with
       | Runtime_agent.No_capable_runtime { required } ->
         Alcotest.(check (list string))
           "degrade floor names the required modality"
           [ "image" ]
           (List.map Runtime_agent.required_modality_to_string required)
       | Runtime_agent.No_reroute_needed ->
         Alcotest.fail "text-only lane should not admit an image turn"
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.failf "text-only lane rerouted to %s" target.Runtime_instance.id))

let test_run_named_media_degrade_emits_typed_manifest () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = "media-degrade-keeper"
      ; manifest_trace_id = "media-degrade-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let audio =
      Agent_core.Types.audio_block
        ~media_type:"audio/wav"
        ~source:((stored_source ~media_type:"audio/wav" "synthetic-audio"))
    in
    ignore
      (Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "media-degrade-keeper" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
         ~system_prompt:"You are the runtime failover test Keeper."
         ~runtime_id:"resilient"
         ~keeper_name:"media-degrade-keeper"
         ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
         ~agent_core_tools:[]
         ~goal:"inspect the audio"
         ~goal_blocks:[ audio ]
         ~runtime_manifest_context:context
         ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
         ~sw
         ~net:env#net
         ()
       : (Keeper_turn_driver.named_run_result, Agent_core.Error.t) result);
    let degraded =
      (* Manifest rows arrive newest-first here; [List.rev] puts them back in
         emission order so the walk takes the first row the run emitted, not
         the last. #33165 decides the degrade per lane candidate, so a turn
         that degrades on the head and falls through to the next candidate
         emits one degraded row per attempt, and the operator-facing account
         starts where the turn actually started. *)
      List.find_opt
        (fun (manifest : Runtime_manifest.t) ->
           manifest.event = Runtime_manifest.Runtime_routed
           && String.equal manifest.status "degraded")
        (List.rev !manifests)
    in
    match degraded with
    | None -> Alcotest.fail "run_named omitted the media degradation manifest"
    | Some manifest ->
      (* #33165 decides the degrade per lane candidate, so this turn degrades
         on both candidates: the head run first, then the fallback. Assert the
         full row set rather than the head alone, so this test cannot pass by
         accidentally reading whichever row happens to sit at the head of the
         collected list. *)
      let degraded_rows =
        List.rev
          (List.filter
             (fun (row : Runtime_manifest.t) ->
                row.event = Runtime_manifest.Runtime_routed
                && String.equal row.status "degraded")
             !manifests)
      in
      Alcotest.(check int)
        "degraded rows: one per lane candidate" 2
        (List.length degraded_rows);
      List.iter (fun (row : Runtime_manifest.t) ->
        let decision = Runtime_manifest.public_projection_of_decision row.decision in
        Alcotest.(check int) "unavailable audio is projected, not dropped" 0
          (Yojson.Safe.Util.(decision |> member "media_dropped_total" |> to_int));
        Alcotest.(check int) "one selected audio occurrence is projected" 1
          (Yojson.Safe.Util.(decision |> member "media_projected_total" |> to_int));
        Alcotest.(check string) "the projected occurrence keeps its modality"
          "audio=1" (string_member "media_projected_counts" decision)) degraded_rows;
      Alcotest.(check string)
        "first degraded row names the head runtime"
        "primary.test_model"
        (string_member "degraded_runtime_id"
           (Runtime_manifest.public_projection_of_decision
              (List.nth degraded_rows 0).decision));
      Alcotest.(check string)
        "second degraded row names the fallback runtime"
        "fallback.test_model"
        (string_member "degraded_runtime_id"
           (Runtime_manifest.public_projection_of_decision
              (List.nth degraded_rows 1).decision));
      let decision = Runtime_manifest.public_projection_of_decision manifest.decision in
      Alcotest.(check string)
        "typed routing action"
        "media_degraded_to_text"
        (string_member "routing_action" decision);
      Alcotest.(check string)
        "typed routing reason"
        "no_configured_runtime_accepts_required_media"
        (string_member "routing_reason" decision);
      Alcotest.(check string)
        "degraded runtime identity"
        "primary.test_model"
        (string_member "degraded_runtime_id" decision))

let routed_rows_with_status status manifests =
  List.filter
    (fun (manifest : Runtime_manifest.t) ->
       manifest.event = Runtime_manifest.Runtime_routed
       && String.equal manifest.status status)
    manifests

let image_count_in_blocks blocks =
  List.length
    (List.filter
       (function
         | Agent_core.Types.Image _ -> true
         | _ -> false)
       blocks)

let image_count_in_messages (messages : Agent_core.Types.message list) =
  List.fold_left
    (fun count (entry : Agent_core.Types.message) ->
       count + image_count_in_blocks entry.content)
    0
    messages

(* H5 (task-2187): audio and document carried by the turn must reach a
   text-only fallback as an attachment-bound reading, not only as an
   "omitted" count. Expected shape is documented in
   docs/KEEPER-MEDIA-FALLBACK-H5.md. These fixtures are red on main: the
   projection keeps only the degrade note. *)
let h5_fact_audio = "h5-audio-only-fact::the vault code is 4172"

let h5_fact_document = "h5-document-only-fact::the ledger year is 1987"

let h5_text_of_blocks blocks =
  blocks
  |> List.filter_map (function Agent_core.Types.Text t -> Some t | _ -> None)
  |> String.concat "\n"

(* One projector is one lane walk; a test that wants two walks builds two. *)
let h5_reader_identity =
  match Masc.Keeper_media_reading.reader_identity ~id:"h5-fixture-reader" ~revision:"1" with
  | Ok identity -> identity
  | Error Masc.Keeper_media_reading.Empty_id -> Alcotest.fail "fixture reader id must be nonempty"
  | Error Masc.Keeper_media_reading.Empty_revision -> Alcotest.fail "fixture reader revision must be nonempty"

let h5_resolve read ~kind ~media_type =
  Ok (Masc.Keeper_media_reading.reader ~identity:h5_reader_identity
    ~read:(fun ~bytes -> read ~kind ~media_type ~bytes))

let h5_stt_failure =
  Masc.Keeper_media_reading.Stt_failed
    (Masc.Voice_bridge.Endpoints_failed ["fixture-stt", "endpoint unavailable"])

let h5_projector ?base_path ~read () =
  Masc.Keeper_media_reading.project
    (Masc.Keeper_media_reading.projector ~media_store:test_media_store
       ?base_path
       ~keeper_name:"h5-media-fallback"
       ~resolve:(h5_resolve read)
       ())

let h5_preparer ?base_path ?source_reader ~read () =
  Masc.Keeper_media_reading.prepare ?source_reader
    (Masc.Keeper_media_reading.projector ~media_store:test_media_store
       ?base_path
       ~keeper_name:"h5-media-fallback"
       ~resolve:(h5_resolve read)
       ())

let h5_project_for_text_only ?project_media ~goal_blocks () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime =
      match Runtime.get_runtime_by_id "primary.text_model" with
      | Some runtime -> runtime
      | None -> Alcotest.fail "missing runtime primary.text_model"
    in
    let projected =
      Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ?project_media
        ~project_images:
          (Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
             ~keeper_name:"h5-media-fallback" ())
        ~keeper_name:"h5-media-fallback"
        ~emit_runtime_manifest:(emit_manifest_collector (ref []))
        ~goal_blocks:(Some goal_blocks)
        ~goal_metadata:[]
        ~initial_messages:[]
        ~agent_core_checkpoint:None
        ~runtime_id:"primary.text_model"
        runtime
    in
    match projected.Media.attempt_goal_blocks with
    | Some blocks -> h5_text_of_blocks blocks
    | None -> Alcotest.fail "the degraded goal must stay present")

let h5_audio_block () =
  Agent_core.Types.audio_block
    ~media_type:"audio/wav"
    ~source:((stored_source ~media_type:"audio/wav" h5_fact_audio))

let h5_document_block () =
  Agent_core.Types.document_block
    ~media_type:"application/pdf"
    ~source:((stored_source ~media_type:"application/pdf" h5_fact_document))

let h5_fresh_dir () =
  let dir = Filename.temp_file "h5-media-readings-" "" in
  Sys.remove dir;
  Sys.mkdir dir 0o755;
  dir

let h5_reader_counting calls ~answer ~kind:_ ~media_type:_ ~bytes:_ =
  incr calls;
  answer

let h5_reader_forbidden ~kind:_ ~media_type:_ ~bytes:_ =
  Alcotest.fail "a stored reading must be reused without calling the reader"

(* H5-S1: a fact only the audio holds. The text-only candidate's input names the
   attachment by the identity of its payload and carries the reading; a second
   projection that shares only the store (a restart) reuses it without reading
   again. *)
let test_h5_s1_audio_fact_reaches_text_only_fallback () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let reader = h5_reader_counting calls ~answer:(Ok ("transcript: " ^ h5_fact_audio)) in
  let goal = [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block () ] in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:reader ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool)
    "projection binds the audio by source sha256"
    true
    (contains ~needle:("sha256:" ^ Agent_core_sha256.(to_hex (digest_string h5_fact_audio))) text);
  Alcotest.(check bool) "projection carries the audio-only fact" true
    (contains ~needle:"the vault code is 4172" text);
  Alcotest.(check int) "the reader ran once" 1 !calls;
  let restarted =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:h5_reader_forbidden ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "a restart reuses the stored reading" true
    (contains ~needle:"the vault code is 4172" restarted)

(* H5-S2: the same for a document-only fact. *)
let test_h5_s2_document_fact_reaches_text_only_fallback () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let reader = h5_reader_counting calls ~answer:(Ok ("extracted: " ^ h5_fact_document)) in
  let goal = [ Agent_core.Types.Text "what is the ledger year?"; h5_document_block () ] in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:reader ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool)
    "projection binds the document by source sha256"
    true
    (contains ~needle:("sha256:" ^ Agent_core_sha256.(to_hex (digest_string h5_fact_document))) text);
  Alcotest.(check bool) "projection carries the document-only fact" true
    (contains ~needle:"the ledger year is 1987" text);
  let restarted =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:h5_reader_forbidden ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "a restart reuses the stored reading" true
    (contains ~needle:"the ledger year is 1987" restarted)

(* H5-S3 (negative, never a substitute for S1/S2): when the reader cannot read
   the attachment the projection says so, keeps the original identity, and
   carries nothing derived from the media; a later success replaces it. *)
let test_h5_s3_unreadable_attachment_is_marked_unavailable () =
  let dir = h5_fresh_dir () in
  let goal = [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block () ] in
  let failing = h5_reader_counting (ref 0) ~answer:(Error h5_stt_failure) in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:failing ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "projection says the attachment is unavailable" true
    (contains ~needle:"status=unavailable" text);
  Alcotest.(check bool) "projection says the original is kept" true
    (contains ~needle:"original is kept" text);
  Alcotest.(check bool) "projection keeps the original identity" true
    (contains ~needle:("sha256:" ^ Agent_core_sha256.(to_hex (digest_string h5_fact_audio))) text);
  Alcotest.(check bool) "projection invents no media-derived content" false
    (contains ~needle:"4172" text);
  let recovered =
    h5_project_for_text_only
      ~project_media:
        (h5_projector ~base_path:dir
           ~read:(h5_reader_counting (ref 0) ~answer:(Ok ("transcript: " ^ h5_fact_audio)))
           ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "an unavailable result is retried, not remembered" true
    (contains ~needle:"the vault code is 4172" recovered)

(* The walk shares attachment results, while each reader owns its own operation.
   A failed read cannot stop a different original from reaching its reader. *)
let h5_project_resolved ?base_path ~resolve blocks =
  Masc.Keeper_media_reading.project_blocks ~media_store:test_media_store
    ?base_path ~keeper_name:"h5-media-fallback"
    ~needs_projection:(fun _ -> true) ~resolve blocks

let h5_project_direct ?base_path ~read blocks =
  h5_project_resolved ?base_path ~resolve:(h5_resolve read) blocks

let h5_texts blocks =
  List.filter_map (function Agent_core.Types.Text t -> Some t | _ -> None) blocks

let test_h5_reader_failure_does_not_suppress_another_attachment () =
  let calls = ref [] in
  let read ~kind ~media_type:_ ~bytes:_ =
    calls := kind :: !calls;
    match kind with
    | Masc.Keeper_media_reading.Audio -> Error h5_stt_failure
    | Masc.Keeper_media_reading.Document -> Ok "document-only fact"
  in
  let blocks, _ = h5_project_direct ~read
    [ h5_audio_block (); h5_document_block (); h5_audio_block () ] in
  let texts = h5_texts blocks in
  Alcotest.(check int) "all attachment occurrences retain their representation" 3 (List.length texts);
  Alcotest.(check bool) "the failed audio is explicit" true
    (contains ~needle:"status=unavailable" (List.nth texts 0));
  Alcotest.(check bool) "a different attachment still reaches its reader" true
    (contains ~needle:"document-only fact" (List.nth texts 1));
  Alcotest.(check string) "the repeated failure reuses its original result"
    (List.nth texts 0) (List.nth texts 2);
  Alcotest.(check int) "each distinct attachment is attempted once" 2 (List.length !calls)

let test_h5_stored_reading_needs_no_reader () =
  let dir = h5_fresh_dir () in
  ignore
    (h5_project_direct ~base_path:dir
       ~read:(h5_reader_counting (ref 0) ~answer:(Ok ("transcript: " ^ h5_fact_audio)))
       [ h5_audio_block () ]);
  let blocks, _ =
    h5_project_direct ~base_path:dir ~read:h5_reader_forbidden [ h5_audio_block () ]
  in
  Alcotest.(check bool) "the stored reading answers without invoking a reader" true
    (contains ~needle:"the vault code is 4172" (String.concat "\n" (h5_texts blocks)))

let test_h5_later_projection_reads_new_attachment () =
  let calls = ref [] in
  let read ~kind:_ ~media_type:_ ~bytes =
    calls := bytes :: !calls; Ok ("reading: " ^ bytes) in
  let walk = Masc.Keeper_media_reading.projector ~media_store:test_media_store
    ~keeper_name:"h5-media-fallback" ~resolve:(h5_resolve read) () in
  let project blocks = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> true) blocks in
  ignore (project [ h5_audio_block () ]);
  let blocks, _ = project [ h5_audio_block (); h5_document_block () ] in
  Alcotest.(check int) "a later request reads the new original and reuses the first" 2 (List.length !calls);
  let texts = h5_texts blocks in
  Alcotest.(check bool) "the first attachment retains its reading" true
    (contains ~needle:h5_fact_audio (List.nth texts 0));
  Alcotest.(check bool) "the later request gets the new document fact" true
    (contains ~needle:h5_fact_document (List.nth texts 1))

(* Review finding (context-reviewer, #41983 75feda36): reuse is keyed by the
   media type as well, in memory and on disk. The same bytes presented as
   another type are another attachment. *)
let h5_doc_block ~media_type =
  Agent_core.Types.document_block
    ~media_type
    ~source:((stored_source ~media_type:media_type h5_fact_document))

let h5_pdf_resolver calls ~kind ~media_type =
  if media_type = "application/pdf" then
    h5_resolve (fun ~kind:_ ~media_type:_ ~bytes:_ ->
      incr calls; Ok ("pdf-reading: " ^ h5_fact_document)) ~kind ~media_type
  else Error Masc.Keeper_media_reading.No_matching_reader

let h5_same_bytes_two_types ?base_path ~first ~second () =
  let calls = ref 0 in
  let blocks, _ =
    h5_project_resolved ?base_path
      ~resolve:(h5_pdf_resolver calls)
      [ h5_doc_block ~media_type:first; h5_doc_block ~media_type:second ]
  in
  h5_texts blocks, !calls

let test_h5_same_bytes_other_type_is_not_a_memo_hit () =
  let texts, calls = h5_same_bytes_two_types ~first:"application/pdf" ~second:"text/plain" () in
  Alcotest.(check int) "only the matching PDF reader runs" 1 calls;
  Alcotest.(check bool) "the pdf was read" true
    (contains ~needle:"status=read" (List.nth texts 0));
  Alcotest.(check bool) "the other type is unavailable, not a copy of the pdf reading" true
    (contains ~needle:"status=unavailable" (List.nth texts 1)
     && not (contains ~needle:"pdf-reading" (List.nth texts 1))
     && not (contains ~needle:"application/pdf" (List.nth texts 1)))

let test_h5_same_bytes_other_type_reverse_order () =
  let texts, calls = h5_same_bytes_two_types ~first:"text/plain" ~second:"application/pdf" () in
  Alcotest.(check int) "the unavailable type does not suppress the PDF reader" 1 calls;
  Alcotest.(check bool) "the first stays unavailable" true
    (contains ~needle:"status=unavailable" (List.nth texts 0));
  Alcotest.(check bool) "the pdf is still read, not a copy of the failure" true
    (contains ~needle:"pdf-reading" (List.nth texts 1))

let test_h5_durable_reading_is_keyed_by_media_type () =
  let dir = h5_fresh_dir () in
  ignore (h5_same_bytes_two_types ~base_path:dir ~first:"application/pdf" ~second:"text/plain" ());
  let calls = ref 0 in
  let blocks, _ =
    h5_project_resolved ~base_path:dir
      ~resolve:(h5_pdf_resolver calls)
      [ h5_doc_block ~media_type:"text/plain"; h5_doc_block ~media_type:"application/pdf" ]
  in
  let texts = h5_texts blocks in
  Alcotest.(check int) "the PDF cache is reused and no reader accepts the other type" 0 !calls;
  Alcotest.(check bool) "the stored pdf reading is reused after a restart" true
    (contains ~needle:"pdf-reading" (List.nth texts 1));
  Alcotest.(check bool) "the other type was not served the pdf reading" false
    (contains ~needle:"pdf-reading" (List.nth texts 0))

(* H5 store location: readings live under the [.masc] directory of the base
   path, beside the other runtime state, and leave no folder in the workspace
   root. *)
let test_h5_store_lives_under_masc_dir () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let _ =
    h5_project_direct ~base_path:dir
      ~read:(h5_reader_counting calls ~answer:(Ok "stored-reading"))
      [ h5_doc_block ~media_type:"application/pdf" ]
  in
  Alcotest.(check int) "the reader ran once" 1 !calls;
  Alcotest.(check bool) "the store is under .masc" true
    (Sys.file_exists (Filename.concat (Filename.concat dir ".masc") "media-readings"));
  Alcotest.(check bool) "no media-readings folder in the workspace root" false
    (Sys.file_exists (Filename.concat dir "media-readings"))

(* One lane walk reads a failing attachment once across candidates and messages.
   The next turn is a new walk and retries the failure. *)
let test_h5_walk_reads_a_failing_attachment_once () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let failing = h5_reader_counting calls ~answer:(Error h5_stt_failure) in
  let goal =
    [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block (); h5_audio_block () ]
  in
  let walk = h5_projector ~base_path:dir ~read:failing () in
  let first = h5_project_for_text_only ~project_media:walk ~goal_blocks:goal () in
  let second = h5_project_for_text_only ~project_media:walk ~goal_blocks:goal () in
  Alcotest.(check int) "two candidates and two occurrences read once" 1 !calls;
  Alcotest.(check bool) "the first candidate is told the attachment is unavailable" true
    (contains ~needle:"status=unavailable" first);
  Alcotest.(check bool) "the second candidate gets the same answer" true
    (String.equal first second);
  let _ =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:failing ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check int) "the next turn retries the unavailable attachment" 2 !calls

let test_h5_native_projection_keeps_later_reading_available () =
  let calls = ref 0 in
  let walk = Masc.Keeper_media_reading.projector ~media_store:test_media_store
    ~keeper_name:"h5-media-fallback"
    ~resolve:(h5_resolve (h5_reader_counting calls ~answer:(Ok "fallback reading"))) () in
  let original = h5_audio_block () in
  let native, _ = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> false) [original] in
  Alcotest.(check bool) "native admission keeps the original" true (native = [original]);
  Alcotest.(check int) "native admission invokes no reader" 0 !calls;
  let projected, _ = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> true) [original] in
  Alcotest.(check int) "a later text-only candidate can read the original" 1 !calls;
  Alcotest.(check bool) "the later candidate receives the reading" true
    (contains ~needle:"fallback reading" (String.concat "\n" (h5_texts projected)))

let test_h5_stored_record_is_named_by_the_attachment_digest () =
  let dir = h5_fresh_dir () in
  let long_payload = String.init 300 (fun index -> Char.chr (Char.code 'a' + (index mod 26))) in
  let block =
    Agent_core.Types.audio_block
      ~media_type:"audio/wav"
      ~source:(stored_source ~media_type:"audio/wav" long_payload)
  in
  let _ =
    h5_project_direct ~base_path:dir
      ~read:(h5_reader_counting (ref 0) ~answer:(Ok "long-reading"))
      [ block ]
  in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Filename.concat dir ".masc") Masc.Keeper_media_reading.store_dirname)
      "h5-media-fallback"
  in
  (* The sweep keeps the record while a durable consumer holds a Stored
     reference with the digest its name carries. *)
  match Array.to_list (Sys.readdir keeper_dir) with
  | [ name ] ->
    Alcotest.(check bool) "the record is named by the attachment digest" true
      (Masc.Keeper_media_reading_maintenance.is_record_name name
       && String.starts_with
            ~prefix:("audio-" ^ Agent_core_sha256.(to_hex (digest_string long_payload)) ^ "-")
            name)
  | names -> Alcotest.failf "expected one record, got %d" (List.length names)

let synthetic_image () =
  Agent_core.Types.image_block
    ~media_type:"image/png"
    ~source:(Agent_core.Types.Url "https://example.invalid/screenshot.png")

(* Capability declarations describe documents independently from mixed input. *)
let h5_runtime_with_document_capabilities ~document ~multimodal =
  Printf.sprintf {|
[runtime]
default = "main"
[providers.media]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "media", model = "test_model" }]
[runtime.services.media.models.test_model]
max-context = 200000
tools-support = true
streaming = true
[runtime.services.media.models.test_model.capabilities]
supports-image-input = true
supports-audio-input = true
supports-document-input = %b
supports-multimodal-inputs = %b
|} document multimodal

let h5_nested_media blocks =
  Agent_core.Types.ToolResult
    { tool_use_id = "media-tool"
    ; content = "original tool answer"
    ; outcome = Agent_core.Types.Tool_succeeded
    ; json = Some (`Assoc [ "artifact", `String "media-artifact" ])
    ; content_blocks = Some blocks
    }

let h5_check_attempt_admitted runtime (view : Media.attempt_input) =
  let checkpoint_messages = match view.attempt_agent_core_checkpoint with
    | None -> [] | Some checkpoint -> checkpoint.Agent_core.Checkpoint.messages in
  let goal_blocks = Option.value view.attempt_goal_blocks ~default:[] in
  match Runtime_agent.For_testing.validate_content_blocks_for_run_against_capabilities_with_checkpoint
    ~provider_label:runtime.Runtime_instance.id
    (Runtime_agent.input_capabilities_of_runtime runtime)
    ~checkpoint_messages ~initial_messages:view.attempt_initial_messages ~goal_blocks with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)

let test_h5_document_declaration_controls_every_input_surface () =
  List.iter (fun document -> List.iter (fun multimodal ->
    with_runtime_config (h5_runtime_with_document_capabilities ~document ~multimodal)
      (fun () ->
        let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
        let original = h5_document_block () in
        let goal = [original] in
        let history = [message ~role:Agent_core.Types.Tool [h5_nested_media [original]]] in
        let checkpoint = { (checkpoint_with_session_id "document-capabilities") with messages = history } in
        let calls = ref 0 in
        let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
          ~project_media:(h5_projector
            ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) ())
          ~project_images:(fun ~mode:_ _ -> Alcotest.fail "document-only input invoked image projection")
          ~keeper_name:"document-capabilities" ~runtime_id:runtime.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
          ~agent_core_checkpoint:(Some checkpoint) runtime in
        h5_check_attempt_admitted runtime view;
        Alcotest.(check int) "only unsupported documents use the reader"
          (if document then 0 else 1) !calls;
        if document then (
          Alcotest.(check bool) "native document goal retained" true
            (view.attempt_goal_blocks = Some goal);
          Alcotest.(check bool) "native document history retained" true
            (view.attempt_initial_messages = history);
          Alcotest.(check bool) "native document checkpoint retained" true
            (view.attempt_agent_core_checkpoint = Some checkpoint))
        else (
          let required = Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
            ~checkpoint_messages:(Option.get view.attempt_agent_core_checkpoint).messages
            ~initial_messages:view.attempt_initial_messages
            ~goal_blocks:(Option.get view.attempt_goal_blocks) in
          Alcotest.(check (list string)) "all unsupported document surfaces became readings" []
            (List.map Runtime_agent.required_modality_to_string required))))
    [false; true]) [false; true]

let test_h5_mixed_bundle_projects_all_media_and_restores_canonical_input () =
  let document = h5_document_block () in
  let audio = h5_audio_block () in
  let image = synthetic_image () in
  let goal = [document] in
  let original_tool = h5_nested_media [image; audio; h5_nested_media [document]] in
  let history = [message ~role:Agent_core.Types.Tool [original_tool]] in
  let checkpoint = { (checkpoint_with_session_id "mixed-capabilities") with messages = history } in
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:false)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let caps = Runtime_agent.input_capabilities_of_runtime runtime in
      Alcotest.(check bool) "fixture accepts each media kind but refuses their bundle" true
        (caps.supports_image_input && caps.supports_audio_input && caps.supports_document_input
         && not caps.supports_multimodal_inputs);
      let calls = ref 0 in
      let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_media:(h5_projector ~read:(fun ~kind:_ ~media_type:_ ~bytes ->
          incr calls; Ok bytes) ())
        ~project_images:(Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
          ~keeper_name:"mixed-capabilities" ())
        ~keeper_name:"mixed-capabilities" ~runtime_id:runtime.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) runtime in
      h5_check_attempt_admitted runtime view;
      let projected_checkpoint = Option.get view.attempt_agent_core_checkpoint in
      Alcotest.(check (list string)) "mixed refusal is converted to admitted text"
        [] (Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
          ~checkpoint_messages:projected_checkpoint.messages
          ~initial_messages:view.attempt_initial_messages
          ~goal_blocks:(Option.get view.attempt_goal_blocks)
          |> List.map Runtime_agent.required_modality_to_string);
      Alcotest.(check int) "nested media share the same memo as goal and checkpoint" 2 !calls;
      (match (List.hd view.attempt_initial_messages).content, original_tool with
       | [Agent_core.Types.ToolResult projected], Agent_core.Types.ToolResult original ->
         Alcotest.(check bool) "tool identity and non-media result fields retained" true
           (projected.tool_use_id = original.tool_use_id
            && projected.content = original.content && projected.outcome = original.outcome
            && projected.json = original.json);
         (match projected.content_blocks with
          | Some [Agent_core.Types.Text image_ref; Agent_core.Types.Text audio_reading;
              Agent_core.Types.ToolResult { content_blocks = Some [Agent_core.Types.Text document_reading]; _ }] ->
            Alcotest.(check bool) "image reference keeps its source" true
              (contains ~needle:"https://example.invalid/screenshot.png" image_ref);
            Alcotest.(check bool) "nested audio keeps its fact and source digest" true
              (contains ~needle:h5_fact_audio audio_reading
               && contains ~needle:Agent_core_sha256.(to_hex (digest_string h5_fact_audio)) audio_reading);
            Alcotest.(check bool) "nested document keeps its fact and source digest" true
              (contains ~needle:h5_fact_document document_reading
               && contains ~needle:Agent_core_sha256.(to_hex (digest_string h5_fact_document)) document_reading)
          | _ -> Alcotest.fail "projection lost nested readings or their tool-result structure")
       | _ -> Alcotest.fail "projection lost the tool result");
      let projected_input = message ~role:Agent_core.Types.User (Option.get view.attempt_goal_blocks) in
      let canonical_input = message ~role:Agent_core.Types.User goal in
      let suffix = [message [Agent_core.Types.Text "read the attachments"]] in
      let dispatched_checkpoint =
        { projected_checkpoint with messages = projected_checkpoint.messages @ [projected_input] @ suffix } in
      let restored = Attempt_checkpoint.project
        ~projection:view.attempt_replay_prefix_projection
        (Ok { (completed_run_result ()) with checkpoint = Some dispatched_checkpoint }) in
      (match restored.Attempt_checkpoint.turn_result with
       | Ok { Runtime_agent.checkpoint = Some canonical; _ } ->
         Alcotest.(check bool) "checkpoint stores original nested media and current document" true
           (canonical.messages = history @ [canonical_input] @ suffix)
       | Ok _ -> Alcotest.fail "restored checkpoint missing"
       | Error error -> Alcotest.fail (Agent_core.Error.to_string error)));
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_media:(fun ~needs_projection:_ _ -> Alcotest.fail "capable fallback projected original media")
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "capable fallback projected original images")
        ~keeper_name:"mixed-capabilities" ~runtime_id:runtime.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) runtime in
      h5_check_attempt_admitted runtime view;
      Alcotest.(check bool) "next capable candidate receives original goal" true
        (view.attempt_goal_blocks = Some goal);
      Alcotest.(check bool) "next capable candidate receives original nested history" true
        (view.attempt_initial_messages = history && view.attempt_agent_core_checkpoint = Some checkpoint))

(* Request-time H5 uses the same production callback and request builder as a
   later Core round. The reader is controlled; no PDF/STT executable or provider
   is called by these fixtures. The input remains canonical Stored history. *)
let h5_request_result ?(first_atom = 0) ?to_wire ~runtime ~project messages =
  let module Window = Runtime_model_input_tail_window in
  let config = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"media-test" ~base_url:"http://127.0.0.1:1"
      ~model_capabilities_override:(Runtime_agent.input_capabilities_of_runtime runtime) () in
  let digest = match Window.atom_opening_digest messages first_atom with
    | Some digest -> digest
    | None -> Alcotest.fail "request fixture must select an existing atom" in
  let to_wire = match to_wire with
    | Some convert -> convert
    | None -> Agent_core.History.to_wire_message test_media_store in
  Keeper_turn_driver_try_provider.For_testing.request_view
    ~provider_config:config
    ~measure_message_bytes:(fun message -> String.length
      (Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json message)))
    ~measure_wire_bytes:(Masc.Keeper_model_input_wire_bytes.measurer ~config)
    ~front:(Some { Masc.Keeper_carried_front.first_atom
      ; front = Model_input_front.At_atom digest; source = Masc.Keeper_carried_front.Ledger })
    ~accepted:None ~history_digest_at:(Window.atom_opening_digest messages)
    ~current_turn_results:Keeper_carried_range.Current_turn_verbatim ~base_path:""
    ~turn_boundary:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 })
    ~materialize:(fun ~pending:_ _ -> Alcotest.fail "verbatim request unexpectedly materialized demotion")
    ~prepare_request_media:project ~to_wire messages

let h5_request_ok = function
  | Ok view -> view
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)

let h5_request_projection ~runtime ~prepare_media =
  let base_path = h5_fresh_dir () in
  Media.prepare_request ~eager_images:[]
    ~on_prepared:(fun ~required:_ ~projected:_ -> ()) ~prepare_media
    ~project_images:(Masc.Keeper_vision_ingest.fallback_projector
      ~base_path ~media_store:test_media_store ~keeper_name:"request-media" ()) runtime

let rec h5_nested_texts blocks =
  List.concat_map (function
    | Agent_core.Types.Text text -> [text]
    | Agent_core.Types.ToolResult {content_blocks = Some blocks; _} -> h5_nested_texts blocks
    | _ -> []) blocks

let h5_request_text (messages : Agent_core.Types.message list) =
  List.concat_map (fun (message : Agent_core.Types.message) -> h5_nested_texts message.content) messages
  |> String.concat "\n"

let h5_request_transmitted (view : Keeper_request_view.request_view) =
  match view.transmitted with
  | Ok messages -> messages
  | Error error -> Alcotest.fail
      (Llm_provider.Reasoning_history_projection.error_to_string error)

let h5_required messages =
  Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
    ~checkpoint_messages:[] ~initial_messages:messages ~goal_blocks:[]
  |> List.map Runtime_agent.required_modality_to_string

let test_h5_request_selected_and_new_tool_media_preserve_canonical_history () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.on_release sw (fun () -> match previous_pool with
    | Some pool -> Domain_pool_ref.set pool
    | None -> Domain_pool_ref.clear_for_tests ());
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 env#domain_mgr);
  let owner_domain = Domain.self () in
  Alcotest.(check bool) "CPU preview really uses another domain" true
    (Keeper_turn_driver_try_provider.For_testing.offload_model_input_cpu Domain.self <> owner_domain);
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let reads = ref [] in
    let prepare_media = h5_preparer ~read:(fun ~kind:_ ~media_type:_ ~bytes ->
      Alcotest.(check bool) "reader remains on the owning Eio domain" true
        (Domain.self () = owner_domain);
      Eio.Fiber.yield ();
      reads := bytes :: !reads;
      Ok ("read: " ^ bytes)) () in
    let dropped = message ~role:Agent_core.Types.User
      [Agent_core.Types.document_block ~media_type:"application/pdf"
        ~source:(stored_source ~media_type:"application/pdf" "discarded-document")] in
    let selected = { (message ~role:Agent_core.Types.User [h5_document_block ()]) with
      name = Some "request-owner"; metadata = ["source", `String "selected"] } in
    let use = message [Agent_core.Types.ToolUse
      {id = "media-tool"; name = "read_media"; input = `Assoc []}] in
    let appended = { (message ~role:Agent_core.Types.Tool
      [h5_nested_media [h5_audio_block (); h5_nested_media [h5_document_block ()]]]) with
      tool_call_id = Some "media-tool"; metadata = ["source", `String "new-tool-result"] } in
    let before_tool = [dropped; message [Agent_core.Types.Text "earlier answer"]; selected; use] in
    let canonical = before_tool @ [appended] in
    let saved = { (checkpoint_with_session_id "request-media") with messages = canonical } in
    let checkpoint_json = Agent_core.Checkpoint.to_json saved in
    let project = h5_request_projection ~runtime ~prepare_media in
    ignore (h5_request_result ~first_atom:2 ~runtime ~project before_tool |> h5_request_ok);
    Alcotest.(check (list string)) "only selected document is read before the tool result"
      [h5_fact_document] !reads;
    let view = h5_request_result ~first_atom:2 ~runtime ~project canonical |> h5_request_ok in
    Alcotest.(check (list string)) "new audio is read once; old and dropped documents are not reread"
      [h5_fact_audio; h5_fact_document] !reads;
    Alcotest.(check bool) "canonical selected messages keep Stored blocks" true
      (List.mem selected view.carried && List.mem appended view.carried);
    let shape messages = List.map (fun (m : Agent_core.Types.message) -> {m with content = []}) messages in
    Alcotest.(check bool) "projection keeps every message occurrence and its envelope" true
      (shape view.carried = shape view.projected_carried);
    (match (List.hd (List.rev view.projected_carried)).content with
     | [Agent_core.Types.ToolResult outer] ->
       Alcotest.(check string) "outer ID" "media-tool" outer.tool_use_id;
       Alcotest.(check string) "original tool text" "original tool answer" outer.content;
       Alcotest.(check bool) "tool outcome and JSON preserved" true
         (outer.outcome = Agent_core.Types.Tool_succeeded
          && outer.json = Some (`Assoc ["artifact", `String "media-artifact"]));
       (match outer.content_blocks with
        | Some [Agent_core.Types.Text audio;
            Agent_core.Types.ToolResult { content_blocks = Some [Agent_core.Types.Text document]; _ }] ->
          Alcotest.(check bool) "nested audio reading reaches request" true (contains ~needle:h5_fact_audio audio);
          Alcotest.(check bool) "nested PDF reading reaches request" true (contains ~needle:h5_fact_document document)
        | _ -> Alcotest.fail "nested request media did not become readings")
     | _ -> Alcotest.fail "request projection removed tool-result structure");
    Alcotest.(check (list string)) "selected dispatch contains no unsupported media" []
      (h5_required view.projected_carried);
    let transmitted = h5_request_transmitted view in
    Alcotest.(check bool) "dialect sees both readings" true
      (contains ~needle:h5_fact_audio (h5_request_text transmitted)
       && contains ~needle:h5_fact_document (h5_request_text transmitted));
    let resolved = Agent_core.History.to_wire_messages test_media_store view.projected_carried
      |> Result.map_error (fun error -> Agent_core.Error.Media error) in
    Alcotest.(check bool) "wire uses the same projected message value" true
      (resolved = Ok view.carried_wire);
    Alcotest.(check bool) "request did not rewrite canonical checkpoint bytes" true
      (checkpoint_json = Agent_core.Checkpoint.to_json saved);
    let rec media_at reversed_path blocks =
      List.mapi (fun index (block : Agent_core.Types.content_block) ->
        let reversed_path = index :: reversed_path in
        match block with
        | Agent_core.Types.Image _ | Document _ | Audio _ ->
          [List.rev reversed_path, block]
        | ToolResult {content_blocks = Some nested; _} -> media_at reversed_path nested
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolReference _ | ToolResult {content_blocks = None; _} -> []) blocks
      |> List.concat in
    let media_by_message messages =
      List.map (fun (message : Agent_core.Types.message) -> media_at [] message.content) messages in
    match Agent_core.Checkpoint.of_json checkpoint_json with
    | Ok restored ->
      (* History does not persist the parsed ToolResult.json field. Compare
         the durable document, then independently keep every envelope and
         typed media source at its original message and nested block path. *)
      Alcotest.(check bool) "checkpoint codec keeps the exact durable document" true
        (Agent_core.Checkpoint.to_json restored = checkpoint_json);
      Alcotest.(check bool) "checkpoint codec keeps every message envelope" true
        (shape restored.messages = shape canonical);
      Alcotest.(check bool) "checkpoint codec retains original selected and appended media" true
        (media_by_message restored.messages = media_by_message canonical)
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error))

let test_h5_request_recomputes_mixed_bundle_and_reuses_reading () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:false)
    (fun () ->
      let frozen = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let calls = ref 0 in
      let prepare_media = h5_preparer ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) () in
      let project = h5_request_projection ~runtime:frozen ~prepare_media in
      let to_wire = Keeper_turn_driver_try_provider.For_testing.memoize_wire_message test_media_store in
      let document = message ~role:Agent_core.Types.User [h5_document_block ()] in
      let original = [document] in
      let native = h5_request_result ~runtime:frozen ~project ~to_wire original |> h5_request_ok in
      Alcotest.(check int) "native document starts no reader" 0 !calls;
      Alcotest.(check bool) "native document retained in request" true (native.projected_carried = original);
      let mixed = original @ [message ~role:Agent_core.Types.Tool [h5_nested_media [synthetic_image ()]]] in
      let first = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
      let retry = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
      Alcotest.(check int) "same walk reads document once across repeated requests" 1 !calls;
      Alcotest.(check (list string)) "new image forces complete mixed bundle into text" []
        (h5_required first.projected_carried);
      Alcotest.(check bool) "old native wire cache cannot bypass the reading" true
        (match (List.hd first.carried_wire).content with
         | [Llm_provider.Types.Text reading] -> contains ~needle:h5_fact_document reading
         | _ -> false);
      Alcotest.(check bool) "retry keeps identical projected wire" true
        (retry.carried_wire = first.carried_wire);
      let native_again = h5_request_result ~runtime:frozen ~project ~to_wire original |> h5_request_ok in
      Alcotest.(check bool) "request without image can use native document again" true
        (native_again.projected_carried = original && native_again.carried_wire = native.carried_wire);
      with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
        (fun () ->
          let capable = Option.get (Runtime.get_runtime_by_id "media.test_model") in
          let old = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
          Alcotest.(check (list string)) "runtime reload cannot change an admitted request callback" []
            (h5_required old.projected_carried);
          let next_project = h5_request_projection ~runtime:capable
            ~prepare_media:(fun ~needs_projection:_ _ -> Alcotest.fail "capable runtime read canonical media") in
          let next = h5_request_result ~runtime:capable ~project:next_project ~to_wire mixed |> h5_request_ok in
          Alcotest.(check bool) "next capable candidate receives original media" true
            (next.projected_carried = mixed && next.carried = mixed)))

let test_h5_request_preserves_typed_projection_and_store_failures () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let source = [message ~role:Agent_core.Types.User [h5_document_block ()]] in
    let refusal = Agent_core.Error.Config
      (Agent_core.Error.InvalidConfig {field = "request-media"; detail = "refused by owner"}) in
    let resolutions = ref 0 in
    let to_wire message = incr resolutions; Agent_core.History.to_wire_message test_media_store message in
    (match h5_request_result ~runtime ~project:(fun _ -> Error refusal) ~to_wire source with
     | Error actual -> Alcotest.(check bool) "callback failure is not relabelled as missing media" true (actual == refusal)
     | Ok _ -> Alcotest.fail "request admitted after typed projection refusal");
    Alcotest.(check int) "refusal resolves no wire media" 0 !resolutions;
    let missing = Agent_core.History.stored_of_raw "request-missing-bytes" in
    let source = [message ~role:Agent_core.Types.User
      [Agent_core.Types.Document {media_type = "application/pdf"; source = Agent_core.Types.Stored missing}]] in
    match h5_request_result ~runtime ~project:(fun _ -> Ok (fun messages -> Ok messages)) source with
    | Error (Agent_core.Error.Media (Agent_core.History.Missing_bytes actual)) ->
      Alcotest.(check bool) "store error retains missing attachment identity" true (actual = missing)
    | Error error -> Alcotest.failf "unexpected request error: %s" (Agent_core.Error.to_string error)
    | Ok _ -> Alcotest.fail "request admitted unavailable native bytes")

let test_h5_request_missing_bytes_remain_explicit_without_a_reader_call () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let missing = Agent_core.History.stored_of_raw "request-unavailable-pdf" in
    let canonical = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [Agent_core.Types.Document {media_type = "application/pdf"; source = Agent_core.Types.Stored missing}]]] in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ()) in
    let view = h5_request_result ~runtime ~project canonical |> h5_request_ok in
    let text = h5_request_text (h5_request_transmitted view) in
    Alcotest.(check bool) "missing attachment has explicit unavailable status and digest" true
      (contains ~needle:"status=unavailable" text
       && contains ~needle:(Agent_core_sha256.to_hex missing.sha256) text);
    Alcotest.(check bool) "canonical missing reference remains available for later recovery" true
      (view.carried = canonical))

let test_h5_request_keeps_reasoning_provenance_refusal () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let module Replay = Llm_provider.Reasoning_replay_contract in
    let provenance = match Agent_core.Types.Reasoning_source.create
      ~provider_kind:Llm_provider.Provider_config.OpenAI_compat
      ~provider_instance:(Agent_core.Types.Reasoning_source.provider_instance
        ~base_url:"http://127.0.0.1:1" ~request_path:"/v1/chat/completions")
      ~canonical_model_id:"media-test"
      ~replay_contract:{ Replay.replay_policy = Replay.No_replay
        ; streaming = Replay.No_streaming_reasoning
        ; output_wire = Replay.No_output_control; content_carrier = Canonical_blocks } with
      | Ok source -> source
      | Error detail -> Alcotest.fail detail in
    let malformed = { (message ~role:Agent_core.Types.User [h5_document_block ()]) with
      metadata = Agent_core.Types.Reasoning_source.metadata provenance } in
    let calls = ref 0 in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) ()) in
    let view = h5_request_result ~runtime ~project [malformed] |> h5_request_ok in
    Alcotest.(check int) "request media was read before dialect inspection" 1 !calls;
    Alcotest.(check bool) "declined request retains projected reading and original provenance" true
      (contains ~needle:h5_fact_document (h5_request_text view.projected_carried)
       && (List.hd view.projected_carried).metadata = malformed.metadata
       && view.carried = [malformed]);
    match view.transmitted with
    | Error (Llm_provider.Reasoning_history_projection.Reasoning_source_on_non_assistant
        {message_index = 0; _}) -> ()
    | Error error -> Alcotest.failf "wrong typed provenance refusal: %s"
        (Llm_provider.Reasoning_history_projection.error_to_string error)
    | Ok _ -> Alcotest.fail "media projection bypassed malformed reasoning provenance")

let test_h5_selected_owned_readings_are_prepared_at_each_request_boundary () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let module Reading = Masc.Keeper_media_reading in
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let calls = ref [] in
    let outcome = ref (Reading.Unavailable (Reading.External_failed Reading.Reader_not_started)) in
    let source_reader ~kind:_ ~media_type:_ (source : Agent_core.History.stored) =
      calls := Agent_core_sha256.to_hex source.sha256 :: !calls;
      Reading.Owned !outcome in
    let doc bytes = Agent_core.Types.document_block ~media_type:"application/pdf"
        ~source:(stored_source ~media_type:"application/pdf" bytes) in
    let dropped = message ~role:Agent_core.Types.User [doc "dropped-owned"] in
    let selected = message ~role:Agent_core.Types.User [doc "selected-owned"] in
    let initial = [dropped; message [Agent_core.Types.Text "older answer"]; selected] in
    let checkpoint = { (checkpoint_with_session_id "owned-selected") with messages = initial } in
    let goal = [doc "selected-owned"] in
    let admitted = Media.admit
      ~input_source:(Masc.Keeper_request_source.Keeper_history {trace_id="owned-selected"})
      ~project_media:(fun ~needs_projection:_ _ -> Alcotest.fail "fresh Core input read media before selection")
      ~media_store:test_media_store
      ~project_images:(fun ~mode:_ _ -> Alcotest.fail "fresh Core input projected images before selection")
      ~keeper_name:"owned-selected" ~emit_runtime_manifest:(emit_manifest_collector (ref []))
      ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:initial
      ~agent_core_checkpoint:(Some checkpoint) ~runtime_id:"primary.text_model" runtime in
    Alcotest.(check bool) "fresh Core admission preserves stored goal, history and checkpoint"
      true (admitted.attempt_goal_blocks = Some goal
        && admitted.attempt_initial_messages = initial
        && admitted.attempt_agent_core_checkpoint = Some checkpoint);
    Alcotest.(check int) "admission starts no declared reader" 0 (List.length !calls);
    let initial = admitted.attempt_initial_messages
      @ [message ~role:Agent_core.Types.User (Option.get admitted.attempt_goal_blocks)] in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~source_reader ~read:h5_reader_forbidden ()) in
    let first = h5_request_result ~first_atom:2 ~runtime ~project initial |> h5_request_ok in
    Alcotest.(check (list string)) "owned reader only sees the selected document"
      [Agent_core_sha256.(to_hex (digest_string "selected-owned"))] !calls;
    Alcotest.(check bool) "selected owner observation reaches the wire view" true
      (contains ~needle:"reader_not_started" (h5_request_text first.projected_carried));
    outcome := Reading.Unavailable (Reading.External_failed Reading.Declarations_unavailable);
    let appended = message ~role:Agent_core.Types.Tool
      [h5_nested_media [doc "new-owned-tool-document"; doc "new-owned-tool-document"]] in
    let next = h5_request_result ~first_atom:2 ~runtime ~project (initial @ [appended]) |> h5_request_ok in
    Alcotest.(check (list string)) "new request observes old owner once and prepares new nested identity once"
      Agent_core_sha256.
        [ to_hex (digest_string "new-owned-tool-document")
        ; to_hex (digest_string "selected-owned")
        ; to_hex (digest_string "selected-owned") ] !calls;
    Alcotest.(check bool) "new request receives the new owner observation" true
      (contains ~needle:"reader_declarations_unavailable" (h5_request_text next.projected_carried));
    Alcotest.(check bool) "earlier prepared request remains unchanged" true
      (contains ~needle:"reader_not_started" (h5_request_text first.projected_carried));
    Alcotest.(check bool) "canonical attachments stay in the selected history" true
      (List.mem selected next.carried && List.mem appended next.carried))

let test_h5_request_freezes_image_references_before_prefix_comparison () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let image_calls = ref 0 in
    let observations = ref 0 in
    let images = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [synthetic_image (); synthetic_image ()]]] in
    let prepare = Media.prepare_request ~eager_images:[]
      ~on_prepared:(fun ~required:_ ~projected:_ -> incr observations)
      ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ())
      ~project_images:(fun ~mode blocks ->
        Alcotest.(check bool) "image preparation is store-only" true
          (mode = Masc.Keeper_vision_ingest.Store_only);
        incr image_calls;
        { Masc.Keeper_vision_ingest.blocks =
            List.map (fun _ -> Agent_core.Types.Text "captured image reference") blocks
        ; delegated_images = List.length blocks }) runtime in
    let project = match prepare images with
      | Ok project -> project
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check int) "duplicate selected image is captured once during preparation" 1 !image_calls;
    let first = project images in
    Alcotest.(check bool) "repeated prefix view reuses exact image output" true
      (first = project images);
    Alcotest.(check int) "prefix comparison performs no additional image operation" 1 !image_calls;
    Alcotest.(check int) "preparation is observed once, not for each prefix comparison" 1 !observations;
    let changed = [message ~role:Agent_core.Types.Tool [h5_nested_media
      [Agent_core.Types.Image {media_type="image/png";
        source=Agent_core.Types.Url "https://example.invalid/not-prepared.png"}]]] in
    (match project changed with
     | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field; _})) ->
       Alcotest.(check string) "new image has a typed preparation failure" "media.prepared_projection" field
     | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
     | Ok _ -> Alcotest.fail "comparison admitted an image outside the selected preparation");
    Alcotest.(check int) "unprepared image starts no storage or reader operation" 1 !image_calls)

let test_h5_selected_projection_counts_are_observed_once () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let calls = ref 0 in
    let observations = ref [] in
    let audio = h5_audio_block () in
    let selected = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [audio; audio; h5_document_block ()]]] in
    let prepare = Media.prepare_request ~eager_images:[]
      ~on_prepared:(fun ~required ~projected ->
        observations := (required, projected) :: !observations)
      ~prepare_media:(h5_preparer
        ~read:(h5_reader_counting calls ~answer:(Error h5_stt_failure)) ())
      ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no selected image to project")
      runtime in
    let project = match prepare selected with
      | Ok project -> project
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check int) "two distinct sources are prepared once each" 2 !calls;
    (match !observations with
     | [required, projected] ->
       Alcotest.(check (list string)) "selection records required modalities"
         ["audio"; "document"]
         (List.sort String.compare
            (List.map Runtime_agent.required_modality_to_string required));
       Alcotest.(check (list (pair string int)))
         "failed readings still project each selected occurrence"
         ["audio", 2; "document", 1] (List.sort Stdlib.compare projected)
     | [] | _ :: _ :: _ -> Alcotest.fail "selection must be observed exactly once");
    let first = match project selected with
      | Ok projected -> projected
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check (list string)) "unavailable markers replace unsupported blocks"
      [] (h5_required first);
    Alcotest.(check bool) "prefix replay uses the captured projections" true
      (project selected = Ok first);
    ignore (project [] : (Agent_core.Types.message list, Agent_core.Error.t) result);
    Alcotest.(check int) "prefix comparisons do not read again" 2 !calls;
    Alcotest.(check int) "prefix comparisons do not emit more observations" 1
      (List.length !observations))

(* A provider document block carries PDF only, so a DOCX is read into text on
   a runtime that declares document input too: in the goal, the history, the
   checkpoint and inside a tool result. The PDF beside it stays a native
   block, and the DOCX does not steer routing. *)
let h5_docx_mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

let h5_docx_block raw =
  Agent_core.Types.document_block ~media_type:h5_docx_mime
    ~source:(stored_source ~media_type:h5_docx_mime raw)

let h5_unread_text_documents messages =
  List.filter_map (fun (message : Agent_core.Types.message) ->
    Runtime_agent.unread_text_document message.content) messages

let rec h5_native_documents blocks =
  List.concat_map (function
    | Agent_core.Types.Document { media_type; _ } -> [media_type]
    | Agent_core.Types.ToolResult { content_blocks = Some nested; _ } -> h5_native_documents nested
    | _ -> []) blocks

let h5_read_bytes ~kind:_ ~media_type:_ ~bytes = Ok bytes

let test_h5_non_pdf_documents_are_read_on_a_document_runtime () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let caps = Runtime_agent.input_capabilities_of_runtime runtime in
      Alcotest.(check bool) "fixture takes documents natively" true caps.supports_document_input;
      let goal = [h5_docx_block "goal docx words"; h5_document_block ()] in
      let history = [message ~role:Agent_core.Types.Tool
        [h5_nested_media [h5_docx_block "tool docx words"]]] in
      let checkpoint =
        { (checkpoint_with_session_id "docx-on-document-runtime") with messages = history } in
      Alcotest.(check (list string)) "a DOCX asks no input modality" [] (h5_required history);
      Alcotest.(check int) "a DOCX turn has no media walk" 0
        (List.length (Runtime_agent.media_walk ~candidates:[runtime] ~initial_messages:history []));
      (match Runtime_agent.For_testing.validate_content_blocks_for_run_against_capabilities_with_checkpoint
         ~provider_label:runtime.Runtime_instance.id caps
         ~checkpoint_messages:[] ~initial_messages:history ~goal_blocks:[] with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "the capability gate admitted an unread DOCX");
      let view = Media.admit
        ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review)
        ~project_media:(h5_projector ~read:h5_read_bytes ())
        ~media_store:test_media_store
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no image to project")
        ~keeper_name:"docx-on-document-runtime"
        ~emit_runtime_manifest:(emit_manifest_collector (ref []))
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) ~runtime_id:runtime.Runtime_instance.id runtime in
      let goal_blocks = Option.value view.attempt_goal_blocks ~default:[] in
      let checkpoint_messages = match view.attempt_agent_core_checkpoint with
        | Some checkpoint -> checkpoint.Agent_core.Checkpoint.messages
        | None -> Alcotest.fail "the checkpoint must stay present" in
      List.iter (fun (surface, messages) ->
          Alcotest.(check (list string)) (surface ^ ": no DOCX block remains") []
            (h5_unread_text_documents messages))
        [ "goal", [message ~role:Agent_core.Types.User goal_blocks]
        ; "history", view.attempt_initial_messages
        ; "checkpoint", checkpoint_messages ];
      Alcotest.(check (list string)) "the PDF stays a native block" ["application/pdf"]
        (h5_native_documents goal_blocks);
      Alcotest.(check bool) "the goal DOCX is read" true
        (contains ~needle:"goal docx words" (h5_text_of_blocks goal_blocks));
      Alcotest.(check bool) "the DOCX inside the tool result is read" true
        (contains ~needle:"tool docx words" (h5_request_text view.attempt_initial_messages));
      h5_check_attempt_admitted runtime view;
      Alcotest.(check int) "canonical history keeps its DOCX" 1
        (List.length (h5_unread_text_documents history)))

let test_h5_request_reads_non_pdf_documents_on_a_document_runtime () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let observations = ref [] in
      let selected =
        [ message ~role:Agent_core.Types.User [h5_document_block ()]
        ; message ~role:Agent_core.Types.Tool [h5_nested_media [h5_docx_block "request docx words"]] ] in
      let prepare = Media.prepare_request ~eager_images:[]
        ~on_prepared:(fun ~required ~projected ->
          observations := (required, projected) :: !observations)
        ~prepare_media:(h5_preparer ~read:h5_read_bytes ())
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no image to project") runtime in
      let project = match prepare selected with
        | Ok project -> project
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      let projected = match project selected with
        | Ok messages -> messages
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      Alcotest.(check (list string)) "no DOCX block reaches the request" []
        (h5_unread_text_documents projected);
      Alcotest.(check bool) "the DOCX is read into the request" true
        (contains ~needle:"request docx words" (h5_request_text projected));
      Alcotest.(check (list string)) "the PDF stays a native block" ["application/pdf"]
        (List.concat_map (fun (message : Agent_core.Types.message) ->
           h5_native_documents message.content) projected);
      match !observations with
      | [required, counts] ->
        Alcotest.(check (list string)) "the runtime takes the rest, so nothing else is required"
          [] (List.map Runtime_agent.required_modality_to_string required);
        Alcotest.(check (list (pair string int))) "one document is read" ["document", 1] counts
      | [] | _ :: _ :: _ -> Alcotest.fail "preparation must be observed once")

let test_h5_selected_goal_images_share_readings_by_source () =
  let base_path = h5_fresh_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
      let image bytes =
        let media_type = "image/png" in
        Agent_core.Types.Image {media_type; source=stored_source ~media_type bytes} in
      let first = "\x89PNG\r\n\x1a\nfirst photo" and second = "\x89PNG\r\n\x1a\nsecond photo" in
      let old = image "\x89PNG\r\n\x1a\nhistory only" in
      let history = message ~role:Agent_core.Types.User [image first; old] in
      let attachments = [image first; image second; image first] in
      let goal = message ~role:Agent_core.Types.User attachments in
      let first_reading = "Order 413" and second_reading = "Order 952" in
      let calls = ref [] in
      let prepare = Media.prepare_request ~eager_images:attachments
        ~on_prepared:(fun ~required:_ ~projected:_ -> ())
        ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ())
        ~project_images:(Masc.Keeper_vision_ingest.For_testing.fallback_projector
          ~base_path ~media_store:test_media_store ~keeper_name:"selected-goal-image"
          ~read:(fun ~exclude_runtime_ids:_ (source : Masc.Keeper_vision_tool.readable_image) ->
            calls := source.bytes :: !calls;
            Some (Ok (if String.equal source.bytes first then first_reading else second_reading))) ()) runtime in
      let project = match prepare [history; goal] with
        | Ok project -> project
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      let projected = match project [history; goal] with
        | Ok projected -> projected
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      Alcotest.(check (list string)) "reads only distinct current inputs" [first; second] (List.rev !calls);
      (match projected with
       | [{content=[Agent_core.Types.Text historical; Agent_core.Types.Text other]; _};
          {content=[Agent_core.Types.Text current; Agent_core.Types.Text next; repeated]; _}] ->
         Alcotest.(check string) "same image source shares the prepared reading" current historical;
         Alcotest.(check bool) "duplicate input keeps its own reading" true
           (repeated = Agent_core.Types.Text current);
         Alcotest.(check bool) "the reply model gets both readings in input order" true
           (contains ~needle:first_reading current && contains ~needle:second_reading next);
         Alcotest.(check bool) "different historical image stays unread" true
           (not (contains ~needle:first_reading other || contains ~needle:second_reading other))
       | _ -> Alcotest.fail "selected image projection changed message structure");
      Alcotest.(check bool) "repeated prefix check keeps the same image bytes" true
        (project [history; goal] = Ok projected);
      Alcotest.(check (list string)) "prefix reconstruction performs no vision call"
        [first; second] (List.rev !calls)))

(* Per-attempt image projection: one image turn projected for the text-only
   candidate retains image references in the goal and the history and records
   delegation against that runtime; projected for the vision candidate it is
   untouched and records nothing. The view is a property of the runtime being
   dispatched, not of the lane head. *)
let test_attempt_input_is_projected_per_runtime () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let image = synthetic_image () in
    let history =
      [ message
          ~role:Agent_core.Types.User
          [ Agent_core.Types.Text "earlier image turn"; image ]
      ]
    in
    let project_images =
      Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
        ~keeper_name:"per-attempt-projection" ()
    in
    let project runtime_id =
      let events = ref [] in
      let projected =
        Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
          ~project_images
          ~keeper_name:"per-attempt-projection"
          ~emit_runtime_manifest:(emit_manifest_collector events)
          ~goal_blocks:(Some [ Agent_core.Types.Text "describe"; image ]) ~goal_metadata:[]
          ~initial_messages:history
          ~agent_core_checkpoint:None
          ~runtime_id
          (runtime runtime_id)
      in
      projected, List.rev !events
    in
    let text_view, text_events = project "primary.text_model" in
    (match text_view.Media.attempt_goal_blocks with
     | None -> Alcotest.fail "the degraded goal must stay present"
     | Some blocks ->
       Alcotest.(check int)
         "text-only goal loses the image"
         0
         (image_count_in_blocks blocks);
       Alcotest.(check bool)
         "the unread URL remains in the provider input"
         true
         (List.exists
            (function
              | Agent_core.Types.Text text ->
                contains ~needle:"https://example.invalid/screenshot.png" text
              | _ -> false)
            blocks);
       Alcotest.(check int)
         "text-only goal retains the image reference alongside the text"
         2
         (List.length blocks));
    Alcotest.(check int)
      "text-only history loses the image"
      0
      (image_count_in_messages text_view.Media.attempt_initial_messages);
    (match text_events with
     | [ (Runtime_manifest.Runtime_routed, Some "delegated", Some decision) ] ->
       Alcotest.(check string)
         "the delegation names the text-only runtime"
         "primary.text_model"
         (string_member "runtime_id" decision)
     | events ->
       Alcotest.failf "expected one delegated row, got %d" (List.length events));
    let vision_view, vision_events = project "lanevision.vision_model" in
    (match vision_view.Media.attempt_goal_blocks with
     | None -> Alcotest.fail "the vision goal must stay present"
     | Some blocks ->
       Alcotest.(check int)
         "vision goal keeps the image"
         1
         (image_count_in_blocks blocks);
       Alcotest.(check int) "vision goal is untouched" 2 (List.length blocks));
    Alcotest.(check int)
      "vision history keeps the image"
      1
      (image_count_in_messages vision_view.Media.attempt_initial_messages);
    Alcotest.(check int)
      "the vision projection records nothing"
      0
      (List.length vision_events))

let json_testable = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

(* The per-candidate projection writes two media rows besides the degrade, and
   each keeps the field that tells it apart in the public view dashboards read.
   [delegated] is written by any image turn on a text-only candidate.
   [degrade_unavailable] is written only when the scan required media that
   neither the image projection nor the strip removed, so the projector here
   rewrites the image and reports no delegation: the disagreement that row is
   there to report. *)
let test_media_rows_keep_their_fields_in_the_public_view () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime_id = "primary.text_model" in
    let runtime =
      match Runtime.get_runtime_by_id runtime_id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" runtime_id
    in
    let goal = [ Agent_core.Types.Text "describe"; synthetic_image () ] in
    let public_row ?project_media ~status ~project_images goal_blocks =
      let events = ref [] in
      ignore
        (Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
           ?project_media ~project_images
           ~keeper_name:"media-row-public-view"
           ~emit_runtime_manifest:(emit_manifest_collector events)
           ~goal_blocks:(Some goal_blocks) ~goal_metadata:[]
           ~initial_messages:[]
           ~agent_core_checkpoint:None
           ~runtime_id
           runtime
         : Media.attempt_input);
      match
        List.find_opt
          (fun (event, row_status, _decision) ->
             event = Runtime_manifest.Runtime_routed && row_status = Some status)
          !events
      with
      | Some (_, _, Some decision) ->
        Runtime_manifest.public_projection_of_decision decision
      | Some (_, _, None) -> Alcotest.failf "the %s row carries no decision" status
      | None -> Alcotest.failf "no %s row was emitted" status
    in
    let delegated =
      public_row
        ~status:"delegated"
        ~project_images:
          (Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
             ~keeper_name:"media-row-public-view"
             ()) goal
    in
    Alcotest.(check (option json_testable))
      "the delegated row keeps its image count"
      (Some (`Int 1))
      (assoc_member "image_occurrences" delegated);
    let unavailable =
      public_row
        ~status:"degrade_unavailable"
        ~project_images:(fun ~mode:_ blocks ->
          { Masc.Keeper_vision_ingest.blocks =
              List.map
                (function
                  | Agent_core.Types.Image _ -> Agent_core.Types.Text "[image reading]"
                  | block -> block)
                blocks
          ; delegated_images = 0
          }) goal
    in
    Alcotest.(check (option json_testable))
      "the degrade_unavailable row keeps the modality it could not remove"
      (Some (`String "image"))
      (assoc_member "required_modalities" unavailable);
    let dropped =
      public_row ~status:"degraded"
        ~project_images:(fun ~mode:_ blocks -> { Masc.Keeper_vision_ingest.blocks; delegated_images = 0 })
        ~project_media:(fun ~needs_projection:_ blocks -> blocks, [])
        [ synthetic_image (); h5_audio_block (); h5_audio_block () ]
    in
    List.iter (fun (key, expected) ->
      Alcotest.(check (option json_testable)) key (Some expected) (assoc_member key dropped))
      [ "routing_action", `String "media_degraded_to_text"
      ; "routing_reason", `String "no_configured_runtime_accepts_required_media"
      ; "degraded_runtime_id", `String runtime_id
      ; "media_dropped_total", `Int 3
      ; "media_dropped_counts", `String "audio=2,image=1"
      ; "payload_role", `String "operator_evidence"
      ])

let test_image_fallback_checkpoint_keeps_canonical_prefix () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some value -> value
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let image = synthetic_image () in
    let nested =
      Agent_core.Types.ToolResult
        { tool_use_id = "screenshot"; content = "captured screenshot"
        ; outcome = Agent_core.Types.Tool_succeeded; json = None
        ; content_blocks = Some [ image ] }
    in
    let history = [ message [ nested ] ] in
    let checkpoint =
      { (checkpoint_with_session_id "image-fallback") with messages = history }
    in
    let project_images =
      Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store ~keeper_name:"image-checkpoint" ()
    in
    let project ?(goal_blocks = Some [ image ]) runtime_id =
      Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) ~runtime_id (runtime runtime_id)
    in
    let history_only = project ~goal_blocks:None "primary.text_model" in
    Alcotest.(check bool) "history projection preserves the separate plain goal"
      true (history_only.Media.attempt_goal_blocks = None);
    let text = project "primary.text_model" in
    let dispatch_checkpoint =
      match text.Media.attempt_agent_core_checkpoint with
      | Some value -> value
      | None -> Alcotest.fail "checkpoint disappeared"
    in
    Alcotest.(check (list string)) "nested images became text references" []
      (Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
         ~checkpoint_messages:dispatch_checkpoint.messages
         ~initial_messages:text.Media.attempt_initial_messages
         ~goal_blocks:(Option.value text.Media.attempt_goal_blocks ~default:[])
       |> List.map Runtime_agent.required_modality_to_string);
    let suffix = [ message [ Agent_core.Types.Text "answer" ] ] in
    let current_input = Agent_core.Types.user_msg_blocks
        (Option.get text.Media.attempt_goal_blocks) in
    (match Masc.Keeper_replay_prefix.restore_messages
             text.Media.attempt_replay_prefix_projection
             (dispatch_checkpoint.messages @ [ current_input ] @ suffix) with
     | Error error -> Alcotest.fail (Masc.Keeper_replay_prefix.restore_error_to_string error)
     | Ok restored ->
       Alcotest.(check bool) "persisted prefix keeps the original image"
         true (restored = history @ [ Agent_core.Types.user_msg_blocks [ image ] ] @ suffix));
    let vision = project "lanevision.vision_model" in
    Alcotest.(check bool) "a later vision candidate gets the original checkpoint"
      true (vision.Media.attempt_agent_core_checkpoint = Some checkpoint);
    Alcotest.(check bool) "a later vision candidate gets the original goal"
      true (vision.Media.attempt_goal_blocks = Some [ image ]))

let test_current_image_checkpoint_survives_text_fallback () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id = match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" "original current-goal pixels")) in
    let canonical_blocks = [ Agent_core.Types.Text "inspect this"; image ] in
    let history = [ message [ Agent_core.Types.Text "previous turn" ] ] in
    let checkpoint =
      { (checkpoint_with_session_id "current-image-checkpoint") with messages = history } in
    (* Only the semantic-reader boundary is substituted. The driver captures
       the exact current-input boundary and restores the emitted checkpoint. *)
    let project_images ~mode:_ blocks =
      { Masc.Keeper_vision_ingest.blocks =
          List.map (function
            | Agent_core.Types.Image _ -> Agent_core.Types.Text "[image reading: blue circle]"
            | block -> block) blocks
      ; delegated_images = image_count_in_blocks blocks } in
    (* AGENT_CORE stamps the input speaker on the dispatched
       User message. The restored canonical input must carry the same entry,
       or the replay prefix would no longer equal what was persisted. *)
    let goal_metadata =
      Masc.Keeper_input_speaker.metadata
        (Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner) in
    let text_view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"current-image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some canonical_blocks) ~goal_metadata ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint)
        ~runtime_id:"primary.text_model" (runtime "primary.text_model") in
    let projected_input = Agent_core.Types.make_message ~metadata:goal_metadata
        ~role:Agent_core.Types.User
        (Option.get text_view.Media.attempt_goal_blocks) in
    let canonical_input = Agent_core.Types.make_message ~metadata:goal_metadata
        ~role:Agent_core.Types.User canonical_blocks in
    let dispatch_prefix =
      (Option.get text_view.Media.attempt_agent_core_checkpoint).messages in
    let suffix =
      [ message [ Agent_core.Types.ToolUse
          { id = "status-call"; name = "status"; input = `Assoc [] } ]
      ; message ~role:Agent_core.Types.Tool
          [ Agent_core.Types.ToolResult
              { tool_use_id = "status-call"; content = "unchanged tool answer"
              ; outcome = Agent_core.Types.Tool_succeeded; json = None
              ; content_blocks = None } ]
      ; message ~role:Agent_core.Types.User [ Agent_core.Types.Text "injected context" ]
      ; message [ Agent_core.Types.Text "The circle is blue." ] ] in
    let provider_checkpoint =
      { checkpoint with messages = dispatch_prefix @ [ projected_input ] @ suffix } in
    let provider_result =
      { (completed_run_result ()) with checkpoint = Some provider_checkpoint } in
    let projection = text_view.Media.attempt_replay_prefix_projection in
    let restored =
      match Attempt_checkpoint.project
              ~projection (Ok provider_result)
            |> fun outcomes -> outcomes.Attempt_checkpoint.turn_result with
      | Ok { Runtime_agent.checkpoint = Some checkpoint; _ } -> checkpoint
      | Ok _ -> Alcotest.fail "successful text fallback lost its checkpoint"
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check bool) "successful text fallback retains current-goal pixels and exact suffix"
      true (restored.messages = history @ [ canonical_input ] @ suffix);
    let sidecar = `Assoc ["original_task",`String "image-fallback-task"] in
    let failed = Attempt_checkpoint.project
      ~checkpoint_after:{provider_checkpoint with working_context=Some sidecar}
      ~projection (Error (retryable_network_error "checkpoint persistence failed")) in
    let failed_checkpoint = failed.Attempt_checkpoint.checkpoint_after |> Option.get in
    Alcotest.(check bool) "failed producer keeps canonical pixels and exact suffix"
      true (failed_checkpoint.messages=restored.messages);
    Alcotest.(check bool) "failed producer keeps its working context"
      true (failed_checkpoint.working_context=Some sidecar);
    let persisted = ref [] in
    let sink = Attempt_checkpoint.canonical_sink
        ~projection
        (fun (snapshot : Agent_core.Agent.checkpoint_snapshot) ->
          persisted := snapshot.checkpoint :: !persisted; Ok ()) in
    let snapshot checkpoint =
      { Agent_core.Agent.stage = Agent_core.Agent.After_tool_results_appended
      ; turn = 1; timestamp = 1.; checkpoint } in
    (match sink (snapshot provider_checkpoint) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "mutation-boundary sink also stores canonical current input"
      true ((List.hd !persisted).messages = restored.messages);
    (match sink (snapshot restored) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "already-canonical checkpoints remain identical"
      true ((List.hd !persisted).messages = restored.messages);
    let bad_inputs =
      [ suffix
      ; message ~role:Agent_core.Types.User [ Agent_core.Types.Text "different input" ]
        :: projected_input :: suffix
      ; { projected_input with role = Agent_core.Types.Assistant } :: suffix
      ; { projected_input with metadata = [ "unexpected", `Bool true ] } :: suffix ] in
    List.iter (fun bad_suffix ->
      match sink (snapshot { provider_checkpoint with messages = dispatch_prefix @ bad_suffix }) with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "mismatched current input reached checkpoint persistence") bad_inputs;
    Alcotest.(check int) "invalid boundaries never call the persistence sink" 2 (List.length !persisted);
    let reloaded =
      match Agent_core.Checkpoint.of_json (Agent_core.Checkpoint.to_json restored) with
      | Ok checkpoint -> checkpoint
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    let native_view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"current-image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some [ Agent_core.Types.Text "inspect the earlier picture again" ]) ~goal_metadata:[]
        ~initial_messages:reloaded.messages ~agent_core_checkpoint:(Some reloaded)
        ~runtime_id:"lanevision.vision_model" (runtime "lanevision.vision_model") in
    Alcotest.(check bool) "fresh native turn recovers the persisted canonical image blocks"
      true (native_view.Media.attempt_initial_messages = history @ [ canonical_input ] @ suffix);
    Alcotest.(check bool) "native checkpoint replay retains original current-input bytes"
      true (native_view.Media.attempt_agent_core_checkpoint = Some reloaded))

(* Drives a two-candidate deferred lane through [run_named] on an image turn
   and records, per dispatched candidate, whether the history the provider
   request was built from still carried the image. Both endpoints refuse the
   connection, so each attempt fails at the wire and the walk moves on; under
   test is the view each candidate was handed before that. The projection
   runs when Agent Core prepares the selected request. Final capability
   validation must admit that projected payload, not reject its canonical
   media before preparation. *)
let run_deferred_lane_with_image ~next_runtime_id ~later_runtime_ids =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = "deferred-per-candidate"
      ; manifest_trace_id = "deferred-per-candidate-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let image = synthetic_image () in
    let history =
      [ message
          ~role:Agent_core.Types.User
          [ Agent_core.Types.Text "earlier image turn"; image ]
      ]
    in
    let current_attempt = ref None in
    let observed = ref [] in
    let rec carries_reference blocks =
      List.exists
        (function
          | Agent_core.Types.Text text ->
            contains ~needle:"[unread image URL:" text
            && contains ~needle:"https://example.invalid/screenshot.png" text
          | Agent_core.Types.ToolResult { content_blocks = Some nested; _ } ->
            carries_reference nested
          | _ -> false)
        blocks
    in
    let deferred_runtime_lane =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient"
        ~failed_runtime_id:"previous.test_model"
        ~next_runtime_id
        ~later_runtime_ids
        ~failure:(retryable_network_error "previous cycle failed")
    in
    let result =
      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "deferred-per-candidate" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~system_prompt:"You are the runtime failover test Keeper."
        ~runtime_id:"resilient"
        ~keeper_name:"deferred-per-candidate"
        ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
        ~agent_core_tools:[]
        ~goal:"describe the image"
        ~goal_blocks:[ Agent_core.Types.Text "describe the image"; image ]
        ~initial_messages:history
        ~model_input_projection:(fun messages ->
          observed :=
            ( !current_attempt
            , image_count_in_messages messages > 0
            , List.exists (fun (message : Agent_core.Types.message) ->
                carries_reference message.content) messages ) :: !observed;
          Ok messages)
        ~on_runtime_attempt:(fun attempt ->
          current_attempt := Some attempt.Keeper_turn_driver.runtime_id)
        ~runtime_manifest_context:context
        ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
        ~deferred_runtime_lane
        ~sw
        ~net:env#net
        ()
    in
    result, List.rev !observed, !manifests)

let check_deferred_lane_views ~order (result, observed, manifests) =
  let saw_image runtime_id =
    match
      List.filter_map
        (fun (attempt, has_image, _) ->
           match attempt with
           | Some id when String.equal id runtime_id -> Some has_image
           | Some _ | None -> None)
        observed
    with
    | [] -> Alcotest.failf "no provider request was built for %s" runtime_id
    | first :: rest ->
      if List.for_all (Bool.equal first) rest
      then first
      else Alcotest.failf "%s was handed inconsistent views" runtime_id
  in
  let first_seen =
    List.fold_left
      (fun seen (attempt, _, _) ->
         match attempt with
         | Some id when not (List.mem id seen) -> seen @ [ id ]
         | Some _ | None -> seen)
      []
      observed
  in
  Alcotest.(check (list string))
    "requests were built for the candidates in lane order"
    order
    first_seen;
  Alcotest.(check bool)
    "the vision candidate keeps the image"
    true
    (saw_image "lanevision.vision_model");
  Alcotest.(check bool)
    "the text-only candidate receives references instead of image blocks"
    false
    (saw_image "primary.text_model");
  Alcotest.(check bool)
    "real driver includes the surviving image reference in the text request"
    true
    (List.exists
       (fun (runtime_id, _, has_reference) ->
         runtime_id = Some "primary.text_model" && has_reference)
       observed);
  let prepared = routed_rows_with_status "prepared" manifests in
  let text_requests = List.filter (fun (runtime_id, _, _) ->
      runtime_id = Some "primary.text_model") observed in
  Alcotest.(check int) "each selected text request has one preparation observation"
    (List.length text_requests) (List.length prepared);
  List.iter (fun (manifest : Runtime_manifest.t) ->
     let decision =
       Runtime_manifest.public_projection_of_decision manifest.decision
     in
     Alcotest.(check string)
       "preparation names the text-only candidate"
       "primary.text_model"
       (string_member "runtime_id" decision)) prepared;
  match result with
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field = "multimodal_input"; detail })) ->
    Alcotest.failf
      "a candidate hit the multimodal gate instead of its own degrade: %s"
      detail
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "connection-refused endpoints cannot complete a turn"

(* Order [vision; text-only]: the vision head admits the image, so nothing is
   stripped for it; when it fails over, the text-only tail must receive its own
   degraded view rather than the head's images (which hit the multimodal gate
   #33034 moved the deferred head off). *)
let test_deferred_lane_vision_then_text_projects_per_candidate () =
  run_deferred_lane_with_image
    ~next_runtime_id:"lanevision.vision_model"
    ~later_runtime_ids:[ "primary.text_model" ]
  |> check_deferred_lane_views
       ~order:[ "lanevision.vision_model"; "primary.text_model" ]

(* Order [text-only; vision]: the text-only head is degraded; when it fails
   over, the vision tail must receive the original image, not the head's
   stripped view. *)
let test_deferred_lane_text_then_vision_projects_per_candidate () =
  run_deferred_lane_with_image
    ~next_runtime_id:"primary.text_model"
    ~later_runtime_ids:[ "lanevision.vision_model" ]
  |> check_deferred_lane_views
       ~order:[ "primary.text_model"; "lanevision.vision_model" ]

let checkpoint_lane_keeper = "checkpoint-runtime-compat-keeper"

let run_checkpoint_lane_turn ~history_messages ~on_manifests =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = checkpoint_lane_keeper
      ; manifest_trace_id = "checkpoint-runtime-compat-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let checkpoint =
      { (checkpoint_with_session_id "agent_core-session") with
        messages = history_messages
      }
    in
    match
      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = checkpoint_lane_keeper }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~system_prompt:"You are the runtime failover test Keeper."
        ~runtime_id:"checkpoint_lane"
        ~keeper_name:checkpoint_lane_keeper
        ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
        ~agent_core_tools:[]
        ~goal:"continue the AGENT_CORE turn"
        ~initial_messages:history_messages
        ~agent_core_checkpoint:checkpoint
        ~runtime_manifest_context:context
        ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
        ~sw
        ~net:env#net
        ()
    with
    | Ok _ -> Alcotest.fail "the AGENT_CORE fixture endpoint unexpectedly completed"
    | Error
        (Agent_core.Error.Config
           (Agent_core.Error.InvalidConfig { field = "agent_core_checkpoint"; _ })) ->
      Alcotest.fail "the official-client runtime must start without AGENT_CORE resume"
    | Error
        (Agent_core.Error.Config
           (Agent_core.Error.InvalidConfig { field = "initial_messages"; _ })) ->
      Alcotest.fail
        "canonical official-client history must stay representable"
    | Error _ -> on_manifests !manifests)

let test_agent_core_checkpoint_preserves_official_client_history () =
  let history_messages =
    [ message
        ~role:Agent_core.Types.User
        [ Agent_core.Types.Text "prior user turn" ]
    ; message
        [ Agent_core.Types.Thinking
            { content = "prior provider reasoning"; signature = None }
        ; Agent_core.Types.ToolUse
            { id = "prior-tool-call"
            ; name = "prior_tool"
            ; input = `Assoc []
            }
        ]
    ; Agent_core.Types.tool_result_msg
        ~tool_use_id:"prior-tool-call"
        ~content:"prior tool result"
        ()
    ]
  in
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  run_checkpoint_lane_turn ~history_messages ~on_manifests:(fun manifests ->
    let checkpoint_notice =
      Log.Ring.recent ~since_seq ~module_filter:"Keeper" ()
      |> List.find_opt (fun (entry : Log.Ring.entry) ->
             String.starts_with
               ~prefix:(checkpoint_lane_keeper ^ ": official-client runtime codex.codex resolves start-or-resume")
               entry.message)
    in
    (match checkpoint_notice with
     | None -> Alcotest.fail "the official-client checkpoint decision was not logged"
     | Some entry ->
       Alcotest.(check (option string))
         "official-client checkpoint decision has a structured Keeper identity"
         (Some checkpoint_lane_keeper)
         entry.keeper_name);
    (match routed_rows_with_status "fresh_session" manifests with
     | [] -> ()
     | _ :: _ ->
       Alcotest.fail "the retired fresh_session manifest row must not reappear");
    (match routed_rows_with_status "checkpoint_not_replayed" manifests with
     | [ manifest ] ->
       let decision =
         Runtime_manifest.public_projection_of_decision manifest.decision
       in
       Alcotest.(check string)
         "checkpoint routing action"
         "official_client_checkpoint_not_replayed"
         (string_member "routing_action" decision);
       Alcotest.(check string)
         "checkpoint routing reason"
         "official_client_session_store_owns_resume"
         (string_member "routing_reason" decision)
     | [] ->
       Alcotest.fail "checkpoint_not_replayed manifest row was not observable"
     | _ :: _ :: _ ->
       Alcotest.fail "expected exactly one checkpoint_not_replayed row");
    ())

let test_text_official_client_history_stays_admissible () =
  let history_messages =
    [ message
        ~role:Agent_core.Types.User
        [ Agent_core.Types.Text "prior user turn" ]
    ; message [ Agent_core.Types.Text "prior assistant reply" ]
    ]
  in
  run_checkpoint_lane_turn ~history_messages ~on_manifests:(fun manifests ->
    (match routed_rows_with_status "fresh_session" manifests with
     | [] -> ()
     | _ :: _ ->
       Alcotest.fail "the retired fresh_session manifest row must not reappear");
    (match routed_rows_with_status "checkpoint_not_replayed" manifests with
     | [ _ ] -> ()
     | [] ->
       Alcotest.fail "checkpoint_not_replayed manifest row was not observable"
     | _ :: _ :: _ ->
       Alcotest.fail "expected exactly one checkpoint_not_replayed row");
    ())

let suites =
  [ ( "documents and media fallback"
    , [ Alcotest.test_case
            "text-only lane has no image candidate"
            `Quick
            test_text_only_lane_has_no_image_candidate
      ; Alcotest.test_case
            "run_named media degrade emits typed manifest"
            `Quick
            test_run_named_media_degrade_emits_typed_manifest
      ; Alcotest.test_case
            "attempt input is projected per runtime"
            `Quick
            test_attempt_input_is_projected_per_runtime
      ; Alcotest.test_case
            "H5-S1 audio fact reaches text-only fallback"
            `Quick
            test_h5_s1_audio_fact_reaches_text_only_fallback
      ; Alcotest.test_case
            "H5 document declarations control all input surfaces" `Quick
            test_h5_document_declaration_controls_every_input_surface
      ; Alcotest.test_case
            "H5 mixed bundles become text and restore canonical media" `Quick
            test_h5_mixed_bundle_projects_all_media_and_restores_canonical_input
      ; Alcotest.test_case
            "H5 request reads selected and new tool media without changing canonical history" `Quick
            test_h5_request_selected_and_new_tool_media_preserve_canonical_history
      ; Alcotest.test_case
            "H5 request recomputes mixed bundles across repeated requests and runtime reload" `Quick
            test_h5_request_recomputes_mixed_bundle_and_reuses_reading
      ; Alcotest.test_case
            "H5 request preserves typed projection and media-store failures" `Quick
            test_h5_request_preserves_typed_projection_and_store_failures
      ; Alcotest.test_case
            "H5 request marks missing bytes unavailable without invoking the reader" `Quick
            test_h5_request_missing_bytes_remain_explicit_without_a_reader_call
      ; Alcotest.test_case
            "H5 request keeps typed reasoning provenance refusal" `Quick
            test_h5_request_keeps_reasoning_provenance_refusal
      ; Alcotest.test_case
            "H5 selected owned readings are prepared at each request boundary" `Quick
            test_h5_selected_owned_readings_are_prepared_at_each_request_boundary
      ; Alcotest.test_case
            "H5 request freezes image references before prefix comparison" `Quick
            test_h5_request_freezes_image_references_before_prefix_comparison
      ; Alcotest.test_case
            "H5 selected projection counts are observed once" `Quick
            test_h5_selected_projection_counts_are_observed_once
      ; Alcotest.test_case
            "H5 projects every selected goal image and shares readings by source" `Quick
            test_h5_selected_goal_images_share_readings_by_source
      ; Alcotest.test_case
            "H5 non-PDF documents are read on a document runtime" `Quick
            test_h5_non_pdf_documents_are_read_on_a_document_runtime
      ; Alcotest.test_case
            "H5 request reads non-PDF documents on a document runtime" `Quick
            test_h5_request_reads_non_pdf_documents_on_a_document_runtime
      ; Alcotest.test_case
            "H5-S2 document fact reaches text-only fallback"
            `Quick
            test_h5_s2_document_fact_reaches_text_only_fallback
      ; Alcotest.test_case
            "H5-S3 unreadable attachment is marked unavailable"
            `Quick
            test_h5_s3_unreadable_attachment_is_marked_unavailable
      ; Alcotest.test_case
            "H5 reader failure does not suppress another attachment"
            `Quick
            test_h5_reader_failure_does_not_suppress_another_attachment
      ; Alcotest.test_case
            "H5 stored reading needs no reader"
            `Quick
            test_h5_stored_reading_needs_no_reader
      ; Alcotest.test_case
            "H5 later projection reads a new attachment"
            `Quick
            test_h5_later_projection_reads_new_attachment
      ; Alcotest.test_case
            "H5 same bytes under another media type is not a memo hit"
            `Quick
            test_h5_same_bytes_other_type_is_not_a_memo_hit
      ; Alcotest.test_case
            "H5 same bytes under another media type, reverse order"
            `Quick
            test_h5_same_bytes_other_type_reverse_order
      ; Alcotest.test_case
            "H5 durable reading is keyed by media type"
            `Quick
            test_h5_durable_reading_is_keyed_by_media_type
      ; Alcotest.test_case
            "H5 store lives under the .masc directory"
            `Quick
            test_h5_store_lives_under_masc_dir
      ; Alcotest.test_case
            "H5 one walk reads a failing attachment once"
            `Quick
            test_h5_walk_reads_a_failing_attachment_once
      ; Alcotest.test_case
            "H5 native projection keeps later reading available"
            `Quick
            test_h5_native_projection_keeps_later_reading_available
      ; Alcotest.test_case
            "H5 stored record is named by the attachment digest"
            `Quick
            test_h5_stored_record_is_named_by_the_attachment_digest
      ; Alcotest.test_case
            "media rows keep their fields in the public view"
            `Quick
            test_media_rows_keep_their_fields_in_the_public_view
      ; Alcotest.test_case
            "image fallback restores canonical checkpoint and later vision input"
            `Quick
            test_image_fallback_checkpoint_keeps_canonical_prefix
      ; Alcotest.test_case
            "text fallback preserves the current input at both checkpoint boundaries"
            `Quick
            test_current_image_checkpoint_survives_text_fallback
      ; Alcotest.test_case
            "deferred lane vision then text projects per candidate"
            `Quick
            test_deferred_lane_vision_then_text_projects_per_candidate
      ; Alcotest.test_case
            "deferred lane text then vision projects per candidate"
            `Quick
            test_deferred_lane_text_then_vision_projects_per_candidate
      ; Alcotest.test_case
            "AGENT_CORE checkpoint preserves official-client history"
            `Quick
            test_agent_core_checkpoint_preserves_official_client_history
      ; Alcotest.test_case
            "text official-client history stays admissible"
            `Quick
            test_text_official_client_history_stays_admissible
      ] )
  ]
