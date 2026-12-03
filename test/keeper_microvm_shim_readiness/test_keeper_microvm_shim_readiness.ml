module Ready = Masc.Keeper_microvm_shim_readiness
module Shim = Masc.Keeper_sandbox_microvm
module Backend = Masc.Keeper_microvm_backend
module Recovery_test = Fs_compat_test_support.Publication_recovery_for_testing

module Catalog = Masc.Keeper_sandbox_image_catalog

let layouts shipped =
  match Catalog.shipped_layouts ~shipped with
  | Ok images -> images
  | Error error -> failwith (Catalog.load_error_to_string error)

(* Two images, so a config written for the wrong one is seen. *)
let images = layouts {|[images.base]
path = ["/fixture/bin", "/usr/bin", "/bin"]
read_roots = []

[images.ocaml]
path = ["/fixture/opam/bin", "/usr/bin", "/bin"]
read_roots = ["/fixture/opam"]
|}

let expected_for images image = Shim.shim_config_content (List.assoc image images)

let expected image = expected_for images image
let guest_name = "masc-keeper-vm-fixture-none-12345678"

let value = function Ok () -> () | Error error -> Alcotest.fail (Ready.error_message error)

let write path contents =
  Out_channel.with_open_bin path (fun output -> output_string output contents)

let read path = In_channel.with_open_bin path In_channel.input_all

let rec mkdir path =
  if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o700)

let shim_dir base = Config_dir_resolver.microvm_shim_dir ~base_path:base
let binary base = Filename.concat (shim_dir base) Shim.shim_binary_name
let sidecar base = Filename.concat (shim_dir base) Shim.shim_sidecar_name
let config_of base image =
  Filename.concat (Shim.shim_config_host_dir ~base_path:base ~image) Shim.shim_config_name
let config base = config_of base "base"
let recovery_root base =
  Filename.concat (Config_dir_resolver.masc_root ~base_path:base) "microvm-shim-recovery"
let recovery_area ?(image = "base") base area =
  Filename.concat (recovery_root base)
    (Filename.concat ("fs-publication-recovery/lanes/microvm-shim-config-" ^ image) area)

(* The bytes exactly as given: a shim built from any source. *)
let install_built base bytes =
  mkdir (shim_dir base);
  write (binary base) bytes;
  Unix.chmod (binary base) 0o700;
  let digest = Agent_core_sha256.(digest_string bytes |> to_hex) in
  write (sidecar base) (digest ^ "  " ^ Shim.shim_binary_name ^ "\n")

(* This test binary's source identity, which the server under test compares
   a mounted shim with (RFC host-and-shim-share-one-build-identity). *)
let this_source =
  match Source_identity.current with
  | Some identity -> identity
  | None -> failwith "this test build has no source identity"

(* A shim built from this source carries its source declaration. *)
let install base bytes =
  install_built base (bytes ^ "\000" ^ Source_identity.declaration this_source ^ "\000")

let corrupt base =
  write (sidecar base) (String.make 64 '0' ^ "  " ^ Shim.shim_binary_name ^ "\n")

let with_fixture use =
  Eio_main.run (fun env ->
    let fs = Eio.Stdenv.fs env in
    let base = Filename.temp_dir "masc-shim-readiness-" "" in
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.clear_fs ();
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree base;
      match previous_fs with None -> () | Some fs -> Fs_compat.set_fs fs)
      (fun () -> use ~fs base))

let initialize fs base = Ready.initialize ~fs ~base_path:base ~images
let verify ?(backend=Backend.Apple_container) ?(guest=guest_name) fs base =
  Ready.verify ~fs ~base_path:base ~backend ~guest_name:guest

let expect_rejected = function
  | Error (Ready.Verification_failed (Ready.Sidecar_rejected _)) -> ()
  | Error error -> Alcotest.fail (Ready.error_message error)
  | Ok () -> Alcotest.fail "invalid sidecar authorized the endpoint"

