(** Tests for Backend: OCaml 5.x Eio-native storage backend *)

(** Recursive directory cleanup *)
let rec rm_rf path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  end else
    Unix.unlink path

(** Generate unique test directory - deterministic using PID + timestamp *)
let make_test_dir () =
  let unique_id = Printf.sprintf "masc_eio_test_%d_%d"
    (Unix.getpid ())
    (int_of_float (Unix.gettimeofday () *. 1000000.)) in
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ()) unique_id in
  (try Unix.mkdir tmp_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  tmp_dir

(** Run test with Eio environment *)
let with_eio_env f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  let tmp_dir = make_test_dir () in
  let config = {
    Backend.base_path = tmp_dir;
    node_id = "test_node";
  } in
  let backend = Backend.FileSystem.create ~fs config in
  Fun.protect
    ~finally:(fun () -> try rm_rf tmp_dir with _ -> ())
    (fun () -> f backend)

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

(** Test set_if_not_exists *)
let test_set_if_not_exists () =
  with_eio_env @@ fun backend ->
  let key = "exclusive:key" in

  (* First set should succeed *)
  (match Backend.FileSystem.set_if_not_exists backend key "first" with
   | Ok true -> ()
   | _ -> Alcotest.fail "first set_if_not_exists should succeed");

  (* Second set should fail with AlreadyExists *)
  match Backend.FileSystem.set_if_not_exists backend key "second" with
  | Error (Backend.AlreadyExists _) -> ()
  | _ -> Alcotest.fail "second set_if_not_exists should fail"

(** Test Memory backend basic operations *)
let test_memory_backend () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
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
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  let tmp_dir = make_test_dir () in
  let root = Filename.concat tmp_dir "private-masc" in
  let config = { Backend.base_path = root; node_id = "test_node" } in
  let backend = Backend.FileSystem.create ~fs config in
  let perm path = (Unix.stat path).Unix.st_perm land 0o777 in
  Fun.protect
    ~finally:(fun () -> try rm_rf tmp_dir with _ -> ())
    (fun () ->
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
    ];
    "validation", [
      Alcotest.test_case "key validation" `Quick test_key_validation;
      Alcotest.test_case "nested keys" `Quick test_nested_keys;
      Alcotest.test_case "recursive prefix get_all" `Quick
        test_recursive_prefix_get_all;
    ];
    "atomic", [
      Alcotest.test_case "set_if_not_exists" `Quick test_set_if_not_exists;
    ];
    "memory", [
      Alcotest.test_case "memory backend" `Quick test_memory_backend;
    ];
    "health", [
      Alcotest.test_case "health check" `Quick test_health_check;
      Alcotest.test_case "private creation modes" `Quick test_private_creation_modes;
    ];
  ]
