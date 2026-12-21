(* Cold builds can suspend inside Eio. Waiters on that store must share
   setup without blocking the domain or a different store's callers. *)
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

let test_concurrent_base_paths () =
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

let require_store = function
  | Ok value -> value
  | Error error -> fail (Backend_types.show_error error)

let test_nested_requests_share_writes () =
  with_cold_cache (fun ~first ~second:_ ->
    Adopted_workspace.with_adopted (Some first) @@ fun () ->
    let git = Filename.concat first ".git" in
    Unix.mkdir git 0o700;
    Out_channel.with_open_bin (Filename.concat git "HEAD") (fun _ -> ());
    let nested = Filename.concat first "worktree" in
    Unix.mkdir nested 0o700;
    let backend request =
      let config = Workspace.default_config request in
      check string "caller retains requested path" request config.workspace_path;
      check string "one checkout" first config.base_path;
      match config.backend with
      | Workspace.FileSystem backend -> backend
      | Workspace.Memory _ -> fail "filesystem unavailable"
    in
    let root, child = Eio.Fiber.pair (fun () -> backend first) (fun () -> backend nested) in
    let module B = Backend.FileSystem in
    let list_keys db = B.list_keys db ~prefix:"" |> require_store in
    B.set root "first" "1" |> require_store;
    check (list string) "initial entries" [ "first" ] (list_keys root);
    B.set child "second" "2" |> require_store;
    check (list string) "root sees child write" [ "first"; "second" ] (list_keys root);
    B.delete root "second" |> require_store;
    check (list string) "child sees root removal" [ "first" ] (list_keys child);
    check bool "one backend owns both write locks" true (root == child);
    (* No wrapper config has been retained. The live backend alone must
       keep its write locks discoverable by both paths. *)
    Gc.full_major ();
    check bool "backend survives collection of its views" true (backend nested == root))

(* The first filesystem query on the cold request stops in a known place.
   [fork_promise] starts its child synchronously up to its first suspension,
   so no clock or scheduler timing threshold enters these checks. *)
let with_observed_fs f =
  with_cold_cache (fun ~first ~second ->
    Eio.Switch.run @@ fun sw ->
    let fs = Option.get (Fs_compat.get_fs_opt ()) in
    let (Eio.Resource.T (dir, ops), prefix) = fs in
    let module Dir = (val Eio.Resource.get ops Eio.Fs.Pi.Dir) in
    let intercept = ref None in
    let module Paused = struct
      include Dir
      let stat dir ~follow path =
        (match !intercept with
         | None -> ()
         | Some pause -> intercept := None; pause ());
        Dir.stat dir ~follow path
    end in
    let observed : Eio.Fs.dir_ty Eio.Path.t =
      Eio.Resource.T (dir, Eio.Resource.handler
        [Eio.Resource.H (Eio.Fs.Pi.Dir, (module Paused))]), prefix
    in
    let before = Workspace.default_config second in
    Fs_compat.set_fs observed;
    let ready = Workspace.default_config second in
    check bool "a distinct capability needs a distinct store" false (before.backend == ready.backend);
    f ~sw ~first ~second ~ready ~intercept)

let with_suspended_build f =
  with_observed_fs (fun ~sw ~first ~second ~ready ~intercept ->
    let resume, release = Eio.Promise.create () in
    intercept := Some (fun () -> Eio.Promise.await resume);
    let building = Eio.Fiber.fork_promise ~sw (fun () -> Workspace.default_config first) in
    check bool "build reached the filesystem" true (Option.is_none !intercept);
    let observation = Fun.protect
        ~finally:(fun () -> Eio.Promise.resolve release ())
        (fun () -> f ~sw ~first ~second ~ready)
    in
    observation (Eio.Promise.await_exn building))

let test_cancelled_setup_does_not_strand_waiters () =
  with_observed_fs (fun ~sw ~first ~second:_ ~ready ~intercept ->
    let started, publish = Eio.Promise.create () in
    intercept := Some (fun () -> Eio.Fiber.await_cancel ());
    let building =
      Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Cancel.sub @@ fun context ->
        Eio.Promise.resolve publish context;
        Workspace.default_config first)
    in
    let context = Eio.Promise.await started in
    let next = Eio.Fiber.fork_promise ~sw (fun () -> Workspace.default_config first) in
    let waiting = not (Eio.Promise.is_resolved next) in
    let during_setup = Adopted_workspace.root () in
    Eio.Cancel.cancel context Exit;
    check bool "second call waits for this store" true waiting;
    check (option string) "unfinished setup keeps the previous selection"
      (Some ready.base_path) during_setup;
    (match Eio.Promise.await building with
     | Error (Eio.Cancel.Cancelled _) -> ()
     | Error exn -> raise exn
     | Ok _ -> fail "cancelled setup returned a config");
    let ready = Eio.Promise.await_exn next in
    check bool "waiter published its own setup" true (Workspace.default_config first == ready))