let test_startup_config_is_written_once () = with_fixture (fun ~fs base ->
  install base "fixture Linux shim bytes";
  value (initialize fs base);
  Alcotest.(check string) "canonical config content"
    (expected "base") (read (config base));
  let original = Unix.stat (config base) in
  value (initialize fs base);
  let repeated = Unix.stat (config base) in
  Alcotest.(check int) "repeat did not replace config" original.st_ino repeated.st_ino;
  Alcotest.(check (float 0.)) "repeat preserved config mtime" original.st_mtime repeated.st_mtime;
  let moved = layouts {|[images.base]
path = ["/different/fixture/bin"]
read_roots = []
|} in
  (match Ready.initialize ~fs ~base_path:base ~images:moved with
   | Error Ready.Initialization_conflict -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "new layouts falsely reused an old config");
  Alcotest.(check string) "conflict kept original bytes"
    (expected "base") (read (config base)))

(* RFC guest-shim-config-follows-its-image D3: one config per image, outside
   the shim directory every guest mounts, and one image's file at fault
   refuses every guest by that image's name. *)
let test_each_image_has_its_own_config () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  value (initialize fs base);
  List.iter (fun (image, _) ->
      Alcotest.(check string) (image ^ "'s config") (expected image) (read (config_of base image)))
    images;
  Alcotest.(check bool) "the two images' configs differ" false
    (String.equal (expected "base") (expected "ocaml"));
  Alcotest.(check (list string)) "the mounted shim directory holds no config"
    [ Shim.shim_binary_name; Shim.shim_sidecar_name ]
    (List.sort String.compare (Array.to_list (Sys.readdir (shim_dir base))));
  value (verify fs base);
  write (config_of base "ocaml") "operator-owned different bytes\n";
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "ocaml"; failure = Ready.Config_not_canonical} as error) ->
     Alcotest.(check bool) "the refusal names the image" true
       (Astring.String.is_infix ~affix:"(image ocaml)" (Ready.error_message error))
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "one image's changed config was accepted");
  Alcotest.(check string) "the other image's config is untouched" (expected "base")
    (read (config base)))

let test_verification_requires_actual_startup () = with_fixture (fun ~fs base ->
  install base "valid but not initialized";
  (match verify fs base with
   | Error Ready.Not_initialized -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "endpoint guessed startup readiness");
  Alcotest.(check bool) "verify did not create config" false (Sys.file_exists (config base)))

let test_startup_failure_recovers_after_install () = with_fixture (fun ~fs base ->
  let missing = function
    | Error (Ready.Initialization_failed (Ready.Startup_shim_missing _)) -> ()
    | Error error -> Alcotest.fail (Ready.error_message error)
    | Ok () -> Alcotest.fail "missing startup shim accepted" in
  missing (initialize fs base);
  missing (verify fs base);
  install base "installed after actual startup failure";
  value (verify fs base);
  Alcotest.(check string) "verification created the canonical config"
    (expected "base") (read (config base));
  let original = Unix.stat (config base) in
  value (initialize fs base);
  Alcotest.(check int) "successful retry is not replaced"
    original.st_ino (Unix.stat (config base)).st_ino)

let test_startup_write_failure_is_retained () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  mkdir (config base);
  let failed = function
    | Error _ -> ()
    | Ok () -> Alcotest.fail "startup config publication failure became Ready" in
  failed (initialize fs base);
  failed (verify fs base);
  Alcotest.(check bool) "failed target was not repaired" true
    ((Unix.lstat (config base)).st_kind = Unix.S_DIR);
  Unix.rmdir (config base);
  value (verify fs base);
  Alcotest.(check string) "a removed obstruction is replaced safely"
    (expected "base") (read (config base)))

