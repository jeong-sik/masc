module Capture = Process_output_capture
module Publish = Masc.Keeper_execute_output_files
module Redaction = Masc.Keeper_secret_redaction

let stdout = "publisher stdout proof — 한글\n"
let stderr = "publisher stderr proof\n"

(* The ceiling a call gets when no lane widened its projection: the Execute
   descriptor's own [Store_above] default. *)
let default_ceiling = Tool_output.inline_ceiling_bytes Tool_output.default_model_projection

let complete_path expected = function
  | Capture.Complete_file { path; byte_length } ->
    Alcotest.(check int) "EOF receipt counts the actual child bytes"
      (String.length expected) byte_length;
    path
  | Capture.Redirected_file _ | Capture.Incomplete_file _ -> Alcotest.fail "child stream did not reach EOF"
  | Capture.Capture_failed { message; _ } -> Alcotest.fail message

let with_process_output ?(stdout = stdout) ?(stderr = stderr) ?(pool = false) ?secret f =
  let base_path = Filename.temp_dir "keeper-output-publication-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      Process_eio.init ~cwd_default:env#fs ~proc_mgr:env#process_mgr ~clock:env#clock;
      Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
        let capture_dir = Publish.capture_directory ~base_path in
        let (status, _, _), files =
          Capture.with_capture ~capture_dir (fun output_capture ->
            Process_eio.run_argv_with_status_split_streaming
              ~output_capture ~cwd:base_path
              ~env:[| "PATH=/usr/bin:/bin"; "LANG=C" |]
              ~on_stdout_chunk:(fun _ -> ()) ~on_stderr_chunk:(fun _ -> ())
              [ "/bin/sh"; "-c"; "printf '%s' \"$1\"; printf '%s' \"$2\" >&2; exit 17"
              ; "publication-fixture"; stdout; stderr ])
        in
        (match status with
         | Unix.WEXITED 17 -> ()
         | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
           Alcotest.fail "the real child's nonzero exit was changed");
        let stdout_path = complete_path stdout files.stdout in
        let stderr_path = complete_path stderr files.stderr in
        let additional_secret_files = match secret with
          | None -> []
          | Some value ->
            let path = Filename.concat base_path "publication-secret.txt" in
            Out_channel.with_open_bin path (fun channel -> output_string channel value);
            [ path ]
        in
        let redaction =
          Redaction.snapshot_with_additional_secret_files
            ~redact_identity_scalars:false ~additional_secret_files
            ~base_path ~keeper_name:"output-publication-fixture"
        in
        let run () = f ~base_path ~redaction ~stdout_path ~stderr_path files in
        if pool then
          Eio.Switch.run (fun sw ->
            let worker = Domain_pool.create ~sw ~domain_count:1
                (Eio.Stdenv.domain_mgr env) in
            let previous_pool = Domain_pool_ref.get () in
            Domain_pool_ref.set worker;
            Eio.Switch.on_release sw (fun () ->
              match previous_pool with
              | Some previous -> Domain_pool_ref.set previous
              | None -> Domain_pool_ref.clear_for_tests ());
            run ())
        else run ())))

let test_changed_eof_source_is_not_published () =
  with_process_output (fun ~base_path ~redaction ~stdout_path ~stderr_path files ->
    Unix.truncate stdout_path 1;
    (match Publish.publish ~placement:(Publish.Inline_when_at_most default_ceiling) ~base_path ~redaction files with
     | Error (Publish.Persistence_failed _) -> ()
     | Error error -> Alcotest.fail (Publish.error_to_string error)
     | Ok _ -> Alcotest.fail "a stale EOF receipt became complete output");
    Alcotest.(check bool) "failed publication retains the changed source" true
      (Sys.file_exists stdout_path);
    Alcotest.(check int) "publication did not replace the changed evidence" 1
      (Unix.stat stdout_path).st_size;
    Alcotest.(check string) "failed publication retains the untouched stream" stderr
      (In_channel.with_open_bin stderr_path In_channel.input_all);
    Alcotest.(check (list string)) "failed publication issued no artifact address" []
      (List.map Agent_core_sha256.to_hex
         (Result.get_ok (Tool_blob_store.list_all_putting_back (Tool_blob_store.create ~base_path)))))

