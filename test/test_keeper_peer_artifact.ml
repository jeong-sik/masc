(** The export half of [keeper_artifact_transfer].

    A Keeper names the path, so the Keeper chooses the size, and the bytes land
    in the blob store for good. This suite pins the ceiling that stands between
    those two facts. *)

module Workspace = Masc.Workspace
module Keeper_peer_artifact = Masc.Keeper_peer_artifact
module Keeper_sandbox = Masc.Keeper_sandbox
module Keeper_tool_execution = Masc.Keeper_tool_execution

let temp_dir () =
  let path = Filename.temp_file "keeper_peer_artifact_" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let rec ensure_dir path =
  if not (Sys.file_exists path)
  then (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    try Unix.mkdir path 0o755 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let write_file path contents =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) @@ fun () ->
  output_string channel contents
;;

let with_env key value f =
  let prior = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match prior with
      | Some value -> Unix.putenv key value
      | None -> Unix.putenv key "")
    f
;;

(* The export runs a command in the Keeper's sandbox. With no turn factory that
   is the Docker fallback, so a fake [docker] on PATH is what stands in for the
   container -- the same stand-in the sandbox read backend's own suite uses. It
   answers [run] with the file the test wrote, regardless of the argv, so what
   the handler sees is the test's choice. *)
let with_fake_docker_printing ~file f =
  let dir = temp_dir () in
  let docker = Filename.concat dir "docker" in
  write_file docker (Sandbox_read_fixture.guest_payload (Printf.sprintf
       "#!/bin/sh\n\
        case \"$1\" in\n\
        \  info) printf '[]\\n'; exit 0;;\n\
        \  image) printf '[]\\n'; exit 0;;\n\
        \  run) cat %s; exit 0;;\n\
        \  *) exit 2;;\n\
        esac\n"
       (Filename.quote file)));
  Unix.chmod docker 0o755;
  let path =
    match Sys.getenv_opt "PATH" with
    | Some prior when String.trim prior <> "" -> dir ^ ":" ^ prior
    | Some _ | None -> dir
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) @@ fun () ->
  with_env "MASC_TEST_FAKE_DOCKER_PATH" docker @@ fun () -> with_env "PATH" path f
;;

