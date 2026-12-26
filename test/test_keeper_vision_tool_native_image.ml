open Test_keeper_vision_tool_fixture

module Vt = Masc.Keeper_vision_tool

module Va = Multimodal.Vision_analyze

let test_generated_sandbox_image_reaches_vision () =
  with_managed_prompt Prompt_names.keeper_vision_request_header "MANAGED_VISION_HEADER" @@ fun () ->
  with_managed_prompt Prompt_names.keeper_vision_output "MANAGED_VISION_OUTPUT" @@ fun () ->
  with_temp_runtime_toml image_capable_vision_runtime_toml (fun () ->
    with_temp_base (fun base ->
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ "base", "alpine:test" ];
      let meta = { (make_meta "generated-image") with
        sandbox_profile = Keeper_types_profile_sandbox.Docker;
        sandbox_image = Some "base" } in
      let config = Masc.Workspace.default_config base in
      let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
      let rec mkdir path =
        if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o755)
      in
      mkdir root;
      let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let source = Filename.concat root "generated.png" in
      write_file source bytes;
      let host_root = Unix.realpath root in
      let container_root = Masc.Keeper_sandbox.container_root meta.name in
      let docker = Filename.concat base "docker" in
      let script = Sandbox_read_fixture.confined_file ~image:"alpine:test"
        ~mounts:[container_root, host_root] in
      write_file docker script; Unix.chmod docker 0o755;
      with_env "PATH" (base ^ ":" ^ Sys.getenv "PATH") (fun () ->
      with_env "MASC_TEST_FAKE_DOCKER_PATH" docker (fun () ->
      with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        (* The server spawns sandbox processes through an initialised
           Process_eio; the image read's binary capture needs its pipe EOF. *)
        Process_eio.init
          ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
        Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
          incr calls;
          let expected = Vt.message_of_request
              ~prompt:"MANAGED_VISION_HEADER\nread generated image\n\nMANAGED_VISION_OUTPUT"
              { Va.query = "read generated image"; image_media_type = "image/png"; image_bytes = bytes } in
          assert (messages = [expected]);
          Ok (ok_response "generated image read") in
        let invoke args = Masc.Keeper_tool_in_process_runtime.handle_analyze_image_with_outcome
            ~complete ~config ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args () in
        let native args = Masc.Keeper_image_read.handle ~config ~meta ~args () in
        let native_result = native (`Assoc ["path", `String "generated.png"]) in
        assert (native_result.disposition = Tool_result.Completed ());
        (match native_result.content_blocks with
         | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {source = Base64 data; _}] ->
           assert (Base64.decode_exn data = bytes)
         | _ -> failwith "sandbox image pixels did not reach the native reader");
        assert (!calls = 0);
        assert ((native (`Assoc ["path", `String "/etc/passwd"])).disposition
          <> Tool_result.Completed ());
        let result = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
        if result.disposition <> Tool_result.Completed ()
        then failwith ("analyze_image did not complete: " ^ result.raw_output);
        let output = json_of_output result.raw_output in
        let handle = assoc_string "artifact" output in
        assert (assoc_string "text" output = "generated image read");
        assert (Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name:meta.name ()) (Result.get_ok (Agent_core_sha256.of_hex handle)) = Ok bytes);
        let again = invoke (`Assoc ["artifact", `String handle; "query", `String "read generated image"]) in
        assert (again.disposition = Tool_result.Completed ());
        assert (!calls = 2);
        let bad_query = invoke (`Assoc ["path", `String "generated.png"; "query", `Int 7]) in
        assert (assoc_string "error" (json_of_output bad_query.raw_output) = "invalid_args");
        let invalid = invoke (`Assoc ["artifact", `String handle; "path", `String source; "query", `String "read generated image"]) in
        assert (assoc_string "error" (json_of_output invalid.raw_output) = "invalid_args");
        let escaped = invoke (`Assoc ["path", `String "/etc/passwd"; "query", `String "read generated image"]) in
        assert (escaped.disposition <> Tool_result.Completed ());
        assert (!calls = 2);
        Unix.symlink "/etc/passwd" (Filename.concat root "outside.png");
        let symlink = invoke (`Assoc ["path", `String "outside.png"; "query", `String "read generated image"]) in
        assert (symlink.disposition <> Tool_result.Completed ());
        assert ((native (`Assoc ["path", `String "outside.png"])).disposition
          <> Tool_result.Completed ());
        write_file source "not an image";
        let non_image = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
        assert (assoc_string "error" (json_of_output non_image.raw_output) = "invalid_media_type");
        with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
          write_file source bytes;
          let oversized = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
          assert (assoc_string "error" (json_of_output oversized.raw_output) = "image_too_large"));
        assert (!calls = 2)
      ))))))))