let test_publication_retains_sources_until_release () =
  with_process_output (fun ~base_path ~redaction ~stdout_path ~stderr_path files ->
    let publication =
      match Publish.publish ~placement:(Publish.Inline_when_at_most default_ceiling) ~base_path ~redaction files with
      | Ok publication -> publication
      | Error error -> Alcotest.fail (Publish.error_to_string error)
    in
    Alcotest.(check bool) "complete output is explicitly marked" true
      (List.assoc_opt "output_completeness" publication.fields = Some (`String "complete"));
    Alcotest.(check int) "compared size is the published combined stream"
      (String.length stdout + String.length stderr)
      publication.compared_output_bytes;
    Alcotest.(check bool) "published output preserves both child streams" true
      (List.assoc_opt "output" publication.fields = Some (`String (stdout ^ stderr)));
    Alcotest.(check string) "stdout survives publication awaiting caller commit" stdout
      (In_channel.with_open_bin stdout_path In_channel.input_all);
    Alcotest.(check string) "stderr survives publication awaiting caller commit" stderr
      (In_channel.with_open_bin stderr_path In_channel.input_all);
    publication.release_sources ();
    Alcotest.(check bool) "explicit release removes stdout" false
      (Sys.file_exists stdout_path);
    Alcotest.(check bool) "explicit release removes stderr" false
      (Sys.file_exists stderr_path))

(* ── Lane ceiling ─────────────────────────────────────────────────── *)

let claude_lane =
  Runtime_execution.Claude_code
    { cli_path = "claude"; account_home = Masc_test_deps.claude_account (); model = None; timeout_s = 1.0 }

let codex_lane =
  Runtime_execution.Codex_app_server
    { cli_path = "codex"; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 1.0 }

(* The ceiling of the projection the Keeper tool bundle builds for an
   Official-client lane: [Store_above] at that lane's inline ceiling. *)
let lane_ceiling lane =
  Tool_output.inline_ceiling_bytes
    (Tool_output.Store_above
       { threshold_bytes = Runtime_execution.tool_result_inline_ceiling_bytes lane })

let payload bytes =
  let line = "execute lane ceiling fixture 0123456789abcdefghijklmnopqrstuvwxyz\n" in
  String.init bytes (fun index -> line.[index mod String.length line])

let publish_payload ~lane bytes check_fields =
  let payload = payload bytes in
  with_process_output ~stdout:payload ~stderr:"" (fun ~base_path ~redaction ~stdout_path:_ ~stderr_path:_ files ->
    match Publish.publish ~placement:(Publish.Inline_when_at_most (lane_ceiling lane)) ~base_path ~redaction files with
    | Error error -> Alcotest.fail (Publish.error_to_string error)
    | Ok publication ->
      Alcotest.(check int) "compared bytes match the redacted stream"
        (String.length payload) publication.compared_output_bytes;
      check_fields ~base_path ~payload publication.Publish.fields)

let blob_bytes ~base_path field fields =
  match List.assoc_opt field fields with
  | None -> Alcotest.failf "%s is missing" field
  | Some reference ->
    let sha256 =
      Yojson.Safe.Util.(reference |> member "_blob" |> member "sha256" |> to_string)
    in
    (match Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
             ~sha256:(Result.get_ok (Agent_core_sha256.of_hex sha256)) with
     | Ok (Some bytes) -> bytes
     | Ok None -> Alcotest.failf "%s names a blob the store does not hold" field
     | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error))

let redirect_stdout ~destination files =
  let module E = Masc_exec in
  let target = E.Redirect_scope.on_this_host (E.Path_scope.of_raw destination) destination in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    E.Sandbox_target.Ran
      { status = Unix.WEXITED 17; output_files = Some files
      ; stdout = "stdout preview"; stderr = "stderr preview" }
  in
  let result = E.Exec_dispatch.dispatch_simple
      { bin = Result.get_ok (E.Exec_program.of_string "cat"); args = []; env = []; cwd = None
      ; sandbox = E.Sandbox_target.docker ~image:"fixture" ~runner ()
      ; redirects = [E.Redirect_scope.File {fd=1; target; mode=Write}] }
  in
  Alcotest.(check bool) "program status survives redirect" true
    (result.status = Unix.WEXITED 17);
  match result.output_files with
  | Some files -> files
  | None -> Alcotest.fail "lost the stderr source"

