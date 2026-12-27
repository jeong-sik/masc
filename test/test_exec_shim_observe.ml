open Alcotest

(* Exercise the actual pre-exec boundary in a disposable child, through the
   same Exec_shim.restrict_self the shim calls; the parent never enters the
   sandbox. *)
let apply_box scratch =
  match Exec_shim.restrict_self scratch true true with
  | Exec_shim.Box_applied -> ()
  | Exec_shim.Box_refused_no_new_privs | Exec_shim.Box_refused_write
  | Exec_shim.Box_refused_socket ->
    failwith "the Observe box did not apply"
;;

let with_fd path flags f =
  let fd = Unix.openfile path flags 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)
;;

let assert_denied label expected operation =
  match operation () with
  | () -> fail (label ^ " unexpectedly succeeded")
  | exception Unix.Unix_error (actual, _, _) when actual = expected -> ()
;;

let test_observe_discard_without_persistent_effects () =
  check
    bool
    "CI kernel must support the actual Observe boundary"
    true
    (Exec_shim.observe_supported ());
  let root = Filename.temp_file "masc-observe-device-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  let scratch = Filename.concat root "scratch" in
  let persistent = Filename.concat root "persistent" in
  let alias = Filename.concat root "persistent-link" in
  let created = Filename.concat root "new-file" in
  let scratch_file = Filename.concat scratch "scratch-output" in
  Unix.mkdir scratch 0o700;
  let sentinel = "persistent content must survive" in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun path -> if Sys.file_exists path then Sys.remove path)
        [ alias; persistent; created; scratch_file ];
      Unix.rmdir scratch;
      Unix.rmdir root)
    (fun () ->
       with_fd persistent [ Unix.O_CREAT; Unix.O_WRONLY ] (fun fd ->
         check
           int
           "fixture written"
           (String.length sentinel)
           (Unix.write_substring fd sentinel 0 (String.length sentinel)));
       Unix.symlink persistent alias;
       flush_all ();
       let pid = Unix.fork () in
       if pid = 0
       then (
         let status =
           try
             apply_box scratch;
             with_fd "/dev/null" [ Unix.O_RDWR ] (fun fd ->
               let discarded = "ordinary observer output" in
               check
                 int
                 "discard device accepts output"
                 (String.length discarded)
                 (Unix.write_substring fd discarded 0 (String.length discarded));
               check int "discard device reads EOF" 0 (Unix.read fd (Bytes.create 1) 0 1));
             (* Shell redirection uses O_TRUNC as well as a writable open. *)
             let shell =
               Unix.create_process
                 "/bin/sh"
                 [| "sh"; "-c"; "printf discarded >/dev/null" |]
                 Unix.stdin
                 Unix.stdout
                 Unix.stderr
             in
             check
               bool
               "ordinary discard redirection works"
               true
               (snd (Unix.waitpid [] shell) = Unix.WEXITED 0);
             let diff_status right =
               let git = Unix.create_process "git"
                 [| "git"; "-C"; root; "diff"; "--no-index"; "--no-ext-diff";
                    "--no-textconv"; "--exit-code"; persistent; right |]
                 Unix.stdin Unix.stdout Unix.stderr in
               snd (Unix.waitpid [] git)
             in
             check bool "unchanged diff is payload exit zero" true
               (diff_status persistent = Unix.WEXITED 0);
             check bool "changed diff is payload exit one under the same Observe policy" true
               (diff_status "/dev/null" = Unix.WEXITED 1);
             List.iter
               (fun path ->
                  assert_denied "persistent write" Unix.EACCES (fun () ->
                    with_fd path [ Unix.O_WRONLY; Unix.O_TRUNC ] (fun _ -> ()));
                  (* truncate(2) opens nothing: Landlock refuses it by a right
                     of its own. *)
                  assert_denied "persistent truncate" Unix.EACCES (fun () ->
                    Unix.truncate path 0))
               [ persistent; alias ];
             assert_denied "persistent create" Unix.EACCES (fun () ->
               with_fd created [ Unix.O_CREAT; Unix.O_WRONLY ] (fun _ -> ()));
             assert_denied "other character device write" Unix.EACCES (fun () ->
               with_fd "/dev/zero" [ Unix.O_WRONLY ] (fun _ -> ()));
             List.iter
               (fun kind ->
                  assert_denied "network socket" Unix.EPERM (fun () ->
                    Unix.close (Unix.socket Unix.PF_INET kind 0)))
               [ Unix.SOCK_STREAM; Unix.SOCK_DGRAM ];
             (* IORING_OP_SOCKET makes a socket without socket(2), so the box
                refuses io_uring_setup itself. The seccomp answer comes
                before the kernel's own, so the check holds on a kernel
                without io_uring as well. *)
             let io_uring =
               Unix.create_process
                 "python3"
                 [| "python3"; "-I"; "-B"; "-c";
                    "import ctypes, errno, sys\n\
                     IO_URING_SETUP = 425\n\
                     IO_URING_PARAMS_BYTES = 120\n\
                     QUEUE_ENTRIES = 4\n\
                     libc = ctypes.CDLL(None, use_errno=True)\n\
                     params = ctypes.create_string_buffer(IO_URING_PARAMS_BYTES)\n\
                     fd = libc.syscall(IO_URING_SETUP, QUEUE_ENTRIES, params)\n\
                     sys.exit(0 if fd == -1 and ctypes.get_errno() == errno.EPERM else 3)\n" |]
                 Unix.stdin
                 Unix.stdout
                 Unix.stderr
             in
             check
               bool
               "io_uring_setup is refused with EPERM"
               true
               (snd (Unix.waitpid [] io_uring) = Unix.WEXITED 0);
             with_fd scratch_file [ Unix.O_CREAT; Unix.O_WRONLY ] (fun fd ->
               check int "scratch is still writable" 1 (Unix.write_substring fd "x" 0 1));
             0
           with
           | exn ->
             prerr_endline (Printexc.to_string exn);
             1
         in
         flush_all ();
         Unix._exit status);
       let _, status = Unix.waitpid [] pid in
       check bool "actual Observe child passed" true (status = Unix.WEXITED 0);
       with_fd persistent [ Unix.O_RDONLY ] (fun fd ->
         let bytes = Bytes.create (String.length sentinel + 1) in
         let count = Unix.read fd bytes 0 (Bytes.length bytes) in
         check
           string
           "workspace content unchanged"
           sentinel
           (Bytes.sub_string bytes 0 count));
       check bool "workspace file not created" false (Sys.file_exists created);
       Printf.printf
         "Observe child: /dev/null read/write and shell discard succeeded; persistent \
          writes, creation, TCP/UDP sockets and io_uring_setup denied; parent verified \
          unchanged content.\n\
          %!")