let test_native_image_read_artifact_and_authority () =
  (* No Eio net, provider callback or runtime configuration is available here:
     successful reading consists only of loading and delivering original bytes. *)
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "native-image-owner" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let bytes = Base64.decode_exn encoded in
    let handle =
      Agent_core_sha256.to_hex
        (Result.get_ok (Vt.store_frame ~keeper_name:meta.name bytes)).Attachment_store.sha256
    in
    let invoke meta args = Masc.Keeper_image_read.handle ~config ~meta ~args () in
    let args = `Assoc ["artifact", `String handle] in
    let result = invoke meta args in
    assert (result.disposition = Tool_result.Completed ());
    (match result.content_blocks with
     | Some [Llm_provider.Types.Text _;
         Llm_provider.Types.Image {media_type="image/png"; source = Base64 data}] ->
       assert (data = encoded)
     | _ -> failwith "native read must deliver the original PNG pixels");
    let output = json_of_output result.raw_output in
    assert (Yojson.Safe.Util.member "visual_input" output = `Bool true);
    assert (Yojson.Safe.Util.member "width" output = `Int 1);
    assert (Yojson.Safe.Util.member "height" output = `Int 1);
    (* Successful reads promote ephemeral frames to Durable in Attachment_store. *)
    let att_store = Attachment_store.create ~base_path in
    let sha256 = Agent_core_sha256.digest_string bytes in
    (match Attachment_store.get_meta_by_sha256 att_store ~sha256 with
     | Ok (Some m) ->
       assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "durable")
     | _ -> failwith "native read must promote frame to Durable in Attachment_store");
    assert (Attachment_store.get_bytes_by_sha256 att_store ~sha256 = Ok (Some bytes));
    assert ((invoke meta args).content_blocks = result.content_blocks);
    let expect_error meta args code =
      let rejected = invoke meta args in
      assert (rejected.disposition <> Tool_result.Completed ());
      assert (rejected.content_blocks = None);
      let data = match rejected.data with
        | Some data -> data
        | None -> failwith "native read failure did not retain its typed data" in
      assert (assoc_string "error" data = code)
    in
    let private_frame_bytes = bytes ^ "private-ephemeral" in
    let private_handle =
      Agent_core_sha256.to_hex
        (Result.get_ok (Vt.store_frame ~keeper_name:meta.name private_frame_bytes))
          .Attachment_store.sha256
    in
    expect_error (make_meta "other-image-owner")
      (`Assoc ["artifact", `String private_handle]) "artifact_not_found";
    expect_error meta (`Assoc ["artifact", `String "bad-reference"]) "invalid_artifact";
    expect_error meta (`Assoc []) "invalid_args";
    expect_error meta (`Assoc ["artifact", `String handle; "path", `String "image.png"]) "invalid_args";
    expect_error meta (`Assoc ["artifact", `String handle; "artifact", `String handle]) "invalid_args";
    expect_error meta (`Assoc ["path", `Int 7]) "invalid_args";
    expect_error meta (`Assoc ["path", `String " "]) "invalid_args";
    with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
      expect_error meta args "image_too_large");
    let non_image = store_image meta "not an image" in
    expect_error meta (`Assoc ["artifact", `String non_image]) "invalid_media_type";
    (* WebP is supported by the MIME reader while dimensions are intentionally
       unavailable. Metadata must not prevent delivery of supported pixels. *)
    let webp = Base64.decode_exn "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA" in
    let webp_handle = store_image meta webp in
    let webp_result = invoke meta (`Assoc ["artifact", `String webp_handle]) in
    assert (webp_result.disposition = Tool_result.Completed ());
    (match webp_result.content_blocks with
     | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {media_type="image/webp";source=Base64 data}] ->
       assert (Base64.decode_exn data = webp)
     | _ -> failwith "supported WebP bytes must remain readable");
    let shard = String.sub handle 0 2 in
    let blob_path =
      List.fold_left Filename.concat base_path [ ".masc"; "attachments"; "blobs"; shard; handle ]
    in
    (try Unix.chmod blob_path 0o600 with _ -> ());
    write_file blob_path "tampered pixels";
    expect_error meta args "artifact_load_failed")

