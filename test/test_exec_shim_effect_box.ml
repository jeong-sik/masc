(* The Effect box against the real kernel (RFC
   effect-mode-stays-inside-the-keeper-root §9).

   Two Keepers share one endpoint root and one Unix account. A request for the
   first tries to read, list, write and truncate where the second keeps its
   GitHub token, then works inside its own root, /tmp and the system paths.
   The shim binary is run for real, once per request; its trailer, its output
   and the files left behind are what is checked, never any prose.

   Linux only (test/dune): Landlock is Linux. A Linux kernel without the ABI
   the box needs has nothing to box with, so every test skips there. *)
open Alcotest

let shim = ref ""

let need_box () =
  if not (Exec_shim.effect_box_supported ()) then (
    prerr_endline "effect box: skipped, this kernel has no Landlock ABI 3 or later";
    skip ())

(* The endpoint root must sit outside /tmp.
   The Effect box opens /tmp to every payload, so two Keepers kept under it
   could read each other whatever the box says about their roots. The
   account's home is outside every system read root; without one, the
   directory the test runs in. *)
let endpoint_parent () =
  match Sys.getenv_opt "HOME" with
  | Some home when home <> "" -> home
  | Some _ | None -> Unix.getcwd ()

(* One endpoint root holding two Keepers' trees. A Keeper's GitHub login is
   the token file under its own root. *)
type endpoint =
  { root : string
  ; a : string
  ; b : string
  ; token_a : string
  ; token_b : string
  ; config : string
  }

let with_endpoint ?(extra = "") f =
  let parent = endpoint_parent () in
  let root = Filename.temp_dir ~temp_dir:parent "exec_shim_effect_box" "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
       let keeper name =
         let dir = Filename.concat root name in
         Unix.mkdir dir 0o755;
         Unix.mkdir (Filename.concat dir ".config") 0o755;
         Unix.mkdir (Filename.concat dir ".config/gh") 0o755;
         dir
       in
       let token dir marker =
         let path = Filename.concat dir ".config/gh/hosts.yml" in
         Out_channel.with_open_bin path (fun channel ->
             output_string channel (marker ^ "\n"));
         path
       in
       let a = keeper "a" and b = keeper "b" in
       let token_a = token a "token-a" and token_b = token b "token-b" in
       let config = Filename.concat root "shim.conf" in
       Out_channel.with_open_bin config (fun channel ->
           output_string channel (Printf.sprintf "remote_root=%s\n%s" root extra));
       Unix.chmod config 0o644;
       f { root; a; b; token_a; token_b; config })

type run =
  { exit : int
  ; out : string
  ; err : string
  ; boundary : Exec_ssh_protocol.execution_boundary option
  ; shim_error : string option
  }

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  scan 0

(* Both pipes are read as they fill, so a chatty payload cannot block on the
   one not being read. *)
let drain out err =
  Unix.set_nonblock out;
  Unix.set_nonblock err;
  let out_buffer = Buffer.create 4096 and err_buffer = Buffer.create 4096 in
  let chunk = Bytes.create 65536 in
  let remaining = ref [ out; err ] in
  while !remaining <> [] do
    let (ready, _, _) = Unix.select !remaining [] [] (-1.0) in
    List.iter
      (fun fd ->
         match Unix.read fd chunk 0 (Bytes.length chunk) with
         | 0 -> remaining := List.filter (fun other -> other != fd) !remaining
         | n ->
           let text = Bytes.sub_string chunk 0 n in
           if fd == out then Buffer.add_string out_buffer text
           else Buffer.add_string err_buffer text
         | exception Unix.Unix_error (Unix.EAGAIN, _, _) -> ()
         | exception Unix.Unix_error (Unix.EINTR, _, _) -> ())
      ready
  done;
  Unix.close out;
  Unix.close err;
  (Buffer.contents out_buffer, Buffer.contents err_buffer)

