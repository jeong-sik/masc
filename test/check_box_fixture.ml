(* A checker box for tests: an SSH endpoint no Keeper can reach, behind
   {!Ssh_stand_in}. Its stub shim answers the probe, reads the framed request,
   and runs the request's argv in the request's cwd on this machine, with the
   request's stdin and time limit, then writes the shim's trailer. The
   endpoint's [remote_root] is a local temporary folder, so a run's folder, its
   two uploaded files and its removal can be seen on disk.

   A test executable that uses {!fixture} calls {!box_stub_main} when its
   first argument is [--box-stub]: the stub is the executable itself. *)

open Masc

let write_all fd content =
  let bytes = Bytes.unsafe_of_string content in
  let rec loop offset =
    if offset < Bytes.length bytes
    then loop (offset + Unix.write fd bytes offset (Bytes.length bytes - offset))
  in
  loop 0
;;

let read_exact fd length =
  let bytes = Bytes.create length in
  let rec loop offset =
    if offset < length
    then (
      let got = Unix.read fd bytes offset (length - offset) in
      if got = 0 then failwith "box stub: truncated frame" else loop (offset + got))
  in
  loop 0;
  Bytes.unsafe_to_string bytes
;;

let save path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

(* A run of this id finds a box whose first step fails with a long text. *)
let wordy_run = "wordy-prepare"

(* Runs one request the way the shim would, without its box: the argv in
   the request's cwd, stdin from the frame, killed at the request's limit.
   Each request's jail, cwd and program go to a log, one line each, so a
   test can see where every step was rooted. *)
let box_stub_main () =
  let log_path = Sys.argv.(2) in
  let args = Array.to_list (Array.sub Sys.argv 3 (Array.length Sys.argv - 3)) in
  if args = [ "--probe" ]
  then (
    write_all Unix.stdout
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
         ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
         ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
         ; release = None
         ; source_identity = None
         ; boot_id = None
         } ^ "\n");
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let body_len = Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int in
  let request, stdin =
    match Exec_ssh_protocol.decode_request (header ^ read_exact Unix.stdin body_len) with
    | Ok decoded -> decoded
    | Error error -> failwith ("box stub could not read the frame: " ^ error)
  in
  let log = open_out_gen [ Open_append; Open_creat; Open_binary ] 0o600 log_path in
  Printf.fprintf log "%s %s %s\n" request.remote_root request.cwd
    (String.concat " " (List.filteri (fun i _ -> i < 3) request.argv));
  close_out log;
  let scratch = Filename.get_temp_dir_name () in
  let stdin_path = Filename.temp_file ~temp_dir:scratch "box-stdin-" "" in
  let stdout_path = Filename.temp_file ~temp_dir:scratch "box-stdout-" "" in
  let stderr_path = Filename.temp_file ~temp_dir:scratch "box-stderr-" "" in
  save stdin_path stdin;
  let open_fd path flags = Unix.openfile path flags 0o600 in
  let pid =
    match Unix.fork () with
    | 0 ->
      (try
         Unix.chdir request.cwd;
         Unix.dup2 (open_fd stdin_path [ Unix.O_RDONLY ]) Unix.stdin;
         Unix.dup2 (open_fd stdout_path [ Unix.O_WRONLY; Unix.O_TRUNC ]) Unix.stdout;
         Unix.dup2 (open_fd stderr_path [ Unix.O_WRONLY; Unix.O_TRUNC ]) Unix.stderr;
         Unix.execvp (List.hd request.argv) (Array.of_list request.argv)
       with
       | Unix.Unix_error (error, call, _) ->
         prerr_endline (call ^ ": " ^ Unix.error_message error);
         Unix._exit 127)
    | pid -> pid
  in
  let deadline = Unix.gettimeofday () +. request.timeout_sec in
  let rec wait () =
    let reaped, status = Unix.waitpid [ Unix.WNOHANG ] pid in
    if reaped <> 0
    then Some status
    else if Unix.gettimeofday () < deadline
    then (
      Unix.sleepf 0.02;
      wait ())
    else (
      Unix.kill pid Sys.sigkill;
      ignore (Unix.waitpid [] pid : int * Unix.process_status);
      None)
  in
  let prepares id =
    match request.argv with
    | [ "sh"; "-c"; _; "sh"; _; folder ] -> String.equal (Filename.basename folder) id
    | _ -> false
  in
  let status =
    match wait () with
    | Some (Unix.WEXITED 0) when prepares "signal-after-mkdir" ->
      (* The directory has been created, but prepare reports a signal
         before the shell can return a successful status. *)
      Some (Unix.WSIGNALED 15)
    | Some (Unix.WEXITED 0) when prepares wordy_run ->
      (* The box fails and says more about it than anyone keeps. *)
      Some (Unix.WEXITED 1)
    | result -> result
  in
  let trailer ?exit ?signal ?(timed_out = false) () =
    Exec_ssh_protocol.render_trailer
      ~execution_receipt:{ mode = request.mode; boundary = Sandbox_applied }
      { v = request.v; exit; signal; timed_out; shim_error = None; observed_syscalls = [] }
  in
  write_all Unix.stdout (read_file stdout_path);
  let stderr = if prepares wordy_run then String.make 20_000 'x' ^ "\n" else read_file stderr_path in
  List.iter Sys.remove [ stdin_path; stdout_path; stderr_path ];
  (match status with
   | None -> write_all Unix.stderr (stderr ^ trailer ~signal:9 ~timed_out:true ())
   | Some (Unix.WEXITED code) -> write_all Unix.stderr (stderr ^ trailer ~exit:code ())
   | Some (Unix.WSIGNALED signal | Unix.WSTOPPED signal) ->
     write_all Unix.stderr (stderr ^ trailer ~signal ()));
  exit 0
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let temp_dir () =
  let path = Filename.temp_file "masc-check-box-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Unix.realpath path
