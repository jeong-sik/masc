let lit s = Masc_exec.Shell_ir.Lit (s, Masc_exec.Shell_ir.default_meta)

let fail msg = raise (Failure msg)

let sleep seconds =
  Eio_main.run @@ fun env -> Eio.Time.sleep (Eio.Stdenv.clock env) seconds

let bin s =
  match Masc_exec.Exec_program.of_string s with
  | Ok bin -> bin
  | Error (`Unknown name) -> fail ("unknown exec program: " ^ s)

let simple ?sandbox ?(redirects = []) executable args =
  let open Masc_exec.Shell_ir in
  { bin = bin executable
  ; args = List.map lit args
  ; env = []
  ; cwd = None
  ; redirects
  (* DET-OK: test helper default keeps sandbox choice explicit at call sites. *)
  ; sandbox = Option.value sandbox ~default:(Masc_exec.Sandbox_target.host ())
  }

let assert_live_first_callback ~label ~first_stdout_at ~elapsed =
  match !first_stdout_at with
  | None -> fail (label ^ ": expected live stdout callback")
  | Some t ->
      if not (t < elapsed -. 0.12) then
        fail
          (Printf.sprintf
             "%s: expected first stdout callback before dispatch completion \
              (first=%.3fs elapsed=%.3fs)"
             label t elapsed)

let test_docker_simple_runner_callback_is_live () =
  (* NDT-OK: this regression asserts callback ordering across dispatch. *)
  let start = Unix.gettimeofday () in
  let first_stdout_at = ref None in
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk ->
        if Option.is_none !first_stdout_at then
          (* NDT-OK: record callback arrival time relative to dispatch start. *)
          first_stdout_at := Some (Unix.gettimeofday () -. start);
        stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env:_ ~cwd:_ =
    assert (stdin_content = None);
    assert (argv = [ "printf"; "ignored" ]);
    Option.iter (fun f -> f "first") on_stdout_chunk;
    sleep 0.30;
    Option.iter (fun f -> f "second") on_stdout_chunk;
    Option.iter (fun f -> f "err") on_stderr_chunk;
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = "firstsecond"; stderr = "err" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple ~sandbox:docker_sandbox "printf" [ "ignored" ])
  in
  (* NDT-OK: compare dispatch completion time to first callback arrival. *)
  let elapsed = Unix.gettimeofday () -. start in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "firstsecond");
  assert (result.stderr = "err");
  assert (String.concat "" (List.rev !stdout_chunks) = "firstsecond");
  assert (String.concat "" (List.rev !stderr_chunks) = "err");
  assert_live_first_callback ~label:"docker simple" ~first_stdout_at ~elapsed

let test_docker_pipeline_runner_callback_is_live () =
  (* NDT-OK: this regression asserts callback ordering across dispatch. *)
  let start = Unix.gettimeofday () in
  let first_stdout_at = ref None in
  let stdout_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk ->
        if Option.is_none !first_stdout_at then
          (* NDT-OK: record callback arrival time relative to dispatch start. *)
          first_stdout_at := Some (Unix.gettimeofday () -. start);
        stdout_chunks := chunk :: !stdout_chunks
    | `Stderr _ -> ()
  in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 9; stdout = ""; stderr = "simple runner should not be used" }
  in
  let pipeline_runner ~on_stdout_chunk ~on_stderr_chunk:_ ~stdin_content:_ ~stages =
    assert (List.length stages = 2);
    Option.iter (fun f -> f "pipe-first") on_stdout_chunk;
    sleep 0.30;
    Option.iter (fun f -> f "pipe-second") on_stdout_chunk;
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = "pipe-firstpipe-second"; stderr = "" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker
      ~image:"fake-docker"
      ~runner
      ~pipeline_runner
      ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_pipeline
      ~on_output_chunk
      [ Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "printf" [ "x" ])
      ; Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "wc" [ "-c" ])
      ]
  in
  (* NDT-OK: compare dispatch completion time to first callback arrival. *)
  let elapsed = Unix.gettimeofday () -. start in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "pipe-firstpipe-second");
  assert (String.concat "" (List.rev !stdout_chunks) = "pipe-firstpipe-second");
  assert_live_first_callback ~label:"docker pipeline" ~first_stdout_at ~elapsed