let test_redirected_stream_is_not_published_twice () =
  with_process_output (fun ~base_path ~redaction ~stdout_path ~stderr_path files ->
    let destination = Filename.concat base_path "redirected" in
    let files = redirect_stdout ~destination files in
    let publish placement =
      match Publish.publish ~placement ~base_path ~redaction files with
      | Ok publication -> publication
      | Error error -> Alcotest.fail (Publish.error_to_string error)
    in
    let inline = publish (Publish.Inline_when_at_most default_ceiling) in
    Alcotest.(check bool) "only the remaining stream goes inline" true
      (List.assoc_opt "output" inline.fields = Some (`String stderr));
    let stored = publish Publish.Stored in
    Alcotest.(check string) "complete stderr artifact" stderr
      (blob_bytes ~base_path "stderr_artifact" stored.fields);
    Alcotest.(check string) "no second stdout copy" ""
      (blob_bytes ~base_path "stdout_artifact" stored.fields);
    Alcotest.(check string) "combined artifact excludes redirected data" stderr
      (blob_bytes ~base_path "output_artifact" stored.fields);
    stored.release_sources ();
    Alcotest.(check bool) "both original files released" false
      (Sys.file_exists stdout_path || Sys.file_exists stderr_path);
    Alcotest.(check string) "release preserves the destination" stdout
      (In_channel.with_open_bin destination In_channel.input_all))

(* The child can emit binary bytes or byte-cut UTF-8 even under the inline
   ceiling. Its result must cross JSON transport without losing the evidence. *)
let test_non_utf8_child_output_is_preserved () =
  let stdout = "한글 intact\n" ^ "\x89PNG\r\n\x1a\n" in
  let stderr = "cut Korean: \xed\x95" in
  with_process_output ~stdout ~stderr ~pool:true (fun ~base_path ~redaction ~stdout_path:_ ~stderr_path:_ files ->
    match Publish.publish ~placement:(Publish.Inline_when_at_most default_ceiling) ~base_path ~redaction files with
    | Error error -> Alcotest.fail (Publish.error_to_string error)
    | Ok publication ->
      let fields = publication.Publish.fields in
      let wire = Yojson.Safe.to_string (`Assoc fields) in
      Alcotest.(check bool) "JSON transport contains only valid UTF-8" true
        (String_util.is_valid_utf8 wire);
      ignore (Yojson.Safe.from_string wire);
      Alcotest.(check bool) "binary output is not misrepresented as inline text" false
        (List.mem_assoc "output" fields);
      Alcotest.(check string) "combined bytes remain available" (stdout ^ stderr)
        (blob_bytes ~base_path "output_artifact" fields);
      Alcotest.(check string) "stdout remains byte-identical" stdout
        (blob_bytes ~base_path "stdout_artifact" fields);
      Alcotest.(check string) "stderr retains its partial character" stderr
        (blob_bytes ~base_path "stderr_artifact" fields);
      publication.release_sources ())

let test_worker_publication_preserves_secret_snapshot () =
  let secret = "publication-exact-secret-value" in
  with_process_output ~stdout:(secret ^ "\n") ~stderr:(secret ^ "\n")
    ~pool:true ~secret (fun ~base_path ~redaction ~stdout_path:_ ~stderr_path:_ files ->
      Alcotest.(check string) "caller has already matched the snapshot"
        "[REDACTED]" (Redaction.redact_text redaction secret);
      match Publish.publish ~placement:(Publish.Inline_when_at_most 0) ~base_path ~redaction files with
      | Error error -> Alcotest.fail (Publish.error_to_string error)
      | Ok publication ->
        let fields = publication.Publish.fields in
        Alcotest.(check string) "worker redacts both captured streams"
          "[REDACTED]\n[REDACTED]\n"
          (blob_bytes ~base_path "output_artifact" fields);
        Alcotest.(check string) "caller snapshot remains usable"
          "[REDACTED]" (Redaction.redact_text redaction secret);
        publication.release_sources ())

let test_claude_lane_returns_20000_bytes_inline () =
  publish_payload ~lane:claude_lane 20_000 (fun ~base_path:_ ~payload fields ->
    Alcotest.(check bool) "20,000 bytes come back inline on the Claude Code lane" true
      (List.assoc_opt "output" fields = Some (`String payload));
    Alcotest.(check bool) "nothing was stored as a blob" false
      (List.mem_assoc "output_artifact" fields))

let test_claude_lane_stores_40000_bytes_byte_identical () =
  publish_payload ~lane:claude_lane 40_000 (fun ~base_path ~payload fields ->
    Alcotest.(check bool) "40,000 bytes are not inlined" false
      (List.mem_assoc "output" fields);
    Alcotest.(check string) "the stored output blob is the child's bytes" payload
      (blob_bytes ~base_path "output_artifact" fields);
    Alcotest.(check string) "the stored stdout blob is the child's bytes" payload
      (blob_bytes ~base_path "stdout_artifact" fields))

(* #55433: Execute publishes with [Inline_when_at_most] first and, when the
   result that would carry the output does not fit its lane, publishes the
   same files again with [Stored]. The first publication stored nothing and
   left the sources; the second stores the bytes the first returned, and one
   release removes the sources both read. *)
let test_the_same_files_publish_again_as_stored () =
  with_process_output (fun ~base_path ~redaction ~stdout_path ~stderr_path files ->
    let publish placement =
      match Publish.publish ~placement ~base_path ~redaction files with
      | Ok publication -> publication
      | Error error -> Alcotest.fail (Publish.error_to_string error)
    in
    let inline = publish (Publish.Inline_when_at_most default_ceiling) in
    Alcotest.(check bool) "the first publication returns the output inline" true
      (inline.placed = Publish.Returned_inline);
    Alcotest.(check bool) "the output it returns is both streams" true
      (List.assoc_opt "output" inline.fields = Some (`String (stdout ^ stderr)));
    Alcotest.(check bool) "its sources remain for a second publication" true
      (Sys.file_exists stdout_path && Sys.file_exists stderr_path);
    let stored = publish Publish.Stored in
    Alcotest.(check bool) "the second publication stores the output" true
      (stored.placed = Publish.Stored_as_artifacts);
    Alcotest.(check bool) "a stored output is not also inline" false
      (List.mem_assoc "output" stored.fields);
    Alcotest.(check string) "the stored output is the bytes the first returned"
      (stdout ^ stderr) (blob_bytes ~base_path "output_artifact" stored.fields);
    Alcotest.(check string) "stdout is stored as the child wrote it" stdout
      (blob_bytes ~base_path "stdout_artifact" stored.fields);
    Alcotest.(check string) "stderr is stored as the child wrote it" stderr
      (blob_bytes ~base_path "stderr_artifact" stored.fields);
    stored.release_sources ();
    Alcotest.(check bool) "one release removes the sources both read" false
      (Sys.file_exists stdout_path || Sys.file_exists stderr_path))

let preview_of field fields =
  match List.assoc_opt field fields with
  | None -> Alcotest.failf "%s is missing" field
  | Some reference -> Yojson.Safe.Util.(reference |> member "_blob" |> member "preview" |> to_string)
;;

let sha256_of field fields =
  match List.assoc_opt field fields with
  | None -> Alcotest.failf "%s is missing" field
  | Some reference -> Yojson.Safe.Util.(reference |> member "_blob" |> member "sha256" |> to_string)
;;

(* With stderr empty, stdout is the same bytes as the combined output. Its
   reference has the output's address and does not repeat the 4 KiB preview:
   the result a model receives stays about half the size. *)
let test_a_stream_equal_to_the_output_carries_no_second_preview () =
  publish_payload ~lane:claude_lane 40_000 (fun ~base_path:_ ~payload:_ fields ->
    Alcotest.(check bool) "the output keeps its preview" true
      (String.length (preview_of "output_artifact" fields) > 0);
    Alcotest.(check string) "stdout has the output's address"
      (sha256_of "output_artifact" fields) (sha256_of "stdout_artifact" fields);
    Alcotest.(check string) "stdout does not repeat the preview" ""
      (preview_of "stdout_artifact" fields))

(* When both streams have bytes, neither is the combined output, and each
   reference keeps its own preview. *)
let test_two_streams_keep_their_own_previews () =
  let store_dir = Filename.temp_file "stream-artifact-fields-" "" in
  Sys.remove store_dir;
  Unix.mkdir store_dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree store_dir) @@ fun () ->
  let store = Tool_blob_store.create ~base_path:store_dir in
  let put bytes = Tool_blob_store.put_durable store ~bytes ~mime:"text/plain" in
  let fields =
    Publish.stream_artifact_fields
      ~output:(put "standard output\nstandard error\n")
      ~stdout:(put "standard output\n")
      ~stderr:(put "standard error\n")
  in
  Alcotest.(check bool) "stdout keeps its preview" true
    (String.length (preview_of "stdout_artifact" fields) > 0);
  Alcotest.(check bool) "stderr keeps its preview" true
    (String.length (preview_of "stderr_artifact" fields) > 0)

