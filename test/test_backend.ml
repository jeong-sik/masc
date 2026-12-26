(** Tests for Backend: OCaml 5.x Eio-native storage backend *)

open Backend_store_fixture

(** Test basic set/get operations *)
let test_set_get () =
  with_eio_env @@ fun backend ->
  let key = "test:key" in
  let value = "hello world" in

  (* Set value *)
  (match Backend.FileSystem.set backend key value with
   | Ok () -> ()
   | Error e -> Alcotest.failf "set failed: %s" (Backend.show_error e));

  (* Get value *)
  match Backend.FileSystem.get backend key with
  | Ok v -> Alcotest.(check string) "value matches" value v
  | Error e -> Alcotest.failf "get failed: %s" (Backend.show_error e)

(** Test exists function *)
let test_exists () =
  with_eio_env @@ fun backend ->
  let key = "exists:test" in

  (* Should not exist initially *)
  Alcotest.(check bool) "not exists initially" false
    (Backend.FileSystem.exists backend key);

  (* Set value *)
  let _ = Backend.FileSystem.set backend key "value" in

  (* Should exist now *)
  Alcotest.(check bool) "exists after set" true
    (Backend.FileSystem.exists backend key)

(** Test delete operation *)
let test_delete () =
  with_eio_env @@ fun backend ->
  let key = "delete:test" in

  (* Set then delete *)
  let _ = Backend.FileSystem.set backend key "to be deleted" in
  Alcotest.(check bool) "exists before delete" true
    (Backend.FileSystem.exists backend key);

  (match Backend.FileSystem.delete backend key with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "delete failed");

  Alcotest.(check bool) "not exists after delete" false
    (Backend.FileSystem.exists backend key)

(** Test key validation *)
let test_key_validation () =
  with_eio_env @@ fun backend ->

  (* Empty key should fail *)
  (match Backend.FileSystem.set backend "" "value" with
   | Error (Backend.InvalidKey _) -> ()
   | _ -> Alcotest.fail "empty key should fail");

  (* Key with slash should fail *)
  (match Backend.FileSystem.set backend "test/key" "value" with
   | Error (Backend.InvalidKey _) -> ()
   | _ -> Alcotest.fail "key with slash should fail");

  (* Key starting with colon should fail *)
  (match Backend.FileSystem.set backend ":test" "value" with
   | Error (Backend.InvalidKey _) -> ()
   | _ -> Alcotest.fail "key starting with colon should fail");

  (* Consecutive colons should fail *)
  (match Backend.FileSystem.set backend "test::key" "value" with
   | Error (Backend.InvalidKey _) -> ()
   | _ -> Alcotest.fail "consecutive colons should fail");

  (* Path traversal should fail *)
  (match Backend.FileSystem.set backend "..:..:etc:passwd" "value" with
   | Error (Backend.InvalidKey _) -> ()
   | _ -> Alcotest.fail "path traversal should fail")

(** Test nested keys *)
let test_nested_keys () =
  with_eio_env @@ fun backend ->
  let key = "workspaces:workspace1:messages:msg001" in
  let value = "nested value" in

  (* Set nested key *)
  (match Backend.FileSystem.set backend key value with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "set nested key failed");

  (* Get nested key *)
  match Backend.FileSystem.get backend key with
  | Ok v -> Alcotest.(check string) "nested value matches" value v
  | Error _ -> Alcotest.fail "get nested key failed"

let test_recursive_prefix_get_all () =
  with_eio_env @@ fun backend ->
  let writes =
    [
      ("mission-sessions:ts-1:session.json", "s1");
      ("mission-sessions:ts-1:events.jsonl", "e1");
      ("mission-sessions:ts-2:session.json", "s2");
      ("relay:node-1", "m1");
    ]
  in
  List.iter
    (fun (key, value) ->
      match Backend.FileSystem.set backend key value with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "set for recursive prefix test failed")
    writes;
  match Backend.FileSystem.list_keys backend ~prefix:"mission-sessions:" with
  | Ok keys ->
      Alcotest.(check int) "recursive keys" 3 (List.length keys);
      Alcotest.(check bool) "session key present" true
        (List.mem "mission-sessions:ts-2:session.json" keys)
  | Error _ -> Alcotest.fail "recursive list_keys failed"

let test_partial_view_then_all () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  Store.set first "old:row" "old" |> require;
  Store.set first "other:row" "other" |> require;
  let second = Store.create ~fs config.backend_config in
  let keys prefix = Store.list_keys second ~prefix |> require in
  Alcotest.(check (list string)) "select one namespace" [ "old:row" ] (keys "old:");
  Alcotest.(check (list string)) "all namespaces survive the partial read"
    [ "old:row"; "other:row" ] (keys "");
  Store.delete first "old:row" |> require;
  Store.set first "new:row" "new" |> require;
  Alcotest.(check (list string)) "other handle can replace a key"
    [ "new:row"; "other:row" ] (keys "")

let test_full_read_after_update () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let staging = Filename.concat config.backend_config.base_path "writing.tmp-atomic" in
  Out_channel.with_open_bin staging (fun _ -> ());
  Store.set db "seed" "one" |> require;
  ignore (Store.atomic_update db "updates:row" ~f:(fun _ -> "value") |> require);
  Alcotest.(check (list string)) "current payloads without sidecars"
    [ "seed"; "updates:row" ] (Store.list_keys db ~prefix:"" |> require)

let test_redirected_store () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let path = Filename.concat config.base_path "selected" in
  Unix.symlink config.backend_config.base_path path;
  let alias = Store.create ~fs {config.backend_config with Backend.base_path=path} in
  Store.set first "one" "A" |> require;
  let keys () = Store.list_keys alias ~prefix:"" |> require in
  Alcotest.(check (list string)) "first store" [ "one" ] (keys ());
  let other = Filename.concat config.base_path "other" in
  let second = Store.create ~fs {config.backend_config with Backend.base_path=other} in
  Store.set second "two" "B" |> require;
  Unix.unlink path;
  Unix.symlink other path;
  Alcotest.(check (list string)) "same spelling, new target" [ "two" ] (keys ())

