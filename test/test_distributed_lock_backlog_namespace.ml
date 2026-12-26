(** task-212: Backlog namespace distributed lock regression tests.

   Covers production paths around [tasks:.backlog]:
   - lock key naming contract
   - N-actor contention storm
   - stale lock takeover
   - invalid metadata recovery
   - lock_info JSON roundtrip contract *)

open Alcotest
module Backend = Backend

let with_store f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  let clock = Eio.Stdenv.clock env in
  Workspace_core.with_scratch_config ~fs @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env) ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
    (fun () ->
      let make base_path =
        Backend.FileSystem.create ~fs { config.backend_config with base_path } in
      f ~clock ~root:config.backend_config.base_path ~make)

let with_eio_backends f =
  with_store @@ fun ~clock ~root ~make ->
  f (make root) clock (fun () -> make root)

let with_eio_backend f = with_eio_backends (fun backend clock _rival -> f backend clock)
let lock_key = Backend_file_key.lease

let test_backlog_lock_key () =
  check string "backlog key uses lock namespace"
    "locks:tasks:.backlog" (lock_key "tasks:.backlog")

let test_backlog_lock_storm () =
  with_eio_backend (fun backend _clock ->
    let namespace = "tasks:.backlog" in
    let contenders = 17 in
    let winners : string list ref = ref [] in
    let winners_mu = Eio.Mutex.create () in

    let attempt idx =
      let owner = Printf.sprintf "keeper-%02d" idx in
      Eio.Fiber.yield ();
      match Backend.FileSystem.acquire_lock backend ~key:namespace ~owner ~ttl_seconds:60 with
      | Ok true ->
          Eio.Mutex.use_rw ~protect:true winners_mu (fun () -> winners := owner :: !winners)
      | Ok false -> ()
      | Error e -> fail (Printf.sprintf "acquire failed: %s" (Backend.show_error e))
    in

    Eio.Fiber.all (List.init contenders (fun i () -> attempt i));

    match !winners with
    | [winner] ->
        (match Backend.FileSystem.get backend (lock_key namespace) with
         | Ok json ->
            (match Backend.FileSystem.lock_info_of_json json with
             | Some info -> check string "single winner owns lock" winner info.owner
             | None -> fail "lock_info_of_json should parse winner metadata")
         | Error e ->
            fail (Printf.sprintf "lock metadata should be readable: %s" (Backend.show_error e)))
    | [] -> fail "no winner under contention"
    | _ -> fail "more than one winner under contention")

let test_stale_lock_recovery () =
  with_eio_backend (fun backend clock ->
    let namespace = "tasks:.backlog" in
    (match Backend.FileSystem.acquire_lock backend ~key:namespace ~owner:"keeper-old" ~ttl_seconds:1 with
     | Ok true -> ()
     | Ok false -> fail "initial acquire should succeed"
     | Error e -> fail (Printf.sprintf "initial acquire should succeed: %s" (Backend.show_error e)));
    Eio.Time.sleep clock 1.5;
    (match Backend.FileSystem.acquire_lock backend ~key:namespace ~owner:"keeper-recover" ~ttl_seconds:60 with
    | Ok true -> ()
    | Ok false -> fail "stale lock should be recoverable after expiry"
    | Error e -> fail (Printf.sprintf "stale lock recover attempt failed: %s" (Backend.show_error e)));

    match Backend.FileSystem.get backend (lock_key namespace) with
    | Ok json ->
        (match Backend.FileSystem.lock_info_of_json json with
         | Some info -> check string "recovered owner" "keeper-recover" info.owner
         | None -> fail "lock_info_of_json should parse recovered metadata")
    | Error e ->
        fail (Printf.sprintf "lock metadata should be readable after recovery: %s" (Backend.show_error e)))

let test_invalid_metadata_recovery () =
  with_eio_backend (fun backend _clock ->
    let namespace = "tasks:.backlog" in
    let lkey = lock_key namespace in
    (match Backend.FileSystem.set backend lkey "not valid json" with
     | Ok () -> ()
     | Error e -> fail (Printf.sprintf "manual invalid metadata injection should work: %s" (Backend.show_error e)));
    (match Backend.FileSystem.acquire_lock backend ~key:namespace ~owner:"keeper-recover" ~ttl_seconds:60 with
    | Ok true -> ()
    | Ok false -> fail "invalid metadata lock should be overwritten"
    | Error e -> fail (Printf.sprintf "invalid metadata acquire failed: %s" (Backend.show_error e)));

    match Backend.FileSystem.get backend lkey with
    | Ok json ->
        (match Backend.FileSystem.lock_info_of_json json with
         | Some info -> check string "recovered owner from invalid metadata" "keeper-recover" info.owner
         | None -> fail "invalid metadata recovery should produce valid lock_info")
    | Error e ->
        fail (Printf.sprintf "lock metadata should be readable after invalid recovery: %s" (Backend.show_error e)))