let export_request path = `Assoc [ "action", `String "export"; "path", `String path ]

let never_writes _ = Alcotest.fail "export must not write into the peer's tree"

let run_transfer ~base ~content ~args =
  let config = Workspace.default_config base in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ "base", "alpine:test" ];
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "peer-exporter" ]) with
    | Ok meta ->
      { meta with
        Masc.Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Docker
      ; sandbox_image = Some "base"
      }
    | Error detail -> Alcotest.fail detail
  in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir (Filename.concat host_root "scratch");
  let file = Filename.concat host_root "scratch/artifact.bin" in
  write_file file content;
  with_fake_docker_printing ~file @@ fun () ->
  Keeper_peer_artifact.handle
    ~config
    ~meta
    ~turn_sandbox_factory:None
    ~write:never_writes
    ~args
;;

let run_export ~base ~emitting =
  run_transfer ~base ~content:(String.make emitting 'x')
    ~args:(export_request "scratch/artifact.bin")
;;

(* One byte past the ceiling is what the read asks for, and it is the only way
   to tell a file that fits from one that was cut. Cutting instead of refusing
   would be worse than it looks: the reference is the sha256 of the cut bytes,
   which the store serves as readily as the whole file's, so the peer would
   receive a truncated artifact as a whole one. *)
let test_an_oversize_export_is_refused_rather_than_shortened () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  with_env "MASC_KEEPER_PEER_ARTIFACT_MAX_BYTES" "64" @@ fun () ->
  let execution = run_export ~base ~emitting:65 in
  (match execution.Keeper_tool_execution.disposition with
   | Tool_result.Failed Tool_result.Policy_rejection -> ()
   | Tool_result.Failed _ ->
     Alcotest.failf "an oversize export is a policy refusal, not a runtime failure: %s"
       execution.Keeper_tool_execution.raw_output
   | Tool_result.Completed _ | Tool_result.Deferred _ ->
     Alcotest.fail "an oversize export was accepted");
  let said = execution.Keeper_tool_execution.raw_output in
  Alcotest.(check bool)
    "the refusal names the ceiling it enforced"
    true
    (String_util.contains_substring said "64");
  Alcotest.(check bool)
    "and says the file was too big rather than that it was cut"
    true
    (String_util.contains_substring said "larger than")
;;

(* The export result names the blob by sha256 alone, which the blob GC does
   not count as a reference, so the call's own ledger row has to keep it
   alive: the row records the result's retained artifacts. *)
let test_an_export_retains_the_blob_it_names () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let execution = run_export ~base ~emitting:8 in
  (match execution.Keeper_tool_execution.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred () | Tool_result.Failed _ ->
     Alcotest.fail execution.Keeper_tool_execution.raw_output);
  let named = match execution.Keeper_tool_execution.data with
    | Some data -> Yojson.Safe.Util.(member "artifact" data |> to_string)
    | None -> Alcotest.fail "the export lost its typed result" in
  Alcotest.(check string) "the export names the stored bytes"
    (Agent_core_sha256.hex (String.make 8 'x')) named;
  Alcotest.(check (list string)) "the export retains exactly that blob" [ named ]
    (List.map (fun (blob : Tool_output.artifact_ref) -> Agent_core_sha256.to_hex blob.sha256)
       execution.Keeper_tool_execution.retained_artifacts)
;;

(* A file the Keeper made in its sandbox reaches a chat only as one of its
   attachments. MASC cannot tell where the file came from, so it is kept as a
   capture that only a post naming it carries out, under the name the Keeper
   chose, and pinned to that Keeper until a post promotes it. *)
let test_an_attached_file_is_a_capture_only_its_keeper_holds () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let execution =
    run_transfer ~base ~content:(String.make 8 'x')
      ~args:
        (`Assoc
            [ "action", `String "attach"
            ; "path", `String "scratch/artifact.bin"
            ; "name", `String "notes.txt"
            ])
  in
  (match execution.Keeper_tool_execution.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred () | Tool_result.Failed _ ->
     Alcotest.fail execution.Keeper_tool_execution.raw_output);
  let id =
    match execution.Keeper_tool_execution.data with
    | Some data -> Yojson.Safe.Util.(member "attachment_id" data |> to_string)
    | None -> Alcotest.fail "the attach lost its typed result"
  in
  let store = Attachment_store.create ~base_path:base in
  let meta =
    match
      Attachment_store.get_meta_by_sha256 store
        ~sha256:(Result.get_ok (Attachment_store.parse_id id))
    with
    | Ok (Some meta) -> meta
    | Ok None -> Alcotest.fail "the attach named an attachment the store does not hold"
    | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)
  in
  (match meta.Attachment_store.origin with
   | Attachment_store.Tool_capture -> ()
   | Attachment_store.User_upload | Attachment_store.Model_generated
   | Attachment_store.Connector_inbound ->
     Alcotest.fail "a sandbox file must be kept as a capture");
  Alcotest.(check (option string)) "under the name the Keeper gave" (Some "notes.txt")
    meta.filename;
  let readable keeper =
    match
      Attachment_store.can_keeper_read store ~keeper ~sha256:meta.Attachment_store.sha256
    with
    | Ok readable -> readable
    | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)
  in
  Alcotest.(check bool) "the Keeper that attached it may post it" true
    (readable "peer-exporter");
  Alcotest.(check bool) "another Keeper may not" false (readable "another-keeper")
;;

(* The post that names a text file hides the Keeper's secrets in its own text,
   and the people who open the file read no more than that. What stands around a
   secret stays, so that a script they download still runs. A file that is no text
   is kept whole, since a mask inside it would break it. *)
let test_an_attached_text_file_hides_the_keepers_secret () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let value = "Zq81mmTPfk22" in
  (match
     Masc.Keeper_secret_projection.set_env_entry ~base_path:base ~keeper_name:"peer-exporter"
       ~scope:Masc.Keeper_secret_projection.Keeper_secret ~name:"TEST_PASSWORD" ~value
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let attached content =
    let execution =
      run_transfer ~base ~content
        ~args:(`Assoc [ "action", `String "attach"; "path", `String "scratch/artifact.bin" ])
    in
    match execution.Keeper_tool_execution.data with
    | None -> Alcotest.fail execution.Keeper_tool_execution.raw_output
    | Some data ->
      let id = Yojson.Safe.Util.(member "attachment_id" data |> to_string) in
      (match
         Attachment_store.get_bytes_by_sha256
           (Attachment_store.create ~base_path:base)
           ~sha256:(Result.get_ok (Attachment_store.parse_id id))
       with
       | Ok (Some bytes) -> bytes
       | Ok None -> Alcotest.fail "the store does not hold the attached file"
       | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error))
  in
  Alcotest.(check string) "a log with colours" "\027[31mlogin with [REDACTED]\027[0m\nok\n"
    (attached ("\027[31mlogin with " ^ value ^ "\027[0m\nok\n"));
  Alcotest.(check string) "a log with a control character between the fields"
    "id=7\001Authorization: Bearer [REDACTED]\001ok\n"
    (attached ("id=7\001Authorization: Bearer " ^ value ^ "\001ok\n"));
  let script = Printf.sprintf {|curl -H "Authorization: Basic %s" https://example.org/items | jq .|} in
  Alcotest.(check string) "a script with a secret in it" (script "[REDACTED]")
    (attached (script value));
  Alcotest.(check string) "a script that names its secret" (script "$TOKEN")
    (attached (script "$TOKEN"));
  Alcotest.(check string) "a dump of an environment"
    "HOME=/x\000AUTH=Authorization: Basic [REDACTED]\000"
    (attached "HOME=/x\000AUTH=Authorization: Basic eA==\000");
  let archive = "entry\000\000\001Authorization: x\000end" in
  Alcotest.(check string) "an archive" archive (attached archive);
  let non_consecutive_nul = "\000a\000bAuthorization: Bearer " ^ value ^ "\000c" in
  Alcotest.(check string) "an unsigned binary with non-consecutive NUL bytes"
    non_consecutive_nul (attached non_consecutive_nul);
  let alternating_control = "\000\001\000\002Authorization: Bearer " ^ value ^ "\000\003" in
  Alcotest.(check string) "an unsigned binary with alternating NUL and control bytes"
    alternating_control (attached alternating_control);
  let dense_controls = "\001\002\003\004\005\006Authorization: Bearer " ^ value ^ "\001\002\003\004" in
  Alcotest.(check string) "an unsigned binary with dense control bytes"
    dense_controls (attached dense_controls)
;;

(* The export reads through the capture path, which needs an authoritative
   pipe EOF; without an Eio runtime it degrades to the Unix fallback and every
   read fails before the ceiling is ever consulted. So the suite boots one,
   the way the sandbox read backend's own suite does. *)
(* A blocked store root must return the canonical store failure through the
   export's typed Runtime_failure result. Compare the public producer and
   consumer directly: parent validation may reject the path before mkdir. *)
let test_an_unwritable_store_root_fails_the_export_not_the_dispatch () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let masc_dir = Filename.concat base ".masc" in
  ensure_dir masc_dir;
  let blocked_root = Filename.concat masc_dir "tool_blobs" in
  write_file blocked_root "not a directory";
  let bytes = String.make 8 'x' in
  let store_failure =
    match Tool_blob_store.put_durable (Tool_blob_store.create ~base_path:base)
            ~bytes ~mime:"application/octet-stream" with
    | _reference -> Alcotest.fail "a blocked store root accepted a durable put"
    | exception Sys_error detail -> detail
  in
  let execution = run_export ~base ~emitting:(String.length bytes) in
  (match execution.Keeper_tool_execution.disposition with
   | Tool_result.Failed Tool_result.Runtime_failure -> ()
   | Tool_result.Failed _ ->
     Alcotest.failf "a failed store put is a runtime failure, not: %s"
       execution.Keeper_tool_execution.raw_output
   | Tool_result.Completed _ | Tool_result.Deferred _ ->
     Alcotest.fail "an export whose store root is not a directory was accepted");
  let said = execution.Keeper_tool_execution.raw_output in
  Alcotest.(check bool)
    "the failure names the store path it could not create"
    true
    (String_util.contains_substring said "tool_blobs");
  Alcotest.(check string)
    "export preserves the exact canonical store failure"
    store_failure
    said;
  Alcotest.(check string)
    "failed storage preserves the blocked root bytes"
    "not a directory"
    (In_channel.with_open_bin blocked_root In_channel.input_all)
;;

let with_materialization f =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let expected = "binary\000\255payload" in
  let blob = Tool_blob_store.put_durable
      (Tool_blob_store.create ~base_path:base) ~bytes:expected ~mime:"application/octet-stream" in
  let artifact = Masc.Keeper_peer_artifact_ref.of_blob blob in
  let state = ref (Error (Masc.Keeper_sandbox_read_backend.Missing_file "absent")) in
  let reads = ref 0 and writes = ref 0 in
  let read ~max_bytes =
    incr reads;
    Alcotest.(check int) "observe one byte beyond expected size" (String.length expected + 1) max_bytes;
    Result.map (fun bytes -> String.sub bytes 0 (min (String.length bytes) max_bytes)) !state in
  let invoke write = Keeper_peer_artifact.materialize ~base_path:base ~artifact ~path:"proof.bin"
      ~fetch:(fun () -> Keeper_peer_artifact.fetch ~config:(Workspace.default_config base) artifact) ~read
      ~write:(fun (written : Tool_output.artifact_ref) ->
        Alcotest.(check string) "the writer receives the named blob"
          (Agent_core_sha256.to_hex (artifact :> Agent_core_sha256.t))
          (Agent_core_sha256.to_hex written.sha256);
        incr writes; write ()) in
  f ~base_path:base ~expected ~state ~reads ~writes ~invoke
;;

(* Follow the actual Tool_bridge consumer, then fetch the model's manifest
   marker. A disposition-only check misses a completed producer whose output
   is rejected at this boundary. *)
let project_execution ~base_path execution =
  let data = match execution.Keeper_tool_execution.data with
    | Some data -> data | None -> Alcotest.fail "expected typed artifact result" in
  let result = match execution.disposition with
    | Tool_result.Completed () -> Tool_result.make_ok ~tool_name:"keeper_artifact_transfer"
        ~start_time:(Tool_timing.start ()) ~data ?metadata:execution.metadata ()
    | Tool_result.Failed class_ -> Tool_result.make_err ~tool_name:"keeper_artifact_transfer"
        ~start_time:(Tool_timing.start ()) ~class_ ~data ?metadata:execution.metadata
        ~effect_disposition:execution.failure_effect_disposition execution.raw_output
    | Tool_result.Deferred () -> Alcotest.fail "expected settled artifact result" in
  Masc.Tool_bridge.to_agent_core_typed_result ~base_path result
;;

let check_projected_manifest ~base_path execution =
  let data = Option.get execution.Keeper_tool_execution.data in
  let content = match project_execution ~base_path execution with
    | Ok output -> output.Agent_core.Types.content
    | Error error -> error.Agent_core.Types.message in
  let manifest = match Tool_output.decode_from_agent_core content with
    | Tool_output.Decoded reference -> reference
    | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
      Alcotest.failf "model did not receive a manifest: %s" content in
  let bytes = match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256:manifest.sha256 with
    | Ok (Some bytes) -> bytes | Ok None -> Alcotest.fail "manifest is not durable"
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
  match Tool_output.artifact_manifest_of_json (Yojson.Safe.from_string bytes) with
  | Tool_output.Decoded_artifact_manifest { content; structured_content } ->
    Alcotest.(check string) "manifest carries this exact producer message" execution.raw_output content;
    Alcotest.(check bool) "model manifest binds this exact result" true
      (Yojson.Safe.equal data structured_content)
  | Tool_output.Not_artifact_manifest -> Alcotest.fail "not a result manifest"
  | Tool_output.Invalid_artifact_manifest { detail } -> Alcotest.fail detail
;;

(* A receipt names its blob by sha256 alone, so unless the writer's own data
   carries normalized references the model reads it inline, with no result
   manifest. Follow the same Tool_bridge consumer as above. *)
let check_projected_inline ~base_path ~expected execution =
  let content = match project_execution ~base_path execution with
    | Ok output -> output.Agent_core.Types.content
    | Error error -> error.Agent_core.Types.message in
  match Tool_output.decode_from_agent_core content with
  | Tool_output.Decoded _ | Tool_output.Invalid_marker _ ->
    Alcotest.failf "a sha256-only receipt was replaced by a marker: %s" content
  | Tool_output.Not_marker ->
    Alcotest.(check bool) "the model reads which artifact this was" true
      (String_util.contains_substring content (Agent_core_sha256.hex expected))
;;

let completed result =
  match result.Keeper_tool_execution.disposition with
  | Tool_result.Completed () -> ()
  | Tool_result.Deferred () | Tool_result.Failed _ -> Alcotest.fail result.raw_output
;;

(* A materialize call names its blob by sha256 alone, which the blob GC does
   not count, so each result has to carry the blob for the call's ledger row. *)
let keeps_blob ~expected (result : Keeper_tool_execution.t) =
  List.exists (fun (root : Tool_output.artifact_ref) ->
    Agent_core_sha256.(equal root.sha256 (digest_string expected))) result.retained_artifacts
;;

let test_materialize_verifies_recipient_and_repeat_does_not_write () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes ~invoke ->
  let write () = state := Ok expected; Keeper_tool_execution.success_data (`Assoc ["ok", `Bool true]) in
  let written = invoke write in
  completed written;
  Alcotest.(check bool) "a verified write keeps the blob it wrote" true (keeps_blob ~expected written);
  let repeated = invoke write in
  completed repeated;
  check_projected_inline ~base_path ~expected repeated;
  Alcotest.(check int) "one write, verified repeat only reads" 1 !writes
;;

let test_materialize_does_not_accept_a_matching_prefix () =
  with_materialization @@ fun ~base_path:_ ~expected ~state ~reads:_ ~writes ~invoke ->
  state := Ok (expected ^ "extra");
  completed (invoke (fun () -> state := Ok expected; Keeper_tool_execution.success "written"));
  Alcotest.(check int) "longer target must be replaced" 1 !writes
;;

let test_materialize_recovers_lost_write_response_without_replay () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads ~writes ~invoke ->
  let result = invoke (fun () ->
    state := Ok expected;
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure "response lost") in
  completed result;
  check_projected_inline ~base_path ~expected result;
  Alcotest.(check int) "uncertain write is never replayed" 1 !writes;
  Alcotest.(check int) "read reconciles the uncertain result" 2 !reads;
  Alcotest.(check bool) "completion is verified" true
    Yojson.Safe.Util.(member "verified" (Option.get result.data) |> to_bool);
  Alcotest.(check bool) "recovery is explicit" true
    Yojson.Safe.Util.(member "recovered" (Option.get result.data) |> to_bool)
;;

let test_materialize_does_not_trust_success_without_bytes () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes ~invoke ->
  let result = invoke (fun () -> state := Ok "partial"; Keeper_tool_execution.success "written") in
  Alcotest.(check bool) "mismatching write is not completion" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "write effect remains recorded" true
    (result.failure_effect_disposition = Tool_result.Proven_post_effect);
  check_projected_inline ~base_path ~expected result;
  Alcotest.(check int) "no blind corrective write" 1 !writes
;;

let test_materialize_preserves_gate_deferral () =
  with_materialization @@ fun ~base_path:_ ~expected ~state ~reads ~writes:_ ~invoke ->
  let deferred = Keeper_tool_execution.deferred_external_effect_data ~approval_id:"exact-approval" (`Assoc []) in
  let result = invoke (fun () -> state := Ok expected; deferred) in
  Alcotest.(check bool) "Gate receipt is unchanged" true (result == deferred);
  Alcotest.(check int) "no post-read turns a Gate decision into success" 1 !reads
;;

let test_materialize_preserves_pre_effect_failure () =
  with_materialization @@ fun ~base_path:_ ~expected ~state ~reads ~writes:_ ~invoke ->
  let refused = Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_pre_effect "writer refused before mutation" in
  let result = invoke (fun () -> state := Ok expected; refused) in
  Alcotest.(check bool) "producer phase remains authoritative" true (result == refused);
  Alcotest.(check int) "no readback after pre-effect failure" 1 !reads
;;

let test_materialize_transport_failure_does_not_launch_write () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes ~invoke ->
  state := Error (Masc.Keeper_sandbox_read_backend.Read_failed "guest unavailable");
  let result = invoke (fun () -> Alcotest.fail "must not write on unknown target state") in
  check_projected_inline ~base_path ~expected result;
  Alcotest.(check int) "no write" 0 !writes;
  Alcotest.(check bool) "not classified as missing" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "this call did not mutate" true
    (result.failure_effect_disposition = Tool_result.Proven_pre_effect)
;;

let test_materialize_refused_target_keeps_the_blob () =
  with_materialization @@ fun ~base_path:_ ~expected ~state ~reads:_ ~writes ~invoke ->
  state := Error (Masc.Keeper_sandbox_read_backend.Not_a_file "proof.bin is a directory");
  let result = invoke (fun () -> Alcotest.fail "must not write over a target that is not a file") in
  Alcotest.(check int) "no write" 0 !writes;
  Alcotest.(check bool) "refused before any effect" true
    (result.disposition = Tool_result.Failed Tool_result.Workflow_rejection
     && result.failure_effect_disposition = Tool_result.Proven_pre_effect);
  Alcotest.(check bool) "the refusal keeps the blob it fetched" true (keeps_blob ~expected result)
;;

(* The sha256 is the whole request. A blob the store does not hold is a
   request the current state does not admit; a blob it holds with other bytes
   is the store's fault. Neither reaches the recipient. *)
let materialize_without_recipient ~base_path artifact =
  Keeper_peer_artifact.materialize ~base_path ~artifact ~path:"proof.bin"
    ~fetch:(fun () -> Keeper_peer_artifact.fetch ~config:(Workspace.default_config base_path) artifact)
    ~read:(fun ~max_bytes:_ -> Alcotest.fail "a failed fetch reads no recipient")
    ~write:(fun _ -> Alcotest.fail "a failed fetch writes nothing")
;;

let test_materialize_of_an_absent_blob_is_a_workflow_rejection () =
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let absent = match Masc.Keeper_peer_artifact_ref.of_json (`String (String.make 64 '0')) with
    | Ok artifact -> artifact
    | Error detail -> Alcotest.fail detail in
  let result = materialize_without_recipient ~base_path absent in
  Alcotest.(check bool) "an absent blob is refused before any effect" true
    (result.disposition = Tool_result.Failed Tool_result.Workflow_rejection
     && result.failure_effect_disposition = Tool_result.Proven_pre_effect);
  Alcotest.(check bool) "shared absent-blob classifier agrees with peer artifact" true
    (Masc.Keeper_blob_lookup_failure.failure_class Absent = Tool_result.Workflow_rejection
     && Keeper_peer_artifact.fetch_error_class (Keeper_peer_artifact.Absent absent)
        = Masc.Keeper_blob_lookup_failure.failure_class Absent)
;;

let test_materialize_of_a_corrupt_blob_is_a_runtime_failure () =
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let store = Tool_blob_store.create ~base_path in
  let blob : Tool_output.artifact_ref =
    Tool_blob_store.put_durable store ~bytes:"exported" ~mime:"application/octet-stream" in
  let hex = Agent_core_sha256.to_hex blob.sha256 in
  let file = Filename.concat (Filename.concat (Tool_blob_store.root_dir store)
      (String.sub hex 0 2)) hex in
  Unix.unlink file;
  Out_channel.with_open_bin file (fun channel -> Out_channel.output_string channel "corrupted");
  let result = materialize_without_recipient ~base_path (Masc.Keeper_peer_artifact_ref.of_blob blob) in
  Alcotest.(check bool) "a blob with other bytes fails in the runtime before any effect" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure
     && result.failure_effect_disposition = Tool_result.Proven_pre_effect)
;;

let test_materialize_verification_loss_does_not_repeat_effect () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes ~invoke ->
  let result = invoke (fun () ->
    state := Error (Masc.Keeper_sandbox_read_backend.Read_failed "read response lost");
    Keeper_tool_execution.success "written") in
  check_projected_inline ~base_path ~expected result;
  Alcotest.(check bool) "unverified result remains failure" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "completed write phase retained" true
    (result.failure_effect_disposition = Tool_result.Proven_post_effect);
  Alcotest.(check int) "no write replay" 1 !writes
;;

let test_materialize_preserves_original_writer_evidence () =
  List.iter (fun recover ->
    with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes:_ ~invoke ->
    let digest_of_digit digit =
      Result.get_ok (Agent_core_sha256.of_hex (String.make 64 digit)) in
    let root = match Tool_output.make_artifact_ref ~sha256:(digest_of_digit 'b')
        ~bytes:3 ~preview:"prior" ~mime:"text/plain" with
      | Ok reference -> reference
      | Error error -> Alcotest.fail (Tool_output.make_error_to_string error) in
    let data_root = match Tool_output.make_artifact_ref ~sha256:(digest_of_digit 'c')
        ~bytes:5 ~preview:"after" ~mime:"text/plain" with
      | Ok reference -> reference
      | Error error -> Alcotest.fail (Tool_output.make_error_to_string error) in
    let data = `Assoc ["snapshot", Tool_output.normalized_artifact_ref_to_json data_root] in
    let metadata = match Masc.Tool_bridge.attach_artifact_manifest ~base_path
        (Tool_result.make_ok ~tool_name:"write" ~start_time:(Tool_timing.start ()) ~data
          ~metadata:(`Assoc ["gate", `String "authorized-original-write"]) ()) with
      | Ok result -> Option.get (Tool_result.metadata result)
      | Error error -> Alcotest.fail error.message in
    let original = (if recover then
        Keeper_tool_execution.failure_data ~class_:Tool_result.Runtime_failure
          ~metadata ~message:"write response lost" data
      else Keeper_tool_execution.success_data ~metadata data
        |> Keeper_tool_execution.with_file_change_evidence (Masc.Keeper_file_change_evidence.written expected))
      |> Keeper_tool_execution.with_retained_artifacts [root] in
    let result = invoke (fun () -> state := Ok (if recover then expected else "partial"); original) in
    Alcotest.(check bool) "original authorization metadata retained" true
      (Option.map (Yojson.Safe.Util.member "gate") result.metadata = Some (`String "authorized-original-write"));
    check_projected_manifest ~base_path result;
    Alcotest.(check bool) "original private roots retained" true (List.mem root result.retained_artifacts);
    let actual = match result.data with Some data -> data | None -> Alcotest.fail "lost typed result" in
    Alcotest.(check bool) "original typed data retained" true
      (Yojson.Safe.Util.member "write_result" actual = data);
    Alcotest.(check bool) "roots carried only by original typed data remain discoverable" true
      (List.mem data_root (Tool_output.normalized_artifact_refs_in_json actual));
    if recover then completed result
    else Alcotest.(check bool) "completed write line evidence survives failed verification" true
      (Yojson.Safe.Util.member "write_evidence" actual =
       Masc.Keeper_file_change_evidence.to_yojson (Masc.Keeper_file_change_evidence.written expected)))
    [false; true]
