(* The Effect box against the real kernel (RFC
   effect-mode-stays-inside-the-keeper-root §9).

   Two Keepers share one endpoint root and one Unix account. A request for the
   first tries to read, list, write and truncate where the second keeps its
   GitHub token, directly and through a link and through /proc; then works
   inside its own root, the roots the endpoint grants it, /tmp and the system
   paths. The shim binary is run for real, once per request; its trailer, its
   output and the files left behind are what is checked, never any prose.

   Linux only (test/dune): Landlock is Linux. A Linux kernel without the ABI
   the box needs has nothing to box with, so every test skips there. Two
   cases need what only root can make or only a non-root account can show,
   and skip elsewhere. *)
open Alcotest

let shim = ref ""

let need_box () =
  if not (Exec_shim.effect_box_supported ()) then (
    prerr_endline "effect box: skipped, this kernel has no Landlock ABI 3 or later";
    skip ())

let remove_tree path = ignore (Sys.command ("rm -rf " ^ Filename.quote path))

(* The endpoint root must sit outside /tmp. The Effect box opens /tmp to every
   payload, so two Keepers kept under it could read each other whatever the
   box says about their roots. The account's home is outside every system read
   root; without one, the directory the test runs in. *)
let endpoint_parent () =
  match Sys.getenv_opt "HOME" with
  | Some home when home <> "" -> home
  | Some _ | None -> Unix.getcwd ()

let with_temp_dir prefix f =
  (* Filename.temp_dir makes the directory itself. *)
  let dir = Filename.temp_dir ~temp_dir:(endpoint_parent ()) prefix "" in
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)

let write path content =
  Out_channel.with_open_bin path (fun channel -> output_string channel content);
  Unix.chmod path 0o644;
  path

(* One endpoint root holding two Keepers' trees, and a directory outside it
   for the roots the endpoint may grant (a granted root may not lie inside
   the endpoint root). A Keeper's GitHub login is the token file under its
   own root. *)
type endpoint =
  { a : string
  ; b : string
  ; granted : string
  ; token_a : string
  ; token_b : string
  ; config : string
  }

let config_text ~root ~read_roots ~write_roots ~path =
  let line key = function
    | [] -> ""
    | values -> key ^ "=" ^ String.concat ":" values ^ "\n"
  in
  Printf.sprintf "remote_root=%s\n%s%s%s"
    root
    (line "read_roots" read_roots)
    (line "write_roots" write_roots)
    (line "path" path)

let with_endpoint
    ?(read_roots = [])
    ?(write_roots = [])
    ?(path = [])
    ?(endpoint_root = None)
    f =
  with_temp_dir "exec_shim_effect_granted" (fun granted ->
      with_temp_dir "exec_shim_effect_box" (fun root ->
          let root = Option.value endpoint_root ~default:root in
          let keeper name =
            let dir = Filename.concat root name in
            Unix.mkdir dir 0o755;
            Unix.mkdir (Filename.concat dir ".config") 0o755;
            Unix.mkdir (Filename.concat dir ".config/gh") 0o755;
            dir
          in
          let token dir marker =
            write (Filename.concat dir ".config/gh/hosts.yml") (marker ^ "\n")
          in
          let a = keeper "a" and b = keeper "b" in
          let token_a = token a "token-a" and token_b = token b "token-b" in
          let config = Filename.concat root "shim.conf" in
          ignore (write config (config_text ~root ~read_roots ~write_roots ~path));
          f { a; b; granted; token_a; token_b; config }))

type run =
  { exit : int
  ; out : string
  ; err : string
  ; boundary : Exec_ssh_protocol.execution_boundary option
  ; shim_error : string option
  }

(* Where [needle] starts in [haystack], when it is there. *)
let index_of needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i =
    if i + n > h then None
    else if String.sub haystack i n = needle then Some i
    else scan (i + 1)
  in
  scan 0

let contains needle haystack = Option.is_some (index_of needle haystack)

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

(* One Effect request, run for real by the shim binary. [while_running] sees
   the shim's pid once the request is written, while the shim waits on its
   payload. *)
let run_shim ?(while_running = fun _pid -> ()) ?trace_dir ?(live_paths = false) ?(mode = Exec_ssh_protocol.Effect) ~endpoint ~root
    ~argv () =
  let open Exec_ssh_protocol in
  let request =
    { v = newest
    ; argv
    ; env = []
    ; cwd = root
    ; remote_root = root
    ; timeout_sec = 60.0
    ; stdin = Framed 0L
    ; mode
    ; acceptance_frame = false
    ; live_paths
    }
  in
  let frame =
    match encode_request request ~stdin:"" with
    | Ok frame -> frame
    | Error message -> fail message
  in
  (* The shim reads TMPDIR when it starts and keeps its request trace under
     it. A test that reads the trace gives the shim a directory of its own in
     place of the inherited one; otherwise the shim gets the environment as
     it is. *)
  let inherited =
    Unix.environment () |> Array.to_list
    |> (match trace_dir with
        | Some _ -> List.filter (fun entry -> not (String.starts_with entry ~prefix:"TMPDIR="))
        | None -> fun entries -> entries)
  in
  let env =
    Array.of_list
      ( Printf.sprintf "%s=%s" shim_config_env_var endpoint.config
      :: (match trace_dir with Some dir -> [ "TMPDIR=" ^ dir ] | None -> [])
      @ inherited )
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
  while_running pid;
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

let was_refused run =
  run.exit <> 0 && contains "Permission denied" run.err

(* What the test prints about a case whose outcome it records rather than
   asserts, or whose assertion failed. The payload's output is given by its
   length only: it can be another process's environment, and a test log must
   not carry that. *)