let test_stderr_only_large_output_shares_output_blob () =
  let body = payload 40_000 in
  with_process_output ~stdout:"" ~stderr:body
    (fun ~base_path ~redaction ~stdout_path:_ ~stderr_path:_ files ->
      match Publish.publish
              ~placement:(Publish.Inline_when_at_most (lane_ceiling claude_lane))
              ~base_path ~redaction files with
      | Error error -> Alcotest.fail (Publish.error_to_string error)
      | Ok publication ->
        let fields = publication.Publish.fields in
        Alcotest.(check bool) "output keeps its preview" true
          (String.length (preview_of "output_artifact" fields) > 0);
        Alcotest.(check string) "stderr has the output's address"
          (sha256_of "output_artifact" fields) (sha256_of "stderr_artifact" fields);
        Alcotest.(check string) "stderr does not repeat the preview" ""
          (preview_of "stderr_artifact" fields);
        Alcotest.(check string) "stored output matches stderr bytes" body
          (blob_bytes ~base_path "output_artifact" fields);
        Alcotest.(check string) "stored stdout is empty" ""
          (blob_bytes ~base_path "stdout_artifact" fields);
        publication.release_sources ())

let test_empty_streams_stored_share_empty_blob () =
  with_process_output ~stdout:"" ~stderr:""
    (fun ~base_path ~redaction ~stdout_path:_ ~stderr_path:_ files ->
      match Publish.publish ~placement:Publish.Stored ~base_path ~redaction files with
      | Error error -> Alcotest.fail (Publish.error_to_string error)
      | Ok publication ->
        let fields = publication.Publish.fields in
        let out_sha = sha256_of "output_artifact" fields in
        Alcotest.(check string) "stdout shares empty blob digest" out_sha
          (sha256_of "stdout_artifact" fields);
        Alcotest.(check string) "stderr shares empty blob digest" out_sha
          (sha256_of "stderr_artifact" fields);
        Alcotest.(check string) "empty output preview is empty" ""
          (preview_of "output_artifact" fields);
        Alcotest.(check string) "empty output blob holds zero bytes" ""
          (blob_bytes ~base_path "output_artifact" fields);
        publication.release_sources ())

