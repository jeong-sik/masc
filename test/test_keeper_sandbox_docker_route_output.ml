open Test_keeper_sandbox_docker_route_fixture

module Workspace = Masc.Workspace
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Keeper_tool_execute_runtime = Masc.Keeper_tool_execute_runtime
module Keeper_workspace_ops = Masc.Keeper_workspace_ops

module Keeper_sandbox_exec_failure = Masc.Keeper_sandbox_exec_failure

module Keeper_sandbox_runtime = Masc.Keeper_sandbox_runtime

module Fs_compat = Fs_compat
module Json = Yojson.Safe.Util

let fake_docker_rg_no_match_script =
  "#!/bin/sh\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"inspect\" ]; then\n\
  printf 'fake-container-id\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"ps\" ]; then\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"exec\" ]; then\n\
  shift\n\
  while [ \"$#\" -gt 0 ]; do\n\
    case \"$1\" in\n\
      -i|--interactive) shift ;;\n\
      -w|--workdir|-e|--env|-u|--user) shift 2 ;;\n\
      --) shift; break ;;\n\
      *) shift; break ;;\n\
    esac\n\
  done\n\
  if [ \"$1\" = \"rg\" ]; then\n\
    exit 1\n\
  fi\n\
  cat >/dev/null\n\
  printf 'stdout:%s\\n' \"$*\"\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"rm\" ]; then\n\
  exit 0\n\
fi\n\
if [ \"$1\" != \"run\" ]; then\n\
  printf 'unexpected docker invocation\\n' >&2\n\
  exit 2\n\
fi\n\
shift\n\
while [ \"$#\" -gt 0 ]; do\n\
  if [ \"$1\" = \"alpine:test\" ]; then\n\
    shift\n\
    break\n\
  fi\n\
  shift\n\
done\n\
script=$(cat)\n\
case \"$script\" in\n\
  *rg*) exit 1 ;;\n\
esac\n\
if [ \"$1\" = \"rg\" ]; then\n\
  exit 1\n\
fi\n\
printf '%s\\n' \"$*\"\n\
exit 0\n"

let test_rg_no_match_remains_successful_in_docker_route () =
  with_fake_docker (Sandbox_read_fixture.guest_payload fake_docker_rg_no_match_script) @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let host_path = Filename.concat playground "scratch/demo.txt" in
  ensure_dir (Filename.dirname host_path);
  ignore (Fs_compat.save_file_atomic host_path "alpha\nbeta\ngamma\n");
  let raw =
    Keeper_workspace_ops.handle_tool_search_files ~turn_sandbox_factory:None ~config ~meta
      ~args:
        (`Assoc
            [
              ("op", `String "rg");
              ("pattern", `String "missing");
              ("path", `String "scratch");
            ])
  in
  Alcotest.(check (option bool)) "rg no-match stays ok" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check int) "rg keeps exit=1 status" 1
    (parse_status_exit_code raw);
  Alcotest.(check int) "rg no-match returns empty matches" 0
    (parse_field raw "matches" |> Json.to_list |> List.length)

(* The Docker protocol remains the existing fixture; its exec arm is a real
   child that drains two independently generated source files. *)
