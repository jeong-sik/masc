(* [Workspace.default_config] builds a config on a cache miss while it holds the
   cache lock. The build stats the filesystem through Eio, which suspends the
   calling fiber, and every fiber of a domain shares one thread. A lock that
   raises when the thread that holds it locks it again therefore fails the next
   caller instead of making it wait. At server boot the maintenance pass asked
   for the config of one base path once per Keeper while the first build was
   still stat-ing, and each of the 41 calls raised
   Sys_error "Mutex.lock: Resource deadlock avoided". *)
open Alcotest
open Masc

(* Both base paths start cold: the cache is emptied before the scheduler runs
   and the Eio filesystem is installed, so a build has to stat through Eio. *)
let with_cold_cache f =
  let first = Filename.temp_dir "default-config-cold-first-" "" in
  let second = Filename.temp_dir "default-config-cold-second-" "" in
  Fun.protect
    ~finally:(fun () ->
      Workspace.reset_default_config_cache ();
      Fs_compat.remove_tree first;
      Fs_compat.remove_tree second)
    (fun () ->
      Workspace.reset_default_config_cache ();
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        Fun.protect ~finally:Fs_compat.clear_fs (fun () -> f ~first ~second)))

let test_waiters_share_the_first_build () =
  with_cold_cache (fun ~first ~second:_ ->
    let callers = 8 in
    let asked = ref 0 in
    let asked_when_served = ref [] in
    let ask _ =
      incr asked;
      let config = Workspace.default_config first in
      asked_when_served := !asked :: !asked_when_served;
      config
    in
    let configs = Eio.Fiber.List.map ask (List.init callers Fun.id) in
    (* The first build suspends inside the lock, so every other caller has
       asked before any caller is served. A build that never suspended would
       serve the first caller after one ask and the test would prove nothing. *)
    check (list int) "every caller asked before any was served"
      (List.init callers (fun _ -> callers)) !asked_when_served;
    match configs with
    | [] -> fail "no caller returned"
    | config :: others ->
      List.iter
        (fun other -> check bool "one cached config" true (other == config))
        others)

let test_other_base_path_waits_instead_of_raising () =
  with_cold_cache (fun ~first ~second ->
    let configs = Eio.Fiber.List.map Workspace.default_config [ first; second ] in
    List.iter2
      (fun path config ->
        check string "config belongs to the base path it was asked for" path
          config.Workspace.workspace_path)
      [ first; second ] configs)

let test_restored_request_restores_test_scope () =
  with_cold_cache (fun ~first ~second ->
    Adopted_workspace.with_adopted None @@ fun () ->
    let old = Workspace.default_config first in
    ignore (Workspace.default_config second);
    let again = Workspace.default_config first in
    check bool "same store still reusable" true (old == again);
    check (option string) "implicit reads follow selected config" (Some again.base_path)
      (Adopted_workspace.root ()))

let test_request_follows_checkout () =
  with_cold_cache (fun ~first ~second:_ ->
    Adopted_workspace.with_adopted None @@ fun () ->
    let nested = Filename.concat first "work" in
    Unix.mkdir nested 0o700;
    let original = Workspace.default_config nested in
    check string "initial root" nested original.base_path;
    let git = Filename.concat first ".git" in
    Unix.mkdir git 0o700;
    Out_channel.with_open_bin (Filename.concat git "HEAD") (fun _ -> ());
    let current = Workspace.default_config nested in
    check string "requested directory retained" nested current.workspace_path;
    check string "now shares checkout state" first current.base_path;
    check string "backend follows revived checkout"
      (Filename.concat first Common.masc_dirname) current.backend_config.base_path)