let test_docker_decomposed_fallback_callback_is_live () =
  (* NDT-OK: this regression asserts callback ordering across dispatch. *)
  let start = Unix.gettimeofday () in
  let first_stdout_at = ref None in
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk ->
        if Option.is_none !first_stdout_at then
          (* NDT-OK: record callback arrival time relative to dispatch start. *)
          first_stdout_at := Some (Unix.gettimeofday () -. start);
        stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env:_ ~cwd:_ =
    match argv, stdin_content with
    | [ "printf"; "mid" ], None ->
        Option.iter (fun f -> f "mid") on_stdout_chunk;
        Option.iter (fun f -> f "stage1-err") on_stderr_chunk;
        Masc_exec.Sandbox_target.Ran
          { output_files = None; status = Unix.WEXITED 0; stdout = "mid"; stderr = "stage1-err" }
    | [ "cat" ], Some "mid" ->
        Option.iter (fun f -> f "final-first") on_stdout_chunk;
        sleep 0.30;
        Option.iter (fun f -> f "final-second") on_stdout_chunk;
        Option.iter (fun f -> f "stage2-err") on_stderr_chunk;
        Masc_exec.Sandbox_target.Ran
          { output_files = None; status = Unix.WEXITED 0
          ; stdout = "final-firstfinal-second"
          ; stderr = "stage2-err"
          }
    | _ -> fail "unexpected decomposed fallback stage"
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_pipeline
      ~on_output_chunk
      [ Masc_exec.Shell_ir.Simple
          (simple ~sandbox:docker_sandbox "printf" [ "mid" ])
      ; Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "cat" [])
      ]
  in
  (* NDT-OK: compare dispatch completion time to first callback arrival. *)
  let elapsed = Unix.gettimeofday () -. start in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "final-firstfinal-second");
  assert (result.stderr = "stage1-errstage2-err");
  assert (String.concat "" (List.rev !stdout_chunks) = "final-firstfinal-second");
  assert (String.concat "" (List.rev !stderr_chunks) = "stage1-errstage2-err");
  assert_live_first_callback
    ~label:"docker decomposed fallback"
    ~first_stdout_at
    ~elapsed

let test_docker_decomposed_final_redirect_does_not_stream_dropped_stdout () =
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let dev_null =
    Masc_exec.Path_scope.of_raw "/dev/null"
  in
  let drop_stdout =
    Masc_exec.Redirect_scope.File
      { fd = 1
      ; target = Masc_exec.Redirect_scope.In_command_namespace dev_null
      ; mode = Masc_exec.Redirect_scope.Write
      }
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env:_ ~cwd:_ =
    match argv, stdin_content with
    | [ "printf"; "mid" ], None ->
        Option.iter (fun f -> f "mid") on_stdout_chunk;
        Option.iter (fun f -> f "stage1-err") on_stderr_chunk;
        Masc_exec.Sandbox_target.Ran
          { output_files = None; status = Unix.WEXITED 0; stdout = "mid"; stderr = "stage1-err" }
    | [ "cat" ], Some "mid" ->
        (match on_stdout_chunk with
         | None -> ()
         | Some _ -> fail "redirected final stage received live stdout callback");
        Option.iter (fun f -> f "final-err") on_stderr_chunk;
        Masc_exec.Sandbox_target.Ran
          { output_files = None; status = Unix.WEXITED 0; stdout = "dropped-final-stdout"; stderr = "final-err" }
    | _ -> fail "unexpected redirected decomposed fallback stage"
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_pipeline
      ~on_output_chunk
      [ Masc_exec.Shell_ir.Simple
          (simple ~sandbox:docker_sandbox "printf" [ "mid" ])
      ; Masc_exec.Shell_ir.Simple
          (simple ~sandbox:docker_sandbox ~redirects:[ drop_stdout ] "cat" [])
      ]
  in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "");
  assert (result.stderr = "stage1-errfinal-err");
  assert (String.concat "" (List.rev !stdout_chunks) = "");
  assert (String.concat "" (List.rev !stderr_chunks) = "stage1-errfinal-err")

let test_docker_simple_redirect_does_not_stream_dropped_stdout () =
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let dev_null =
    Masc_exec.Path_scope.of_raw "/dev/null"
  in
  let drop_stdout =
    Masc_exec.Redirect_scope.File
      { fd = 1
      ; target = Masc_exec.Redirect_scope.In_command_namespace dev_null
      ; mode = Masc_exec.Redirect_scope.Write
      }
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    (match on_stdout_chunk with
     | None -> ()
     | Some _ -> fail "simple redirected command received live stdout callback");
    (match on_stderr_chunk with
     | None -> ()
     | Some _ -> fail "simple redirected command received live stderr callback");
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = "dropped-simple-stdout"; stderr = "simple-err" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple ~sandbox:docker_sandbox ~redirects:[ drop_stdout ] "printf" [ "ignored" ])
  in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "");
  assert (result.stderr = "simple-err");
  assert (String.concat "" (List.rev !stdout_chunks) = "");
  assert (String.concat "" (List.rev !stderr_chunks) = "simple-err")