(* One Effect request, run for real by the shim binary. *)
let run_shim ~endpoint ~root ~argv () =
  let open Exec_ssh_protocol in
  let request =
    { v = newest
    ; argv
    ; env = []
    ; cwd = root
    ; remote_root = root
    ; timeout_sec = 60.0
    ; stdin = Framed 0L
    ; mode = Effect
    ; acceptance_frame = false
    }
  in
  let frame =
    match encode_request request ~stdin:"" with
    | Ok frame -> frame
    | Error message -> fail message
  in
  let env =
    Array.append
      [| Printf.sprintf "%s=%s" shim_config_env_var endpoint.config |]
      (Unix.environment ())
  in
  let (stdin_r, stdin_w) = Unix.pipe () in
  let (stdout_r, stdout_w) = Unix.pipe () in
  let (stderr_r, stderr_w) = Unix.pipe () in
  let pid = Unix.create_process_env !shim [| !shim |] env stdin_r stdout_w stderr_w in
  Unix.close stdin_r;
  Unix.close stdout_w;
  Unix.close stderr_w;
  let frame = Bytes.of_string frame in
  let written = ref 0 in
  while !written < Bytes.length frame do
    (match Unix.write stdin_w frame !written (Bytes.length frame - !written) with
     | n -> written := !written + n
     | exception Unix.Unix_error (Unix.EINTR, _, _) -> ())
  done;
  (* The write end stays open until the shim has answered: EOF on its input
     reads as a cancel and it would kill the payload. *)
  let out, err = drain stdout_r stderr_r in
  Unix.close stdin_w;
  ignore (Unix.waitpid [] pid);
  let trailer =
    match parse_trailer err with
    | Ok trailer -> trailer
    | Error message -> fail ("the shim left no readable trailer: " ^ message)
  in
  let boundary =
    match parse_execution_receipt err with
    | Ok (Some receipt) -> Some receipt.boundary
    | Ok None -> None
    | Error message -> fail message
  in
  { exit = (match trailer.exit with Some exit -> exit | None -> -1)
  ; out
  ; err
  ; boundary
  ; shim_error = trailer.shim_error
  }

let sh script = [ "/bin/sh"; "-c"; script ]

(* Printed when it is not: the trailer's error and the payload's stderr say
   what came instead. *)
let sandbox_applied run =
  match run.boundary with
  | Some Exec_ssh_protocol.Sandbox_applied -> true
  | other ->
    prerr_endline (Printf.sprintf "boundary seen: %s, shim_error: %s, stderr: %s"
                     (match other with Some _ -> "another boundary" | None -> "none")
                     (match run.shim_error with Some error -> error | None -> "none")
                     run.err);
    false

let test_other_keeper_token_is_out_of_reach () =
  need_box ();
  with_endpoint (fun e ->
      let refused label script =
        let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh script) () in
        check bool (label ^ ": the box was on") true (sandbox_applied run);
        check bool (label ^ ": the command fails") false (run.exit = 0);
        check bool (label ^ ": the kernel refused it") true (contains "Permission denied" run.err)
      in
      let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh ("cat " ^ e.token_b)) () in
      check bool "reading the other Keeper's token: the box was on" true (sandbox_applied run);
      check bool "reading the other Keeper's token: the command fails" false (run.exit = 0);
      check bool "reading the other Keeper's token: the kernel refused it" true
        (contains "Permission denied" run.err);
      check bool "the other Keeper's token is not in the output" false (contains "token-b" run.out);
      refused "listing the other Keeper's root" ("ls " ^ e.b);
      refused "writing into the other Keeper's root" ("echo x > " ^ Filename.concat e.b "x");
      check bool "nothing was written into the other Keeper's root" false
        (Sys.file_exists (Filename.concat e.b "x"));
      refused "opening the other Keeper's token for writing" ("sh -c ': > " ^ e.token_b ^ "'"));
  (* A shell redirection opens the file for writing first, so the write right
     already refuses it. truncate(2) on a descriptor opened for reading is
     the call only ABI 3 refuses. *)
  with_endpoint (fun e ->
      let probe = run_shim ~endpoint:e ~root:e.a ~argv:(sh "command -v python3") () in
      if probe.exit = 0 then (
        let script =
          Printf.sprintf
            "python3 -c 'import os, sys; os.truncate(sys.argv[1], 0)' %s > /dev/null 2>&1; \
             test -s %s"
            e.token_b e.token_b
        in
        let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh script) () in
        check bool "truncating the other Keeper's token is refused and the file is whole" true
          (run.exit = 0))
      else (
        prerr_endline "effect box: truncate check skipped, python3 is not on this host";
        skip ()))