;;

(* Only a receipt that carries the writer's normalized references needs a
   result manifest; one that names its blob by sha256 alone has none to store.
   So the manifest can fail only after a write whose data holds references. *)
let test_materialize_manifest_failure_keeps_effect_and_roots () =
  with_materialization @@ fun ~base_path ~expected ~state ~reads:_ ~writes ~invoke ->
  let store = Tool_blob_store.create ~base_path in
  let data_root = Tool_blob_store.put_durable store ~bytes:"original writer data" ~mime:"text/plain" in
  let private_root = Tool_blob_store.put_durable store ~bytes:"original private observer root" ~mime:"text/plain" in
  let writer_data = `Assoc ["snapshot", Tool_output.normalized_artifact_ref_to_json data_root] in
  let writer = match Masc.Tool_bridge.attach_artifact_manifest ~base_path
      (Tool_result.make_err ~tool_name:"write" ~class_:Tool_result.Runtime_failure
        ~start_time:(Tool_timing.start ()) ~data:writer_data
        ~metadata:(`Assoc ["gate", `String "original authorization"]) "response lost") with
    | Ok result -> result | Error error -> Alcotest.fail error.message in
  let old_manifest = match Masc.Tool_bridge.artifact_manifest_reference writer with
    | Ok (reference, _) -> reference | Error detail -> Alcotest.fail detail in
  let original = Keeper_tool_execution.of_tool_result writer
    |> Keeper_tool_execution.with_retained_artifacts [private_root] in
  let block_store () =
    let root = Tool_blob_store.root_dir (Tool_blob_store.create ~base_path) in
    Unix.rename root (root ^ ".saved");
    write_file root "not a directory" in
  let result = invoke (fun () ->
    state := Ok expected;
    block_store ();
    original) in
  Alcotest.(check bool) "unpublished receipt remains a failure" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "manifest failure keeps the proven phase" true
    (result.failure_effect_disposition = Tool_result.Proven_post_effect);
  Alcotest.(check int) "no write is replayed for publication failure" 1 !writes;
  Alcotest.(check bool) "raw diagnostic identifies manifest persistence" true
    (String_util.contains_substring result.raw_output "manifest could not be stored");
  Alcotest.(check bool) "artifact stays rooted" true (keeps_blob ~expected result);
  Alcotest.(check bool) "no stale manifest binding" true (result.metadata = None);
  let receipt = Yojson.Safe.Util.member "result" (Option.get result.data) in
  Alcotest.(check bool) "unpublished exact verification remains inspectable" true
    Yojson.Safe.Util.(member "verified" receipt |> to_bool);
  Alcotest.(check bool) "unpublished receipt keeps original typed writer data" true
    (Yojson.Safe.Util.member "write_result" receipt = writer_data);
  Alcotest.(check bool) "old metadata stays evidence, not a new binding" true
    (Yojson.Safe.Util.member "producer_metadata" (Option.get result.data) = Option.get original.metadata);
  List.iter (fun root -> Alcotest.(check bool) "all original roots survive failed publication" true
    (List.mem root result.retained_artifacts)) [data_root; private_root; old_manifest];
  match project_execution ~base_path result with
  | Ok _ -> Alcotest.fail "publication failure was presented as success"
  | Error error ->
    Alcotest.(check string) "model retains applied-effect warning" "proven_post_effect"
      Yojson.Safe.Util.(member "effect_disposition" (Yojson.Safe.from_string error.Agent_core.Types.message) |> to_string)
;;

let () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  Eio_context.set_clock clock;
  Eio_context.set_switch sw;
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock;
  Alcotest.run
    "keeper peer artifact"
    [ ( "export ceiling"
      , [ Alcotest.test_case "an oversize export is refused" `Quick
            test_an_oversize_export_is_refused_rather_than_shortened
        ; Alcotest.test_case "an unwritable store root fails the export" `Quick
            test_an_unwritable_store_root_fails_the_export_not_the_dispatch
        ] )
    ; ( "export reference"
      , [ Alcotest.test_case "an export retains the blob it names" `Quick
            test_an_export_retains_the_blob_it_names
        ] )
    ; ( "attach"
      , [ Alcotest.test_case "an attached file is a capture only its Keeper holds" `Quick
            test_an_attached_file_is_a_capture_only_its_keeper_holds
        ; Alcotest.test_case "an attached text file hides the Keeper's secret" `Quick
            test_an_attached_text_file_hides_the_keepers_secret
        ] )
    ; ( "recipient reconciliation"
      , [ Alcotest.test_case "verified repeat writes once" `Quick test_materialize_verifies_recipient_and_repeat_does_not_write
        ; Alcotest.test_case "matching prefix is not whole artifact" `Quick test_materialize_does_not_accept_a_matching_prefix
        ; Alcotest.test_case "lost response recovers without replay" `Quick test_materialize_recovers_lost_write_response_without_replay
        ; Alcotest.test_case "writer success requires recipient bytes" `Quick test_materialize_does_not_trust_success_without_bytes
        ; Alcotest.test_case "Gate deferral remains authoritative" `Quick test_materialize_preserves_gate_deferral
        ; Alcotest.test_case "pre-effect failure remains authoritative" `Quick test_materialize_preserves_pre_effect_failure
        ; Alcotest.test_case "transport fault is not missing target" `Quick test_materialize_transport_failure_does_not_launch_write
        ; Alcotest.test_case "a refused target keeps the fetched blob" `Quick test_materialize_refused_target_keeps_the_blob
        ; Alcotest.test_case "verification loss never replays write" `Quick test_materialize_verification_loss_does_not_repeat_effect
        ; Alcotest.test_case "writer authorization and artifact evidence survive reconciliation" `Quick test_materialize_preserves_original_writer_evidence
        ; Alcotest.test_case "manifest failure preserves effect phase and artifact roots" `Quick test_materialize_manifest_failure_keeps_effect_and_roots
        ] )
    ; ( "blob fetch"
      , [ Alcotest.test_case "an absent blob is a workflow rejection" `Quick
            test_materialize_of_an_absent_blob_is_a_workflow_rejection
        ; Alcotest.test_case "a corrupt blob is a runtime failure" `Quick
            test_materialize_of_a_corrupt_blob_is_a_runtime_failure
        ] )
    ]
;;