let test_hot_store_during_cold_build () =
  with_suspended_build (fun ~sw ~first:_ ~second ~ready ->
    let read = Eio.Fiber.fork_promise ~sw (fun () -> Workspace.default_config second) in
    let served = Eio.Promise.is_resolved read in
    fun (finished : Workspace_utils_backend_setup.config) ->
      check (option string) "implicit scope follows the returning caller"
        (Some finished.base_path) (Adopted_workspace.root ());
      check bool "same ready store" true (Eio.Promise.await_exn read == ready);
      check bool "no wait on unrelated store" true served)

let test_reset_during_cold_build () =
  with_suspended_build (fun ~sw ~first ~second:_ ~ready:_ ->
    let reset = Eio.Fiber.fork_promise ~sw Workspace.reset_default_config_cache in
    let cleared = Eio.Promise.is_resolved reset in
    fun previous ->
      Eio.Promise.await_exn reset;
      check bool "reset independent of ongoing setup" true cleared;
      let current = Workspace.default_config first in
      check bool "detached setup cannot repopulate the cache" false (previous == current))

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

let test_worker_sees_usable_store () =
  with_cold_cache (fun ~first ~second:_ ->
    let git = Filename.concat first ".git" in
    Unix.mkdir git 0o700;
    Out_channel.with_open_bin (Filename.concat git "HEAD") (fun _ -> ());
    let nested = Filename.concat first "child" in
    Unix.mkdir nested 0o700;
    let hot = Workspace.default_config first in
    let kind (config : Workspace_utils_backend_setup.config) =
      match config.backend with Memory _ -> "memory" | FileSystem _ -> "file"
    in
    let same, cached, fresh = Eio_unix.run_in_systhread (fun () ->
      let same = Workspace.default_config first in
      let cached = Workspace.default_config nested in
      let fresh = Workspace_utils_backend_setup.default_config_uncached nested in
      kind same, kind cached, kind fresh)
    in
    check string "worker with a warm request" fresh same;
    check string "worker with a new request for that store" fresh cached;
    check bool "worker lookup preserves fiber store" true (Workspace.default_config first == hot))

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
        ; test_case "another base path builds concurrently" `Quick
            test_concurrent_base_paths
        ; test_case "cached store restores its test workspace" `Quick
            test_restored_request_restores_test_scope
        ; test_case "cached request follows the current Git root" `Quick
            test_request_follows_checkout
        ; test_case "nested requests share the checkout and write locks" `Quick
            test_nested_requests_share_writes
        ; test_case "ready store independent of unrelated setup" `Quick
            test_hot_store_during_cold_build
        ; test_case "waiter retries after setup cancellation" `Quick
            test_cancelled_setup_does_not_strand_waiters
        ; test_case "reset detaches an incomplete setup" `Quick test_reset_during_cold_build
        ; test_case "classify a replaced link before reuse" `Quick
            test_temporary_request_follows_link_changes
        ; test_case "worker lookup checks ambient capabilities" `Quick test_worker_sees_usable_store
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