let fake_docker_file_output_script =
  {|#!/bin/sh
if [ "$1" = "exec" ]; then
  printf '%s\n' "$*" >> "$MASC_KEEPER_TEST_DOCKER_LOG"
  fixture_dir=${MASC_KEEPER_TEST_DOCKER_LOG%/*}
  printf x >> "$fixture_dir/exec-count"
  if [ "${2-}" = "-i" ]; then cat >/dev/null; fi
  cat "$fixture_dir/source.stdout"
  cat "$fixture_dir/source.stderr" >&2
  IFS= read -r exit_code < "$fixture_dir/exit-code"
  exit "$exit_code"
fi
|} ^ fake_docker_echo_script
;;

module Output_sha = Agent_core_sha256

let write_large_execute_source ~path ~stream ~private_token ~combined =
  let block = String.make 4095 (if stream = `Stdout then 'a' else 'b') ^ "\n" in
  let capture_ceiling = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes in
  let blocks = 1 + (capture_ceiling / String.length block) in
  let digest = ref Output_sha.empty in
  let combined = ref combined in
  let bytes = ref 0 in
  let label = if stream = `Stdout then "STDOUT" else "STDERR" in
  Out_channel.with_open_bin path (fun channel ->
    let emit actual expected =
      output_string channel actual;
      digest := Output_sha.feed_string !digest expected;
      combined := Output_sha.feed_string !combined expected;
      bytes := !bytes + String.length expected
    in
    let emit_same value = emit value value in
    emit_same (label ^ "-BEGIN\n");
    for i = 0 to blocks - 1 do
      emit_same block;
      if i = blocks / 2 then
        match private_token with
        | None -> emit_same (label ^ "-MIDDLE\n")
        | Some token ->
          (* The token crosses a bounded redaction flush within one long
             record, independently of the process pipe's chunk boundaries. *)
          let before = String.make 4090 'p' in
          let after = String.make 5000 'q' ^ "\n" in
          emit (before ^ token ^ after) (before ^ "[REDACTED]" ^ after)
    done;
    emit_same (label ^ "-END\n"));
  Output_sha.(to_hex (get !digest)), !bytes, !combined
;;

let execute_artifact raw field =
  match Tool_output.normalized_artifact_ref_of_json (parse_field raw field) with
  | Tool_output.Decoded_normalized_artifact_ref artifact -> artifact
  | Tool_output.Not_normalized_artifact_ref -> Alcotest.fail (field ^ " is not an artifact")
  | Tool_output.Invalid_normalized_artifact_ref { detail } -> Alcotest.fail detail
;;

let verify_execute_artifact_pages store (artifact : Tool_output.artifact_ref) ~sha ~bytes =
  Alcotest.(check string) "artifact addresses the full expected output" sha
    (Output_sha.to_hex artifact.sha256);
  Alcotest.(check int) "artifact includes every output byte" bytes artifact.bytes;
  let rec pages offset digest =
    match Tool_blob_store.fetch_range store ~sha256:artifact.sha256 ~offset ~max_bytes:65536 with
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
    | Ok None -> Alcotest.fail "published output artifact is absent"
    | Ok (Some page) ->
      Alcotest.(check int) "page reports complete output length" bytes page.total_bytes;
      if String.length page.content = 0 then (
        Alcotest.(check int) "EOF follows the tail" bytes offset;
        Alcotest.(check string) "all pages reproduce the complete output"
          sha Output_sha.(to_hex (get digest)))
      else pages (offset + String.length page.content) (Output_sha.feed_string digest page.content)
  in
  pages 0 Output_sha.empty
;;

let test_execute_preserves_large_docker_output ~exit_code ~private_output ~storage_failure () =
  with_fake_docker fake_docker_file_output_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let stdout_path = Filename.concat config.Workspace.base_path "source.stdout" in
  let stderr_path = Filename.concat config.Workspace.base_path "source.stderr" in
  let counter_path = Filename.concat config.Workspace.base_path "exec-count" in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  let private_token =
    if private_output then Some "private-execute-fixture-token-9e320ad6" else None
  in
  (match private_token with
   | None -> ()
   | Some token ->
     let path = Filename.concat
         (Filename.concat
            (Filename.concat (Common.masc_dir_from_base_path ~base_path:config.base_path) "secrets")
            (Workspace_utils.safe_filename meta.name)) "env/GH_TOKEN" in
     ensure_dir (Filename.dirname path);
     write_file path (token ^ "\n"));
  let stdout_sha, stdout_bytes, combined =
    write_large_execute_source ~path:stdout_path ~stream:`Stdout ~private_token ~combined:Output_sha.empty
  in
  let stderr_sha, stderr_bytes, combined =
    write_large_execute_source ~path:stderr_path ~stream:`Stderr ~private_token ~combined
  in
  let store = Tool_blob_store.create ~base_path:config.base_path in
  if storage_failure then write_file (Tool_blob_store.root_dir store) "not a directory";
  write_file (Filename.concat config.base_path "exit-code") (string_of_int exit_code ^ "\n");
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  let streamed_stdout = ref Output_sha.empty in
  let streamed_stderr = ref Output_sha.empty in
  let leaked = ref false in
  Eio.Switch.run @@ fun sw ->
  Eio.Switch.on_release sw (fun () ->
    Masc.Keeper_keepalive_signal.register_record_execute_stream_chunk
      (fun ~keeper_name:_ ~stream_id:_ ~stream:_ _ -> ()));
  Masc.Keeper_keepalive_signal.register_record_execute_stream_chunk
    (fun ~keeper_name:_ ~stream_id:_ ~stream chunk ->
      (match private_token with
       | Some token when String_util.contains_substring chunk token -> leaked := true
       | Some _ | None -> ());
      match stream with
      | `Stdout -> streamed_stdout := Output_sha.feed_string !streamed_stdout chunk
      | `Stderr -> streamed_stderr := Output_sha.feed_string !streamed_stderr chunk);
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "emit-file-fixture" ~argv:[]) ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check string) "the fake Docker exec really ran exactly once" "x" (read_file counter_path);
  Alcotest.(check int) "the child's actual exit status is retained" exit_code (parse_status_exit_code raw);
  Alcotest.(check bool) "private token never reached streaming observers" false !leaked;
  Alcotest.(check string) "stdout stream is complete and redacted"
    stdout_sha Output_sha.(to_hex (get !streamed_stdout));
  Alcotest.(check string) "stderr stream is complete and redacted"
    stderr_sha Output_sha.(to_hex (get !streamed_stderr));
  (match private_token with
   | None -> ()
   | Some token -> Alcotest.(check bool) "response does not expose the private token" false
       (String_util.contains_substring raw token));
  let network_mode =
    Keeper_types_profile_sandbox.network_mode_to_string meta.network_mode
  in
  (* #32799: a failure after the run and a stored result both name it. *)
  Alcotest.(check (option string)) "the result names the network mode the child ran under"
    (Some network_mode) (parse_string_field raw "network_mode");
  if storage_failure then (
    Alcotest.(check bool) "storage failure is a failure after an actual execution" true
      (match outcome.disposition, outcome.failure_effect_disposition with
       | Tool_result.Failed _, Tool_result.Proven_post_effect -> true
       | _ -> false);
    Alcotest.(check (option string)) "storage failure follows the completed process"
      (Some "execute_output_externalization_failed") (parse_string_field raw "code");
    List.iter (fun field -> Alcotest.(check bool) "no false artifact is published" true
      (parse_field raw field = `Null)) [ "stdout_artifact"; "stderr_artifact"; "output_artifact" ])
  else (
    Alcotest.(check bool) "a nonzero child is a completed Execute result" true
      (match outcome.disposition with Tool_result.Completed () -> true | _ -> false);
    Alcotest.(check (option bool)) "success matches the real exit status"
      (Some (exit_code = 0)) (parse_bool_field raw "ok");
    Alcotest.(check (option string)) "the files reached actual EOF"
      (Some "complete") (parse_string_field raw "output_completeness");
    (* A stored result reaches the tool-call hook as a blob marker rather
       than as this payload, so the ledger's route evidence has only the
       execution evidence to read the network mode from (#32799). *)
    Alcotest.(check (option string)) "a stored result's ledger route keeps its network mode"
      (Some network_mode)
      (Option.bind
         (Masc.Keeper_tool_call_row.route_evidence_json_of_tool_io
            ~tool_name:"tool_execute"
            ~input:(`Assoc [])
            ~output_text:
              (Tool_output.encode_for_agent_core
                 (Tool_output.Stored (execute_artifact raw "output_artifact")))
            ~execution_evidence:
              (Masc.Keeper_tool_call_log.execution_evidence_of_metadata outcome.metadata))
         (fun route -> Json.member "network_mode" route |> Json.to_string_option));
    Sys.remove stdout_path;
    Sys.remove stderr_path;
    verify_execute_artifact_pages store (execute_artifact raw "stdout_artifact")
      ~sha:stdout_sha ~bytes:stdout_bytes;
    verify_execute_artifact_pages store (execute_artifact raw "stderr_artifact")
      ~sha:stderr_sha ~bytes:stderr_bytes;
    verify_execute_artifact_pages store (execute_artifact raw "output_artifact")
      ~sha:Output_sha.(to_hex (get combined)) ~bytes:(stdout_bytes + stderr_bytes))
;;

let test_binary_read_failure_keeps_only_metadata () =
  let binary = "private payload\000\255" in
  let digest = Agent_core_sha256.hex binary in
  let error = Keeper_sandbox_exec_failure.docker_exec_error
      ~head_program:"cat" ~status:(Unix.WEXITED 7)
      ~output:(Read_bytes { stdout = binary; stderr = "cat: input/output error\n" }) in
  Alcotest.(check bool) "raw bytes withheld" false
    (String_util.contains_substring error "private payload");
  Alcotest.(check bool) "digest of the full byte sequence" true
    (String_util.contains_substring error digest);
  Alcotest.(check bool) "byte count" true
    (String_util.contains_substring error ("binary_bytes=" ^ string_of_int (String.length binary)));
  Alcotest.(check bool) "what the command said" true
    (String_util.contains_substring error "cat: input/output error")

(* A failed [docker run] that printed only a container id used to read as
   "docker_container_start_failed: <hex>": no exit status, and nothing to say
   whether a container of that name was left behind (#31363). *)
let container_id_only = "49e2edb7faf9d6b3de3552a1273ca31e847c72f9b91af7e487c07836efe17610"

let start_prefix = "docker_container_start_failed"

let run_failure ?(output = container_id_only) ?container_state ~status () =
  Keeper_sandbox_exec_failure.docker_run_failure_message
    ~prefix:start_prefix
    ~image:"masc-keeper-sandbox:local"
    ?container_state
    ~status
    ~output
    ()

let contains = String_util.contains_substring

(* Number of non-overlapping occurrences of [needle] in [haystack]. *)
let occurrences haystack needle =
  let n = String.length needle in
  let rec go from count =
    if from + n > String.length haystack
    then count
    else if String.equal (String.sub haystack from n) needle
    then go (from + n) (count + 1)
    else go (from + 1) count
  in
  go 0 0

let test_run_failure_message_keeps_mount_context () =
  let mount_path = "/host_mnt/Users/worker/ws/.masc/playground/docker/repos/masc" in
  let output =
    "docker: Error response from daemon: failed to create task for container: "
    ^ "failed to create shim task: OCI runtime create failed: "
    ^ "runc create failed: unable to start container process: "
    ^ "error during container init: error mounting \""
    ^ mount_path
    ^ "\" to rootfs at \"/workspace\": stat "
    ^ mount_path
    ^ ": no such file or directory"
  in
  let message =
    run_failure
      ~output
      ~status:(Unix.WEXITED 125)
      ~container_state:(Ok Keeper_sandbox_runtime.Docker_container_stopped)
      ()
  in
  Alcotest.(check bool) "mount marker kept" true
    (contains message "docker_mount_failure=true");
  Alcotest.(check bool) "mount path kept" true (contains message mount_path);
  Alcotest.(check int) "status stated once" 1 (occurrences message "status=exit=125")

let test_docker_mount_failure_path_is_bounded () =
  let mount_path = "/host_mnt/" ^ String.make 5000 'x' in
  let output =
    "OCI runtime create failed: error during container init: error mounting \""
    ^ mount_path
    ^ "\""
  in
  match Keeper_sandbox_runtime.docker_mount_failure_path output with
  | None -> Alcotest.fail "expected bounded mount path"
  | Some path ->
    Alcotest.(check int) "bounded mount path length" 4096 (String.length path);
    Alcotest.(check bool) "bounded path remains prefix" true
      (String.starts_with ~prefix:path mount_path)

let test_docker_mount_failure_requires_path () =
  let output =
    "OCI runtime create failed: error during container init: error mounting without quoted path"
  in
  Alcotest.(check (option string)) "missing path is not a mount diagnostic" None
    (Keeper_sandbox_runtime.docker_mount_failure_path output);
  Alcotest.(check string) "missing path has no mount context" ""
    (Keeper_sandbox_runtime.docker_mount_failure_context_suffix output)

let test_docker_mount_failure_requires_daemon_origin () =
  let app_output = {|application stderr: error mounting "./fixtures" failed|} in
  Alcotest.(check (option string)) "app output is not a mount diagnostic" None
    (Keeper_sandbox_runtime.docker_mount_failure_path app_output);
  Alcotest.(check string) "app output has no mount context" ""
    (Keeper_sandbox_runtime.docker_mount_failure_context_suffix app_output);
  let marker_output = {|mount_path="/tmp/user-output"|} in
  Alcotest.(check (option string)) "marker-only output is not daemon-originated" None
    (Keeper_sandbox_runtime.docker_mount_failure_path marker_output)
  ;
  let app_oci_output =
    {|application stderr: OCI runtime create failed: error mounting "./fixtures"|}
  in
  Alcotest.(check (option string)) "runtime-like app output lacks init origin" None
    (Keeper_sandbox_runtime.docker_mount_failure_path app_oci_output)

let suites =
  [ ( "output kept or withheld"
    , [ Alcotest.test_case
            "docker Execute preserves every stdout and stderr byte as paged artifacts"
            `Quick (test_execute_preserves_large_docker_output
              ~exit_code:0 ~private_output:false ~storage_failure:false)
      ; Alcotest.test_case
            "failed docker Execute preserves complete redacted output without replay"
            `Quick (test_execute_preserves_large_docker_output
              ~exit_code:17 ~private_output:true ~storage_failure:false)
      ; Alcotest.test_case
            "docker output storage failure retains the executed status without replay"
            `Quick (test_execute_preserves_large_docker_output
              ~exit_code:17 ~private_output:false ~storage_failure:true)
      ; Alcotest.test_case "binary read failure withholds the payload"
            `Quick test_binary_read_failure_keeps_only_metadata
      ; Alcotest.test_case
            "docker run failure keeps mount context"
            `Quick test_run_failure_message_keeps_mount_context
      ; Alcotest.test_case
            "docker mount failure path is bounded"
            `Quick test_docker_mount_failure_path_is_bounded
      ; Alcotest.test_case
            "docker mount failure requires extracted path"
            `Quick test_docker_mount_failure_requires_path
      ; Alcotest.test_case
            "docker mount failure requires daemon origin"
            `Quick test_docker_mount_failure_requires_daemon_origin
      ; Alcotest.test_case "rg no-match remains successful" `Quick
            test_rg_no_match_remains_successful_in_docker_route
      ] )
  ]