;;

let test_git_status_fsmonitor_is_confined () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  check bool "Observe boundary available" true (Exec_shim.observe_supported ());
  let root = Filename.temp_dir "masc-status-observe-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let scratch = Filename.concat root "scratch" in
  Unix.mkdir scratch 0o700;
  let git_env = [| "PATH=" ^ Sys.getenv "PATH"; "HOME=" ^ root;
    "GIT_CONFIG_NOSYSTEM=1"; "GIT_CONFIG_GLOBAL=/dev/null" |] in
  let git args =
    let argv = Array.of_list (["git"; "-C"; root] @ args) in
    let pid = Unix.create_process_env "git" argv git_env Unix.stdin Unix.stdout Unix.stderr in
    snd (Unix.waitpid [] pid) in
  let git_ok args = check bool "Git fixture command succeeds" true (git args = Unix.WEXITED 0) in
  git_ok ["-c"; "init.templateDir="; "init"; "--quiet"];
  Fs_compat.save_file (Filename.concat root "tracked.txt") "tracked\n";
  git_ok ["add"; "tracked.txt"];
  let hook = Filename.concat root ".git/fsmonitor-probe" in
  Fs_compat.save_file hook "#!/bin/sh\nprintf invoked > 'scratch/fsmonitor-invoked'\nprintf observed > '.git/fsmonitor-invoked'\nprintf \"token\\000\"\n";
  Unix.chmod hook 0o700;
  git_ok ["config"; "core.fsmonitor"; hook];
  git_ok ["status"; "--short"];
  let marker = Filename.concat root ".git/fsmonitor-invoked" in
  check string "plain status invokes a writing repository hook" "observed" (Fs_compat.load_file marker);
  let invocation_marker = Filename.concat scratch "fsmonitor-invoked" in
  check string "baseline hook also records invocation" "invoked" (Fs_compat.load_file invocation_marker);
  Sys.remove marker;
  Sys.remove invocation_marker;
  flush_all ();
  let pid = Unix.fork () in
  if pid = 0 then (
    let exit_code = try
      apply_box scratch;
      git_ok ["status"; "--short"];
      0
    with error -> prerr_endline (Printexc.to_string error); 1 in
    flush_all (); Unix._exit exit_code);
  check bool "status remains executable under enforced Observe" true
    (snd (Unix.waitpid [] pid) = Unix.WEXITED 0);
  check string "confined hook actually executed" "invoked" (Fs_compat.load_file invocation_marker);
  check bool "Observe prevents fsmonitor persistent write" false (Sys.file_exists marker)
;;

(* The answer names the step that refused, and no step after it applies. A
   scratch that does not exist refuses the Landlock step, and so does a link
   at its path. The socket filter that would follow is then never installed
   and a socket still opens. Exit 2 is a box that answered anything but
   [Box_refused_write]. *)