(* An image handle of an ended turn names the SHA-256 of an image the Keeper
   history holds in the Agent Core media store, which no attachment holds.
   A successful read also keeps the bytes as an attachment, so every failure
   is read first, while the media store alone holds them. *)
let test_native_image_read_history_media () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "history-image-owner" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let bytes = Base64.decode_exn encoded in
    let put raw =
      match (Tool_blob_media_store.of_base_path ~base_path).put ~media_type:"image/png" ~raw with
      | Ok stored -> stored.Agent_core.History.sha256
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let sha256 = put bytes in
    let handle = Agent_core_sha256.to_hex sha256 in
    let tampered = Agent_core_sha256.to_hex (put (bytes ^ "tampered later")) in
    let attachments = Attachment_store.create ~base_path in
    assert (Attachment_store.get_bytes_by_sha256 attachments ~sha256 = Ok None);
    let invoke artifact =
      Masc.Keeper_image_read.handle ~config ~meta ~args:(`Assoc ["artifact", `String artifact]) ()
    in
    let expect_error artifact code =
      let rejected = invoke artifact in
      assert (rejected.disposition <> Tool_result.Completed ());
      assert (rejected.content_blocks = None);
      match rejected.data with
      | Some data -> assert (assoc_string "error" data = code)
      | None -> failwith "history image read failure did not retain its typed data"
    in
    with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
      expect_error handle "image_too_large");
    expect_error (String.make 64 'a') "artifact_not_found";
    let sha1_like = String.make 40 'b' in
    (match invoke sha1_like with
     | { disposition; content_blocks = None; data = Some data; _ }
       when disposition <> Tool_result.Completed () ->
       assert (assoc_string "error" data = "invalid_artifact");
       assert (String_util.contains_substring (assoc_string "detail" data) "40-char hex")
     | _ -> failwith "40-char hex handle must fail with invalid_artifact and report length");
    let tampered_path =
      List.fold_left Filename.concat
        (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path))
        [ String.sub tampered 0 2; tampered ]
    in
    Unix.chmod tampered_path 0o600;
    write_file tampered_path "tampered pixels";
    expect_error tampered "artifact_load_failed";
    assert (Attachment_store.get_bytes_by_sha256 attachments ~sha256 = Ok None);
    let result = invoke handle in
    assert (result.disposition = Tool_result.Completed ());
    (match result.content_blocks with
     | Some [Llm_provider.Types.Text _;
         Llm_provider.Types.Image {media_type="image/png"; source = Base64 data}] ->
       assert (Base64.decode_exn data = bytes)
     | _ -> failwith "a history image must reach the model as its original bytes"))

let test_native_image_admission () =
  let invocation = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"native-image-test" ~turn:1
      ~schedule:{planned_index=0; batch_index=0; batch_size=1; execution_mode=Serial}
      ~completion:Continue_after_success in
  let event tool_name = Agent_core.Hooks.PreToolUse
      {invocation; tool_name; input=`Assoc ["artifact", `String "opaque"];
       usage=None} in
  let admitted = Masc.Keeper_image_read.admission_hook ~accepts_image_input:true in
  let rejected = Masc.Keeper_image_read.admission_hook ~accepts_image_input:false in
  assert (admitted (event "keeper_image_read") = Agent_core.Hooks.Continue);
  (match rejected (event "keeper_image_read") with
   | Agent_core.Hooks.Block detail -> assert (String.length detail > 0)
   | _ -> failwith "a text-only runtime must reject native pixels before execution");
  assert (rejected (event "keeper_analyze_image") = Agent_core.Hooks.Continue)