let test_uncertain_startup_publication_is_reconciled () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  let fault = Recovery_test.parent_sync_dispatch_fault
      ~exception_:(Unix.Unix_error (Unix.EIO, "fsync", "private fixture path")) in
  let failure = Recovery_test.with_replace_dispatch_fault fault (fun () -> initialize fs base) in
  (match failure with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_publication_failed error}) ->
     Alcotest.(check bool) "publication reached target" true
       (error.target_effect = Fs_compat.Target_created || error.target_effect = Target_replaced);
     Alcotest.(check bool) "diagnostic does not expose path" false
       (Astring.String.is_infix ~affix:"private fixture path" (Ready.error_message
          (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_publication_failed error})))
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "uncertain publication was admitted");
  Alcotest.(check string) "real publication reached config"
    (expected "base") (read (config base));
  Alcotest.(check bool) "uncertain publication retains an owned record" true
    (Array.length (Sys.readdir (recovery_area base "owned")) > 0);
  value (verify fs base);
  Alcotest.(check int) "reconciliation settles the owned record" 0
    (Array.length (Sys.readdir (recovery_area base "owned")));
  Alcotest.(check bool) "reconciliation preserves forensic evidence" true
    (Array.length (Sys.readdir (recovery_area base "forensic")) > 0);
  Alcotest.(check string) "reconciliation preserved canonical config"
    (expected "base") (read (config base)))

let test_recovery_uses_current_runtime_fs () =
  let base = Filename.temp_dir "masc-shim-readiness-restart-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Eio_main.run (fun env ->
      install base "fixture shim";
      value (initialize (Eio.Stdenv.fs env) base));
    Unix.unlink (config base);
    Eio_main.run (fun env ->
      value (verify (Eio.Stdenv.fs env) base);
      Alcotest.(check string) "new runtime restored config"
        (expected "base") (read (config base))))

let test_recovery_registry_is_outside_guest_mount () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  let shared = Filename.concat (Config_dir_resolver.masc_root ~base_path:base)
      "fs-publication-recovery" in
  write shared "unrelated unavailable keeper registry";
  let microvm = Filename.dirname (shim_dir base) in
  (* The image directories exist, as after an earlier start; the registry
     must not need the microvm directory writable. *)
  List.iter (fun (image, _) -> mkdir (Filename.dirname (config_of base image))) images;
  Unix.chmod microvm 0o555;
  Fun.protect ~finally:(fun () -> Unix.chmod microvm 0o700) (fun () ->
    value (initialize fs base);
    Alcotest.(check bool) "shim registry uses its own namespace" true
      (Sys.file_exists (Filename.concat (recovery_root base) "fs-publication-recovery"));
    Alcotest.(check string) "shared keeper registry was left untouched"
      "unrelated unavailable keeper registry" (read shared);
    Alcotest.(check bool) "registry is not in guest shim mount" false
      (Sys.file_exists (Filename.concat (shim_dir base) "fs-publication-recovery"))))

let test_recovery_refuses_namespace_symlink () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  let other = Filename.concat base "operator-directory" in
  Unix.mkdir other 0o700;
  Unix.symlink other (recovery_root base);
  (match initialize fs base with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_registry_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "symlink namespace was accepted");
  Alcotest.(check bool) "namespace symlink was preserved" true
    ((Unix.lstat (recovery_root base)).st_kind = Unix.S_LNK);
  Alcotest.(check int) "symlink target was untouched" 0
    (Array.length (Sys.readdir other)))

let test_corrupt_recovery_record_blocks_admission () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  let fault = Recovery_test.parent_sync_dispatch_fault
      ~exception_:(Unix.Unix_error (Unix.EIO, "fsync", "fixture")) in
  (match Recovery_test.with_replace_dispatch_fault fault (fun () -> initialize fs base) with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_publication_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "uncertain publication was admitted");
  let owned = recovery_area base "owned" in
  let records = Sys.readdir owned in
  Alcotest.(check int) "one record is retained" 1 (Array.length records);
  let record = Filename.concat owned records.(0) in
  write record "corrupt recovery record\n";
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_lane_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "corrupt journal was accepted");
  Alcotest.(check string) "corrupt journal remains available for diagnosis"
    "corrupt recovery record\n" (read record);
  Alcotest.(check string) "config was preserved"
    (expected "base") (read (config base)))