let test_narrow_lanes_still_store_20000_bytes () =
  List.iter
    (fun (name, lane) ->
      publish_payload ~lane 20_000 (fun ~base_path ~payload fields ->
        Alcotest.(check bool) (name ^ " does not inline 20,000 bytes") false
          (List.mem_assoc "output" fields);
        Alcotest.(check string) (name ^ " stores the child's bytes") payload
          (blob_bytes ~base_path "output_artifact" fields)))
    [ "Codex", codex_lane ]

let test_capture_limits_preserve_only_complete_streams () =
  let root = Filename.temp_dir "capture-limit-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun _env ->
      let (), files = Capture.with_capture ~stdout_limit:3 ~stderr_limit:2
          ~capture_dir:(Filename.concat root "streams") (fun capture ->
        Capture.append capture ~stream:Capture.Stdout "ab";
        Capture.append capture ~stream:Capture.Stdout "c";
        Capture.append capture ~stream:Capture.Stderr "xy";
        Capture.append capture ~stream:Capture.Stderr "z";
        Capture.end_of_stream capture ~stream:Capture.Stdout;
        Capture.end_of_stream capture ~stream:Capture.Stderr) in
      let stdout_path = complete_path "abc" files.stdout in
      Alcotest.(check string) "exact limit reaches EOF byte-for-byte" "abc"
        (In_channel.with_open_bin stdout_path In_channel.input_all);
      match files.stderr with
      | Capture.Capture_failed { path = Some path; limit_exceeded = true; _ } ->
        Alcotest.(check bool) "over-limit file never exceeds its limit" true
          ((Unix.stat path).st_size <= 2)
      | Capture.Capture_failed _ -> Alcotest.fail "limit lost its typed failure or owned file"
      | Capture.Complete_file _ | Capture.Redirected_file _ | Capture.Incomplete_file _ ->
        Alcotest.fail "over-limit stream was reported as complete or merely incomplete"))

let test_a_run_that_raises_leaves_no_output_file () =
  let root = Filename.temp_dir "capture-raise-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun _env ->
      Alcotest.check_raises "the caller's exception comes through" Exit (fun () ->
        ignore
          (Capture.with_capture ~capture_dir:root (fun capture ->
             Capture.append capture ~stream:Capture.Stdout "not yet redacted";
             raise Exit)
           : unit * Capture.files));
      Alcotest.(check (array string)) "no file is left" [||] (Sys.readdir root)))