let test_temporary_request_follows_link_changes () =
  with_cold_cache (fun ~first ~second ->
    (* Classification only. No workspace is opened on either target. *)
    let request = Filename.concat first "request" in
    let outside = Filename.dir_sep in
    let escapes () = Workspace.resolved_base_escapes_temp_request request outside in
    Unix.symlink outside request;
    check bool "outside link" false (escapes ());
    Unix.unlink request;
    Unix.symlink second request;
    check bool "link now names temporary storage" true (escapes ());
    Unix.unlink request;
    check bool "missing child under temporary parent" true (escapes ());
    let cwd = Unix.getcwd () in
    let first = Unix.realpath first in
    Fun.protect ~finally:(fun () -> Unix.chdir cwd) (fun () ->
      Unix.chdir first;
      check string "relative and absolute spellings of an absent path agree"
        (Filename.concat first "new")
        (Fs_compat.realpath_lenient "absent/../new");
      check bool "missing relative child below the temporary working directory"
        true (Workspace.resolved_base_escapes_temp_request "new" outside)))

let test_cache_lifetime_follows_filesystem () =
  with_cold_cache (fun ~first ~second:_ ->
    Adopted_workspace.with_adopted None @@ fun () ->
    let fs = Option.get (Fs_compat.get_fs_opt ()) in
    let original = Workspace.default_config first in
    Fs_compat.clear_fs ();
    let no_fs = Workspace.default_config first in
    (match no_fs.backend with
     | Workspace.Memory _ -> ()
     | Workspace.FileSystem _ -> fail "reused an uninstalled filesystem");
    Fs_compat.set_fs fs;
    let restored = Workspace.default_config first in
    (match restored.backend with
     | Workspace.FileSystem _ -> ()
     | Workspace.Memory _ -> fail "retained a degraded backend");
    check string "store restored" original.base_path restored.base_path;
    check bool "warm configuration reused" true (restored == Workspace.default_config first))

let in_scratch ~parent f =
  let fs = Option.get (Fs_compat.get_fs_opt ()) in
  Workspace.with_scratch_config ~fs ~temp_dir:parent f

let test_scratch_owns_its_files () =
  with_cold_cache (fun ~first ~second ->
    let git = Filename.concat first ".git" in
    Unix.mkdir git 0o700;
    Out_channel.with_open_bin (Filename.concat git "HEAD") (fun _ -> ());
    let parent = Filename.concat first "artifacts" in
    Unix.mkdir parent 0o700;
    Adopted_workspace.with_adopted (Some second) @@ fun () ->
    let path = in_scratch ~parent (fun config ->
      let root = config.Workspace.base_path in
      check string "private directory below requested parent"
        (Unix.realpath parent) (Filename.dirname (Filename.dirname root));
      check string "requested and resolved roots agree" root config.workspace_path;
      check string "backend under fresh root"
        (Filename.concat root Common.masc_dirname) config.backend_config.base_path;
      (match config.backend with
       | FileSystem _ -> ()
       | Memory _ -> fail "scratch store degraded to Memory");
      ignore (Workspace.init config ~agent_name:None);
      check bool "state in fresh store" true (Sys.file_exists (Workspace.state_path config));
      check bool "backlog in fresh store" true (Sys.file_exists (Workspace.backlog_path config));
      check (option string) "ambient workspace unchanged" (Some second) (Adopted_workspace.root ());
      root)
    in
    check bool "child removed" false (Sys.file_exists path);
    check (array string) "private parent removed" [||] (Sys.readdir parent);
    List.iter (fun workspace ->
      check bool "no state written to the parent or the adopted workspace"
        false (Sys.file_exists (Filename.concat workspace Common.masc_dirname)))
      [ first; parent; second ])

let test_scratch_concurrent_cleanup () =
  with_cold_cache (fun ~first ~second ->
    let released, release = Eio.Promise.create () in
    let first_ready, signal_ready = Eio.Promise.create () in
    let root = ref None in
    let exception Interrupted in
    Eio.Fiber.both
      (fun () ->
         try
           in_scratch ~parent:first (fun a ->
             root := Some a.base_path;
             Eio.Promise.resolve signal_ready a;
             Eio.Promise.await released;
             raise Interrupted)
         with Interrupted -> ())
      (fun () ->
         let a = Eio.Promise.await first_ready in
         let other = in_scratch ~parent:first (fun b ->
           check bool "concurrent roots differ" false (String.equal a.base_path b.base_path);
           Unix.symlink second (Filename.concat b.base_path "external");
           b.base_path)
         in
         check bool "completed root removed" false (Sys.file_exists other);
         check bool "sibling still live" true (Sys.is_directory a.base_path);
         check bool "link target intact" true (Sys.is_directory second);
         Eio.Promise.resolve release ());
    check bool "raised callback cleaned up" false (Sys.file_exists (Option.get !root)))