let with_lock_observation ?(for_caller="backend_eio") ~after_lock f =
  let hook = File_lock_eio.on_lock_attempt_fn in
  let previous = Atomic.get hook in
  let observe ~caller ~retries:_ ~elapsed_s:_ ~outcome =
    if String.equal caller for_caller && String.equal outcome "acquired" then after_lock ()
  in
  Atomic.set hook observe;
  Fun.protect ~finally:(fun () -> Atomic.set hook previous) f

let test_update_rejects_sidecar_link () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let data = Filename.concat config.backend_config.base_path "record" in
  Store.set db "record" "old" |> require;
  Unix.symlink data (File_lock_eio.lock_file_path data);
  let entered = ref false in
  (match Store.atomic_update db "record" ~f:(fun _ -> entered := true; "new") with
   | Error (Backend.IOError _) -> ()
   | _ -> Alcotest.fail "update trusted a symbolic link for coordination");
  Alcotest.(check bool) "no transform" false !entered;
  Alcotest.(check string) "unchanged" "old" (require (Store.get db "record"))

let probe_sidecar path _ =
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    if Storage_file_lock.try_lock fd Exclusive then "unprotected" else "protected")

let test_update_rechecks_named_lock () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config _ ->
  let path = File_lock_eio.lock_file_path
      (Filename.concat config.backend_config.base_path "record") in
  let original = Unix.openfile path [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_CLOEXEC ] 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close original) @@ fun () ->
  Storage_file_lock.lock original Exclusive;
  let replaced = ref false in
  let module Clock = struct
    type t = unit
    type time = float
    let now () = 0.
    let sleep_until () _ =
      if !replaced then Alcotest.fail "waited again after the replacement was free";
      Unix.unlink path;
      Out_channel.with_open_bin path ignore;
      Storage_file_lock.unlock original;
      replaced := true
  end in
  let clock = Eio.Resource.T ((), Eio.Time.Pi.clock (module Clock)) in
  let db = Store.create ~fs ~clock config.backend_config in
  let admissions = ref 0 in
  let written = with_lock_observation ~after_lock:(fun () -> incr admissions)
      (fun () -> Store.atomic_update db "record" ~f:(probe_sidecar path))
  in
  Alcotest.(check bool) "replaced during a real conflict" true !replaced;
  Alcotest.(check string) "held the replacement during transform" "protected" (require written);
  Alcotest.(check int) "one admission for the current inode" 1 !admissions

let test_observer_cannot_invalidate_update () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = File_lock_eio.lock_file_path
      (Filename.concat config.backend_config.base_path "record") in
  let observed = ref false in
  let after_lock () =
    if not !observed then (
      observed := true;
      Unix.unlink path;
      Out_channel.with_open_bin path ignore)
  in
  let result =
    with_lock_observation ~after_lock (fun () -> Store.atomic_update db "record" ~f:(probe_sidecar path))
  in
  Alcotest.(check bool) "observation delivered" true !observed;
  Alcotest.(check string) "no observer between validation and write"
    "protected" (require result)

let test_rejected_durable_lock_has_no_admission () =
  with_store @@ fun ~fs:_ ~config _ ->
  let file = Filename.concat config.backend_config.base_path "data" in
  Out_channel.with_open_bin file ignore;
  let lock_path = File_lock_eio.lock_file_path file in
  Unix.symlink file lock_path;
  let entered = ref false in
  let observed = ref false in
  let attempt =
    with_lock_observation ~for_caller:"File_lock_eio.durable"
      ~after_lock:(fun () -> observed := true)
      (fun () -> File_lock_eio.with_durable_lock ~lock_path (fun () -> entered := true))
  in
  Alcotest.(check bool) "rejected lock" true (Result.is_error attempt);
  Alcotest.(check bool) "body did not run" false !entered;
  Alcotest.(check bool) "no acquired sample" false !observed

let test_observer_preserves_outcome () =
  with_store @@ fun ~fs:_ ~config _ ->
  let path = Filename.concat config.backend_config.base_path "record" in
  let lock_path = File_lock_eio.lock_file_path path in
  let released = ref false in
  let after_lock () =
    released := Option.value ~default:false (File_lock_eio.try_with_mutex path (fun () ->
      String.equal (probe_sidecar lock_path ()) "unprotected"));
    raise (Eio.Cancel.Cancelled Exit)
  in
  with_lock_observation ~for_caller:"File_lock_eio" ~after_lock @@ fun () ->
  let value = File_lock_eio.with_lock path (fun () -> 42) in
  Alcotest.(check bool) "callback follows local and OS release" true !released;
  Alcotest.(check int) "callback cancellation cannot hide result" 42 value;
  match File_lock_eio.with_lock path (fun () -> raise Not_found) with
  | exception Not_found -> ()
  | _ -> Alcotest.fail "body failure was lost"

let test_invalid_lease_cannot_publish () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let key = "job" in
  let attempt json =
    require (Store.set db (Backend_file_key.lease key) json);
    match require (Store.commit_under_lease db ~key ~owner:"a" ~ttl_seconds:60
                     (fun () -> Alcotest.fail "ambiguous or invalid owner published")) with
    | Error { holder = None } -> ()
    | Error { holder = Some _ } | Ok () -> Alcotest.fail "attributed an invalid lease"
  in
  List.iter attempt [
    {|{"owner":"a","owner":"b","acquired_at":1,"expires_at":12}|};
    {|{"owner":"a","acquired_at":1,"acquired_at":2,"expires_at":12}|};
    {|{"owner":"a","acquired_at":1,"expires_at":12,"expires_at":13}|};
    {|{"owner":"a","acquired_at":"NaN","expires_at":12}|};
    {|{"owner":"a","acquired_at":1,"expires_at":"-Infinity"}|};
  ]