;;

let with_eio_env f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw (fun () -> f env)))
;;

let save_keeper ~base_path name body =
  save (Filename.concat base_path (".masc/config/keepers/" ^ name ^ ".toml")) body
;;

let save_remote_keeper ~base_path name home =
  save_keeper ~base_path name
    (Printf.sprintf
       "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = %S\n"
       home)
;;

(* Endpoints in one file are written as leaf tables: a file that repeats
   [exec] does not parse. *)
let table ~name ~host ?(port = 22) ~remote_root ~private_home () =
  Printf.sprintf
    "[exec.ssh.endpoints.%s]\nhost = %S\nuser = \"masc\"\nport = %d\nremote_root = %S\nprivate_home = %b\n"
    name host port remote_root private_home
;;

let request_log base_path = Filename.concat base_path "box-requests"

let requests base_path =
  if Sys.file_exists (request_log base_path)
  then
    read_file (request_log base_path)
    |> String.split_on_char '\n'
    |> List.filter (fun line -> line <> "")
  else []
;;

(* [web-checker] is the box: private, and no Keeper's own endpoint. Its
   account has a second name, [checker-alias]. [build-box] is where
   [keeper-a] runs, and [open-box] is a shared account. *)
let fixture () =
  let base_path = temp_dir () in
  let box_root = Filename.concat base_path "box" in
  Unix.mkdir box_root 0o700;
  Fs_compat.mkdir_p (Filename.concat base_path ".masc/config/keepers");
  save_remote_keeper ~base_path "keeper-a" "build-box";
  save
    (Filename.concat base_path ".masc/config/runtime.toml")
    (String.concat "\n"
       [ table ~name:"web-checker" ~host:"checker.example" ~remote_root:box_root
           ~private_home:true ()
       ; table ~name:"checker-alias" ~host:"CHECKER.EXAMPLE" ~remote_root:box_root
           ~private_home:false ()
       ; table ~name:"build-box" ~host:"build.example" ~remote_root:"/srv/masc"
           ~private_home:false ()
       ; table ~name:"open-box" ~host:"open.example" ~remote_root:"/srv/masc"
           ~private_home:false ()
       ; table ~name:"other-port" ~host:"checker.example" ~port:2222
           ~remote_root:"/srv/masc" ~private_home:false ()
       ]);
  Ssh_stand_in.save_registered_keys ~base_path;
  let ssh_bin =
    Ssh_stand_in.install ~dir:base_path
      ~shim:
        (Printf.sprintf "#!/bin/sh\nexec %s --box-stub %s \"$@\"\n"
           (shell_quote Sys.executable_name)
           (shell_quote (request_log base_path)))
      ()
  in
  base_path, box_root, ssh_bin
;;

let run_folder ~box_root id =
  Filename.concat (Filename.concat box_root Keeper_check_box_run.checks_dir) id
;;