(* Neither the child streams nor the fixture configuration exceed one
   KiB. The redaction or concatenation alone takes a file over the limit. *)
let publication_limit_probe which =
  let check ~base_path ~redaction ~stdout_path ~stderr_path files =
    let files =
      if which = "redaction" then
        redirect_stdout ~destination:(Filename.concat base_path "delivered") files
      else files
    in
    match Publish.publish ~placement:(Publish.Inline_when_at_most default_ceiling)
            ~base_path ~redaction files with
    | Error (Publish.Persistence_failed _) ->
      if not (Sys.file_exists stdout_path && Sys.file_exists stderr_path) then
        failwith "failed publication released the original streams"
    | Error _ | Ok _ -> failwith "expected the temporary file write to fail"
  in
  if which = "redaction" then
    let secret = "fixture8" in
    let stderr = String.concat "" (List.init 100 (fun _ -> secret ^ "\n")) in
    with_process_output ~secret ~stderr check
  else
    with_process_output ~stdout:(String.make 600 'a') ~stderr:(String.make 600 'b') check

let test_publication_respects_inherited_limit which () =
  let argv = [| "bash"; "-c"
              ; {|set +o posix && builtin ulimit -c 0 && builtin ulimit -S -f 1 && exec "$1" --publication-size-probe "$2"|}
              ; "probe"; Unix.realpath Sys.executable_name; which |] in
  let output = Unix.openfile Filename.null [Unix.O_WRONLY; Unix.O_CLOEXEC] 0 in
  let pid = Fun.protect ~finally:(fun () -> Unix.close output)
    (fun () -> Unix.create_process "/bin/bash" argv Unix.stdin output output) in
  let rec wait () =
    try snd (Unix.waitpid [] pid)
    with Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
  in
  let status = wait () in
  Alcotest.(check bool) (which ^ " reports an ordinary persistence error, "
    ^ Process_exit_text.label status) true (status = Unix.WEXITED 0)

let () =
  (match Sys.argv with
   | [|_; "--publication-size-probe"; which|] -> publication_limit_probe which; exit 0
   | _ -> ());
  Alcotest.run "Keeper Execute output publication"
    [ "actual child output",
      [ Alcotest.test_case "stale EOF source cannot become complete output" `Quick
          test_changed_eof_source_is_not_published
      ; Alcotest.test_case "publication waits for the caller to release sources" `Quick
          test_publication_retains_sources_until_release
      ; Alcotest.test_case "redirected bytes stay out of inline and stored output" `Quick
          test_redirected_stream_is_not_published_twice
      ; Alcotest.test_case "redaction respects the inherited file limit" `Quick
          (test_publication_respects_inherited_limit "redaction")
      ; Alcotest.test_case "combined output respects the inherited file limit" `Quick
          (test_publication_respects_inherited_limit "combined")
      ; Alcotest.test_case "the same files publish again as stored" `Quick
          test_the_same_files_publish_again_as_stored
      ; Alcotest.test_case "worker publication preserves captured secret values" `Quick
          test_worker_publication_preserves_secret_snapshot
      ; Alcotest.test_case "non-UTF-8 child output survives JSON transport" `Quick
          test_non_utf8_child_output_is_preserved
      ; Alcotest.test_case "a run that raises leaves no output file" `Quick
          test_a_run_that_raises_leaves_no_output_file
      ; Alcotest.test_case "capture limits retain only complete streams" `Quick
          test_capture_limits_preserve_only_complete_streams
      ]
    ; "lane ceiling",
      [ Alcotest.test_case "Claude Code lane returns 20,000 bytes inline" `Quick
          test_claude_lane_returns_20000_bytes_inline
      ; Alcotest.test_case "Claude Code lane stores 40,000 bytes byte-identical" `Quick
          test_claude_lane_stores_40000_bytes_byte_identical
      ; Alcotest.test_case "a stream equal to the output carries no second preview" `Quick
          test_a_stream_equal_to_the_output_carries_no_second_preview
      ; Alcotest.test_case "stderr-only large output shares the output blob" `Quick
          test_stderr_only_large_output_shares_output_blob
      ; Alcotest.test_case "empty streams stored share the empty blob" `Quick
          test_empty_streams_stored_share_empty_blob
      ; Alcotest.test_case "two streams keep their own previews" `Quick
          test_two_streams_keep_their_own_previews
      ; Alcotest.test_case "the Codex lane still stores 20,000 bytes" `Quick
          test_narrow_lanes_still_store_20000_bytes
      ]
    ]