(* RFC guest-shim-config-follows-its-image D3: each image's file has its own
   recovery lane, so a record one image left unresolved blocks only that image
   and the refusal names it. A failed image does not stop a later image's
   write: recovery never replaces a file, so a skipped one would keep a
   previous release's bytes until the next start. *)
let test_each_image_recovers_in_its_own_lane () = with_fixture (fun ~fs base ->
  install base "fixture shim";
  let fault = Recovery_test.parent_sync_dispatch_fault
      ~exception_:(Unix.Unix_error (Unix.EIO, "fsync", "fixture")) in
  (match Recovery_test.with_replace_dispatch_fault fault (fun () -> initialize fs base) with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_publication_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "uncertain publication was admitted");
  Alcotest.(check string) "the image after the failed one was still written"
    (expected "ocaml") (read (config_of base "ocaml"));
  List.iter (fun image ->
      Alcotest.(check int) (image ^ " keeps its record in its own lane") 1
        (Array.length (Sys.readdir (recovery_area ~image base "owned"))))
    [ "base"; "ocaml" ];
  let owned = recovery_area ~image:"ocaml" base "owned" in
  write (Filename.concat owned (Sys.readdir owned).(0)) "corrupt recovery record\n";
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "ocaml"; failure = Ready.Recovery_lane_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "a corrupt record in the ocaml lane was accepted");
  Alcotest.(check int) "base's record was settled in its own lane" 0
    (Array.length (Sys.readdir (recovery_area base "owned"))))

(* A first start that cannot make an image's config directory refuses every
   guest and names that image. *)
let test_an_unwritable_microvm_directory_names_the_image () = with_fixture (fun ~fs base ->
  if Unix.geteuid () = 0 then Alcotest.skip ();
  install base "fixture shim";
  let microvm = Filename.dirname (shim_dir base) in
  Unix.chmod microvm 0o555;
  Fun.protect ~finally:(fun () -> Unix.chmod microvm 0o700) (fun () ->
    match initialize fs base with
    | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Recovery_io_failed _}) -> ()
    | Error error -> Alcotest.fail (Ready.error_message error)
    | Ok () -> Alcotest.fail "a config directory that could not be made was accepted"))

let test_missing_config_recovers_after_cached_verification () = with_fixture (fun ~fs base ->
  install base "fixture verified bytes";
  value (initialize fs base);
  value (verify fs base);
  Unix.unlink (config base);
  let first, second = Eio.Fiber.pair (fun () -> verify fs base) (fun () -> verify fs base) in
  value first;
  value second;
  Alcotest.(check string) "concurrent admissions recovered the complete config"
    (expected "base") (read (config base));
  Alcotest.(check int) "recovered file is private" 0o600
    ((Unix.stat (config base)).st_perm land 0o777))

let test_existing_config_is_not_overwritten_by_recovery () = with_fixture (fun ~fs base ->
  install base "fixture verified bytes";
  value (initialize fs base);
  value (verify fs base);
  write (config base) "operator-owned different bytes\n";
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Config_not_canonical}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "changed config was accepted");
  Alcotest.(check string) "changed config was preserved"
    "operator-owned different bytes\n" (read (config base));
  write (config base) (expected "base");
  Unix.chmod (config base) 0o666;
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Config_owner_or_mode_refused}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "writable config was accepted");
  Unix.chmod (config base) 0o600;
  value (verify fs base))

let test_config_symlink_is_preserved () = with_fixture (fun ~fs base ->
  install base "fixture verified bytes";
  value (initialize fs base);
  value (verify fs base);
  let other = Filename.concat (shim_dir base) "operator-file" in
  write other "keep these bytes\n";
  Unix.unlink (config base);
  Unix.symlink other (config base);
  (match verify fs base with
   | Error (Ready.Config_unavailable {image = "base"; failure = Ready.Config_inspection_failed _}) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "symlink config was accepted");
  Alcotest.(check bool) "symlink was preserved" true
    ((Unix.lstat (config base)).st_kind = Unix.S_LNK);
  Alcotest.(check string) "symlink target was preserved" "keep these bytes\n" (read other))

let test_success_is_cached_until_guest_is_forgotten () = with_fixture (fun ~fs base ->
  install base "fixture verified bytes";
  value (initialize fs base);
  value (verify fs base);
  corrupt base;
  value (verify fs base);
  Ready.forget ~backend:Backend.Apple_container ~guest_name;
  expect_rejected (verify fs base))