let test_docker_simple_fd_redirect_replays_stderr_as_stdout () =
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let stderr_to_stdout = Masc_exec.Redirect_scope.Fd_to_fd { src = 2; dst = 1 } in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    (match on_stdout_chunk with
     | None -> ()
     | Some _ -> fail "simple fd redirect received live stdout callback");
    (match on_stderr_chunk with
     | None -> ()
     | Some _ -> fail "simple fd redirect received live stderr callback");
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = ""; stderr = "redirected-simple-err" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple
         ~sandbox:docker_sandbox
         ~redirects:[ stderr_to_stdout ]
         "printf"
         [ "ignored" ])
  in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "redirected-simple-err");
  assert (result.stderr = "");
  assert (String.concat "" (List.rev !stdout_chunks) = "redirected-simple-err");
  assert (String.concat "" (List.rev !stderr_chunks) = "")

let test_docker_simple_runner_captured_error_is_streamed () =
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout _ -> ()
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 1; stdout = ""; stderr = "setup-error" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple ~sandbox:docker_sandbox "printf" [ "ignored" ])
  in
  assert (result.status = Unix.WEXITED 1);
  assert (result.stderr = "setup-error");
  assert (String.concat "" (List.rev !stderr_chunks) = "setup-error")

let test_docker_simple_runner_replays_unstreamed_stderr () =
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    Option.iter (fun f -> f "live-out") on_stdout_chunk;
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 1; stdout = "live-out"; stderr = "buffered-err" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple ~sandbox:docker_sandbox "printf" [ "ignored" ])
  in
  assert (result.status = Unix.WEXITED 1);
  assert (result.stdout = "live-out");
  assert (result.stderr = "buffered-err");
  assert (String.concat "" (List.rev !stdout_chunks) = "live-out");
  assert (String.concat "" (List.rev !stderr_chunks) = "buffered-err")

let test_docker_simple_runner_callback_exception_is_not_replayed () =
  let stdout_calls = ref 0 in
  let on_output_chunk = function
    | `Stdout chunk ->
        assert (chunk = "live-out");
        incr stdout_calls;
        raise (Failure "callback boom")
    | `Stderr _ -> fail "unexpected stderr callback"
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    (match on_stdout_chunk with
     | None -> fail "expected stdout callback"
     | Some f -> (
       try f "live-out" with
       | Failure _ -> ()
       | exn -> raise exn));
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = "live-out"; stderr = "" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_simple
      ~on_output_chunk
      (simple ~sandbox:docker_sandbox "printf" [ "ignored" ])
  in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "live-out");
  assert (result.stderr = "");
  assert (!stdout_calls = 1)

let test_docker_pipeline_runner_captured_output_is_streamed () =
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr chunk -> stderr_chunks := chunk :: !stderr_chunks
  in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 9; stdout = ""; stderr = "simple runner should not be used" }
  in
  let pipeline_runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~stages:_ =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 0; stdout = "buffered-out"; stderr = "buffered-err" }
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker
      ~image:"fake-docker"
      ~runner
      ~pipeline_runner
      ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_pipeline
      ~on_output_chunk
      [ Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "printf" [ "x" ])
      ; Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "wc" [ "-c" ])
      ]
  in
  assert (result.status = Unix.WEXITED 0);
  assert (result.stdout = "buffered-out");
  assert (result.stderr = "buffered-err");
  assert (String.concat "" (List.rev !stdout_chunks) = "buffered-out");
  assert (String.concat "" (List.rev !stderr_chunks) = "buffered-err")

