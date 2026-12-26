(** A server that is killed while it holds a workspace lock leaves the record
    of that lock behind. Each case here runs such a server in a process of its
    own, as this executable started again, and then starts the next server in
    this process.

    The clock of a start stands still at a moment before the record was
    written, so the record never expires and no case waits for real time. *)

open Alcotest
open Masc

module Paths = Workspace_utils_paths_backend
module Takeover = Server_startup_takeover

(* {1 The servers} *)

let take_lease ~run_dir base_path =
  match Takeover.acquire_base_path_lock ~run_dir base_path with
  | Takeover.Base_path_acquired lease -> lease
  | Takeover.Base_path_already_owned _ ->
    failwith "the BasePath lease is held by another process"
  | Takeover.Base_path_rejected rejection ->
    failwith (Takeover.base_path_lock_rejection_to_string rejection)
;;

let begin_tenure lease =
  match Takeover.begin_writer_tenure lease with
  | Takeover.Writer_tenure_begun -> ()
  | Takeover.Writer_lease_not_held -> failwith "the lease just taken is not held"
  | Takeover.Kernel_boot_unnamed -> failwith "this system names no boot of its kernel"
;;

(* Real seconds a case waits for what comes at once when the code is right. *)
let hang_guard_s = 60

let serve_flag = "--serve-until-stdin-ends"
let holds_the_lock = "L"

(* The server of the other process. It starts as a server does, takes the lock
   of the workspace state, says so, and keeps the lock until its standard input
   ends. Its alarm ends it when it hangs, so no wait for it is without an end. *)
let serve ~run_dir ~base_path =
  let (_ : int) = Unix.alarm hang_guard_s in
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  begin_tenure (take_lease ~run_dir base_path);
  let config = Workspace.default_config base_path in
  let (_ : string) = Workspace.init config ~agent_name:None in
  Workspace_utils_ops.with_file_lock config (Paths.state_path config) (fun () ->
    let (_ : int) =
      Unix.write_substring Unix.stdout holds_the_lock 0 (String.length holds_the_lock)
    in
    let (_ : int) = Unix.read Unix.stdin (Bytes.create 1) 0 1 in
    ())
;;

type server =
  { pid : int
  ; stdin : Unix.file_descr
  }

(* Returns once the server holds the lock. The end of this process closes
   [stdin] too, so a case that fails half way leaves no server behind. *)
let start_server ~run_dir ~base_path =
  let stdin_read, stdin_write = Unix.pipe ~cloexec:true () in
  let stdout_read, stdout_write = Unix.pipe ~cloexec:true () in
  let pid =
    Unix.create_process
      Sys.executable_name
      [| Sys.executable_name; serve_flag; run_dir; base_path |]
      stdin_read
      stdout_write
      Unix.stderr
  in
  Unix.close stdin_read;
  Unix.close stdout_write;
  let said = Bytes.create (String.length holds_the_lock) in
  let length = Unix.read stdout_read said 0 (Bytes.length said) in
  Unix.close stdout_read;
  check string "what the server says" holds_the_lock (Bytes.sub_string said 0 length);
  { pid; stdin = stdin_write }
;;

let status_of server =
  let (_ : int), status = Masc_test_deps.waitpid_nointr server.pid in
  status
;;

let kill_server server =
  Unix.kill server.pid Sys.sigkill;
  let status = status_of server in
  Unix.close server.stdin;
  check bool "the server was killed" true (status = Unix.WSIGNALED Sys.sigkill)
;;

let let_server_finish server =
  Unix.close server.stdin;
  check bool "the server released its lock and ended" true
    (status_of server = Unix.WEXITED 0)
;;

(* {1 The start} *)

(* No retry of a lock sleeps longer than this. The other sleep of a lock is
   the lifetime of its lease. *)
let longest_retry_delay_s = 0.5

module Still_clock = struct
  type t =
    { time : float
    ; retry_sleeps : int Atomic.t
    }

  type time = float

  let now t = t.time

  let sleep_until t wake =
    if wake -. t.time > longest_retry_delay_s
    then Eio.Fiber.await_cancel ()
    else (
      Atomic.incr t.retry_sleeps;
      Eio.Fiber.yield ())
  ;;
end

let retry_sleeps (clock : Still_clock.t) = Atomic.get clock.retry_sleeps

(* Runs [f] in this process as in a server that starts on [base_path]. *)
let starting ~time ~base_path f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let still_clock = { Still_clock.time; retry_sleeps = Atomic.make 0 } in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T (still_clock, Eio.Time.Pi.clock (module Still_clock))
  in
  Time_compat.set_clock clock;
  Fun.protect ~finally:(fun () ->
    Time_compat.clear_clock ();
    Fs_compat.clear_fs ())
  @@ fun () ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
       Eio.Time.with_timeout_exn
         (Eio.Stdenv.clock env)
         (float_of_int hang_guard_s)
         (fun () -> f still_clock (Workspace.default_config base_path)))