let test_lock_info_roundtrip () =
  let server : Backend_writer_tenure.t =
    { process = "server"; lease = { boot = "boot"; device = 16777234; inode = 9 } }
  in
  List.iter
    (fun writer_tenure ->
      let expected : Backend.FileSystem.lock_info =
        { owner = "keeper-qa"; acquired_at = 1700000000.0; expires_at = 1700000060.0;
          writer_tenure }
      in
      let json = Backend.FileSystem.lock_info_to_json expected in
      match Backend.FileSystem.lock_info_of_json json with
      | Some parsed ->
          check string "owner roundtrip" expected.owner parsed.owner;
          check (float 0.001) "acquired_at roundtrip" expected.acquired_at parsed.acquired_at;
          check (float 0.001) "expires_at roundtrip" expected.expires_at parsed.expires_at;
          check bool "writer roundtrip" true (expected.writer_tenure = parsed.writer_tenure)
      | None -> fail "lock_info roundtrip should succeed")
    [ Some server; None ]

(* {2 Lease fence}

   A lease record may change hands only through a fenced acquire, and a
   publication made under a lease runs inside the same fence as its owner
   check. The cases below stop a holder between that owner check and its
   renewal and let a rival try to take the lease over at exactly that point. *)

let lease_owner backend key =
  match Backend.FileSystem.get backend (lock_key key) with
  | Error _ -> None
  | Ok json ->
      Option.map
        (fun (info : Backend.FileSystem.lock_info) -> info.owner)
        (Backend.FileSystem.lock_info_of_json json)

let acquire_ok backend ~key ~owner ~ttl_seconds =
  match Backend.FileSystem.acquire_lock backend ~key ~owner ~ttl_seconds with
  | Ok true -> ()
  | Ok false -> failf "%s could not acquire %s" owner key
  | Error e -> fail (Backend.show_error e)

(* A lease taken with a zero TTL has expired once the clock moves on. *)
let acquire_expired backend clock ~key ~owner =
  acquire_ok backend ~key ~owner ~ttl_seconds:0;
  Eio.Time.sleep clock 0.02

let with_owner_read_hook hook f =
  let seam = Backend.FileSystem.after_lease_owner_read_hook in
  let previous = Atomic.get seam in
  Atomic.set seam hook;
  Fun.protect ~finally:(fun () -> Atomic.set seam previous) f

let fence_probe_env = "MASC_LEASE_FENCE_PROBE"

(* Runs in a separate process: this executable re-invoked with
   [fence_probe_env] naming the fence file. It tries the file's fcntl lock
   without waiting and exits 0 when the lock was free, 3 when another process
   holds it. Keep the peer on traditional process locks so the test also
   covers cooperating programs that have not switched lock implementations. *)
let run_fence_probe path =
  let fd = Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
  let code =
    match Unix.lockf fd Unix.F_TLOCK 0 with
    | () -> 0
    | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EACCES), _, _) -> 3
  in
  Unix.close fd;
  exit code

let probe_fence_from_another_process fence_path =
  Eio_unix.run_in_systhread (fun () ->
    let env =
      Array.append
        [| fence_probe_env ^ "=" ^ fence_path |]
        (Unix.environment ())
    in
    let pid =
      Unix.create_process_env Sys.executable_name [| Sys.executable_name |] env
        Unix.stdin Unix.stdout Unix.stderr
    in
    match Unix.waitpid [] pid with
    | _, Unix.WEXITED code -> code
    | _, (Unix.WSIGNALED signal | Unix.WSTOPPED signal) -> 100 + signal)

let fence_path_of backend key =
  match Backend.FileSystem.lease_fence_path backend ~key with
  | Ok path -> path
  | Error e -> fail (Backend.show_error e)