let test_scratch_replaced_before_cleanup ~callback_fails () =
  with_cold_cache (fun ~first ~second ->
    let marker = ref None in
    let exception Work_failed in
    let reported =
      try
        in_scratch ~parent:first (fun config ->
          let path = config.base_path in
          Unix.rename path (Filename.concat second "moved");
          Unix.mkdir path 0o700;
          let file = Filename.concat path "keep" in
          Out_channel.with_open_bin file (fun channel -> output_string channel "other");
          marker := Some file;
          if callback_fails then raise Work_failed);
        false
      with
      | Work_failed -> callback_fails
      | Failure _ -> not callback_fails
    in
    check bool "first failure reported" true reported;
    check string "replacement survived" "other"
      (In_channel.with_open_bin (Option.get !marker) In_channel.input_all))

let test_scratch_unavailable_store () =
  with_cold_cache (fun ~first ~second ->
    let fs = Option.get (Fs_compat.get_fs_opt ()) in
    let closed =
      Eio.Switch.run (fun sw -> Eio.Path.open_dir ~sw Eio.Path.(fs / second))
    in
    let invoked = ref false in
    let unavailable =
      try
        Workspace.with_scratch_config ~temp_dir:first ~fs:closed (fun _ -> invoked := true);
        false
      with Eio.Io _ | Invalid_argument _ -> true
    in
    check bool "closed filesystem refused" true unavailable;
    check bool "no callback with an unusable store" false !invoked;
    check (array string) "failed setup cleaned up" [||] (Sys.readdir first))

let test_scratch_cancellation () =
  with_cold_cache (fun ~first ~second:_ ->
    let created, signal_created = Eio.Promise.create () in
    let path = Eio.Fiber.first
        (fun () ->
           in_scratch ~parent:first (fun config ->
             Eio.Promise.resolve signal_created config.base_path;
             Eio.Fiber.await_cancel ()))
        (fun () -> Eio.Promise.await created)
    in
    check bool "cancelled callback cleaned up" false (Sys.file_exists path))

let () =
  run "workspace default_config concurrent"
    [ ( "cold cache"
      , [ test_case "waiters share the first build" `Quick
            test_waiters_share_the_first_build
        ; test_case "another base path waits instead of raising" `Quick
            test_other_base_path_waits_instead_of_raising
        ; test_case "cached store restores its test workspace" `Quick
            test_restored_request_restores_test_scope
        ; test_case "cached request follows the current Git root" `Quick
            test_request_follows_checkout
        ; test_case "classify a replaced link before reuse" `Quick
            test_temporary_request_follows_link_changes
        ; test_case "do not retain an uninstalled filesystem" `Quick
            test_cache_lifetime_follows_filesystem
        ] )
    ; ( "scratch store"
      , [ test_case "writes stay in the allocated directory" `Quick
            test_scratch_owns_its_files
        ; test_case "overlapping lifetimes and cleanup on error" `Quick
            test_scratch_concurrent_cleanup
        ; test_case "replacement survives cleanup" `Quick
            (test_scratch_replaced_before_cleanup ~callback_fails:false)
        ; test_case "cleanup cannot mask the callback failure" `Quick
            (test_scratch_replaced_before_cleanup ~callback_fails:true)
        ; test_case "store creation failed" `Quick test_scratch_unavailable_store
        ; test_case "cleanup on cancellation" `Quick test_scratch_cancellation
        ] )
    ]