let test_failed_verification_can_observe_repair () = with_fixture (fun ~fs base ->
  install base "fixture bytes";
  corrupt base;
  value (initialize fs base);
  let original = Unix.stat (config base) in
  expect_rejected (verify fs base);
  install base "repaired fixture bytes";
  value (verify fs base);
  Alcotest.(check int) "verification repair did not rewrite config"
    original.st_ino (Unix.stat (config base)).st_ino)

let test_cache_key_includes_guest_backend_and_base () = with_fixture (fun ~fs base ->
  let other_base = Filename.concat base "another-base" in
  Unix.mkdir other_base 0o700;
  install base "first base fixture bytes";
  install other_base "other base fixture bytes";
  corrupt other_base;
  value (initialize fs base);
  value (initialize fs other_base);
  value (verify fs base);
  expect_rejected (verify fs other_base);
  corrupt base;
  expect_rejected (verify ~guest:"another-actual-guest" fs base);
  expect_rejected (verify ~backend:Backend.Nerdctl_kata fs base);
  value (verify fs base))

let test_forget_clears_matching_guest_across_bases () = with_fixture (fun ~fs base ->
  let other_base = Filename.concat base "another-base" in
  Unix.mkdir other_base 0o700;
  List.iter (fun base -> install base "valid fixture bytes"; value (initialize fs base);
    value (verify fs base); corrupt base) [base; other_base];
  Ready.forget ~backend:Backend.Apple_container ~guest_name;
  List.iter (fun base -> expect_rejected (verify fs base)) [base; other_base])

let test_hand_built_unverified_policy_is_preserved () = with_fixture (fun ~fs base ->
  install base "hand-built fixture bytes";
  Unix.unlink (sidecar base);
  value (initialize fs base);
  value (verify fs base))

let test_cancelled_caller_cannot_reuse_cached_success () = with_fixture (fun ~fs base ->
  install base "valid fixture bytes";
  value (initialize fs base);
  value (verify fs base);
  let original = Unix.stat (config base) in
  let expect_cancelled call =
    let cancelled = try
      Eio.Cancel.sub (fun context ->
        Eio.Cancel.cancel context Exit;
        value (call ()));
      false
    with Eio.Cancel.Cancelled _ -> true in
    Alcotest.(check bool) "caller cancellation propagates" true cancelled in
  expect_cancelled (fun () -> initialize fs base);
  expect_cancelled (fun () -> verify fs base);
  Alcotest.(check int) "cancelled callers preserved the published config"
    original.st_ino (Unix.stat (config base)).st_ino;
  value (verify fs base))

let test_cancellation_during_failed_recovery_propagates () = with_fixture (fun ~fs base ->
  install base "valid fixture bytes";
  value (initialize fs base);
  value (verify fs base);
  Unix.unlink (config base);
  let cancelled = try
    Eio.Cancel.sub (fun context ->
      let fault = Recovery_test.before_parent_sync_dispatch ~before_sync:(fun () ->
        Eio.Cancel.cancel context Exit;
        raise (Unix.Unix_error (Unix.EIO, "fsync", "fixture"))) in
      Recovery_test.with_replace_dispatch_fault fault (fun () -> ignore (verify fs base)));
    false
  with Eio.Cancel.Cancelled _ -> true in
  Alcotest.(check bool) "cancellation survives recovery error" true cancelled;
  value (verify fs base))