let test_docker_decomposed_timeout_stdout_is_streamed () =
  let stdout_chunks = ref [] in
  let on_output_chunk = function
    | `Stdout chunk -> stdout_chunks := chunk :: !stdout_chunks
    | `Stderr _ -> ()
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk:_ ~stdin_content ~argv ~env:_ ~cwd:_ =
    match argv, stdin_content with
    | [ "printf"; "slow" ], None ->
        Option.iter (fun f -> f "partial") on_stdout_chunk;
        Masc_exec.Sandbox_target.Transport_failed
          { failure = Payload_timed_out; reason = "deadline reached"
          ; output_files = None; stdout = "partial"; stderr = "timeout" }
    | _ -> fail "unexpected stage after timeout"
  in
  let docker_sandbox =
    Masc_exec.Sandbox_target.docker ~image:"fake-docker" ~runner ()
  in
  let result =
    Masc_exec.Exec_dispatch.dispatch_pipeline
      ~on_output_chunk
      [ Masc_exec.Shell_ir.Simple
          (simple ~sandbox:docker_sandbox "printf" [ "slow" ])
      ; Masc_exec.Shell_ir.Simple (simple ~sandbox:docker_sandbox "cat" [])
      ]
  in
  assert (result.status = Unix.WEXITED 124);
  assert (result.stdout = "partial");
  assert (result.stderr = "timeout");
  assert (String.concat "" (List.rev !stdout_chunks) = "partial")

let test_target_status_alone_does_not_stop_a_pipeline () =
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content ~argv ~env:_ ~cwd:_ =
    match argv, stdin_content with
    | [ "printf"; "early" ], None ->
      Masc_exec.Sandbox_target.Ran
        { output_files = None; status = Unix.WEXITED 124; stdout = "partial"; stderr = "" }
    | [ "cat" ], Some "partial" ->
      Masc_exec.Sandbox_target.Ran
        { output_files = None; status = Unix.WEXITED 0; stdout = "delivered"; stderr = "" }
    | _ -> fail "unexpected dispatch after a numeric status"
  in
  let sandbox = Masc_exec.Sandbox_target.docker ~image:"fixture" ~runner () in
  let open Masc_exec in
  let result = Exec_dispatch.dispatch_observed
    (Shell_ir.Pipeline
       [ Simple (simple ~sandbox "printf" ["early"]); Simple (simple ~sandbox "cat" []) ])
  in
  assert (result.status = Exec_dispatch.Target_status (Unix.WEXITED 124));
  assert (result.stdout = "delivered")

let test_raising_pipeline_is_not_retried_as_separate_commands () =
  let open Masc_exec in
  let attempts = ref 0 and individual_calls = ref 0 in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    incr individual_calls;
    fail "unexpected command replay"
  in
  let pipeline_runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~stages:_ =
    incr attempts;
    fail "unable to deliver pipeline"
  in
  let sandbox = Sandbox_target.docker ~image:"fixture" ~runner ~pipeline_runner () in
  let stage = Shell_ir.Simple (simple ~sandbox "cat" []) in
  let result = Exec_dispatch.dispatch_observed (Shell_ir.Pipeline [stage; stage]) in
  assert (!attempts = 1);
  assert (!individual_calls = 0);
  assert (result.status = Exec_dispatch.Dispatch_failure 1);
  assert (result.stderr <> "")

let test_runner_deadline_follows_output_redirects_with_or_without_input () =
  let open Masc_exec in
  let failure = Sandbox_target.Runner_deadline Timeout_origin.Command in
  let output_files =
    Some Process_output_capture.
      { stdout = Incomplete_file { path = "out"; byte_length = 3 }
      ; stderr = Incomplete_file { path = "err"; byte_length = 3 } }
  in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    Sandbox_target.Transport_failed
      { failure; reason = "deadline"; stdout = "out"; stderr = "err"; output_files }
  in
  let sandbox = Sandbox_target.docker ~image:"fixture" ~runner () in
  let input = Redirect_scope.Literal {bytes = ""} in
  let attached = Exec_dispatch.dispatch_simple (simple ~sandbox ~redirects:[input] "cat" []) in
  assert (attached.output_files == output_files);
  let merge = Redirect_scope.Fd_to_fd { src = 2; dst = 1 } in
  List.iter (fun redirects ->
    let ir = Shell_ir.Simple (simple ~sandbox ~redirects "cat" []) in
    let result = Exec_dispatch.dispatch_observed ir in
    assert (result.status = Exec_dispatch.Transport_failure failure);
    assert (result.output_files = None);
    assert (result.stdout = "outerr" && result.stderr = ""))
    [[merge]; [input; merge]]