(* A's lease expired and B took it over. A's publication must not run. *)
let test_commit_refused_after_takeover () =
  with_eio_backend (fun backend clock ->
    let key = "lease_stolen" in
    acquire_expired backend clock ~key ~owner:"holder-a";
    acquire_ok backend ~key ~owner:"holder-b" ~ttl_seconds:60;
    let published = ref 0 in
    (match
       Backend.FileSystem.commit_under_lease backend ~key ~owner:"holder-a"
         ~ttl_seconds:60 (fun () -> incr published)
     with
     | Ok (Error { Backend.FileSystem.holder }) ->
         check (option string) "the refusal names the new holder"
           (Some "holder-b") holder
     | Ok (Ok ()) -> fail "a lease that was taken over still published"
     | Error e -> fail (Backend.show_error e));
    check int "the publication never ran" 0 !published;
    check (option string) "the new holder keeps the lease" (Some "holder-b")
      (lease_owner backend key))

let test_nonwaiting_acquire_returns_while_fence_is_held () =
  with_eio_backends (fun backend clock rival ->
    let key = "lease_try_fence" in
    acquire_ok backend ~key ~owner:"holder-a" ~ttl_seconds:60;
    let entered, signal_entered = Eio.Promise.create () in
    let resume, signal_resume = Eio.Promise.create () in
    Eio.Switch.run (fun sw ->
      let holder = Eio.Fiber.fork_promise ~sw (fun () ->
        Backend.FileSystem.commit_under_lease backend ~key ~owner:"holder-a" ~ttl_seconds:60
          (fun () -> Eio.Promise.resolve signal_entered (); Eio.Promise.await resume)) in
      Fun.protect ~finally:(fun () -> ignore (Eio.Promise.try_resolve signal_resume ())) (fun () ->
        Eio.Promise.await entered;
        let result = Eio.Time.with_timeout clock 1. (fun () ->
          Ok (Backend.FileSystem.try_acquire_lock (rival ()) ~key ~owner:"holder-b" ~ttl_seconds:60)) in
        (match result with
         | Ok (Ok false) -> ()
         | Ok (Ok true) -> fail "rival took a held lease"
         | Ok (Error error) -> fail (Backend.show_error error)
         | Error `Timeout -> fail "nonwaiting acquisition blocked on the fence"));
      match Eio.Promise.await_exn holder with
      | Ok (Ok ()) -> () | Ok (Error _) -> fail "holder lost its own lease"
      | Error error -> fail (Backend.show_error error)))

(* The holder A is stopped inside its commit after reading itself as owner
   and before renewing, with a lease that has already expired, so a rival may
   take it over. [rival] tries the takeover right then. It must wait until A
   has renewed and published, and then find the lease renewed and refuse.
   [while_held] runs while A is still stopped, after the rival has had time
   to get through. *)
let check_takeover_waits ~backend ~rival ~clock ~key ~while_held =
  acquire_expired backend clock ~key ~owner:"holder-a";
  let owner_read, owner_read_r = Eio.Promise.create () in
  let resume, resume_r = Eio.Promise.create () in
  let events = ref [] in
  let note event = events := event :: !events in
  let hook ~key:hook_key =
    if String.equal hook_key key then begin
      Eio.Promise.resolve owner_read_r ();
      Eio.Promise.await resume
    end
  in
  with_owner_read_hook hook (fun () ->
    Eio.Switch.run (fun sw ->
      let commit =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Backend.FileSystem.commit_under_lease backend ~key ~owner:"holder-a"
            ~ttl_seconds:60 (fun () -> note "holder-a published"))
      in
      (* A stays stopped inside the fence, where cancellation cannot reach
         it, until [resume] is resolved. Resolve it exactly once on every way
         out of the observation, a failed check included, so a red run
         releases A and fails instead of hanging the suite. *)
      let release_holder () = ignore (Eio.Promise.try_resolve resume_r ()) in
      let takeover =
        Fun.protect ~finally:release_holder (fun () ->
          (match
             Eio.Fiber.first
               (fun () -> Eio.Promise.await owner_read; `Owner_read)
               (fun () -> ignore (Eio.Promise.await commit); `Commit_done)
           with
           | `Owner_read -> ()
           | `Commit_done ->
               fail "the holder's commit ended before it read its owner");
          let takeover =
            Eio.Fiber.fork_promise ~sw (fun () ->
              let result =
                Backend.FileSystem.acquire_lock rival ~key ~owner:"holder-b"
                  ~ttl_seconds:60
              in
              note "holder-b acquire returned";
              result)
          in
          for _ = 1 to 20 do Eio.Fiber.yield () done;
          Eio.Time.sleep clock 0.1;
          check bool
            "the takeover waits while the holder is between its owner read \
             and its renewal"
            false (Eio.Promise.is_resolved takeover);
          while_held ();
          takeover)
      in
      (match Eio.Promise.await_exn commit with
       | Ok (Ok ()) -> ()
       | Ok (Error _) -> fail "the holder's own lease was refused"
       | Error e -> fail (Backend.show_error e));
      match Eio.Promise.await_exn takeover with
      | Ok false -> ()
      | Ok true -> fail "the rival took over a lease its holder had just renewed"
      | Error e -> fail (Backend.show_error e)));
  check (list string) "the publication came before the rival's decision"
    [ "holder-a published"; "holder-b acquire returned" ]
    (List.rev !events);
  check (option string) "the holder keeps the renewed lease" (Some "holder-a")
    (lease_owner backend key)

(* The rival is a separate backend value on the same base path, as another
   component of the same process would build. Without the fence it would take
   over between A's read and A's renewal, and A would publish under a lease
   it no longer held. *)
let test_takeover_waits_between_owner_read_and_renewal () =
  with_eio_backends (fun backend clock rival ->
    check_takeover_waits ~backend ~rival:(rival ()) ~clock
      ~key:"lease_race" ~while_held:(fun () -> ()))

(* The same point seen from a real second process: while the holder is
   between its owner read and its renewal, another process cannot take the
   fence's fcntl lock; once the commit is done it can. *)
let test_fence_excludes_another_process () =
  with_eio_backend (fun backend _clock ->
    let key = "lease_process" in
    acquire_ok backend ~key ~owner:"holder-a" ~ttl_seconds:60;
    let fence_path = fence_path_of backend key in
    let probe_inside = ref (-1) in
    with_owner_read_hook
      (fun ~key:hook_key ->
        if String.equal hook_key key then begin
          let fence = lock_key key ^ ".fence" in
          (* Exercise the direct-key rule independently of descriptor ownership. *)
          let lookup = Backend.FileSystem.get backend fence in
          probe_inside := probe_fence_from_another_process fence_path;
          (match lookup with
           | Error (Backend.InvalidKey _) -> ()
           | _ -> failf "private fence accessible, other process exit %d" !probe_inside)
        end)
      (fun () ->
        match
          Backend.FileSystem.commit_under_lease backend ~key ~owner:"holder-a"
            ~ttl_seconds:60 (fun () -> ())
        with
        | Ok (Ok ()) -> ()
        | Ok (Error _) -> fail "the holder's own lease was refused"
        | Error e -> fail (Backend.show_error e));
    check int
      "another process finds the fence held between owner read and renewal" 3
      !probe_inside;
    check int "another process takes the fence once the commit is done" 0
      (probe_fence_from_another_process fence_path))

let physical_root_of backend =
  match Backend.FileSystem.physical_root backend with
  | Ok root -> root
  | Error e -> fail (Backend.show_error e)

let test_lease_exclusion_survives_other_readers () =
  with_eio_backend (fun backend _clock ->
    let key = "lease_read" in
    acquire_ok backend ~key ~owner:"holder" ~ttl_seconds:60;
    let path = fence_path_of backend key in
    let locks = Filename.dirname path in
    let alias = Filename.concat (Filename.dirname locks) "alias" in
    Unix.symlink locks alias;
    Fun.protect ~finally:(fun () -> Unix.unlink alias) @@ fun () ->
    with_owner_read_hook
      (fun ~key:hook ->
        if String.equal hook key then begin
          check int "before an independent close" 3 (probe_fence_from_another_process path);
          (* An unrelated opener need not use a MASC path or mutex. *)
          In_channel.with_open_bin (Filename.concat alias (Filename.basename path)) ignore;
          check int "after an independent close" 3 (probe_fence_from_another_process path)
        end)
      (fun () ->
        match Backend.FileSystem.commit_under_lease backend ~key ~owner:"holder"
                ~ttl_seconds:60 (fun () -> ()) with
        | Ok (Ok ()) -> ()
        | Ok (Error _) -> fail "lease refused"
        | Error e -> fail (Backend.show_error e));
    check int "after release" 0 (probe_fence_from_another_process path))

let test_shared_range_and_copies () =
  with_store @@ fun ~clock:_ ~root ~make:_ ->
  let module Lock = Storage_file_lock in
  let path = Filename.concat root "range" in
  let open_record f =
    let fd = Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)
  in
  open_record @@ fun a ->
  open_record @@ fun b ->
  ignore (Unix.lseek a 3 Unix.SEEK_SET);
  Lock.lock a Shared;
  (* [a] was at offset three. A lock relative to that position would
     wrongly allow another writer to take byte zero. *)
  (match Unix.lockf b Unix.F_TLOCK 1 with
   | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EACCES), _, _) -> ()
   | () -> fail "byte zero was unlocked");
  check bool "readers coexist" true (Lock.try_lock b Shared);
  Lock.unlock b;
  check bool "reader excludes a second writer" false (Lock.try_lock b Exclusive);
  ignore (Unix.lseek a 0 Unix.SEEK_SET);
  Lock.unlock a;
  check bool "release independent of position" true (Lock.try_lock b Exclusive);
  let copy = Unix.dup ~cloexec:true b in
  Unix.close copy;
  check bool "closing a copy keeps exclusion" false (Lock.try_lock a Shared);
  Lock.unlock b;
  Unix.lockf a Unix.F_TLOCK 0;
  check bool "a legacy writer excludes readers" false (Lock.try_lock b Shared);
  check bool "a legacy writer excludes writers" false (Lock.try_lock b Exclusive)

let test_early_reader () =
  with_eio_backend (fun backend _clock ->
    let path = Filename.concat (physical_root_of backend) "record" in
    Out_channel.with_open_bin path (fun channel -> output_string channel "old");
    let reader = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in_noerr reader) @@ fun () ->
    let read () =
      check int "while a previous reader is open" 3 (probe_fence_from_another_process path);
      close_in reader;
      check int "after the previous reader closes" 3 (probe_fence_from_another_process path);
      (match Backend.FileSystem.get backend "record" with
       | Ok row -> check string "ordinary payload" "old" row
       | Error e -> fail (Backend.show_error e));
      check int "after the next reader closes" 3 (probe_fence_from_another_process path)
    in
    (match File_lock_eio.with_durable_lock ~lock_path:path read with
     | Ok () -> ()
     | Error e -> fail (File_lock_eio.durable_lock_error_to_string e));
    check int "after release" 0 (probe_fence_from_another_process path))

let test_plain_log_read_while_writing () =
  with_eio_backend (fun backend _clock ->
    let path = Filename.concat (physical_root_of backend) "events.jsonl" in
    let writing, start = Eio.Promise.create () in
    let finish = Semaphore.Binary.make false in
    let prepare ~path:_ fd bytes pos len =
      if not (Eio.Promise.is_resolved writing) then begin
        Eio.Promise.resolve_ok start ();
        Semaphore.Binary.acquire finish
      end;
      Unix.single_write_substring fd bytes pos len
    in
    let append () =
      try Fs_compat.append_jsonl_rows_locked path "1\n" with exn ->
        if not (Eio.Promise.is_resolved writing) then Eio.Promise.resolve_error start exn;
        raise exn
    in
    let read () =
      Fun.protect ~finally:(fun () -> Semaphore.Binary.release finish) @@ fun () ->
      Eio.Promise.await_exn writing;
      check int "before ordinary read" 3 (probe_fence_from_another_process path);
      (match Backend.FileSystem.get backend "events.jsonl" with
       | Ok _ -> ()
       | Error e -> fail (Backend.show_error e));
      check int "after ordinary read" 3 (probe_fence_from_another_process path)
    in
    Fs_compat.with_locked_jsonl_write_for_testing ~prepare (fun () -> Eio.Fiber.both append read);
    check int "after append" 0 (probe_fence_from_another_process path))

(* Backends for one directory spelled three ways: its own path, a link to
   it, and a path through [..]. [make path] builds a backend on [path]. *)
let with_eio_alias_backends f =
  with_store @@ fun ~clock ~root ~make ->
  let link = root ^ ".link" in
  Unix.symlink root link;
  let sub = Filename.concat root "sub" in
  Unix.mkdir sub 0o700;
  f ~backend:(make root) ~via_link:(make link)
    ~via_dotdot:(make (Filename.concat sub "..")) clock

(* A fence named from the base path as written would give one directory
   three fences here. Named from the physical root, all three spellings
   share one root, and so one fence file and one process-wide mutex. *)
let test_alias_backends_share_root_and_fence () =
  with_eio_alias_backends (fun ~backend ~via_link ~via_dotdot _clock ->
    let key = "lease_alias" in
    check string "a link reaches the same physical root"
      (physical_root_of backend) (physical_root_of via_link);
    check string "a path through .. reaches the same physical root"
      (physical_root_of backend) (physical_root_of via_dotdot);
    check string "a link names the same fence" (fence_path_of backend key)
      (fence_path_of via_link key);
    check string "a path through .. names the same fence"
      (fence_path_of backend key) (fence_path_of via_dotdot key))

(* The rival reaches the directory through a link. With a fence per
   spelling it would take its own mutex and a second fcntl lock on the same
   file in this process (fcntl does not exclude a process from itself), take
   the lease over between A's read and renewal, and closing its descriptor
   would drop the lock A still relied on. It must wait instead, and another
   process must find the fence held for as long as A is inside it. *)
let test_alias_backend_waits_on_the_same_fence () =
  with_eio_alias_backends (fun ~backend ~via_link ~via_dotdot:_ clock ->
    let key = "lease_alias_race" in
    let fence_path = fence_path_of via_link key in
    let probe_while_held = ref (-1) in
    check_takeover_waits ~backend ~rival:via_link ~clock ~key
      ~while_held:(fun () ->
        probe_while_held := probe_fence_from_another_process fence_path);
    check int "another process finds the shared fence held while A is inside"
      3 !probe_while_held;
    check int "another process takes the fence once both are done" 0
      (probe_fence_from_another_process fence_path))

(* After B took A's expired lease over, A's late renewal and release must
   leave B's lease in place. *)
let test_release_and_extend_after_takeover_keep_new_holder () =
  with_eio_backend (fun backend clock ->
    let key = "lease_late" in
    acquire_expired backend clock ~key ~owner:"holder-a";
    acquire_ok backend ~key ~owner:"holder-b" ~ttl_seconds:60;
    (match
       Backend.FileSystem.extend_lock backend ~key ~owner:"holder-a"
         ~ttl_seconds:60
     with
     | Ok false -> ()
     | Ok true -> fail "a lease that was taken over was renewed"
     | Error e -> fail (Backend.show_error e));
    (match Backend.FileSystem.release_lock backend ~key ~owner:"holder-a" with
     | Ok false -> ()
     | Ok true -> fail "a lease that was taken over was released"
     | Error e -> fail (Backend.show_error e));
    check (option string) "the new holder keeps the lease" (Some "holder-b")
      (lease_owner backend key))

let () =
  match Sys.getenv_opt fence_probe_env with
  | Some fence_path -> run_fence_probe fence_path
  | None ->
  run "distributed_lock_backlog_namespace"
    [ "lock_key", [
        test_case "backlog namespace uses lock key" `Quick test_backlog_lock_key;
      ];
      "storm", [
        test_case "17 contenders => one winner" `Quick test_backlog_lock_storm;
      ];
      "recovery", [
        test_case "stale lock becomes reclaimable" `Quick test_stale_lock_recovery;
        test_case "invalid metadata is overwritten" `Quick test_invalid_metadata_recovery;
      ];
      "metadata", [
        test_case "lock_info json roundtrip" `Quick test_lock_info_roundtrip;
      ];
      "record owners", [
        test_case "shared locks, offsets and copies" `Quick test_shared_range_and_copies;
        test_case "independent close through a link" `Quick test_lease_exclusion_survives_other_readers;
        test_case "readers opened before and after acquisition" `Quick test_early_reader;
        test_case "ordinary read during an append" `Quick test_plain_log_read_while_writing;
      ];
      "lease fence", [
        test_case "nonwaiting acquire returns while fence is held" `Quick
          test_nonwaiting_acquire_returns_while_fence_is_held;
        test_case "commit refused after takeover" `Quick
          test_commit_refused_after_takeover;
        test_case "takeover waits between owner read and renewal" `Quick
          test_takeover_waits_between_owner_read_and_renewal;
        test_case "fence excludes another process" `Quick
          test_fence_excludes_another_process;
        test_case "late release and extend keep the new holder" `Quick
          test_release_and_extend_after_takeover_keep_new_holder;
        test_case "alias backends share one root and fence" `Quick
          test_alias_backends_share_root_and_fence;
        test_case "alias backend waits on the same fence" `Quick
          test_alias_backend_waits_on_the_same_fence;
      ];
    ]