let test_nonfinite_lease_recovery () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let key = "job" in
  List.iter (fun json ->
    require (Store.set db (Backend_file_key.lease key) json);
    Alcotest.(check bool) "a broken deadline cannot exclude another owner" true
      (require (Store.try_acquire_lock db ~key ~owner:"b" ~ttl_seconds:60));
    Alcotest.(check bool) "ordinary exclusion resumes" false
      (require (Store.acquire_lock db ~key ~owner:"a" ~ttl_seconds:60)))
    [ {|{"owner":"a","acquired_at":1,"expires_at":"Infinity"}|};
      {|{"owner":"a","acquired_at":1,"expires_at":1e999}|} ]

let test_legacy_lease_metadata () =
  let module Store = Backend.FileSystem in
  let json = {|{"owner":"a","acquired_at":"1.5","expires_at":2,"extension":true}|} in
  match Store.lock_info_of_json json with
  | Some { owner = "a"; acquired_at = 1.5; expires_at = 2.; writer_tenure = None } -> ()
  | _ -> Alcotest.fail "lost a finite legacy record"

(* A process has one tenure at a time. These cases play one server after the
   other in this process, by beginning one tenure after the other. *)
let lease_lock : Backend_writer_tenure.lease_lock = { boot = "boot"; device = 1; inode = 2 }
let server ?(lease = lease_lock) process : Backend_writer_tenure.t = { process; lease }

let end_tenure () =
  match Backend_writer_tenure.current () with
  | None -> ()
  | Some { lease = { device; inode; boot = _ }; process = _ } ->
    Backend_writer_tenure.end_under ~device ~inode

let test_lease_left_behind_by_a_server () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  Fun.protect ~finally:end_tenure @@ fun () ->
  let key = "job" in
  let takes owner = require (Store.try_acquire_lock db ~key ~owner ~ttl_seconds:60) in
  let check_counts label expected =
    let { Store.held; expired; malformed } =
      require (Store.observe_leases db ~now:(Unix.gettimeofday ()))
    in
    Alcotest.(check (triple int int int)) label expected (held, expired, malformed)
  in
  Backend_writer_tenure.begin_ (server "first");
  Alcotest.(check bool) "the first server takes the lease" true (takes "a");
  (* A holder renews its lease each time it publishes. *)
  (match Store.commit_under_lease db ~key ~owner:"a" ~ttl_seconds:60 ignore with
   | Ok (Ok ()) -> ()
   | Ok (Error _) | Error _ -> Alcotest.fail "the holder could not publish");
  Alcotest.(check bool) "nobody else in the first server gets it" false (takes "b");
  check_counts "the first server sees it held" (1, 0, 0);
  Backend_writer_tenure.begin_ (server "second");
  check_counts "the next server sees nothing in its way" (0, 1, 0);
  Alcotest.(check bool) "the next server gets it at the first attempt" true (takes "b");
  Alcotest.(check bool) "the lease of the next server holds" false (takes "c")

(* Nothing tells the reader that the writer has ended, so the record holds
   until it expires. *)
let test_lease_of_a_writer_that_may_live () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  Fun.protect ~finally:end_tenure @@ fun () ->
  let play = function
    | Some tenure -> Backend_writer_tenure.begin_ tenure
    | None -> end_tenure ()
  in
  let under changed = Some (server ~lease:changed "second") in
  List.iteri (fun index (name, writer, reader) ->
    let key = Printf.sprintf "job-%d" index in
    let takes owner = require (Store.try_acquire_lock db ~key ~owner ~ttl_seconds:60) in
    play writer;
    Alcotest.(check bool) (name ^ ": the writer takes it") true (takes "a");
    play reader;
    Alcotest.(check bool) name false (takes "b"))
    [ "the reader is the writer", Some (server "first"), Some (server "first");
      "the writer is no server", None, Some (server "second");
      "the reader is no server", Some (server "first"), None;
      "another lease file", Some (server "first"),
        under { lease_lock with Backend_writer_tenure.inode = 3 };
      "a lease file on another device", Some (server "first"),
        under { lease_lock with Backend_writer_tenure.device = 4 };
      "another kernel", Some (server "first"),
        under { lease_lock with Backend_writer_tenure.boot = "another boot" } ]

let test_lease_with_an_unreadable_tenure () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  Fun.protect ~finally:end_tenure @@ fun () ->
  Backend_writer_tenure.begin_ (server "second");
  let key = "job" in
  let takes_from tenure =
    require (Store.set db (Backend_file_key.lease key)
      (Printf.sprintf {|{"owner":"a","acquired_at":1,"expires_at":1e12,"writer_tenure":%s}|}
        tenure));
    require (Store.try_acquire_lock db ~key ~owner:"b" ~ttl_seconds:60)
  in
  List.iter (fun tenure -> Alcotest.(check bool) tenure false (takes_from tenure))
    [ "null";
      {|"first"|};
      {|{"process":"first","kernel_boot":"boot","lease_device":1}|};
      {|{"process":1,"kernel_boot":"boot","lease_device":1,"lease_inode":2}|};
      {|{"process":"first","process":"third","kernel_boot":"boot","lease_device":1,"lease_inode":2}|} ];
  Alcotest.(check bool) "a tenure that can be read" true
    (takes_from {|{"process":"first","kernel_boot":"boot","lease_device":1,"lease_inode":2}|})