let test_file_sources_follow_the_returned_streams () =
  (* Synthetic producer receipts test dispatch provenance. The Keeper suite
     separately writes real process output and reads its durable artifacts. *)
  let output_files =
    Some Process_output_capture.
      { stdout = Complete_file { path = "stdout.capture"; byte_length = 3 }
      ; stderr = Incomplete_file { path = "stderr.capture"; byte_length = 3 }
      }
  in
  let calls = ref 0 in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env:_ ~cwd:_ =
    incr calls;
    Masc_exec.Sandbox_target.Ran
      { status = Unix.WEXITED 17; stdout = "out"; stderr = "err"; output_files }
  in
  let sandbox = Masc_exec.Sandbox_target.docker ~image:"fixture" ~runner () in
  let stage = simple ~sandbox "printf" [ "ignored" ] in
  let result = Masc_exec.Exec_dispatch.dispatch_simple stage in
  assert (result.status = Unix.WEXITED 17);
  assert (result.output_files == output_files);
  assert (!calls = 1);
  let input_only =
    Masc_exec.Exec_dispatch.dispatch_simple
      { stage with redirects = [ Masc_exec.Redirect_scope.Literal { bytes = "" } ] }
  in
  assert (input_only.output_files == output_files);
  let redirected =
    Masc_exec.Exec_dispatch.dispatch_simple
      { stage with redirects = [ Masc_exec.Redirect_scope.Fd_to_fd { src = 2; dst = 1 } ] }
  in
  assert (redirected.stdout = "outerr");
  assert (redirected.stderr = "");
  assert (redirected.output_files = None);
  let combined =
    Masc_exec.Exec_dispatch.dispatch
      (Masc_exec.Shell_ir.Sequence
         { head = Masc_exec.Shell_ir.Simple stage
         ; tail = [ Masc_exec.Shell_ir.Seq, Masc_exec.Shell_ir.Simple stage ]
         })
  in
  assert (combined.stdout = "outout");
  assert (combined.stderr = "errerr");
  assert (combined.output_files = None);
  assert (!calls = 5)

(* An incomplete dispatch is not a command's negative answer. In particular,
   losing the result of a write must not submit a fallback write, feed
   partial bytes to another command or turn them into a substitution. *)
let test_interrupted_dispatch () =
  let open Masc_exec in
  let open Shell_ir in
  let check failure =
    let submitted = ref [] in
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv ~env:_ ~cwd:_ =
      submitted := argv :: !submitted;
      match argv with
      | [ "first" ] -> Sandbox_target.Transport_failed
          { failure; reason = "lost"; stdout = "partial"; stderr = "diagnostic"; output_files = None }
      | _ -> Sandbox_target.Ran
          { status = Unix.WEXITED 0; stdout = "next"; stderr = ""; output_files = None }
    in
    let sandbox = Sandbox_target.docker ~image:"fixture" ~runner () in
    let first = Simple (simple ~sandbox "first" []) in
    let next = simple ~sandbox "next" [] in
    let parent = Simple { next with args = [Concat [lit "pre"; Subst first]; Subst (Simple next)] } in
    let sequence connector = Sequence { head = first; tail = [connector, Simple next] } in
    List.iter (fun stages ->
      submitted := [];
      let result = Exec_dispatch.dispatch_observed (Pipeline stages) in
      assert (!submitted = []);
      assert (result.status = Exec_dispatch.Dispatch_failure 1))
      [[parent]; [parent; Pipeline [first; first]]];
    List.iter (fun (ir, visible) ->
      submitted := [];
      let stdout = Buffer.create 16 and stderr = Buffer.create 16 in
      let on_output_chunk = function
        | `Stdout bytes -> Buffer.add_string stdout bytes
        | `Stderr bytes -> Buffer.add_string stderr bytes in
      let result = Exec_dispatch.dispatch_observed ~on_output_chunk ir in
      assert (!submitted = [["first"]]);
      assert (result.status = Exec_dispatch.Transport_failure failure);
      assert (result.stderr = "diagnostic" && result.stderr = Buffer.contents stderr);
      assert (result.stdout = visible && result.stdout = Buffer.contents stdout))
      [ sequence Or_if, "partial"; sequence Seq, "partial"
      ; Pipeline [first; Simple next], "partial"
      ; parent, ""; Pipeline [parent; Simple next], ""
      ; Simple { next with env = ["KEY", Subst first]; args = [Subst (Simple next)] }, "" ]
  in
  List.iter check Sandbox_target.[Lane_unavailable; Payload_timed_out; Runner_deadline Timeout_origin.Command]

