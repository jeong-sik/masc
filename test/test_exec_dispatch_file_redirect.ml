(* Dispatch is where a redirect stops being a description and becomes bytes on
   disk. Every case here runs a real command through the real IR and then reads
   the file back. *)

module E = Masc_exec

let temp_dir =
  Filename.concat (Filename.get_temp_dir_name ()) "masc-dispatch-file-redirect"
;;

let path name = Filename.concat temp_dir name

let read_file p =
  let ic = open_in_bin p in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let write_file p contents =
  let oc = open_out_bin p in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc contents)
;;

let remove_if_present p = if Sys.file_exists p then Sys.remove p

let lit s = E.Shell_ir.Lit (s, E.Shell_ir.default_meta)

let bin name =
  match E.Exec_program.of_string name with
  | Ok bin -> bin
  | Error (`Unknown raw) -> Alcotest.failf "unknown exec program: %s" raw
;;

let target p =
  E.Redirect_scope.In_command_namespace (E.Path_scope.of_raw p)
;;

let host_target p =
  E.Redirect_scope.on_this_host (E.Path_scope.of_raw p) p

let simple ?(redirects = []) ?sandbox executable args =
  { E.Shell_ir.bin = bin executable
  ; args = List.map lit args
  ; env = []
  ; cwd = None
  ; redirects
  ; sandbox = Option.value sandbox ~default:(E.Sandbox_target.host ())
  }
;;

let with_runtime f =
  Eio_main.run @@ fun env ->
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.fs env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  f ()
;;

let dispatch s = E.Exec_dispatch.dispatch (E.Shell_ir.Simple s)

let exited_zero (r : E.Exec_dispatch.dispatch_result) =
  match r.status with
  | Unix.WEXITED 0 -> true
  | _ -> false
;;

let test_stdout_lands_on_disk () =
  with_runtime (fun () ->
    let out = path "dispatch-out.txt" in
    remove_if_present out;
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1; target = target out; mode = E.Redirect_scope.Write }
          ]
        "printf"
        [ "hello" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "the command ran" true (exited_zero result);
    Alcotest.(check string) "the bytes did not come back" "" result.stdout;
    Alcotest.(check string) "the bytes are on disk" "hello" (read_file out))
;;

let test_append_adds_to_the_file () =
  with_runtime (fun () ->
    let out = path "dispatch-append.txt" in
    write_file out "kept ";
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1; target = target out; mode = E.Redirect_scope.Append }
          ]
        "printf"
        [ "added" ]
    in
    let _ = dispatch s in
    Alcotest.(check string) "append kept what was there" "kept added" (read_file out))
;;

(* Reading nothing is the most innocuous redirect there is, and it used to be
   refused because the discard shortcut was wired only to the write side. *)
let test_stdin_from_dev_null_runs () =
  with_runtime (fun () ->
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 0
              ; target = E.Redirect_scope.In_command_namespace (E.Path_scope.of_raw "/dev/null")
              ; mode = E.Redirect_scope.Read
              }
          ]
        "cat"
        []
    in
    let result = dispatch s in
    Alcotest.(check bool) "cat ran" true (exited_zero result);
    Alcotest.(check string) "and read nothing" "" result.stdout)
;;

let test_stdin_reads_a_real_file () =
  with_runtime (fun () ->
    let input = path "dispatch-in.txt" in
    write_file input "from disk\n";
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 0; target = target input; mode = E.Redirect_scope.Read }
          ]
        "cat"
        []
    in
    let result = dispatch s in
    Alcotest.(check string) "cat read the file" "from disk\n" result.stdout)
;;

(* Commands with no file redirect must take exactly the plumbing they took
   before, so this pins the unchanged path rather than trusting it. *)
let test_discard_still_drops_without_touching_a_file () =
  with_runtime (fun () ->
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1
              ; target = E.Redirect_scope.In_command_namespace (E.Path_scope.of_raw "/dev/null")
              ; mode = E.Redirect_scope.Write
              }
          ]
        "printf"
        [ "dropped" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "the command ran" true (exited_zero result);
    Alcotest.(check string) "and its output went nowhere" "" result.stdout)
;;

let test_unopenable_target_does_not_claim_the_command_ran () =
  with_runtime (fun () ->
    let out = Filename.concat (path "no-such-directory") "out.txt" in
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1; target = target out; mode = E.Redirect_scope.Write }
          ]
        "printf"
        [ "hello" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "it did not report success" false (exited_zero result);
    Alcotest.(check bool)
      "and it says which path"
      true
      (Astring.String.is_infix ~affix:"out.txt" result.stderr))
;;

let test_ssh_redirect_is_named_and_never_opens_host_file () =
  with_runtime (fun () ->
    let out = path "ssh-must-not-open.txt" in
    remove_if_present out;
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_
        ~env:_ ~cwd:_ =
      E.Sandbox_target.Ran { output_files = None; status = Unix.WEXITED 0; stdout = "remote"; stderr = "" }
    in
    let endpoint : E.Sandbox_target.ssh_endpoint =
      { name = "fixture"
      ; host = "fixture.invalid"
      ; user = "masc"
      ; port = 22
      ; identity_file = "/key"
      ; known_hosts_file = "/known-hosts"
      ; remote_root = "/srv/masc/playground"
      ; workspace_root = "/srv/masc/playground/keeper"
      ; connect_timeout_sec = 1
      ; env_allowlist = []
      ; allowed_paths = []
      }
    in
    let sandbox = E.Sandbox_target.ssh ~endpoint ~runner () in
    let s =
      simple ~sandbox
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1; target = target out; mode = E.Redirect_scope.Write }
          ]
        "printf" [ "hello" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "command did not report success" false (exited_zero result);
    Alcotest.(check bool) "named remote redirect error" true
      (Astring.String.is_infix ~affix:"remote_ssh_redirect_unavailable" result.stderr);
    Alcotest.(check bool) "host file was not opened" false (Sys.file_exists out))
;;

(* A relative target resolves against the command's cwd. Without one, the
   child runs at the filesystem root while this process sits somewhere else,
   so the same string names two different files. *)
let test_relative_target_without_a_cwd_is_refused () =
  with_runtime (fun () ->
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1
              ; target =
                  E.Redirect_scope.In_command_namespace
                    (E.Path_scope.of_raw "relative-out.txt")
              ; mode = E.Redirect_scope.Write
              }
          ]
        "printf"
        [ "hello" ]
    in
    let result = dispatch { s with cwd = None } in
    Alcotest.(check bool) "it did not report success" false (exited_zero result);
    Alcotest.(check bool)
      "and it says a cwd is missing"
      true
      (Astring.String.is_infix ~affix:"cwd" result.stderr))
;;

let pipeline stages = E.Exec_dispatch.dispatch (E.Shell_ir.Pipeline stages)

(* A stage naming a file used to knock the whole pipeline off real process
   pipes and onto a buffered chain that runs each stage to completion in turn.
   `yes` only stops when its reader closes, so that chain never returned. This
   finishing at all is the assertion. *)
let test_a_stage_redirect_keeps_real_pipes () =
  with_runtime (fun () ->
    let out = path "pipeline-out.txt" in
    remove_if_present out;
    let result =
      pipeline
        [ E.Shell_ir.Simple (simple "yes" [ "line" ])
        ; E.Shell_ir.Simple
            (simple
               ~redirects:
                 [ E.Redirect_scope.File
                     { fd = 1; target = target out; mode = E.Redirect_scope.Write }
                 ]
               "head"
               [ "-1" ])
        ]
    in
    ignore result;
    Alcotest.(check string) "the last stage wrote the file" "line\n" (read_file out))
;;

let test_pipeline_input_origin () =
  with_runtime (fun () ->
    let open E in
    let merge = Redirect_scope.Fd_to_fd { src = 2; dst = 1 } in
    let input = path "pipeline-input.txt" in
    write_file input "from disk";
    let file = Redirect_scope.File { fd = 0; target = target input; mode = Read } in
    let cat redirects = Shell_ir.Simple (simple ~redirects "cat" []) in
    let run redirects expected =
      let chunks = Buffer.create 32 in
      let on_output_chunk = function
        | `Stdout bytes -> Buffer.add_string chunks bytes
        | `Stderr _ -> ()
      in
      let result = Exec_dispatch.dispatch_pipeline ~stdin_content:"from caller\x00"
        ~on_output_chunk [cat redirects; cat []; cat []] in
      Alcotest.(check bool) "pipeline succeeded" true (exited_zero result);
      Alcotest.(check string) "first stage receives the selected input" expected result.stdout;
      Alcotest.(check string) "only the final stdout reaches the callback" expected
        (Buffer.contents chunks)
    in
    List.iter (fun rest ->
        run rest "from caller\x00";
        run (file :: rest) "from disk";
        run (Redirect_scope.Literal {bytes = ""} :: rest) "")
      [ []; [merge] ])
;;

let test_pipeline_still_pipes_without_a_redirect () =
  with_runtime (fun () ->
    let result =
      pipeline
        [ E.Shell_ir.Simple (simple "printf" [ "a\nb\nc\n" ])
        ; E.Shell_ir.Simple (simple "head" [ "-2" ])
        ]
    in
    Alcotest.(check string) "the pipe still carries bytes" "a\nb\n" result.stdout)
;;

let sequence head tail = E.Exec_dispatch.dispatch (E.Shell_ir.Sequence { head; tail })

let ok argv = E.Shell_ir.Simple (simple "true" argv)
let fails = E.Shell_ir.Simple (simple "false" [])
let says text = E.Shell_ir.Simple (simple "printf" [ text ])

(* `a && b` runs b only when a exited zero. Keepers write this today as a
   literal argv token, where no shell reads it and the second command never
   runs at all. *)
let test_and_runs_the_next_command_after_success () =
  with_runtime (fun () ->
    let result = sequence (ok []) [ E.Shell_ir.And_if, says "ran" ] in
    Alcotest.(check string) "the guarded command ran" "ran" result.stdout)
;;

let test_and_skips_the_next_command_after_failure () =
  with_runtime (fun () ->
    let result = sequence fails [ E.Shell_ir.And_if, says "ran" ] in
    Alcotest.(check string) "the guarded command did not run" "" result.stdout;
    Alcotest.(check bool) "and the failure is the outcome" false (exited_zero result))
;;

let test_or_runs_the_next_command_after_failure () =
  with_runtime (fun () ->
    let result = sequence fails [ E.Shell_ir.Or_if, says "recovered" ] in
    Alcotest.(check string) "the fallback ran" "recovered" result.stdout;
    Alcotest.(check bool) "and its success is the outcome" true (exited_zero result))
;;

(* Each guard reads whatever ran last, so a run of them goes left to right
   with no precedence of its own: `false || printf a && printf b` runs both. *)
let test_guards_read_whatever_ran_last () =
  with_runtime (fun () ->
    let result =
      sequence fails [ E.Shell_ir.Or_if, says "a"; E.Shell_ir.And_if, says "b" ]
    in
    Alcotest.(check string) "both continuations ran, in order" "ab" result.stdout)
;;

(* The fd merge joins two capture buffers after the run, so it groups by
   stream instead of by time. A real dup2 would give "err\nout\n" here. This
   pins the behaviour the schema now states, so a later move to real
   descriptors has to update both together. *)
let test_fd_merge_groups_by_stream_not_by_time () =
  with_runtime (fun () ->
    let s =
      simple
        ~redirects:
          [ E.Redirect_scope.Fd_to_fd { src = 2; dst = 1 } ]
        "sh"
        [ "-c"; "echo err >&2; sleep 0.2; echo out" ]
    in
    let result = dispatch s in
    Alcotest.(check string) "grouped by stream" "out\nerr\n" result.stdout;
    Alcotest.(check string) "and nothing is left on stderr" "" result.stderr)
;;

let docker_sandbox () =
  E.Sandbox_target.docker
    ~image:"redirect-image"
    ~runner:(fun ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ ->
      Alcotest.fail "the runner must not be reached when the target is unresolved")
    ()
;;

(* A sandboxed stage names paths as the sandbox sees them. Opening one of
   those here would hit whatever this host happens to have at that path, so
   an untranslated target is refused and the command does not run. *)
let test_sandboxed_stage_refuses_an_untranslated_target () =
  with_runtime (fun () ->
    let s =
      simple
        ~sandbox:(docker_sandbox ())
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1
              ; target = target (path "sandbox-out.txt")
              ; mode = E.Redirect_scope.Write
              }
          ]
        "printf"
        [ "hello" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "it did not report success" false (exited_zero result);
    Alcotest.(check bool)
      "and it says the path is the sandbox's"
      true
      (Astring.String.is_infix ~affix:"sandbox" result.stderr))
;;

(* Once a layer that knows the mounts has resolved it, the same stage writes
   the file, because the path now names something on this filesystem. *)
let test_sandboxed_stage_writes_a_resolved_target () =
  with_runtime (fun () ->
    let out = path "sandbox-resolved.txt" in
    remove_if_present out;
    let ran = ref false in
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
      ran := true;
      E.Sandbox_target.Ran
        { output_files = None; status = Unix.WEXITED 0; stdout = "from the container"; stderr = "" }
    in
    let s =
      simple
        ~sandbox:(E.Sandbox_target.docker ~image:"redirect-image" ~runner ())
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 1; target = host_target out; mode = E.Redirect_scope.Write }
          ]
        "printf"
        [ "hello" ]
    in
    let result = dispatch s in
    Alcotest.(check bool) "the stage was not refused" true !ran;
    Alcotest.(check string) "the bytes did not come back" "" result.stdout;
    Alcotest.(check string) "they are in the file" "from the container" (read_file out))
;;

let test_redirect_error_keeps_deadline_and_does_not_replay () =
  with_runtime @@ fun () ->
  let failure = E.Sandbox_target.Runner_deadline Timeout_origin.Command in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    E.Sandbox_target.Transport_failed
      { failure; reason = "deadline"; stdout = "written"; stderr = "diagnostic"
      ; output_files = None }
  in
  let output = path "deadline-output" in
  let redirect fd path =
    E.Redirect_scope.File {fd; target = host_target path; mode = Write}
  in
  let s =
    simple ~sandbox:(E.Sandbox_target.docker ~image:"fixture" ~runner ())
      ~redirects:[redirect 1 output; redirect 2 temp_dir] "cat" []
  in
  let observed = Buffer.create 16 in
  let result = E.Exec_dispatch.dispatch_observed
    ~on_output_chunk:(function `Stdout text -> Buffer.add_string observed text | `Stderr _ -> ())
    (E.Shell_ir.Simple s)
  in
  remove_if_present output;
  Alcotest.(check bool) "original deadline" true
    (result.status = E.Exec_dispatch.Transport_failure failure);
  Alcotest.(check string) "no replay in the result" "" result.stdout;
  Alcotest.(check string) "no replay to the consumer" "" (Buffer.contents observed);
  Alcotest.(check bool) "redirect diagnostic" true (result.stderr <> "")
;;

let captured_bytes () =
  String.init (Sys.io_buffer_size + 1) (fun i -> Char.chr (i land 255))
;;

let with_captured_redirect ?(stderr = "report") f =
  with_runtime (fun () ->
    let module Capture = Process_output_capture in
    let dir = Filename.temp_dir ~temp_dir "captured-" "" in
    Fun.protect ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
      Unix.rmdir dir) @@ fun () ->
    let output = Filename.concat dir "output" in
    let diagnostic = Filename.concat dir "diagnostic" in
    let bytes = captured_bytes () in
    let (), files =
      Capture.with_capture ~capture_dir:dir (fun capture ->
        Capture.append capture ~stream:Stdout bytes;
        Capture.append capture ~stream:Stderr stderr;
        Capture.end_of_stream capture ~stream:Stdout;
        Capture.end_of_stream capture ~stream:Stderr)
    in
    let run ?(files = files) ?(mode = E.Redirect_scope.Write) ?(both = false)
        ?(err_mode = mode) ?(err_path = diagnostic) () =
      let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
        E.Sandbox_target.Ran
          { output_files = Some files; status = Unix.WEXITED 0
          ; stdout = "preview"; stderr }
      in
      let sink fd path mode = E.Redirect_scope.File {fd; target = host_target path; mode} in
      let redirects = sink 1 output mode :: (if both then [sink 2 err_path err_mode] else []) in
      dispatch (simple ~sandbox:(E.Sandbox_target.docker ~image:"fixture" ~runner ())
        ~redirects "cat" [])
    in
    f ~run ~files ~output ~diagnostic ~bytes)
;;

let test_redirect_uses_eof_bytes () =
  with_captured_redirect @@ fun ~run ~files:_ ~output ~diagnostic:_ ~bytes ->
  let result = run () in
  Alcotest.(check bool) "redirect completed" true (exited_zero result);
  Alcotest.(check bool) "exact binary stream" true (read_file output = bytes);
  Alcotest.(check string) "stdout left the response" "" result.stdout;
  Alcotest.(check string) "stderr remains" "report" result.stderr;
  let append = run ~mode:E.Redirect_scope.Append () in
  Alcotest.(check bool) "append completed" true (exited_zero append);
  Alcotest.(check bool) "appended the full stream once" true (read_file output = bytes ^ bytes)
;;

let test_redirect_checks_both_streams_before_writing () =
  with_captured_redirect @@ fun ~run ~files ~output ~diagnostic ~bytes:_ ->
  let module Capture = Process_output_capture in
  let path, byte_length = match files.Capture.stderr with
    | Capture.Complete_file {path; byte_length} -> path, byte_length
    | _ -> Alcotest.fail "missing fixture receipt" in
  write_file output "first";
  write_file diagnostic "second";
  List.iter (fun stderr ->
    let result = run ~files:{files with stderr} ~both:true () in
    Alcotest.(check bool) "invalid source refused" false (exited_zero result);
    Alcotest.(check string) "first untouched" "first" (read_file output);
    Alcotest.(check string) "second untouched" "second" (read_file diagnostic))
    [ Capture.Incomplete_file {path; byte_length}
    ; Capture.Capture_failed {path = Some path; message = "capture incomplete"; limit_exceeded = true}
    ; Capture.Complete_file {path; byte_length = byte_length + 1} ]
;;

let test_aliases_are_truncated_before_either_transfer () =
  with_captured_redirect ~stderr:"" @@ fun ~run ~files:_ ~output ~diagnostic ~bytes ->
  write_file output "old";
  Unix.link output diagnostic;
  let result = run ~both:true () in
  Alcotest.(check bool) "two writes completed" true (exited_zero result);
  Alcotest.(check bool) "empty diagnostic did not erase stdout" true
    (read_file diagnostic = bytes)
;;

(* Use a real child that flushes stdout first. A sandbox receives separate
   streams and can only reproduce this ordering, not arbitrary interleaving. *)
let test_alias_offsets_match_host () =
  with_captured_redirect ~stderr:"XY" @@ fun ~run ~files:_ ~output ~diagnostic ~bytes ->
  let open E.Redirect_scope in
  write_file output "old";
  Unix.link output diagnostic;
  let dest path mode = Process_eio.Written_to {path; append = mode = Append} in
  let overwritten = "XY" ^ String.sub bytes 2 (String.length bytes - 2) in
  List.iter (fun err_path ->
    List.iter (fun (mode, err_mode, expected) ->
      write_file output "old";
      (match Process_eio.run_argv_with_redirects ~stdin:Plumbed
          ~stdout:(dest output mode) ~stderr:(dest err_path err_mode)
          [Unix.realpath Sys.executable_name; "--alias-ordered-writes"] with
       | Ok (Unix.WEXITED 0, "", "") -> ()
       | Ok _ -> Alcotest.fail "host child did not write both files"
       | Error error -> Alcotest.fail error);
      let host = read_file output in
      Alcotest.(check bool) "independent open positions" true (host = expected);
      write_file output "old";
      let result = run ~both:true ~mode ~err_mode ~err_path () in
      Alcotest.(check bool) "captured pair delivered" true (exited_zero result);
      Alcotest.(check bool) "same bytes as host" true (read_file err_path = host))
      [ Write, Write, overwritten; Append, Write, overwritten
      ; Write, Append, bytes ^ "XY"; Append, Append, "old" ^ bytes ^ "XY" ])
    [output; diagnostic]
;;

let test_redirect_cannot_overwrite_a_capture () =
  with_captured_redirect @@ fun ~run ~files ~output ~diagnostic:_ ~bytes:_ ->
  let source = match files.Process_output_capture.stderr with
    | Process_output_capture.Complete_file {path; _} -> path
    | _ -> Alcotest.fail "missing fixture receipt" in
  Unix.link source output;
  let result = run () in
  Alcotest.(check bool) "alias of the other stream refused" false (exited_zero result);
  Alcotest.(check string) "capture intact" "report" (read_file source)
;;

let test_unavailable_runner_leaves_destination_alone () =
  with_runtime @@ fun () ->
  let out = path "unavailable-output" in
  write_file out "untouched";
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    E.Sandbox_target.Transport_failed
      {failure = Lane_unavailable; reason = "absent"; stdout = ""; stderr = "absent"
      ; output_files = None}
  in
  let result = dispatch (simple ~sandbox:(E.Sandbox_target.docker ~image:"fixture" ~runner ())
      ~redirects:[E.Redirect_scope.File {fd=1; target=host_target out; mode=Write}] "cat" [])
  in
  Alcotest.(check bool) "failure" false (exited_zero result);
  Alcotest.(check string) "no truncation" "untouched" (read_file out);
  remove_if_present out
;;

(* Run under Bash's one-KiB soft limit in a child only. An unchecked write
   beyond it could signal the entire process. *)
let redirect_limit_probe out =
  let invoke ?(path = out) ?also ?err_mode mode stdout =
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
      E.Sandbox_target.Ran { status = Unix.WEXITED 0; stdout; stderr = "d"; output_files = None }
    in
    let sink fd path mode = E.Redirect_scope.File {fd; target=host_target path; mode} in
    let redirects = sink 1 path mode ::
      (match also with None -> [] | Some target -> [sink 2 target (Option.value err_mode ~default:mode)]) in
    dispatch (simple ~sandbox:(E.Sandbox_target.docker ~image:"fixture" ~runner ())
        ~redirects "cat" [])
  in
  let open E.Redirect_scope in
  let full = "x" ^ String.make 1023 'a' in
  write_file out "x";
  if exited_zero (invoke Append (String.make 1023 'a'))
     && not (exited_zero (invoke Append "b"))
     && not (exited_zero (invoke Write (full ^ "c")))
     && read_file out = full
  then (
    let alias = out ^ ".second" in
    Unix.link out alias;
    (* A separate truncating fd writes at zero even when stdout reaches
       the limit. An append would exceed it and must fail before truncation. *)
    List.iter (fun mode ->
      if not (exited_zero (invoke ~also:alias ~err_mode:Write mode full))
         || read_file out <> "d" ^ String.make 1023 'a'
      then exit 4) [Write; Append];
    if exited_zero (invoke ~also:alias ~err_mode:Append Write full)
       || read_file out <> "d" ^ String.make 1023 'a'
    then exit 5;
    let almost = String.make 1023 'a' in
    write_file out almost;
    if exited_zero (invoke ~also:alias Append "1") || read_file out <> almost then exit 2;
    let first, second = Eio_main.run (fun _ ->
      Eio.Fiber.pair
        (fun () -> exited_zero (invoke Append "1"))
        (fun () -> exited_zero (invoke ~path:alias Append "2")))
    in
    if first = second || read_file out <> almost ^ (if first then "1" else "2")
    then exit 3
    else exit 0)
  else exit 1
;;

let test_redirect_respects_inherited_limit () =
  let out = Filename.temp_file ~temp_dir "extent-" "" in
  Fun.protect ~finally:(fun () ->
    remove_if_present out;
    remove_if_present (out ^ ".second")) @@ fun () ->
  let argv = [| "bash"; "-c"
              ; {|set +o posix && builtin ulimit -S -f 1 && exec "$1" --redirect-size-probe "$2"|}
              ; "probe"; Unix.realpath Sys.executable_name; out |] in
  let pid = Unix.create_process "/bin/bash" argv Unix.stdin Unix.stdout Unix.stderr in
  let rec wait () =
    try snd (Unix.waitpid [] pid)
    with Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
  in
  Alcotest.(check bool) "append fits once and both oversized writes leave it intact"
    true (wait () = Unix.WEXITED 0)
;;

let test_sandboxed_missing_stdin_redirect_fails_closed () =
  with_runtime (fun () ->
    let missing = path "does-not-exist-stdin.txt" in
    remove_if_present missing;
    let ran = ref false in
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
      ran := true;
      E.Sandbox_target.Ran
        { output_files = None; status = Unix.WEXITED 0; stdout = ""; stderr = "" }
    in
    let s =
      simple
        ~sandbox:(E.Sandbox_target.docker ~image:"redirect-image" ~runner ())
        ~redirects:
          [ E.Redirect_scope.File
              { fd = 0; target = host_target missing; mode = E.Redirect_scope.Read }
          ]
        "cat"
        []
    in
    let result = dispatch s in
    Alcotest.(check bool) "runner was never invoked" false !ran;
    Alcotest.(check bool) "failed closed with non-zero status" false (exited_zero result))
;;

let () =
  (match Sys.argv with
   | [|_; "--redirect-size-probe"; out|] -> redirect_limit_probe out
   | [|_; "--alias-ordered-writes"|] ->
     output_string stdout (captured_bytes ());
     flush stdout;
     output_string stderr "XY";
     flush stderr;
     exit 0
   | _ -> ());
  (try Sys.mkdir temp_dir 0o700 with Sys_error _ -> ());
  Alcotest.run
    "exec dispatch file redirect"
    [ ( "dispatch"
      , [ Alcotest.test_case
            "sandboxed_missing_stdin_redirect_fails_closed"
            `Quick
            test_sandboxed_missing_stdin_redirect_fails_closed
        ; Alcotest.test_case
            "sandboxed_stage_refuses_an_untranslated_target"
            `Quick
            test_sandboxed_stage_refuses_an_untranslated_target
        ; Alcotest.test_case
            "sandboxed_stage_writes_a_resolved_target"
            `Quick
            test_sandboxed_stage_writes_a_resolved_target
        ; Alcotest.test_case "redirect failure preserves deadline without replay" `Quick
            test_redirect_error_keeps_deadline_and_does_not_replay
        ; Alcotest.test_case "redirect copies exact capture bytes" `Quick test_redirect_uses_eof_bytes
        ; Alcotest.test_case "both receipts precede truncation" `Quick
            test_redirect_checks_both_streams_before_writing
        ; Alcotest.test_case "do not overwrite a capture" `Quick
            test_redirect_cannot_overwrite_a_capture
        ; Alcotest.test_case "refused request leaves existing files alone" `Quick
            test_unavailable_runner_leaves_destination_alone
        ; Alcotest.test_case "redirect respects the process file size limit" `Quick
            test_redirect_respects_inherited_limit
        ; Alcotest.test_case "same file truncated before transfers" `Quick
            test_aliases_are_truncated_before_either_transfer
        ; Alcotest.test_case "same path and hard-link offsets match the host" `Quick
            test_alias_offsets_match_host
        ; Alcotest.test_case "stdout_lands_on_disk" `Quick test_stdout_lands_on_disk
        ; Alcotest.test_case "append_adds_to_the_file" `Quick test_append_adds_to_the_file
        ; Alcotest.test_case
            "stdin_from_dev_null_runs"
            `Quick
            test_stdin_from_dev_null_runs
        ; Alcotest.test_case "pipeline input precedence" `Quick test_pipeline_input_origin
        ; Alcotest.test_case "stdin_reads_a_real_file" `Quick test_stdin_reads_a_real_file
        ; Alcotest.test_case
            "discard_still_drops_without_touching_a_file"
            `Quick
            test_discard_still_drops_without_touching_a_file
        ; Alcotest.test_case
            "fd_merge_groups_by_stream_not_by_time"
            `Quick
            test_fd_merge_groups_by_stream_not_by_time
        ; Alcotest.test_case
            "and_runs_the_next_command_after_success"
            `Quick
            test_and_runs_the_next_command_after_success
        ; Alcotest.test_case
            "and_skips_the_next_command_after_failure"
            `Quick
            test_and_skips_the_next_command_after_failure
        ; Alcotest.test_case
            "or_runs_the_next_command_after_failure"
            `Quick
            test_or_runs_the_next_command_after_failure
        ; Alcotest.test_case
            "guards_read_whatever_ran_last"
            `Quick
            test_guards_read_whatever_ran_last
        ; Alcotest.test_case
            "a_stage_redirect_keeps_real_pipes"
            `Quick
            test_a_stage_redirect_keeps_real_pipes
        ; Alcotest.test_case
            "pipeline_still_pipes_without_a_redirect"
            `Quick
            test_pipeline_still_pipes_without_a_redirect
        ; Alcotest.test_case
            "relative_target_without_a_cwd_is_refused"
            `Quick
            test_relative_target_without_a_cwd_is_refused
        ; Alcotest.test_case
            "unopenable_target_does_not_claim_the_command_ran"
            `Quick
            test_unopenable_target_does_not_claim_the_command_ran
        ; Alcotest.test_case
            "ssh_redirect_is_named_and_never_opens_host_file"
            `Quick
            test_ssh_redirect_is_named_and_never_opens_host_file
        ] )
    ]
;;