;;

let holding_the_lease ~run_dir ~base_path f =
  let lease = take_lease ~run_dir base_path in
  Fun.protect ~finally:(fun () -> Takeover.release_base_path_lease lease) (fun () -> f lease)
;;

let with_dirs f =
  let root = Filename.temp_dir "start-after-a-killed-server-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root)
  @@ fun () ->
  let made name =
    let path = Filename.concat root name in
    Unix.mkdir path 0o700;
    path
  in
  f ~base_path:(made "base") ~run_dir:(made "run") ~other_run_dir:(made "other-run")
;;

(* The killed server filed a message and did not come to count it. The next
   start counts it, and writes the state under the lock that was left behind. *)
let filed = 7

let file_a_message config =
  let name = Printf.sprintf "%d_operator_filed%s" filed Paths.committed_message_suffix in
  Out_channel.with_open_bin
    (Filename.concat (Paths.messages_dir config) name)
    (fun channel -> output_string channel "{}")
;;

let counted config = (Workspace.read_state config).message_seq

let test_the_next_start_does_not_wait () =
  with_dirs
  @@ fun ~base_path ~run_dir ~other_run_dir:(_ : string) ->
  let time = Unix.gettimeofday () in
  kill_server (start_server ~run_dir ~base_path);
  starting ~time ~base_path
  @@ fun clock config ->
  file_a_message config;
  holding_the_lease ~run_dir ~base_path
  @@ fun lease ->
  begin_tenure lease;
  let (_ : string) = Workspace.init config ~agent_name:None in
  check int "the first attempt at every lock succeeded" 0 (retry_sleeps clock);
  check int "the start wrote the state" filed (counted config)
;;

(* The same start without a tenure, as on a system that names no boot of its
   kernel. Nothing says that the writer has ended, so the record holds. This
   also shows that the case above meets a record that is in its way. *)
let test_without_a_tenure_the_record_holds () =
  with_dirs
  @@ fun ~base_path ~run_dir ~other_run_dir:(_ : string) ->
  let time = Unix.gettimeofday () in
  kill_server (start_server ~run_dir ~base_path);
  starting ~time ~base_path
  @@ fun clock config ->
  file_a_message config;
  holding_the_lease ~run_dir ~base_path
  @@ fun (_ : Takeover.base_path_lease) ->
  (match Workspace.init config ~agent_name:None with
   | exception Invalid_argument _ -> ()
   | (_ : string) -> fail "a start took a lock whose holder may live");
  check bool "it tried again until its attempts were spent" true (retry_sleeps clock > 0);
  check int "it wrote nothing" 0 (counted config)
;;

(* Two servers that name different lease directories both get the lease of one
   workspace, and each holds its own. Neither has ended. *)
let test_a_live_server_under_another_lease_keeps_its_lock () =
  with_dirs
  @@ fun ~base_path ~run_dir ~other_run_dir ->
  let time = Unix.gettimeofday () in
  let other = start_server ~run_dir:other_run_dir ~base_path in
  starting ~time ~base_path
  @@ fun (_ : Still_clock.t) config ->
  holding_the_lease ~run_dir ~base_path
  @@ fun lease ->
  begin_tenure lease;
  let takes_the_lock () =
    match Workspace_utils_ops.try_with_file_lock config (Paths.state_path config) ignore with
    | Workspace_utils_ops.Lock_acquired () -> true
    | Workspace_utils_ops.Lock_contended -> false
    | Workspace_utils_ops.Lock_unavailable detail -> fail detail
  in
  check bool "while the other server holds it" false (takes_the_lock ());
  let_server_finish other;
  check bool "once the other server released it" true (takes_the_lock ())
;;

let () =
  match Array.to_list Sys.argv with
  | [ _; flag; run_dir; base_path ] when String.equal flag serve_flag ->
    serve ~run_dir ~base_path
  | _ ->
    run
      "start after a killed server"
      [ ( "a lock left behind"
        , [ test_case "the next start does not wait for it" `Quick
              test_the_next_start_does_not_wait
          ; test_case "without a tenure it holds until it expires" `Quick
              test_without_a_tenure_the_record_holds
          ] )
      ; ( "a lock still held"
        , [ test_case "by a server under another lease" `Quick
              test_a_live_server_under_another_lease_keeps_its_lock
          ] )
      ]
;;