let test_child_negative_answer () =
  let open Masc_exec in
  let open Shell_ir in
  let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv ~env:_ ~cwd:_ =
    let code, stdout = match argv with
      | [ "first" ] -> 124, "a"
      | [ "second" ] -> 127, "b"
      | [ "last"; "a" ] -> 0, "c"
      | _ -> fail "unexpected command" in
    Sandbox_target.Ran
      { status = Unix.WEXITED code; stdout; stderr = stdout; output_files = None }
  in
  let sandbox = Sandbox_target.docker ~image:"fixture" ~runner () in
  let first = Simple (simple ~sandbox "first" []) in
  let last = Simple { (simple ~sandbox "last" []) with args = [Subst first] } in
  let result = Exec_dispatch.dispatch_observed
      (Sequence { head = first; tail = [And_if, last; Or_if, Simple (simple ~sandbox "second" []); Or_if, last] })
  in
  assert (result.status = Exec_dispatch.Target_status (Unix.WEXITED 0));
  assert (result.stdout = "abc" && result.stderr = "abac")

(* A substitution never forwards stdout to the caller. When the runner
   captured a prefix of stdout and no stderr, only the completion can
   explain why the parent did not run. *)
let test_partial_substitution_diagnostic () =
  let open Masc_exec in
  let open Shell_ir in
  let check failure =
    let submitted = ref [] in
    let runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv ~env:_ ~cwd:_ =
      submitted := argv :: !submitted;
      match argv with
      | [ "earlier" ] ->
        Sandbox_target.Ran
          { status = Unix.WEXITED 124; stdout = ""; stderr = "earlier\n"; output_files = None }
      | [ "partial" ] ->
        Sandbox_target.Transport_failed
          { failure; reason = "fixture"; stdout = "discarded"; stderr = ""; output_files = None }
      | _ -> fail "interrupted substitution submitted its parent" in
    let sandbox = Sandbox_target.docker ~image:"fixture" ~runner () in
    let stage name = Simple (simple ~sandbox name []) in
    let run ?(sandbox = sandbox) args =
      let chunks = Buffer.create 16 in
      let on_output_chunk = function
        | `Stderr bytes -> Buffer.add_string chunks bytes
        | `Stdout _ -> fail "substitution stdout escaped" in
      let result = Exec_dispatch.dispatch_observed ~on_output_chunk
          (Simple { (simple ~sandbox "parent" []) with args }) in
      assert (result.status = Exec_dispatch.Transport_failure failure);
      assert (result.stdout = "" && result.stderr <> "");
      assert (Buffer.contents chunks = result.stderr);
      result.stderr in
    let one = run [Subst (stage "partial")] in
    let earlier = stage "earlier" and partial = stage "partial" in
    List.iter (fun stdout ->
      let pipeline_runner ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~stages:_ =
        Sandbox_target.Transport_failed
          { failure; reason = "fixture"; stdout; stderr = "earlier\n"; output_files = None }
      in
      let streaming = Sandbox_target.docker ~image:"fixture" ~runner ~pipeline_runner () in
      let combined = run ~sandbox:streaming [Subst (Pipeline [earlier; partial])] in
      assert (combined = "earlier\n" ^ one))
      [""; "hidden"];
    List.iter (fun args ->
      submitted := [];
      let diagnostics = run args in
      assert (diagnostics = "earlier\n" ^ one);
      assert (List.rev !submitted = [["earlier"]; ["partial"]]))
      [[Subst earlier; Subst partial];
       [Subst (Sequence {head = earlier; tail = [Seq, partial]})];
       [Subst (Pipeline [earlier; partial])]]
  in
  List.iter check Sandbox_target.[Runner_deadline Timeout_origin.Command; Payload_timed_out; Lane_unavailable]

let () =
  test_partial_substitution_diagnostic ();
  test_interrupted_dispatch ();
  test_child_negative_answer ();
  test_runner_deadline_follows_output_redirects_with_or_without_input ();
  test_file_sources_follow_the_returned_streams ();
  test_docker_simple_runner_callback_is_live ();
  test_docker_pipeline_runner_callback_is_live ();
  test_docker_decomposed_fallback_callback_is_live ();
  test_docker_decomposed_final_redirect_does_not_stream_dropped_stdout ();
  test_docker_simple_redirect_does_not_stream_dropped_stdout ();
  test_docker_simple_fd_redirect_replays_stderr_as_stdout ();
  test_docker_simple_runner_captured_error_is_streamed ();
  test_docker_simple_runner_replays_unstreamed_stderr ();
  test_docker_simple_runner_callback_exception_is_not_replayed ();
  test_docker_pipeline_runner_captured_output_is_streamed ();
  test_docker_decomposed_timeout_stdout_is_streamed ();
  test_target_status_alone_does_not_stop_a_pipeline ();
  test_raising_pipeline_is_not_retried_as_separate_commands ();
  print_endline "exec_dispatch_docker_streaming: ok"