let test_native_image_admission_continues_turn () =
  let module Core = Agent_core in
  List.iter (fun accepts_image_input ->
    with_temp_base (fun base_path ->
      let config = Masc.Workspace.default_config base_path in
      let meta = make_meta "native-image-loop" in
      let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let handle = store_image meta (Base64.decode_exn encoded) in
      let reads = ref 0 and analyses = ref 0 and requests = ref 0 in
      let native = Core.Tool.create ~name:"keeper_image_read" ~description:"Read pixels" ~parameters:[]
          (fun _ ->
            incr reads;
            let result = Masc.Keeper_image_read.handle ~config ~meta
                ~args:(`Assoc ["artifact", `String handle]) () in
            assert (result.disposition = Tool_result.Completed ());
            Ok {Core.Types.content=result.raw_output; content_blocks=result.content_blocks; _meta=None}) in
      let analysis = Core.Tool.create ~name:"keeper_analyze_image" ~description:"Delegated reading" ~parameters:[]
          (fun _ -> incr analyses;
            Ok {Core.Types.content="delegated reading";content_blocks=None;_meta=None}) in
      let next () =
        incr requests;
        match !requests with
        | 1 -> { (text_response "") with stop_reason=Core.Types.StopToolUse;
            content=[Llm_provider.Types.ToolUse {id="read-image";name="keeper_image_read";input=`Assoc []}] }
        | 2 when not accepts_image_input ->
          { (text_response "") with stop_reason=Core.Types.StopToolUse;
            content=[Llm_provider.Types.ToolUse {id="analyse-image";name="keeper_analyze_image";input=`Assoc []}] }
        | _ -> text_response "inspection completed"
      in
      let transport : Llm_provider.Llm_transport.t =
        Llm_provider.Llm_transport.custom ({ complete_sync=(fun _ -> {response=Ok (next ());latency_ms=None})
        ; complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> Ok (next ())) }) in
      let provider_config = Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"test"
          ~api_key:"" ~base_url:"http://mock.local" ~request_path:"/v1/chat/completions"
          ~model_id:"mock-model" () in
      let hooks = {Core.Hooks.empty with pre_tool_use=Some
          (Masc.Keeper_image_read.admission_hook ~accepts_image_input)} in
      let options = {Core.Agent.default_options with hooks;
          provider_config=Some provider_config;transport=Some transport} in
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let agent = Core.Agent.create ~media_store:test_media_store ~net:(Eio.Stdenv.net env)
            ~config:(Core.Types.default_config ~model:"mock-model") ~options ~tools:[native;analysis] () in
        (
          (match Core.Agent.run ~sw agent "inspect the screenshot" with
           | Ok _ -> ()
           | Error error -> failwith (Core.Error.to_string error));
          assert (!reads = if accepts_image_input then 1 else 0);
          assert (!analyses = if accepts_image_input then 0 else 1);
          let checkpoint = Core.Agent.checkpoint ~session_id:"native-read" agent in
          let blocks = List.concat_map (fun (message : Core.Types.message) -> message.content)
              checkpoint.messages in
          let saw_pixels = List.exists (function
            | Core.Types.ToolResult {tool_use_id="read-image";content_blocks=Some nested;_} ->
              List.exists (function
                | Core.Types.Image {media_type="image/png";source=Core.Types.Stored stored} ->
                  stored = Agent_core.History.stored_of_raw (Base64.decode_exn encoded)
                | _ -> false) nested
            | _ -> false) blocks in
          assert (saw_pixels = accepts_image_input)))))) [true; false]

(* An evicted ephemeral capture must not read as "never stored": the prune
   deletes pin, metadata and bytes together but leaves the eviction marker,
   and an ephemeral attachment reserved for another Keeper is a retention
   boundary, not eviction. *)