let test_lease_observation () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path in
  let counts now expected =
    let { Store.held; expired; malformed } = require (Store.observe_leases db ~now) in
    Alcotest.(check (triple int int int)) "held, expired, malformed"
      expected (held, expired, malformed)
  in
  let write key json = Store.set db (Backend_file_key.lease key) json |> require in
  let current = {|{"owner":"worker","acquired_at":1,"expires_at":10}|} in
  counts 10. (0, 0, 0);
  Alcotest.(check bool) "acquired" true
    (require (Store.acquire_lock db ~key:"released" ~ttl_seconds:60 ~owner:"owner"));
  Alcotest.(check bool) "released" true
    (require (Store.release_lock db ~key:"released" ~owner:"owner"));
  write "group:job.lock" current;
  write "job.flock" current;
  write "expired" {|{"owner":"old","acquired_at":1,"expires_at":9}|};
  write "unreadable" {|{"owner":"x","owner":"y","acquired_at":1,"expires_at":20}|};
  List.iter (fun name ->
    Out_channel.with_open_bin (path ("locks/" ^ name)) (fun ch -> output_string ch current))
    [ "config-patch.lock"; "private.fence"; "..slot.tmp-atomic"; "group:job.lock" ];
  Unix.symlink "group" (path "locks/linked");
  Unix.symlink "." (path "locks/loop");
  Unix.symlink "group/job.lock" (path "locks/alias");
  Unix.symlink "../" (path "locks/outside");
  counts 9. (3, 0, 1);
  counts 10. (2, 1, 1);
  counts 11. (0, 3, 1);
  Alcotest.(check string) "observation preserves malformed evidence"
    {|{"owner":"x","owner":"y","acquired_at":1,"expires_at":20}|}
    (require (Store.get db (Backend_file_key.lease "unreadable")));
  Alcotest.(check (option string)) "reading did not create a fence" None
    (let fence = require (Store.lease_fence_path db ~key:"expired") in
     if Sys.file_exists fence then Some fence else None)

let test_lease_observation_read_failure () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config db ->
  let key = Backend_file_key.lease "unavailable" in
  require (Store.set db key {|{"owner":"x","acquired_at":0,"expires_at":1}|});
  let observe f =
    let input path =
      (* Refuse directory descriptors to exercise the portable path. *)
      if Filename.basename path = "unavailable" then (f (); path)
      else Filename.concat path "no-directory-descriptor"
    in
    let reader = Store.create ~fs:(observe_fs ~input fs) config.backend_config in
    Store.observe_leases reader ~now:1.
  in
  (match observe (fun () -> raise (Sys_error "fixture read failed")) with
   | Error (Backend.IOError _) -> ()
   | Error error -> Alcotest.fail (Backend.show_error error)
   | Ok _ -> Alcotest.fail "a read error was counted as an empty store");
  let { Store.held; expired; malformed } =
    require (observe (fun () -> require (Store.delete db key))) in
  Alcotest.(check (triple int int int)) "a concurrent release is not corruption"
    (0, 0, 0) (held, expired, malformed)