let test_refused_write_step_is_named_and_ends_the_box () =
  check bool "Observe boundary available" true (Exec_shim.observe_supported ());
  let root = Filename.temp_dir "masc-observe-refused-scratch-" "" in
  let elsewhere = Filename.concat root "elsewhere" in
  let link = Filename.concat root "link" in
  Unix.mkdir elsewhere 0o700;
  Unix.symlink elsewhere link;
  Fun.protect
    ~finally:(fun () ->
      Unix.unlink link;
      Unix.rmdir elsewhere;
      Unix.rmdir root)
    (fun () ->
       List.iter
         (fun (label, scratch) ->
            flush_all ();
            let pid = Unix.fork () in
            if pid = 0
            then (
              let status =
                try
                  match Exec_shim.restrict_self scratch true true with
                  | Exec_shim.Box_refused_write ->
                    Unix.close (Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0);
                    0
                  | Exec_shim.Box_applied | Exec_shim.Box_refused_no_new_privs
                  | Exec_shim.Box_refused_socket ->
                    2
                with
                | exn ->
                  prerr_endline (Printexc.to_string exn);
                  1
              in
              flush_all ();
              Unix._exit status);
            check
              bool
              (label ^ ": the refused write step is named and the socket filter after it is not applied")
              true
              (snd (Unix.waitpid [] pid) = Unix.WEXITED 0))
         [ "no scratch", Filename.concat root "missing"; "a link to a directory", link ])
;;

let make_files directory count =
  Unix.mkdir directory 0o700;
  for number = 1 to count do
    with_fd
      (Filename.concat directory (Printf.sprintf "file-%d" number))
      [ Unix.O_CREAT; Unix.O_WRONLY ]
      ignore
  done
;;

let test_a_scratch_goes_with_everything_in_it () =
  check bool "Observe boundary available" true (Exec_shim.observe_supported ());
  let root = Filename.temp_dir "masc-observe-cleanup-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let scratch = Filename.concat root "scratch" in
       make_files scratch 2;
       let closed = Filename.concat scratch "closed" in
       make_files closed 2;
       Unix.chmod closed 0o500;
       Exec_shim.remove_scratch scratch;
       check bool "the scratch is gone" false (Sys.file_exists scratch);
       (* The program that starts the shim may ignore its children's ends, and
          the shim inherits that. *)
       make_files scratch 2;
       let before = Sys.signal Sys.sigchld Sys.Signal_ignore in
       Fun.protect
         ~finally:(fun () -> Sys.set_signal Sys.sigchld before)
         (fun () -> Exec_shim.remove_scratch scratch);
       check bool "and also where nobody waits for a child" false (Sys.file_exists scratch))
;;

(* What a payload left behind can still change the scratch while it is
   removed. Here a name in it leads to a directory outside and back again,
   and both hold files of the same names. *)
let test_nothing_outside_a_scratch_goes_with_it () =
  check bool "Observe boundary available" true (Exec_shim.observe_supported ());
  let rounds = 50 in
  let files = 20 in
  let left_behind_lifetime_sec = 60 in
  let root = Filename.temp_dir "masc-observe-cleanup-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let outside = Filename.concat root "outside" in
       make_files outside files;
       for round = 1 to rounds do
         let scratch = Filename.concat root (Printf.sprintf "scratch-%d" round) in
         let inner = Filename.concat scratch "inner" in
         let aside = Filename.concat scratch "aside" in
         Unix.mkdir scratch 0o700;
         make_files inner files;
         flush_all ();
         match Unix.fork () with
         | 0 ->
           ignore (Unix.alarm left_behind_lifetime_sec : int);
           Fun.protect
             ~finally:(fun () -> Unix._exit 1)
             (fun () ->
                while true do
                  List.iter
                    (fun step -> try step () with Unix.Unix_error _ -> ())
                    [ (fun () -> Unix.rename inner aside)
                    ; (fun () -> Unix.symlink outside inner)
                    ; (fun () -> Unix.unlink inner)
                    ; (fun () -> Unix.rename aside inner)
                    ]
                done)
         | left_behind ->
           Fun.protect
             ~finally:(fun () ->
               Unix.kill left_behind Sys.sigkill;
               ignore (Unix.waitpid [] left_behind : int * Unix.process_status))
             (fun () -> Exec_shim.remove_scratch scratch)
       done;
       check int "every file outside is still there" files (Array.length (Sys.readdir outside)))
;;

let () =
  run
    "exec shim Observe"
    [ ( "Git repository hooks", [test_case "status fsmonitor effects stay confined" `Quick test_git_status_fsmonitor_is_confined] )
    ; ( "box outcome"
      , [ test_case
            "a refused write step is named and ends the box"
            `Quick
            test_refused_write_step_is_named_and_ends_the_box
        ] )
    ; ( "scratch"
      , [ test_case
            "a scratch goes with everything in it"
            `Quick
            test_a_scratch_goes_with_everything_in_it
        ; test_case
            "nothing outside a scratch goes with it"
            `Quick
            test_nothing_outside_a_scratch_goes_with_it
        ] )
    ; ( "discard device"
      , [ test_case
            "discard output without persistent effects"
            `Quick
            test_observe_discard_without_persistent_effects
        ] )
    ]
;;