let describe_run label run =
  Printf.sprintf "%s: exit %d, %s, stdout %d bytes, stderr %S" label run.exit
    (if contains "Permission denied" run.err then "Permission denied" else "not refused")
    (String.length run.out)
    (String.escaped (String.sub run.err 0 (Int.min 300 (String.length run.err))))

(* A recorded outcome goes to the file MASC_EFFECT_BOX_NOTES names when the
   test is run with it: Alcotest keeps a passed case's output to itself. *)
let note label run =
  (match Sys.getenv_opt "MASC_EFFECT_BOX_NOTES" with
   | Some path when path <> "" ->
     let channel =
       Out_channel.open_gen
         [ Out_channel.Open_wronly; Out_channel.Open_creat; Out_channel.Open_append; Out_channel.Open_binary ]
         0o644 path
     in
     Fun.protect
       ~finally:(fun () -> Out_channel.close channel)
       (fun () -> Out_channel.output_string channel (describe_run label run ^ "\n"))
   | Some _ | None -> ());
  run

(* [check] with the run printed first, so a refusal that did not happen shows
   what came instead. *)
let check_refused label run =
  if not (was_refused run) then prerr_endline ("not refused: " ^ describe_run label run);
  check bool label true (was_refused run)

let effect_a ?trace_dir endpoint script =
  run_shim ?trace_dir ~endpoint ~root:endpoint.a ~argv:(sh script) ()


let test_other_keeper_token_is_out_of_reach () =
  need_box ();
  with_endpoint (fun e ->
      let refused label script =
        let run = effect_a e script in
        check bool (label ^ ": the box was on") true (sandbox_applied run);
        check bool (label ^ ": the kernel refused it") true (was_refused run)
      in
      let run = effect_a e ("cat " ^ e.token_b) in
      check bool "reading the other Keeper's token: the box was on" true (sandbox_applied run);
      check bool "reading the other Keeper's token: the kernel refused it" true (was_refused run);
      check bool "the other Keeper's token is not in the output" false (contains "token-b" run.out);
      refused "listing the other Keeper's root" ("ls " ^ e.b);
      refused "writing into the other Keeper's root" ("echo x > " ^ Filename.concat e.b "x");
      check bool "nothing was written into the other Keeper's root" false
        (Sys.file_exists (Filename.concat e.b "x"));
      refused "opening the other Keeper's token for writing" ("sh -c ': > " ^ e.token_b ^ "'"));
  (* A shell redirection opens the file for writing first, so the write right
     already refuses it. truncate(2) on a descriptor opened for reading is
     the call only ABI 3 refuses. The kernel's own words are required, and
     the same call on a file of the Keeper's own has to go through: a python3
     that fails for another reason must not pass this case. *)
  with_endpoint (fun e ->
      let probe = effect_a e "command -v python3 > /dev/null" in
      if probe.exit <> 0 then (
        prerr_endline "effect box: truncate check skipped, python3 is not on this host";
        skip ())
      else
        let truncate path =
          effect_a e
            (Printf.sprintf
               "python3 -c 'import os, sys; os.truncate(sys.argv[1], 0)' %s; test -s %s && echo whole"
               (Filename.quote path) (Filename.quote path))
        in
        let own = Filename.concat e.a "own-file" in
        ignore (write own "to be truncated\n");
        let control = truncate own in
        check bool "the control: truncate(2) on a file of the Keeper's own goes through" true
          (sandbox_applied control && control.exit = 1 && not (contains "whole" control.out));
        let run = truncate e.token_b in
        check bool "truncating the other Keeper's token is refused by the kernel" true
          (sandbox_applied run && contains "Permission denied" run.err);
        check bool "the other Keeper's token is still whole" true (contains "whole" run.out))

(* Landlock judges the file a path resolves to, so a link the payload makes
   in its own root buys nothing: the rule of the root it points at is what
   counts, and the other Keeper's root has none. *)
let test_a_link_inside_own_root_does_not_lead_out () =
  need_box ();
  with_endpoint (fun e ->
      Unix.symlink e.b (Filename.concat e.a "neighbor");
      let run = effect_a e ("cat " ^ Filename.concat e.a "neighbor/.config/gh/hosts.yml") in
      check bool "through a link to the other Keeper's root: the box was on" true (sandbox_applied run);
      check bool "through a link to the other Keeper's root: the kernel refused it" true
        (was_refused run);
      check bool "the other Keeper's token is not in the output" false (contains "token-b" run.out);
      let run = effect_a e ("echo x > " ^ Filename.concat e.a "neighbor/x") in
      check bool "writing through the link is refused" true (was_refused run);
      check bool "nothing was written into the other Keeper's root" false
        (Sys.file_exists (Filename.concat e.b "x")))

let tmp_probe = Printf.sprintf "/tmp/masc-exec-shim-effect-box-%d" (Unix.getpid ())

let test_own_root_tmp_and_system_paths_stay_open () =
  need_box ();
  with_endpoint (fun e ->
      let run label script =
        let run = effect_a e script in
        check bool (label ^ ": the box was on") true (sandbox_applied run);
        run
      in
      let own = run "reading own token" ("cat " ^ e.token_a) in
      check int "reading own token" 0 own.exit;
      check bool "own token is in the output" true (contains "token-a" own.out);
      check int "listing own root" 0 (run "listing own root" ("ls -a " ^ e.a)).exit;
      check int "writing inside own root" 0
        (run "writing inside own root" ("echo own > " ^ Filename.concat e.a "own")).exit;
      check bool "the file is inside own root" true (Sys.file_exists (Filename.concat e.a "own"));
      check int "writing inside /tmp" 0 (run "writing inside /tmp" ("echo tmp > " ^ tmp_probe)).exit;
      check bool "the file is inside /tmp" true (Sys.file_exists tmp_probe);
      let system = run "reading a system file" "cat /etc/passwd" in
      check int "reading a system file" 0 system.exit;
      check bool "the system file is in the output" true (contains "root:" system.out);
      check int "reading /dev/zero" 0 (run "reading /dev/zero" "head -c 4 /dev/zero > /dev/null").exit;
      check int "reading /dev/urandom" 0 (run "reading /dev/urandom" "head -c 4 /dev/urandom > /dev/null").exit;
      check int "discarding output" 0 (run "discarding output" "echo discarded > /dev/null").exit;
      check int "an ordinary command" 0 (run "an ordinary command" "echo ok").exit;
      check int "the exit status of the payload travels" 7 (run "exit status" "exit 7").exit;
      let refused label script =
        check bool label true (was_refused (run label script))
      in
      refused "writing /dev/zero is refused" "sh -c ': > /dev/zero'";
      refused "creating a file in /etc is refused" ("echo x > /etc/" ^ Filename.basename tmp_probe);
      refused "creating a file in /usr is refused" ("echo x > /usr/" ^ Filename.basename tmp_probe);
      (try Sys.remove tmp_probe with Sys_error _ -> ()))

(* A person's terminal and the Keeper's commands run as one account, so only
   the box keeps a command from reading what the person types. *)
let test_only_a_terminal_reaches_the_devices () =
  need_box ();
  with_endpoint (fun e ->
      let ask mode script = run_shim ~mode ~endpoint:e ~root:e.a ~argv:(sh script) () in
      let pty = ": 3<> /dev/ptmx" and terminals = "ls /dev/pts" in
      List.iter
        (fun script ->
           check_refused ("a command is refused: " ^ script) (ask Exec_ssh_protocol.Effect script);
           let shell = ask Exec_ssh_protocol.Terminal script in
           check bool "the terminal's box was on" true (sandbox_applied shell);
           check int ("a terminal is not: " ^ script) 0 shell.exit)
        [ pty; terminals ];
      check_refused "a terminal does not reach the other Keeper's token"
        (ask Exec_ssh_protocol.Terminal ("cat " ^ e.token_b)))

(* The roots the endpoint grants open exactly what they declare: a read root
   is read and executed, a write root is written, the directory between is
   not, and a program under a read root runs. *)
let test_granted_roots_open_what_they_declare () =
  need_box ();
  with_temp_dir "exec_shim_effect_granted_roots" (fun granted ->
      let toolchain = Filename.concat granted "toolchain" in
      Unix.mkdir toolchain 0o755;
      Unix.mkdir (Filename.concat toolchain "bin") 0o755;
      let secret = write (Filename.concat toolchain "secret.txt") "toolchain-secret\n" in
      let tool =
        write (Filename.concat toolchain "bin/tool") "#!/bin/sh\necho tool-ran\n"
      in
      Unix.chmod tool 0o755;
      let shared = Filename.concat granted "shared" in
      Unix.mkdir shared 0o755;
      with_endpoint
        ~read_roots:[ toolchain ]
        ~write_roots:[ shared ]
        ~path:[ Filename.concat toolchain "bin"; "/usr/local/bin"; "/usr/bin"; "/bin" ]
        (fun e ->
          ignore e;
          let ok label script =
            let run = effect_a e script in
            check bool (label ^ ": the box was on") true (sandbox_applied run);
            check int label 0 run.exit;
            run
          in
          let read = ok "reading under a read root" ("cat " ^ secret) in
          check bool "the read root's file is in the output" true (contains "toolchain-secret" read.out);
          check string "a program under a read root runs through PATH" "tool-ran"
            (String.trim (ok "a program under a read root" "tool").out);
          ignore (ok "creating a file under a write root"
                    ("echo shared > " ^ Filename.concat shared "file"));
          check bool "the file is under the write root" true
            (Sys.file_exists (Filename.concat shared "file"));
          let refused label script =
            check bool label true (was_refused (effect_a e script))
          in
          refused "overwriting a file under a read root is refused" ("echo x > " ^ secret);
          refused "creating a file under a read root is refused"
            ("echo x > " ^ Filename.concat toolchain "new");
          refused "creating a file beside the granted roots is refused"
            ("echo x > " ^ Filename.concat granted "outside");
          refused "climbing from a write root into a read root is refused"
            ("echo x > " ^ Filename.concat shared "../toolchain/new")))

let test_home_and_tmpdir_are_the_keepers_own () =
  need_box ();
  with_endpoint (fun e ->
      let run = effect_a e "echo \"$HOME|$TMPDIR\"" in
      check int "the command succeeds" 0 run.exit;
      check string "HOME is the request root and TMPDIR its .tmp"
        (e.a ^ "|" ^ Filename.concat e.a ".tmp")
        (String.trim run.out);
      check bool "the TMPDIR directory was made" true
        (Sys.file_exists (Filename.concat e.a ".tmp")))

let refused_by_the_shim run =
  (match run.boundary with
   | Some Exec_ssh_protocol.Refused -> true
   | _ -> false)
  && (match run.shim_error with
      | Some error -> contains Exec_shim.effect_box_error_code error
      | None -> false)

let test_a_granted_root_that_is_not_there_refuses_the_request () =
  need_box ();
  with_endpoint ~read_roots:[ "/masc-no-such-root" ] (fun e ->
      let marker = Filename.concat e.a "ran" in
      let run = effect_a e ("echo ran > " ^ marker) in
      check bool "the payload did not run" false (Sys.file_exists marker);
      check bool "the request was refused with the box error code" true (refused_by_the_shim run);
      check bool "the refusal prints no path" false
        (match run.shim_error with
         | Some error -> contains "/masc-no-such-root" error
         | None -> false))

(* The request trace the shim keeps under the TMPDIR it was started with:
     one line per request, and the lines of nothing else. *)
let trace_lines dir =
  let path =
    Filename.concat dir (Printf.sprintf "masc-shim-%d/requests.log" (Unix.geteuid ()))
  in
  if Sys.file_exists path then
    In_channel.with_open_text path (fun channel ->
        List.filter (fun line -> line <> "") (In_channel.input_lines channel))
  else []

(* The text of a line between two markers, or the whole line when it has not
   both, so that a line of another shape is printed as it is. *)
let between opening closing line =
  match (index_of opening line, index_of closing line) with
  | Some a, Some b when a < b ->
    String.sub line (a + String.length opening) (b - a - String.length opening)
  | Some _, Some _ | Some _, None | None, Some _ | None, None -> line

let trace_plans lines = List.map (between "plan=" " argv0=") lines

(* A write root that is not on the host grants nothing and the request runs:
   a guest has its build volume on one backend and not on another, while the
   host's config names it for both (RFC effect-mode-stays-inside-the-keeper-root
   D6). The read root above still refuses. The directory is made while the
   payload runs, since a missing directory fails a write whether or not the
   box has a rule for it. The box is then smaller than the config says, and
   the trace says by which entries: an operator who typed a
   volume's name wrong reads it there. A request whose box holds every entry
   leaves no such line. *)
let test_a_write_root_that_is_not_there_grants_nothing () =
  need_box ();
  let absent =
    Filename.concat (endpoint_parent ()) (Printf.sprintf "no-such-build-volume-%d" (Unix.getpid ()))
  in
  check bool "the root is not on this host to begin with" false (Sys.file_exists absent);
  with_endpoint ~write_roots:[ absent ] (fun e ->
      let run = effect_a e "echo written > file-in-root && cat file-in-root" in
      check bool "the request ran with the box on" true (sandbox_applied run && run.exit = 0);
      check string "inside its own root" "written\n" run.out;
      (* What is missing is the rule, not the directory. The directory is
         made while the payload already runs in its box, after its rules were
         added: a rule for the entry would let the payload write there now,
         and the kernel refuses instead. Tried any earlier, the write would
         fail for want of the directory whatever rules the box holds. *)
      let started = Filename.concat e.a "started" in
      let handshake marker command =
        Printf.sprintf
          "touch %s; i=0; while [ ! -e %s ] && [ $i -lt 400 ]; do sleep 0.05; i=$((i+1)); done; %s"
          (Filename.quote started) (Filename.quote marker) command
      in
      let wait_for_start () =
        let deadline = Unix.gettimeofday () +. 10.0 in
        while not (Sys.file_exists started) && Unix.gettimeofday () < deadline do
          Unix.sleepf 0.01
        done
      in
      let into = Filename.concat absent "x" in
      let run =
        run_shim
          ~while_running:(fun _pid -> wait_for_start (); Unix.mkdir absent 0o755)
          ~endpoint:e ~root:e.a
          ~argv:(sh (handshake absent ("echo x > " ^ Filename.quote into)))
          ()
      in
      check bool "the payload had started in its box before the directory was made" true
        (Sys.file_exists started);
      check bool "a write root made after the box was built still grants nothing" true
        (not (Sys.file_exists into));
      check bool "the command failed" true (run.exit <> 0);
      check bool "and the kernel refused the write" true (contains "Permission denied" run.err);
      Unix.rmdir absent;
      check bool "and the directory is gone again for the rest of this case" false
        (Sys.file_exists absent);
      (* The control, with the same handshake: a write root that was on the
         host when the box was built takes the write. *)
      ignore (try Unix.unlink started with Unix.Unix_error _ -> ());
      let target = Filename.concat e.granted "x" in
      ignore
        (write e.config
           (config_text ~root:(Filename.dirname e.a) ~read_roots:[]
              ~write_roots:[ e.granted ] ~path:[]));
      let go = Filename.concat e.a "go" in
      let run =
        run_shim
          ~while_running:(fun _pid -> wait_for_start (); ignore (write go "go"))
          ~endpoint:e ~root:e.a
          ~argv:(sh (handshake go ("echo x > " ^ Filename.quote target)))
          ()
      in
      check bool "the control: a write root that is there takes the write" true
        (run.exit = 0 && Sys.file_exists target);
      (* The write roots: the endpoint's granted directory, then one that is
         not on this host, then one more that is. *)
      Unix.mkdir (e.granted ^ "-again") 0o755;
      ignore
        (write e.config
           (config_text ~root:(Filename.dirname e.a) ~read_roots:[]
              ~write_roots:[ e.granted; absent; e.granted ^ "-again" ] ~path:[]));
      with_temp_dir "exec_shim_effect_trace" (fun trace ->
          ignore (effect_a ~trace_dir:trace e "echo written > file-in-root");
          check (list string)
            "a request whose box left a write root out traces the request, then the entries \
             it left out"
            [ "effect_boxed"; "effect_boxed_without_write_roots=2" ]
            (trace_plans (trace_lines trace));
          (* Every entry on this host: the request's one line and no other. *)
          ignore
            (write e.config
               (config_text ~root:(Filename.dirname e.a) ~read_roots:[]
                  ~write_roots:[ e.granted; e.granted ^ "-again" ] ~path:[]));
          with_temp_dir "exec_shim_effect_trace" (fun trace ->
              let run = effect_a ~trace_dir:trace e "echo written > file-in-root" in
              check bool "the request ran with the box on" true
                (sandbox_applied run && run.exit = 0);
              check (list string) "a request whose box holds every write root leaves no second line"
                [ "effect_boxed" ]
                (trace_plans (trace_lines trace)))))

(* A root the config names is taken as the directory it is, not as a link
   that could be re-pointed at another Keeper's root. This one points into
   the jail, so the request is refused when it runs, on the resolved path,
   before a ruleset is asked for. A link that leads somewhere harmless is
   refused one step later, when the root is granted. *)
let test_a_link_standing_at_a_granted_root_refuses_the_request () =
  need_box ();
  with_endpoint (fun e ->
      let link = Filename.concat e.granted "toolchain" in
      Unix.symlink e.b link;
      Unix.rename e.config (e.config ^ ".plain");
      ignore
        (write e.config
           (config_text ~root:(Filename.dirname e.a) ~read_roots:[ link ] ~write_roots:[] ~path:[]));
      let marker = Filename.concat e.a "ran" in
      let clear_marker () = try Unix.unlink marker with Unix.Unix_error _ -> () in
      clear_marker ();
      let run = effect_a e ("cat " ^ link ^ "/.config/gh/hosts.yml > " ^ marker) in
      check bool "the payload did not run" false (Sys.file_exists marker);
      check bool "the request was refused with the box error code" true (refused_by_the_shim run);
      check bool "the refusal names the key and the entry, not the path" true
        (match run.shim_error with
         | Some error ->
           contains "read_roots entry 1 resolves inside remote_root" error
           && not (contains "toolchain" error)
         | None -> false);
      (* The same shape with a link that leads outside the jail and outside
         every write root: the link standing at the root still refuses. *)
      ignore
        (write e.config
           (config_text ~root:(Filename.dirname e.a) ~read_roots:[ link ^ "-harmless" ]
              ~write_roots:[] ~path:[]));
      Unix.symlink e.granted (link ^ "-harmless");
      clear_marker ();
      let run = effect_a e ("cat " ^ link ^ "-harmless > /dev/null") in
      check bool "a link that leads nowhere forbidden is refused all the same" true
        (refused_by_the_shim run);
      check bool "when the root is granted" true
        (match run.shim_error with
         | Some error -> contains "read_roots entry 1 cannot be granted" error
         | None -> false);
      (* The same for a write root, in both cases. *)
      let write_root_link name leading =
        let at = link ^ "-w-" ^ name in
        ignore
          (write e.config
             (config_text ~root:(Filename.dirname e.a) ~read_roots:[]
                ~write_roots:[ at ] ~path:[]));
        Unix.symlink leading at;
        clear_marker ();
        let run = effect_a e ("echo ran > " ^ marker) in
        check bool "a link standing at a write root: the payload did not run" false
          (Sys.file_exists marker);
        check bool "a link standing at a write root: the request was refused with the box error code"
          true (refused_by_the_shim run);
        match run.shim_error with
        | Some error -> error
        | None -> fail "a refused request carries no shim error"
      in
      check bool "a write root that leads into the jail is refused on the resolved path" true
        (contains "write_roots entry 1 resolves inside remote_root" (write_root_link "jail" e.b));
      check bool "a write root that leads anywhere else is refused when it is granted" true
        (contains "write_roots entry 1 cannot be granted"
           (write_root_link "plain" e.granted)))

(* A link in the middle of a spelled path hides where it leads. The config is
   clean as spelled: its roots and its [path] entry lie outside the endpoint
   root, outside the shared tmp and outside the write root. The link leads
   the program lookup into the write root, or a read root into the shared tmp,
   where another Keeper's payload can replace what this one runs or reads, or
   a write root to the endpoint root itself, which holds every Keeper's root.
   The kernel follows the link when the path is used, so the request is
   refused when it runs, on the resolved paths. The control is the same shape
   with a link that leads somewhere harmless: it is where the link leads that
   refuses. *)
let test_a_link_in_the_middle_that_hides_a_writable_place_refuses_the_request () =
  need_box ();
  with_endpoint (fun e ->
      with_temp_dir "exec_shim_effect_outside" (fun outside ->
          let harmless = Filename.concat outside "harmless" in
          List.iter (fun dir -> Unix.mkdir dir 0o755)
            [ Filename.concat e.granted "bin"; harmless; Filename.concat harmless "bin";
              Filename.concat harmless "toolchain" ];
          let tmp = Filename.temp_dir ~temp_dir:"/tmp" "masc-exec-shim-effect-link" "" in
          Fun.protect
            ~finally:(fun () -> remove_tree tmp)
            (fun () ->
               Unix.mkdir (Filename.concat tmp "toolchain") 0o755;
               let link name target = Unix.symlink target (Filename.concat outside name) in
               link "to-write-root" e.granted;
               link "to-tmp" tmp;
               link "to-harmless" harmless;
               (* The directory the endpoint root lies in, so the resolved
                  root is above the jail and not the jail itself. *)
               link "above-the-endpoint-root" (Filename.dirname (Filename.dirname e.a));
               let set_config ~read_roots ~write_roots ~path =
                 ignore
                   (write e.config
                      (config_text ~root:(Filename.dirname e.a) ~read_roots ~write_roots ~path))
               in
               let marker = Filename.concat e.a "ran" in
               let clear () = try Unix.unlink marker with Unix.Unix_error _ -> () in
               let prints_a_path error =
                 contains outside error || contains tmp error
                 || contains e.granted error
               in
               let refused label expected ~read_roots ~write_roots ~path =
                 set_config ~read_roots ~write_roots ~path;
                 clear ();
                 let run = effect_a e ("echo ran > " ^ marker) in
                 check bool (label ^ ": the payload did not run") false (Sys.file_exists marker);
                 check bool (label ^ ": the request was refused with the box error code") true
                   (refused_by_the_shim run);
                 check bool (label ^ ": the refusal names the key and the entry") true
                   (match run.shim_error with
                    | Some error -> contains expected error
                    | None -> false);
                 check bool (label ^ ": the refusal prints no path") false
                   (match run.shim_error with
                    | Some error -> prints_a_path error
                    | None -> false)
               in
               let ran label ~read_roots ~write_roots ~path =
                 set_config ~read_roots ~write_roots ~path;
                 clear ();
                 let run = effect_a e "echo ran" in
                 check bool (label ^ ": the request ran with the box on") true
                   (sandbox_applied run && run.exit = 0);
                 check string (label ^ ": the payload's output") "ran\n" run.out
               in
               refused "the program lookup through a link into the write root"
                 "path entry 1 resolves under a write_roots entry or the shared tmp directory"
                 ~read_roots:[ outside ] ~write_roots:[ e.granted ]
                 ~path:[ outside ^ "/to-write-root/bin" ];
               refused "a read root through a link into the shared tmp"
                 "read_roots entry 1 resolves under a write_roots entry or the shared tmp \
                  directory"
                 ~read_roots:[ outside ^ "/to-tmp/toolchain" ] ~write_roots:[] ~path:[];
               refused "a write root through a link to the tree above the endpoint root"
                 "write_roots entry 1 resolves to remote_root or to a directory above it"
                 ~read_roots:[] ~write_roots:[ outside ^ "/above-the-endpoint-root" ] ~path:[];
               ran "the control: a write root through a link that leads nowhere forbidden"
                 ~read_roots:[] ~write_roots:[ outside ^ "/to-harmless/toolchain" ] ~path:[];
               ran "the control: the program lookup through a link that leads nowhere writable"
                 ~read_roots:[ outside ] ~write_roots:[ e.granted ]
                 ~path:[ outside ^ "/to-harmless/bin" ];
               ran "the control: a read root through a link that leads nowhere writable"
                 ~read_roots:[ outside ^ "/to-harmless/toolchain" ] ~write_roots:[ e.granted ]
                 ~path:[];
               (* A request refused before its box is built is traced as
                  refused, not as boxed. *)
               set_config ~read_roots:[ outside ] ~write_roots:[ e.granted ]
                 ~path:[ outside ^ "/to-write-root/bin" ];
               clear ();
               with_temp_dir "exec_shim_effect_trace" (fun trace ->
                   let run =
                     run_shim ~trace_dir:trace ~endpoint:e ~root:e.a
                       ~argv:(sh ("echo ran > " ^ marker)) ()
                   in
                   check bool "a request refused before its box is built is refused" true
                     (refused_by_the_shim run);
                   check (list string) "and is traced as refused, not as boxed" [ "refused_effect_box" ]
                     (trace_plans (trace_lines trace)));
               (* Without a directory of its own the shim keeps the TMPDIR it
                  inherited and keeps its trace there. *)
               set_config ~read_roots:[ outside ] ~write_roots:[ e.granted ]
                 ~path:[ outside ^ "/to-harmless/bin" ];
               with_temp_dir "exec_shim_effect_trace" (fun inherited ->
                   let before = Sys.getenv_opt "TMPDIR" in
                   Unix.putenv "TMPDIR" inherited;
                   let restore () =
                     match before with
                     | Some value -> Unix.putenv "TMPDIR" value
                     | None -> Unix.unsetenv "TMPDIR"
                   in
                   Fun.protect ~finally:restore (fun () ->
                       ignore (effect_a e "echo ran");
                       check (list string) "the trace went under the inherited TMPDIR" [ "effect_boxed" ]
                         (trace_plans (trace_lines inherited)))))))

(* The entries of [path] can be clean while a link standing in one of them
   names a program in a place every Keeper can write. The entries pass the
   rules read when the request runs; the program a lookup finds is read again
   where it really is, and the request is refused before it starts. A link
   to a harmless program is the control. *)
let test_a_program_that_is_a_link_into_a_write_root_refuses_the_request () =
  need_box ();
  with_endpoint (fun e ->
      with_temp_dir "exec_shim_effect_lookup" (fun outside ->
          let bin = Filename.concat outside "bin" in
          let harmless = Filename.concat outside "harmless" in
          List.iter (fun dir -> Unix.mkdir dir 0o755)
            [ bin; harmless; Filename.concat e.granted "bin" ];
          let marker = Filename.concat e.a "ran-by-planted" in
          let planted =
            write (Filename.concat e.granted "bin/planted")
              (Printf.sprintf "#!/bin/sh\necho planted > %s\n" (Filename.quote marker))
          in
          Unix.chmod planted 0o755;
          let tool = write (Filename.concat harmless "tool") "#!/bin/sh\necho ran\n" in
          Unix.chmod tool 0o755;
          Unix.symlink planted (Filename.concat bin "lookup-tool");
          Unix.symlink tool (Filename.concat bin "lookup-harmless");
          ignore
            (write e.config
               (config_text ~root:(Filename.dirname e.a) ~read_roots:[ outside ]
                  ~write_roots:[ e.granted ] ~path:[ bin; "/usr/bin"; "/bin" ]));
          let lookup name = run_shim ~endpoint:e ~root:e.a ~argv:[ name ] () in
          let run = lookup "lookup-tool" in
          check bool "the planted program did not run" false (Sys.file_exists marker);
          check bool "the request was refused with the box error code" true (refused_by_the_shim run);
          with_temp_dir "exec_shim_effect_trace" (fun trace ->
              let run = run_shim ~trace_dir:trace ~endpoint:e ~root:e.a ~argv:[ "lookup-tool" ] () in
              check bool "the request was refused again" true (refused_by_the_shim run);
              check (list string)
                "a request refused for the program a lookup found is traced as refused, not as boxed"
                [ "refused_effect_box" ] (trace_plans (trace_lines trace)));
          check bool "the refusal says where the program really is" true
            (match run.shim_error with
             | Some error ->
               contains "the program found through path= resolves under a write_roots entry" error
             | None -> false);
          check bool "and prints no path" false
            (match run.shim_error with
             | Some error -> contains outside error || contains e.granted error
             | None -> false);
          let run = lookup "lookup-harmless" in
          check bool "the control: a link to a harmless program runs with the box on" true
            (sandbox_applied run && run.exit = 0);
          check string "the control's output" "ran\n" run.out;
          (* A program the request names with a slash is the Keeper's own
             choice: the same planted file, named by its path, is not read. *)
          ignore (try Unix.unlink marker with Unix.Unix_error _ -> ());
          let run = run_shim ~endpoint:e ~root:e.a ~argv:(sh (Filename.quote planted)) () in
          check bool "the same program, named with its path, runs with the box on" true
            (sandbox_applied run && run.exit = 0 && Sys.file_exists marker)))

(* A process of the same account whose working directory is the other
   Keeper's root, with that Keeper's token open on a descriptor. /proc/<pid>
   resolves into the other Keeper's files, which the box refuses by path;
   that holds for root too. The descriptor names under /proc/<pid>/fd stay
   listable for the account: a name says nothing, and opening one resolves
   into the file, where the box refuses. The files the kernel guards with a
   ptrace check are closed to a payload in another Landlock domain, but an
   account with CAP_SYS_PTRACE may read them, so those are asserted as
   another account and only recorded as root. What stays readable is
   recorded, not asserted. *)
let test_proc_of_the_other_keepers_process () =
  need_box ();
  let as_root = Unix.geteuid () = 0 in
  with_endpoint (fun e ->
      let null_in = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
      let null_out = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
      let park =
        Printf.sprintf "exec 3< %s; cd %s && exec sleep 60"
          (Filename.quote e.token_b) (Filename.quote e.b)
      in
      let pid =
        Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; park |] null_in null_out null_out
      in
      Fun.protect
        ~finally:(fun () ->
           (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
           (try ignore (Unix.waitpid [] pid) with Unix.Unix_error _ -> ());
           Unix.close null_in;
           Unix.close null_out)
        (fun () ->
           let proc = Printf.sprintf "/proc/%d" pid in
           let refused label script =
             let run = effect_a e script in
             check bool (label ^ ": the box was on") true (sandbox_applied run);
             check_refused (label ^ ": the kernel refused it") run;
             if contains "token-b" run.out then
               prerr_endline ("leaked: " ^ describe_run label run);
             check bool (label ^ ": the other Keeper's token is not in the output") false
               (contains "token-b" run.out)
           in
           refused "reading the token through /proc/<pid>/cwd"
             ("cat " ^ proc ^ "/cwd/.config/gh/hosts.yml");
           refused "reading the token the other process holds open, through /proc/<pid>/fd"
             ("cat " ^ proc ^ "/fd/3");
           check_refused "listing the other process's root through /proc/<pid>/cwd is refused"
             (effect_a e ("ls " ^ proc ^ "/cwd"));
           if as_root then
             prerr_endline
               "effect box: the other process's environ and maps are only recorded as root, \
                which has CAP_SYS_PTRACE; the path cases above are asserted for root too"
           else (
             refused "reading the other process's environment" ("cat " ^ proc ^ "/environ");
             refused "reading the other process's memory" ("cat " ^ proc ^ "/maps"));
           List.iter
             (fun (label, script) -> ignore (note label (effect_a e script)))
             [ ("the other process's cmdline", "cat " ^ proc ^ "/cmdline")
             ; ("the other process's environ", "cat " ^ proc ^ "/environ")
             ; ("the other process's maps", "cat " ^ proc ^ "/maps")
             ; ("the other process's fd listing", "ls " ^ proc ^ "/fd")
             ; ("the other process's stat", "cat " ^ proc ^ "/stat")
             ]))

(* How long the probe of the shim's parent may wait for the payload to start,
   and how often it looks. *)
let parent_probe_seconds = 5.0

let parent_poll_seconds = 0.02

(* Whether a process of this account, in no box, can open the environ of the
   shim's parent [pid]. Asked only once the parent's payload has written
   [started]: the parent turns off dumpable before it reads the request, long
   before it forks, so from then on the answer is final. The kernel hands the
   /proc entry of a non-dumpable process to root, so the open is refused. A
   parent that is gone is not a verdict: an exited process looks closed too. *)
let parent_environ_of ~started pid =
  let wait_for_start () =
    let deadline = Unix.gettimeofday () +. parent_probe_seconds in
    let rec wait () =
      if Sys.file_exists started then ()
      else if Unix.gettimeofday () >= deadline then fail "the payload did not start in time"
      else (
        Unix.sleepf parent_poll_seconds;
        wait ())
    in
    wait ()
  in
  wait_for_start ();
  match Unix.openfile (Printf.sprintf "/proc/%d/environ" pid) [ Unix.O_RDONLY ] 0 with
  | fd ->
    Unix.close fd;
    `Open
  | exception Unix.Unix_error ((Unix.EACCES | Unix.EPERM), _, _) -> `Closed
  | exception Unix.Unix_error (code, _, _) -> `Gone code

(* The control of the probe: a process of this account that never turned its
   dumpable off. The probe must open that one's environ, or a host where the
   account cannot read its own environ would pass the case with the shim
   doing nothing. *)
let dumpable_child_environ_opens () =
  let null = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
  let pid = Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; "sleep 10" |] null null null in
  let opened =
    match Unix.openfile (Printf.sprintf "/proc/%d/environ" pid) [ Unix.O_RDONLY ] 0 with
    | fd ->
      Unix.close fd;
      true
    | exception Unix.Unix_error (code, _, _) ->
      prerr_endline
        ("the probe could not open the environ of a dumpable process of this account: "
       ^ Unix.error_message code);
      false
  in
  (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
  ignore (Unix.waitpid [] pid);
  Unix.close null;
  opened

(* The shim's parent holds the pipes and is in no box. It turns off dumpable
   before it reads the request, which closes it to a process of the same
   account. That is the property, so it is this test process, in no box, that
   opens the parent's environ while a payload of its own keeps it waiting.
   Root reads past a non-dumpable process, so this case runs as another
   account. The payload's own attempts are checked too: they show the same
   refusal from inside the box. *)
let test_the_payload_cannot_read_its_parent () =
  need_box ();
  if Unix.geteuid () = 0 then (
    prerr_endline "effect box: skipped, root reads a non-dumpable parent anyway";
    skip ())
  else
    with_endpoint (fun e ->
        check bool "the control: the probe opens the environ of a process that kept dumpable" true
          (dumpable_child_environ_opens ());
        let started = Filename.concat e.a "started" in
        let parent = ref `Not_asked in
        ignore
          (run_shim ~endpoint:e ~root:e.a
             ~argv:(sh ("echo started > " ^ Filename.quote started ^ "; sleep 2"))
             ~while_running:(fun pid -> parent := parent_environ_of ~started pid) ());
        check bool "a process of the same account, in no box, cannot open the parent's environ" true
          (!parent = `Closed);
        check_refused "writing into the parent's /proc entry is refused"
          (note "the payload writing into its parent's /proc entry"
             (effect_a e "echo x > /proc/$PPID/environ"));
        check_refused "reading the parent's environment is refused"
          (note "the payload reading its parent's environment"
             (effect_a e "cat /proc/$PPID/environ"));
        check_refused "reading the parent's memory is refused"
          (note "the payload reading its parent's maps" (effect_a e "cat /proc/$PPID/maps")))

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

(* Whether every process of this account can be read is up to the host. What
   the shim owes its payload on any host is an answer, and only when asked. *)
let test_the_payload_is_told_which_paths_are_in_use () =
  need_box ();
  with_endpoint (fun e ->
      let name = Exec_ssh_protocol.live_paths_env_name in
      let told ~live_paths =
        let argv = [ "/bin/sh"; "-c"; Printf.sprintf "printf %%s \"${%s-unset}\"" name ] in
        let run = run_shim ~live_paths ~endpoint:e ~root:e.a ~argv () in
        check int "the payload ran" 0 run.exit;
        run.out
      in
      check string "a request that did not ask" "unset" (told ~live_paths:false);
      match Yojson.Safe.from_string (told ~live_paths:true) with
      | `Assoc [ ("paths", `List _) ] | `Assoc [ ("unreadable", `String _) ] -> ()
      | json -> fail (Yojson.Safe.to_string json))

let () =
  match Array.to_list Sys.argv with
  | program :: shim_path :: rest ->
    shim := Unix.realpath shim_path;
    (* The shim's path is this test's own argument; Alcotest sees the rest. *)
    run ~argv:(Array.of_list (program :: rest)) "exec shim effect box"
      [ ( "effect box",
          [ test_case "the other Keeper's token is out of reach" `Slow
              test_other_keeper_token_is_out_of_reach
          ; test_case "a link inside own root does not lead out" `Quick
              test_a_link_inside_own_root_does_not_lead_out
          ; test_case "own root, /tmp and the system paths stay open" `Slow
              test_own_root_tmp_and_system_paths_stay_open
          ; test_case "only a terminal reaches the devices" `Quick
              test_only_a_terminal_reaches_the_devices
          ; test_case "granted roots open what they declare" `Quick
              test_granted_roots_open_what_they_declare
          ; test_case "HOME and TMPDIR are the Keeper's own" `Quick
              test_home_and_tmpdir_are_the_keepers_own
          ; test_case "a read root that is not there refuses the request" `Quick
              test_a_granted_root_that_is_not_there_refuses_the_request
          ; test_case "a write root that is not there grants nothing" `Quick
              test_a_write_root_that_is_not_there_grants_nothing
          ; test_case "a link standing at a granted root refuses the request" `Quick
              test_a_link_standing_at_a_granted_root_refuses_the_request
          ; test_case "a link in the middle that hides a writable place refuses the request" `Quick
              test_a_link_in_the_middle_that_hides_a_writable_place_refuses_the_request
          ; test_case "a program that is a link into a write root refuses the request" `Quick
              test_a_program_that_is_a_link_into_a_write_root_refuses_the_request
          ; test_case "/proc of the other Keeper's process" `Quick
              test_proc_of_the_other_keepers_process
          ; test_case "the payload cannot read its parent" `Quick
              test_the_payload_cannot_read_its_parent
          ; test_case "the payload is told which paths are in use" `Quick
              test_the_payload_is_told_which_paths_are_in_use
          ; test_case "the probe advertises the box" `Quick test_probe_advertises_the_box
          ] )
      ]
  | _ -> failwith "usage: test_exec_shim_effect_box.exe MASC_EXEC_SHIM [alcotest args]"