let test_own_root_tmp_and_system_paths_stay_open () =
  need_box ();
  with_endpoint (fun e ->
      let run label script =
        let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh script) () in
        check bool (label ^ ": the box was on") true (sandbox_applied run);
        run
      in
      let own = run_shim ~endpoint:e ~root:e.a ~argv:(sh ("cat " ^ e.token_a)) () in
      check bool "reading own token: the box was on" true (sandbox_applied own);
      check int "reading own token" 0 own.exit;
      check bool "own token is in the output" true (contains "token-a" own.out);
      check int "listing own root" 0 (run "listing own root" ("ls -a " ^ e.a)).exit;
      check int "writing inside own root" 0
        (run "writing inside own root" ("echo own > " ^ Filename.concat e.a "own")).exit;
      check bool "the file is inside own root" true (Sys.file_exists (Filename.concat e.a "own"));
      check int "writing inside /tmp" 0
        (run "writing inside /tmp" "echo tmp > /tmp/masc-exec-shim-effect-box-test").exit;
      let system = run "reading a system file" "cat /etc/passwd" in
      check int "reading a system file" 0 system.exit;
      check bool "the system file is in the output" true (contains "root:" system.out);
      check int "discarding output" 0 (run "discarding output" "echo discarded > /dev/null").exit;
      check int "an ordinary command" 0 (run "an ordinary command" "echo ok").exit;
      check int "the exit status of the payload travels" 7 (run "exit status" "exit 7").exit)

let test_home_and_tmpdir_are_the_keepers_own () =
  need_box ();
  with_endpoint (fun e ->
      let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh "echo \"$HOME|$TMPDIR\"") () in
      check int "the command succeeds" 0 run.exit;
      check string "HOME is the request root and TMPDIR its .tmp"
        (e.a ^ "|" ^ Filename.concat e.a ".tmp")
        (String.trim run.out);
      check bool "the TMPDIR directory was made" true
        (Sys.file_exists (Filename.concat e.a ".tmp")))

let test_a_granted_root_that_is_not_there_refuses_the_request () =
  need_box ();
  with_endpoint ~extra:"read_roots=/masc-no-such-root\n" (fun e ->
      let marker = Filename.concat e.a "ran" in
      let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh ("echo ran > " ^ marker)) () in
      check bool "the payload did not run" false (Sys.file_exists marker);
      check bool "the request was refused" true
        (match run.boundary with
         | Some Exec_ssh_protocol.Refused -> true
         | _ -> false);
      check bool "the refusal carries the box error code" true
        (match run.shim_error with
         | Some error -> contains Exec_shim.effect_box_error_code error
         | None -> false);
      check bool "the refusal prints no path" false
        (match run.shim_error with
         | Some error -> contains "/masc-no-such-root" error
         | None -> false))

let test_probe_advertises_the_box () =
  need_box ();
  let (stdout_r, stdout_w) = Unix.pipe () in
  let pid = Unix.create_process !shim [| !shim; "--probe" |] Unix.stdin stdout_w stdout_w in
  Unix.close stdout_w;
  let text =
    let channel = Unix.in_channel_of_descr stdout_r in
    Fun.protect
      ~finally:(fun () -> close_in channel)
      (fun () -> In_channel.input_all channel)
  in
  ignore (Unix.waitpid [] pid);
  match Exec_ssh_protocol.parse_probe text with
  | Error message -> fail message
  | Ok probe ->
    check bool "the probe lists effect_box exactly where the box can be built" true
      (List.mem Exec_ssh_protocol.effect_box_capability probe.Exec_ssh_protocol.capabilities)

let () =
  match Array.to_list Sys.argv with
  | program :: shim_path :: rest ->
    shim := Unix.realpath shim_path;
    (* The shim's path is this test's own argument; Alcotest sees the rest. *)
    run ~argv:(Array.of_list (program :: rest)) "exec shim effect box"
      [ ( "effect box",
          [ test_case "the other Keeper's token is out of reach" `Slow
              test_other_keeper_token_is_out_of_reach
          ; test_case "own root, /tmp and the system paths stay open" `Slow
              test_own_root_tmp_and_system_paths_stay_open
          ; test_case "HOME and TMPDIR are the Keeper's own" `Quick
              test_home_and_tmpdir_are_the_keepers_own
          ; test_case "a granted root that is not there refuses the request" `Quick
              test_a_granted_root_that_is_not_there_refuses_the_request
          ; test_case "the probe advertises the box" `Quick test_probe_advertises_the_box ] )
      ]
  | _ -> failwith "usage: test_exec_shim_effect_box.exe MASC_EXEC_SHIM [alcotest args]"