let test_lease_observation_raced_link () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config db ->
  let write key = Store.set db (Backend_file_key.lease key)
      {|{"owner":"worker","acquired_at":1,"expires_at":10}|} |> require in
  write "first";
  write "second";
  let redirected = ref false in
  let input path =
    match Filename.basename path with
    | "second" ->
        Unix.unlink path;
        Unix.symlink "first" path;
        redirected := true;
        path
    | "first" -> path
    | _ -> Filename.concat path "no-directory-descriptor"
  in
  let reader = Store.create ~fs:(observe_fs ~input fs) config.backend_config in
  let result = Store.observe_leases reader ~now:10. in
  Alcotest.(check bool) "replaced the second name before open" true !redirected;
  match result with
  | Error (Backend.IOError _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok counts ->
      Alcotest.(check int) "the redirected name cannot duplicate the first record" 1 counts.held

let test_lease_observation_raced_directory () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config db ->
  let write key = Store.set db (Backend_file_key.lease key)
      {|{"owner":"worker","acquired_at":1,"expires_at":10}|} |> require in
  write "first:job";
  write "second:job";
  let redirected = ref false in
  let input path =
    if Filename.basename path = "job" then path
    else Filename.concat path "no-directory-descriptor"
  in
  let opening_dir path =
    if Filename.basename path = "second" then (
      Unix.rename path (Filename.concat config.backend_config.base_path "previous");
      Unix.symlink "first" path;
      redirected := true)
  in
  let reader = Store.create ~fs:(observe_fs ~input ~opening_dir fs) config.backend_config in
  let result = Store.observe_leases reader ~now:10. in
  Alcotest.(check bool) "replaced a group before open" true !redirected;
  match result with
  | Error (Backend.IOError _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok counts -> Alcotest.(check int) "the redirected group cannot duplicate a lease" 1 counts.held

let test_lease_observation_linked_parent () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path in
  Unix.mkdir (path "locks") 0o700;
  Unix.mkdir (path "locks/group:1") 0o700;
  Unix.symlink "group:1" (path "locks/alias");
  Alcotest.(check bool) "nested alias acquired" true
    (require (Store.acquire_lock db ~key:"alias:job" ~owner:"working" ~ttl_seconds:60));
  let counts = require (Store.observe_leases db ~now:0.) in
  Alcotest.(check int) "a physical group reachable through a valid alias" 1 counts.held

let test_lease_observation_invalid_root () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let root = Filename.concat config.backend_config.base_path Storage_lock_path.directory_name in
  Out_channel.with_open_bin root (fun ch -> output_string ch "not a directory");
  match Store.observe_leases db ~now:0. with
  | Error (Backend.IOError _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok _ -> Alcotest.fail "an invalid root was reported as an empty store"

let test_lease_keys () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let keys prefix = require (Store.list_keys db ~prefix) in
  let acquire key = require (Store.acquire_lock db ~key ~owner:"reader" ~ttl_seconds:60) in
  let release key = require (Store.release_lock db ~key ~owner:"reader") in
  Store.set db "notes:entry.fence" "user" |> require;
  List.iter (fun key -> Alcotest.(check bool) "lease acquired" true (acquire key))
    [ "job"; "job.lock"; "sub:other" ];
  let leases = [ "locks:job"; "locks:job.lock"; "locks:sub:other" ] in
  Alcotest.(check (list string)) "only lease records in this namespace" leases (keys "locks:");
  Alcotest.(check (list string)) "ordinary fence suffix outside the lease namespace"
    (leases @ [ "notes:entry.fence" ]) (keys "");
  List.iter (fun key -> Alcotest.(check bool) "lease released" true (release key))
    [ "job"; "job.lock"; "sub:other" ];
  Alcotest.(check (list string)) "no stale lease after release" [] (keys "locks:");
  Alcotest.(check (list string)) "fence files are private" [ "notes:entry.fence" ] (keys "")

let invalid = function
  | Error (Backend.InvalidKey _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok _ -> Alcotest.fail "accepted an internal storage key"

let test_sidecars_are_not_data () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let legacy = Filename.concat config.backend_config.base_path "old.lock" in
  Out_channel.with_open_bin legacy (fun channel -> output_string channel "previous");
  Alcotest.(check string) "explicit lookup of legacy data" "previous" (require (Store.get db "old.lock"));
  List.iter (fun key ->
    invalid (Store.set db key "payload");
    invalid (Store.set_with_file_version db key "payload");
    invalid (Store.set_if_not_exists db key "payload");
    invalid (Store.atomic_update db key ~f:(fun _ -> failwith "unexpected update"));
    invalid (Store.delete db key))
    [ "old.lock"; "notes:entry.lock"; "locks:sub:job.fence"; "writing.tmp-atomic" ];
  invalid (Store.atomic_update db "locks:job" ~f:(fun _ -> failwith "lease collision"));
  invalid (Store.acquire_lock db ~key:"job.fence" ~owner:"reader" ~ttl_seconds:60);
  Alcotest.(check string) "legacy bytes retained" "previous" (require (Store.get db "old.lock"))

let test_private_fences () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Config_dir_resolver.config_patch_lock_path ~base_path:config.base_path in
  Store.set db "locks:job.fence2" "record" |> require;
  Out_channel.with_open_bin path (fun channel -> output_string channel "marker");
  invalid (Store.get db "locks:config-patch.lock");
  invalid (Store.acquire_lock db ~key:"config-patch.lock" ~owner:"reader" ~ttl_seconds:60);
  Alcotest.(check bool) "not a record" false (Store.exists db "locks:config-patch.lock");
  List.iter (fun prefix ->
    Alcotest.(check (list string)) "prefix can end at a reserved suffix"
      [ "locks:job.fence2" ] (require (Store.list_keys db ~prefix)))
    [ "locks:"; "locks:job.fence" ];
  Alcotest.(check string) "config lock remains intact"
    "marker" (In_channel.with_open_bin path In_channel.input_all)

let expect_busy = function
  | Error (Backend.IOError _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok _ -> Alcotest.fail "opened an active lock"

let test_legacy_read_ownership () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let root = config.backend_config.base_path in
  let data = Filename.concat root "old" in
  let path = data ^ ".lock" in
  Out_channel.with_open_bin path (fun channel -> output_string channel "previous");
  let read () = Store.get db "old.lock" in
  List.iter (fun owner ->
    File_lock_eio.with_mutex owner (fun () -> expect_busy (read ()))) [ data; path ];
  Unix.link path data;
  invalid (read ());
  Unix.unlink data;
  Unix.symlink path data;
  Unix.symlink data (Filename.concat root "link.lock");
  invalid (Store.get db "link.lock");
  Alcotest.(check bool) "link is not a legacy record" false (Store.exists db "link.lock");
  Alcotest.(check string) "after both owners released" "previous" (require (read ()))

let test_legacy_read_during_append () =
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path "old.lock" in
  let writing, started = Eio.Promise.create () in
  let finish = Semaphore.Binary.make false in
  let prepare ~path:_ fd bytes pos len =
    if not (Eio.Promise.is_resolved writing) then begin
      Eio.Promise.resolve_ok started ();
      Semaphore.Binary.acquire finish
    end;
    Unix.single_write_substring fd bytes pos len
  in
  let read () = Backend.FileSystem.get db "old.lock" in
  Fs_compat.with_locked_jsonl_write_for_testing ~prepare @@ fun () ->
  Eio.Fiber.both
    (fun () ->
      try Fs_compat.append_jsonl_rows_locked path "1\n" with exn ->
        if not (Eio.Promise.is_resolved writing) then Eio.Promise.resolve_error started exn;
        raise exn)
    (fun () ->
      Fun.protect ~finally:(fun () -> Semaphore.Binary.release finish) (fun () ->
        Eio.Promise.await_exn writing;
        expect_busy (read ())));
  Alcotest.(check string) "can read after writer closed" "1\n" (require (read ()))

let test_cancelled_writer_has_no_hold () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config _ ->
  let started, signal = Eio.Promise.create () in
  let finish, release = Eio.Promise.create () in
  let writing _ =
    Eio.Promise.resolve signal ();
    Eio.Promise.await finish
  in
  let db = Store.create ~fs:(observe_fs ~writing fs) config.backend_config in
  let waits, holds = ref [], ref [] in
  let note samples ~op ~seconds:_ = samples := op :: !samples in
  let drop ~op:_ ~seconds:_ = () in
  Store.set_mutex_observers ~acquire:(note waits) ~held:(note holds);
  Fun.protect ~finally:(fun () -> Store.set_mutex_observers ~acquire:drop ~held:drop) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let first = Eio.Fiber.fork_promise ~sw (fun () -> Store.set db "entry" "committed" |> require) in
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) (fun () ->
    Eio.Promise.await started;
    let context, give_context = Eio.Promise.create () in
    let waiter = Eio.Fiber.fork_promise ~sw (fun () ->
      Eio.Cancel.sub @@ fun cancel ->
      Eio.Promise.resolve give_context cancel;
      Store.set db "entry" "cancelled" |> require)
    in
    Eio.Cancel.cancel (Eio.Promise.await context) Exit;
    match Eio.Promise.await waiter with
    | Error (Eio.Cancel.Cancelled _) -> ()
    | Error exn -> raise exn
    | Ok () -> Alcotest.fail "cancelled writer published");
  Eio.Promise.await_exn first;
  Alcotest.(check (list string)) "both callers waited" [ "set"; "set" ] !waits;
  Alcotest.(check (list string)) "only the owner held the lock" [ "set" ] !holds;
  Alcotest.(check string) "only the owner published" "committed" (require (Store.get db "entry"))

let test_cancelled_legacy_read () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config db ->
  let path = Filename.concat config.backend_config.base_path "old.lock" in
  Out_channel.with_open_bin path (fun channel -> output_string channel "previous");
  let interrupted = ref false in
  let read () =
    Eio.Cancel.sub @@ fun context ->
    let opened name =
      if String.equal name path then Eio.Cancel.cancel context Exit
    in
    let other = Store.create ~fs:(observe_fs ~opened fs) config.backend_config in
    match Store.get other "old.lock" with
    | exception Eio.Cancel.Cancelled _ -> interrupted := true
    | _ -> ()
  in
  (try read () with Eio.Cancel.Cancelled _ -> ());
  Alcotest.(check bool) "cancellation reached the caller" true !interrupted;
  Alcotest.(check string) "both locks released" "previous" (require (Store.get db "old.lock"))

let with_linked_entries f =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path in
  Alcotest.(check bool) "lease held" true
    (require (Store.acquire_lock db ~key:"job" ~owner:"holder" ~ttl_seconds:60));
  Out_channel.with_open_bin (path "locks/config-patch.lock") (fun ch -> output_string ch "held");
  Store.set db "locks-new:price.fence" "amount" |> require;
  Store.set db "notes:one" "first" |> require;
  List.iter (fun (target, name) -> Unix.symlink target (path name))
    ["locks", "alias"; "alias/job.fence", "quiet"; "alias/config-patch.lock", "patch";
     "locks-new/price.fence", "visible"; "notes/one", "public"];
  f db path

let test_linked_private_lookup () =
  let module Store = Backend.FileSystem in
  with_linked_entries @@ fun db _ ->
  List.iter (fun key ->
    invalid (Store.get db key);
    Alcotest.(check bool) "absent from the readable set" false (Store.exists db key))
    ["alias:job.fence"; "alias:config-patch.lock"; "quiet"; "patch"];
  Alcotest.(check string) "same prefix is a distinct namespace"
    "amount" (require (Store.get db "visible"));
  Alcotest.(check string) "ordinary link" "first" (require (Store.get db "public"))

let test_linked_private_list () =
  let module Store = Backend.FileSystem in
  with_linked_entries @@ fun db _ ->
  let check prefix expected =
    Alcotest.(check (list string)) prefix expected (require (Store.list_keys db ~prefix)) in
  check "alias:" ["alias:job"];
  check "alias:job.f" [];
  check "" ["alias:job"; "locks-new:price.fence"; "locks:job"; "notes:one"; "public"; "visible"]

let test_linked_private_writes () =
  let module Store = Backend.FileSystem in
  with_linked_entries @@ fun db path ->
  let key = "alias:job.fence" in
  invalid (Store.set db key "damage");
  invalid (Store.set_with_file_version db key "damage");
  invalid (Store.set_if_not_exists db "alias:new.fence" "damage");
  invalid (Store.delete db key);
  Alcotest.(check bool) "same fence remains" true (Sys.file_exists (path "locks/job.fence"));
  Store.set db "locks-new:price.fence" "updated" |> require;
  Alcotest.(check string) "user fence name still writable"
    "updated" (require (Store.get db "visible"))

let test_linked_update () =
  let module Store = Backend.FileSystem in
  with_linked_entries @@ fun db path ->
  invalid (Store.atomic_update db "alias:job" ~f:(fun _ -> failwith "lease collision"));
  Alcotest.(check bool) "no overlapping lease sidecar" false (Sys.file_exists (path "locks/job.lock"))

let test_recursive_directory_links () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  Store.set db "items:one" "A" |> require;
  let path = Filename.concat config.backend_config.base_path in
  Unix.symlink "." (path "items/again");
  Unix.symlink ".." (path "items/root");
  Unix.symlink "items" (path "alias");
  let all = require (Store.list_keys db ~prefix:"") in
  Alcotest.(check (list string)) "each acyclic spelling remains" ["alias:one"; "items:one"] all;
  List.iter (fun prefix ->
    Alcotest.(check (list string)) prefix
      (List.filter (String.starts_with ~prefix) all)
      (require (Store.list_keys db ~prefix)))
    ["items:"; "items:again:"; "items:root:"; "alias:"; "alias:again:o"; "alias:root:items:"]

let test_nested_lease_parent () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path in
  Store.set db "notes:entry" "text" |> require;
  Store.set db "locks:group:prior" "prior" |> require;
  Unix.symlink "../notes" (path "locks/other");
  invalid (Store.acquire_lock db ~key:"other:job" ~owner:"holder" ~ttl_seconds:60);
  Alcotest.(check (list string)) "no lease data in the payload directory"
    ["notes:entry"] (require (Store.list_keys db ~prefix:"notes:"));
  Unix.symlink "group" (path "locks/alias");
  Alcotest.(check bool) "nested lease uses its actual group" true
    (require (Store.acquire_lock db ~key:"alias:build" ~owner:"holder" ~ttl_seconds:60));
  Alcotest.(check bool) "same holder through the original spelling" true
    (require (Store.release_lock db ~key:"group:build" ~owner:"holder"))

(* A caller starts over from an empty record when the store says there is
   none, so the store may say it only when nothing has the name. *)
let test_folder_is_not_a_missing_record () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path in
  Unix.mkdir (path "folder") 0o700;
  Unix.symlink "folder" (path "link");
  Unix.symlink "nowhere" (path "dangling");
  List.iter (fun key ->
    (match Store.get db key with
     | Error (Backend.IOError _) -> ()
     | Error error -> Alcotest.fail (Backend.show_error error)
     | Ok _ -> Alcotest.fail "read a folder as a record");
    Alcotest.(check bool) "a folder is not a record" false (Store.exists db key))
    ["folder"; "link"];
  match Store.get db "dangling" with
  | Error (Backend.NotFound _) -> ()
  | Error error -> Alcotest.fail (Backend.show_error error)
  | Ok _ -> Alcotest.fail "read a link that leads nowhere"

let test_directory_descriptors () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let root = config.backend_config.base_path in
  Store.set first "items:one" "A" |> require;
  Unix.symlink "items/one" (Filename.concat root "leaf");
  Unix.symlink "items" (Filename.concat root "alias");
  let native =
    Eio.Switch.run (fun sw ->
      match Eio.Path.open_in ~sw Eio.Path.(fs / root / ".") with
      | exception Eio.Io _ -> false
      | flow -> Option.is_some (Eio_unix.Resource.fd_opt flow))
  in
  let used_fallback = ref false in
  let observed_fs = observe_fs ~on_read:(fun _ -> used_fallback := true) fs in
  let second = Store.create ~fs:observed_fs config.backend_config in
  Alcotest.(check (list string)) "follow directory and leaf links"
    [ "alias:one"; "items:one"; "leaf" ]
    (require (Store.list_keys second ~prefix:""));
  if native then Alcotest.(check bool) "use directory descriptors" false !used_fallback

let test_directory_changes () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let root = config.backend_config.base_path in
  let disappearing = Filename.concat root "z" in
  Unix.mkdir disappearing 0o700;
  Store.set first "alpha:prefix:keep" "A" |> require;
  Store.set first "beta:row" "B" |> require;
  let cancel = ref false in
  let on_read path =
    if !cancel then raise (Eio.Cancel.Cancelled Exit);
    if String.equal path disappearing then Unix.rmdir disappearing
  in
  (* A filesystem can support [read_dir] without opening directories as
     input files. Exercise the portable branch independently of the host. *)
  let observed_fs =
    observe_fs ~on_read ~input:(fun _ -> Filename.concat root "unavailable-input") fs
  in
  let second = Store.create ~fs:observed_fs config.backend_config in
  let keys prefix = Store.list_keys second ~prefix |> require in
  let check = Alcotest.(check (list string)) in
  check "partial parent" [ "alpha:prefix:keep" ] (keys "al");
  check "partial child" [ "alpha:prefix:keep" ] (keys "alpha:pre");
  check "partial leaf" [ "alpha:prefix:keep" ] (keys "alpha:prefix:k");
  Alcotest.(check bool) "unrelated directory not visited" true (Sys.file_exists disappearing);
  check "remaining entries" [ "alpha:prefix:keep"; "beta:row" ] (keys "");
  Alcotest.(check bool) "directory disappeared mid-read" false (Sys.file_exists disappearing);
  cancel := true;
  match keys "" with
  | exception Eio.Cancel.Cancelled Exit -> ()
  | _ -> Alcotest.fail "cancelled listing returned normally"

(** Test Memory backend basic operations *)
let test_memory_backend () =
  Eio_main.run @@ fun _ ->
  let backend = Backend.Memory.create () in

  (* Set value *)
  (match Backend.Memory.set backend "key1" "value1" with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "memory set failed");

  (* Get value *)
  (match Backend.Memory.get backend "key1" with
   | Ok v -> Alcotest.(check string) "memory get" "value1" v
   | Error _ -> Alcotest.fail "memory get failed");

  (* Exists check *)
  Alcotest.(check bool) "memory exists" true
    (Backend.Memory.exists backend "key1");

  (* Delete *)
  (match Backend.Memory.delete backend "key1" with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "memory delete failed");

  Alcotest.(check bool) "memory not exists after delete" false
    (Backend.Memory.exists backend "key1")

(** Test private creation modes for backend directories, payloads, and lock sidecars *)
let test_private_creation_modes () =
  with_store (fun ~fs ~config _ ->
      let root = Filename.concat config.Workspace_core.base_path "private-masc" in
      let config = { config.backend_config with Backend.base_path = root } in
      let backend = Backend.FileSystem.create ~fs config in
      let perm path = (Unix.stat path).Unix.st_perm land 0o777 in
      Alcotest.(check int) "backend root dir is owner-only" 0o700 (perm root);
      (match Backend.FileSystem.set backend "tasks:item.json" "{}" with
       | Ok () -> ()
       | Error e -> Alcotest.failf "set failed: %s" (Backend.show_error e));
      Alcotest.(check int) "nested subdir is owner-only" 0o700
        (perm (Filename.concat root "tasks"));
      Alcotest.(check int) "set payload file is owner-only" 0o600
        (perm (Filename.concat (Filename.concat root "tasks") "item.json"));
      (match Backend.FileSystem.set_with_file_version backend "tasks:versioned.json" "{}" with
       | Ok _ -> ()
       | Error e -> Alcotest.failf "set_with_file_version failed: %s" (Backend.show_error e));
      Alcotest.(check int) "versioned payload file is owner-only" 0o600
        (perm (Filename.concat (Filename.concat root "tasks") "versioned.json"));
      (match Backend.FileSystem.set_if_not_exists backend "tasks:once.json" "{}" with
       | Ok true -> ()
       | Ok false -> Alcotest.fail "set_if_not_exists returned false"
       | Error e -> Alcotest.failf "set_if_not_exists failed: %s" (Backend.show_error e));
      Alcotest.(check int) "exclusive payload file is owner-only" 0o600
        (perm (Filename.concat (Filename.concat root "tasks") "once.json"));
      (match Backend.FileSystem.atomic_update backend "updates:state.json" ~f:(fun _ -> "{}") with
       | Ok "{}" -> ()
       | Ok other -> Alcotest.failf "unexpected atomic_update result: %s" other
       | Error e -> Alcotest.failf "atomic_update failed: %s" (Backend.show_error e));
      let updates_dir = Filename.concat root "updates" in
      let state_path = Filename.concat updates_dir "state.json" in
      Alcotest.(check int) "atomic_update parent dir is owner-only" 0o700 (perm updates_dir);
      Alcotest.(check int) "atomic_update file is owner-only" 0o600 (perm state_path);
      Alcotest.(check int) "atomic_update lock file is owner-only" 0o600
        (perm (state_path ^ ".lock")))

(** Test health check *)
let test_health_check () =
  with_eio_env @@ fun backend ->
  match Backend.FileSystem.health_check backend with
  | Ok result -> Alcotest.(check bool) "is healthy" true result.is_healthy
  | Error _ -> Alcotest.fail "health check failed"

let () =
  Alcotest.run "Backend" [
    "basic", [
      Alcotest.test_case "set and get" `Quick test_set_get;
      Alcotest.test_case "exists" `Quick test_exists;
      Alcotest.test_case "delete" `Quick test_delete;
      Alcotest.test_case "a folder is not a missing record" `Quick test_folder_is_not_a_missing_record;
    ];
    "validation", [
      Alcotest.test_case "key validation" `Quick test_key_validation;
      Alcotest.test_case "nested keys" `Quick test_nested_keys;
      Alcotest.test_case "recursive prefix get_all" `Quick
        test_recursive_prefix_get_all;
    ];
    "listing", [
      Alcotest.test_case "partial then complete view" `Quick test_partial_view_then_all;
      Alcotest.test_case "updated records and sidecars" `Quick test_full_read_after_update;
      Alcotest.test_case "directory alias replacement" `Quick test_redirected_store;
      Alcotest.test_case "invalid leases cannot publish" `Quick test_invalid_lease_cannot_publish;
      Alcotest.test_case "nonfinite deadline recovery" `Quick test_nonfinite_lease_recovery;
      Alcotest.test_case "finite legacy lease" `Quick test_legacy_lease_metadata;
      Alcotest.test_case "lease left behind by a server" `Quick test_lease_left_behind_by_a_server;
      Alcotest.test_case "lease of a writer that may live" `Quick test_lease_of_a_writer_that_may_live;
      Alcotest.test_case "lease with an unreadable tenure" `Quick test_lease_with_an_unreadable_tenure;
      Alcotest.test_case "stored lease observations" `Quick test_lease_observation;
      Alcotest.test_case "lease read faults and releases" `Quick test_lease_observation_read_failure;
      Alcotest.test_case "lease swap before open" `Quick test_lease_observation_raced_link;
      Alcotest.test_case "lease group swap before open" `Quick test_lease_observation_raced_directory;
      Alcotest.test_case "lease in physically named group" `Quick test_lease_observation_linked_parent;
      Alcotest.test_case "lease inventory root" `Quick test_lease_observation_invalid_root;
      Alcotest.test_case "leases and private fence files" `Quick test_lease_keys;
      Alcotest.test_case "linked private reads" `Quick test_linked_private_lookup;
      Alcotest.test_case "linked private listings" `Quick test_linked_private_list;
      Alcotest.test_case "linked private writes" `Quick test_linked_private_writes;
      Alcotest.test_case "linked lease transform" `Quick test_linked_update;
      Alcotest.test_case "lease parent roles" `Quick test_nested_lease_parent;
      Alcotest.test_case "directory cycles" `Quick test_recursive_directory_links;
      Alcotest.test_case "directory descriptors and links" `Quick test_directory_descriptors;
      Alcotest.test_case "narrowing, disappearance and cancellation" `Quick test_directory_changes;
    ];
    "locks", [
      Alcotest.test_case "observers cannot invalidate a write" `Quick test_observer_cannot_invalidate_update;
      Alcotest.test_case "observer preserves outcome" `Quick test_observer_preserves_outcome;
      Alcotest.test_case "rejected durable lock has no admission" `Quick test_rejected_durable_lock_has_no_admission;
      Alcotest.test_case "update refuses sidecar links" `Quick test_update_rejects_sidecar_link;
      Alcotest.test_case "update locks the current file" `Quick test_update_rechecks_named_lock;
      Alcotest.test_case "internal keys are not payloads" `Quick test_sidecars_are_not_data;
      Alcotest.test_case "config and lease coordination" `Quick test_private_fences;
      Alcotest.test_case "legacy reads respect both process locks" `Quick test_legacy_read_ownership;
      Alcotest.test_case "legacy reads exclude locked appends" `Quick test_legacy_read_during_append;
      Alcotest.test_case "cancelled writer has no hold observation" `Quick test_cancelled_writer_has_no_hold;
      Alcotest.test_case "cancelled legacy lookup" `Quick test_cancelled_legacy_read;
    ];
    "publication", Backend_publication_cases.cases;
    "memory", [
      Alcotest.test_case "memory backend" `Quick test_memory_backend;
    ];
    "health", [
      Alcotest.test_case "health check" `Quick test_health_check;
      Alcotest.test_case "private creation modes" `Quick test_private_creation_modes;
    ];
  ]