(* #52968: the 0.73.1 release shim declares nothing; a shim built from
   another commit, or from this commit with other edits, declares another
   source; a shim that carries two declarations is neither. All are refused
   with the sidecar verified and without one, and the refusal is not cached:
   reinstalling this source's shim is observed by the next call. *)
let expect_other_source ~shim = function
  | Error (Ready.Verification_failed (Ready.Shim_from_other_source {shim = got; server})) ->
    Alcotest.(check bool) "server is this build's source" true (server = Some this_source);
    Alcotest.(check bool) "shim is what the bytes declare" true (got = shim)
  | Error error -> Alcotest.fail (Ready.error_message error)
  | Ok () -> Alcotest.fail "a shim of another source authorized the endpoint"

let test_shim_of_another_source_is_refused_until_reinstalled () = with_fixture (fun ~fs base ->
  let other_commit = { this_source with Source_identity.commit = String.make 40 '0' } in
  let other_edits =
    { this_source with
      Source_identity.state = Source_identity.Modified { digest = String.make 40 'f' } } in
  install_built base "release shim from before the declaration";
  value (initialize fs base);
  expect_other_source ~shim:Source_identity.Undeclared (verify fs base);
  install_built base ("shim " ^ Source_identity.declaration other_commit ^ " bytes");
  expect_other_source ~shim:(Source_identity.Declared other_commit) (verify fs base);
  Unix.unlink (sidecar base);
  expect_other_source ~shim:(Source_identity.Declared other_commit) (verify fs base);
  install_built base ("shim " ^ Source_identity.declaration other_edits ^ " bytes");
  expect_other_source ~shim:(Source_identity.Declared other_edits) (verify fs base);
  install_built base
    (Source_identity.declaration this_source ^ Source_identity.declaration other_commit);
  expect_other_source ~shim:(Source_identity.Several [ this_source; other_commit ]) (verify fs base);
  install_built base "relay-2 shim MASC_EXEC_SHIM_RELAY_VERSION=2; bytes";
  expect_other_source ~shim:Source_identity.Undeclared (verify fs base);
  install base "reinstalled shim of this source";
  value (verify fs base))

let failing_open_dir_fs ~fs exn : Eio.Fs.dir_ty Eio.Path.t =
  let (Eio.Resource.T (dir, ops), prefix) = fs in
  let module Dir = (val Eio.Resource.get ops Eio.Fs.Pi.Dir) in
  let module Failing = struct
    include Dir
    let open_dir _dir ~sw:_ _path = raise exn
  end in
  Eio.Resource.T (dir, Eio.Resource.handler
    [Eio.Resource.H (Eio.Fs.Pi.Dir, (module Failing))]), prefix

let test_exception_in_config_lock_does_not_poison_ensure_config () = with_fixture (fun ~fs base ->
  install base "valid fixture bytes";
  value (initialize fs base);
  value (verify fs base);
  Unix.unlink (config base);
  let escaped_ensure =
    try
      ignore (Ready.ensure_config
        ~fs:(failing_open_dir_fs ~fs (Failure "injected ensure_entry fault"))
        ~base_path:base);
      false
    with Failure msg -> String.equal msg "injected ensure_entry fault" in
  Alcotest.(check bool) "unexpected exception in ensure_entry propagates" true escaped_ensure;
  value (Ready.ensure_config ~fs ~base_path:base);
  value (verify fs base);
  Alcotest.(check string) "subsequent ensure_config restored canonical config"
    (expected "base") (read (config base));
  let recover_base = Filename.concat base "recover-init-base" in
  Unix.mkdir recover_base 0o700;
  (match initialize fs recover_base with
   | Error (Ready.Initialization_failed (Ready.Startup_shim_missing _)) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "missing startup shim accepted");
  install recover_base "installed after startup failure";
  let escaped_recover =
    try
      ignore (Ready.ensure_config
        ~fs:(failing_open_dir_fs ~fs (Failure "injected recover_initialization fault"))
        ~base_path:recover_base);
      false
    with Failure msg -> String.equal msg "injected recover_initialization fault" in
  Alcotest.(check bool) "unexpected exception in recover_initialization propagates"
    true escaped_recover;
  value (Ready.ensure_config ~fs ~base_path:recover_base);
  value (verify fs recover_base);
  Alcotest.(check string) "subsequent ensure_config recovered failed initialization"
    (expected "base") (read (config recover_base)))

let test_cancellation_in_recover_and_ensure_config_does_not_poison () = with_fixture (fun ~fs base ->
  (match initialize fs base with
   | Error (Ready.Initialization_failed (Ready.Startup_shim_missing _)) -> ()
   | Error error -> Alcotest.fail (Ready.error_message error)
   | Ok () -> Alcotest.fail "missing startup shim accepted");
  install base "valid fixture bytes";
  let cancel_during_ensure () =
    try
      Eio.Cancel.sub (fun context ->
        let fault = Recovery_test.before_parent_sync_dispatch ~before_sync:(fun () ->
          Eio.Cancel.cancel context Exit;
          Eio.Fiber.yield ()) in
        Recovery_test.with_replace_dispatch_fault fault (fun () ->
          ignore (Ready.ensure_config ~fs ~base_path:base)));
      false
    with Eio.Cancel.Cancelled _ -> true in
  Alcotest.(check bool) "cancellation during recover_initialization propagates"
    true (cancel_during_ensure ());
  value (Ready.ensure_config ~fs ~base_path:base);
  value (verify fs base);
  Unix.unlink (config base);
  Alcotest.(check bool) "cancellation during ensure_entry propagates"
    true (cancel_during_ensure ());
  value (Ready.ensure_config ~fs ~base_path:base);
  value (verify fs base);
  Alcotest.(check string) "canonical config restored after cancellation"
    (expected "base") (read (config base)))

let () = Alcotest.run "microvm startup and endpoint shim readiness"
  ["actual fixture filesystem", [
    Alcotest.test_case "startup config once and conflicting payload" `Quick test_startup_config_is_written_once;
    Alcotest.test_case "each image has its own config" `Quick test_each_image_has_its_own_config;
    Alcotest.test_case "uninitialized endpoint never guesses Ready" `Quick test_verification_requires_actual_startup;
    Alcotest.test_case "startup failure recovers after install" `Quick test_startup_failure_recovers_after_install;
    Alcotest.test_case "actual config publication failure is retained" `Quick test_startup_write_failure_is_retained;
    Alcotest.test_case "uncertain startup publication is reconciled" `Quick test_uncertain_startup_publication_is_reconciled;
    Alcotest.test_case "recovery uses current runtime filesystem" `Quick test_recovery_uses_current_runtime_fs;
    Alcotest.test_case "recovery registry stays outside guest mount" `Quick test_recovery_registry_is_outside_guest_mount;
    Alcotest.test_case "recovery namespace refuses symlinks" `Quick test_recovery_refuses_namespace_symlink;
    Alcotest.test_case "corrupt recovery record blocks admission" `Quick test_corrupt_recovery_record_blocks_admission;
    Alcotest.test_case "each image recovers in its own lane" `Quick test_each_image_recovers_in_its_own_lane;
    Alcotest.test_case "unwritable microvm directory names the image" `Quick test_an_unwritable_microvm_directory_names_the_image;
    Alcotest.test_case "cached endpoint repairs missing config" `Quick test_missing_config_recovers_after_cached_verification;
    Alcotest.test_case "changed or writable config is preserved" `Quick test_existing_config_is_not_overwritten_by_recovery;
    Alcotest.test_case "symlink config is preserved" `Quick test_config_symlink_is_preserved;
    Alcotest.test_case "successful verification cache and actual forget" `Quick test_success_is_cached_until_guest_is_forgotten;
    Alcotest.test_case "failed sidecar check observes later repair" `Quick test_failed_verification_can_observe_repair;
    Alcotest.test_case "guest backend and base isolate cache authority" `Quick test_cache_key_includes_guest_backend_and_base;
    Alcotest.test_case "forget invalidates every matching base" `Quick test_forget_clears_matching_guest_across_bases;
    Alcotest.test_case "hand-built shim remains allowed" `Quick test_hand_built_unverified_policy_is_preserved;
    Alcotest.test_case "shim of another source refused until reinstalled" `Quick test_shim_of_another_source_is_refused_until_reinstalled;
    Alcotest.test_case "cached readiness preserves caller cancellation" `Quick test_cancelled_caller_cannot_reuse_cached_success;
    Alcotest.test_case "failed recovery preserves caller cancellation" `Quick test_cancellation_during_failed_recovery_propagates;
    Alcotest.test_case "exception in config_lock does not poison ensure_config" `Quick test_exception_in_config_lock_does_not_poison_ensure_config;
    Alcotest.test_case "cancellation in recover and ensure_config does not poison" `Quick test_cancellation_in_recover_and_ensure_config_does_not_poison]]