let test_native_image_read_absent_cause () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "absent-cause-reader" in
    let store = Attachment_store.create ~base_path in
    let png =
      Base64.decode_exn
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    in
    let put_ephemeral ~keeper ~now bytes =
      match
        Attachment_store.put
          ~ephemeral_max_entries:1
          ~now
          ~origin:Attachment_store.Tool_capture
          ~created_by:keeper
          ~retention:(Attachment_store.Ephemeral { keeper })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> failwith (Attachment_store.put_error_to_string err)
    in
    let first = put_ephemeral ~keeper:meta.name ~now:100.0 png in
    let survivor = put_ephemeral ~keeper:meta.name ~now:200.0 (png ^ "-survivor") in
    (* The prune deleted the first capture's pin, metadata and bytes together. *)
    assert (Attachment_store.get_meta_by_sha256 store ~sha256:first.sha256 = Ok None);
    assert (Attachment_store.get_bytes_by_sha256 store ~sha256:first.sha256 = Ok None);
    assert (Attachment_store.evicted_marker_exists store ~sha256:first.sha256);
    assert (not (Attachment_store.evicted_marker_exists store ~sha256:survivor.sha256));
    (match Attachment_store.check_ephemeral_pin store ~keeper:meta.name ~sha256:survivor.sha256 with
     | Ok true -> ()
     | Ok false -> failwith "survivor pin present must not fold into absent"
     | Error detail -> failwith ("survivor pin check failed: " ^ detail));
    let invoke artifact =
      Masc.Keeper_image_read.handle ~config ~meta
        ~args:(`Assoc [ "artifact", `String artifact ]) ()
    in
    let detail_of artifact =
      let rejected = invoke artifact in
      assert (rejected.disposition <> Tool_result.Completed ());
      let data =
        match rejected.data with
        | Some data -> data
        | None -> failwith "absent read failure did not retain its typed data"
      in
      assert (assoc_string "error" data = "artifact_not_found");
      assoc_string "detail" data
    in
    let evicted_detail = detail_of (Agent_core_sha256.to_hex first.sha256) in
    assert (String_util.contains_substring evicted_detail "evicted by the store's LRU prune");
    assert (not (String_util.contains_substring evicted_detail "never stored"));
    let unknown_detail = detail_of (String.make 64 'a') in
    assert (String_util.contains_substring unknown_detail "never stored");
    assert (not (String_util.contains_substring unknown_detail "LRU prune"));
    let other = put_ephemeral ~keeper:"other-frame-owner" ~now:300.0 (png ^ "-other-owner") in
    let other_detail = detail_of (Agent_core_sha256.to_hex other.sha256) in
    assert (String_util.contains_substring other_detail "reserved for Keeper other-frame-owner");
    assert (String_util.contains_substring other_detail "retention boundary, not eviction");
    (* Shared bytes: another Keeper still pins them, so evicting this Keeper's
       pin leaves the metadata behind and the cause names the lost pin. *)
    let shared = put_ephemeral ~keeper:meta.name ~now:400.0 png in
    ignore (put_ephemeral ~keeper:"other-frame-owner" ~now:410.0 png);
    ignore (put_ephemeral ~keeper:meta.name ~now:500.0 (png ^ "-next"));
    assert (Attachment_store.get_meta_by_sha256 store ~sha256:shared.sha256 <> Ok None);
    assert (not (Attachment_store.evicted_marker_exists store ~sha256:shared.sha256));
    let shared_detail = detail_of (Agent_core_sha256.to_hex shared.sha256) in
    assert (String_util.contains_substring shared_detail "ephemeral pin for it is gone");
    assert (String_util.contains_substring shared_detail "not a read failure");
    assert (not (String_util.contains_substring shared_detail "eviction marker remains")))
;;

let suites =
  [ ( "images the Keeper reads itself"
    , [ Alcotest.test_case "native image admission continues turn" `Quick test_native_image_admission_continues_turn
      ; Alcotest.test_case "native image read artifact and authority" `Quick test_native_image_read_artifact_and_authority
      ; Alcotest.test_case "native image read history media" `Quick test_native_image_read_history_media
      ; Alcotest.test_case "native image read absent cause" `Quick test_native_image_read_absent_cause
      ; Alcotest.test_case "native image admission" `Quick test_native_image_admission
      ; Alcotest.test_case "generated sandbox image reaches vision" `Quick test_generated_sandbox_image_reaches_vision
      ] )
  ]
