(** Web_dashboard tests

    Which assets root a server without a manifest selects, which paths may be
    read, and what /health says about the Dashboard's source against the
    binary's.
*)

open Alcotest

module Web_dashboard = Masc.Web_dashboard
module Build_identity = Masc.Build_identity
module Installed_dashboard = Masc.Installed_dashboard

(* Under `dune test`, the working directory differs from the project root,
   so assets_root() can't find assets/dashboard/index.html.
   Resolve it from the executable path: _build/default/test/foo.exe → 3 dirs up. *)
let has_repo_root root =
  Sys.file_exists (Filename.concat root "dune-project")
  && Sys.file_exists (Filename.concat (Filename.concat root "dashboard") "package.json")
  && Sys.file_exists (Filename.concat (Filename.concat root "lib") "web_dashboard.ml")

let rec ascend_repo_root dir =
  if has_repo_root dir then Some dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then None else ascend_repo_root parent

let executable_repo_root () =
  let d = Filename.dirname Sys.executable_name in
  let d = Filename.dirname d in
  let d = Filename.dirname d in
  ascend_repo_root (Filename.dirname d)

let project_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when has_repo_root root -> root
  | _ ->
      (match ascend_repo_root (Sys.getcwd ()) with
       | Some root -> root
       | None ->
           (match executable_repo_root () with
            | Some root -> root
            | None -> Sys.getcwd ()))

let () =
  if Sys.getenv_opt "MASC_ASSETS_DIR" = None then
    let assets = Filename.concat (project_root ()) "assets" in
    if Sys.file_exists assets then Unix.putenv "MASC_ASSETS_DIR" assets

let restore_env name = function
  | Some value -> Unix.putenv name value
  | None -> Unix.putenv name ""

let with_env vars f =
  let original = List.map (fun (name, _) -> (name, Sys.getenv_opt name)) vars in
  List.iter (fun (name, value) -> Unix.putenv name value) vars;
  Fun.protect f ~finally:(fun () ->
    List.iter (fun (name, value) -> restore_env name value) original)

let write_file path contents =
  let oc = open_out_bin path in
  output_string oc contents;
  close_out oc

let read_file path = In_channel.with_open_bin path In_channel.input_all

let make_temp_dashboard_root label marker =
  let root = Filename.temp_file ("masc-dashboard-" ^ label) "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let assets = Filename.concat root "assets" in
  Unix.mkdir assets 0o755;
  let dashboard = Filename.concat assets "dashboard" in
  Unix.mkdir dashboard 0o755;
  write_file (Filename.concat dashboard "index.html")
    (Printf.sprintf "<!DOCTYPE html><html><body>%s</body></html>" marker);
  root

let cleanup_temp_dashboard_root root =
  let assets = Filename.concat root "assets" in
  let dashboard = Filename.concat assets "dashboard" in
  let index = Filename.concat dashboard "index.html" in
  if Sys.file_exists index then Sys.remove index;
  if Sys.file_exists dashboard then Unix.rmdir dashboard;
  if Sys.file_exists assets then Unix.rmdir assets;
  if Sys.file_exists root then Unix.rmdir root

let make_temp_dir label =
  let root = Filename.temp_file ("masc-dashboard-" ^ label) "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  root

(* ============================================================
   Asset root selection
   ============================================================ *)

(* A configured directory is the root even when it holds no Dashboard: the
   server reports the missing index instead of reading somewhere else. *)
let test_configured_directory_is_the_root_without_a_dashboard () =
  let empty_root = make_temp_dir "empty-assets" in
  Fun.protect
    (fun () ->
      with_env ["MASC_ASSETS_DIR", empty_root] (fun () ->
        check (option string) "configured directory is the assets root" (Some empty_root)
          (Web_dashboard.assets_root ());
        check bool "its missing index does not load" true
          (Result.is_error (Web_dashboard.load_dashboard_asset "index.html"))))
    ~finally:(fun () -> Unix.rmdir empty_root)

(* The runtime base path holds .masc. The installer that once put the
   Dashboard there is gone, and a bundle left in a workspace is not served. *)
let test_runtime_base_path_is_not_an_assets_root () =
  let base_root = make_temp_dashboard_root "base" "dashboard-from-base-path" in
  Fun.protect
    (fun () ->
      with_env [ ("MASC_ASSETS_DIR", "") ] (fun () ->
        Masc_test_deps.with_workspace base_root (fun () ->
          check bool "the base path is not searched" false
            (Option.equal String.equal (Web_dashboard.assets_root ())
               (Some (Filename.concat base_root "assets"))))))
    ~finally:(fun () -> cleanup_temp_dashboard_root base_root)
;;
let test_bound_worktree_assets_override_valid_common_assets () =
  let common_root = make_temp_dashboard_root "common-authority" "common-dashboard" in
  let worktree_root =
    make_temp_dashboard_root "worktree-authority" "worktree-dashboard"
  in
  Fun.protect
    ~finally:(fun () ->
      cleanup_temp_dashboard_root worktree_root;
      cleanup_temp_dashboard_root common_root)
    (fun () ->
      let selected =
        Web_dashboard.For_testing.select_assets_root
          ~launch_source_root_state:(Build_identity.Bound_valid worktree_root)
          ~configured_assets_dir:(Some (Filename.concat common_root "assets"))
          ~exe_dir:(Filename.concat common_root "_build/default/bin")
          ~is_dir:Sys.is_directory
      in
      check (option string) "bound worktree asset root wins"
        (Some (Filename.concat worktree_root "assets")) selected;
      let selected = Option.get selected in
      check string "selected index is the worktree build"
        "<!DOCTYPE html><html><body>worktree-dashboard</body></html>"
        (read_file (Filename.concat selected "dashboard/index.html")))

let test_invalid_binding_never_falls_back_but_unbound_launch_can () =
  let configured = "/configured/assets" in
  let select state =
    Web_dashboard.For_testing.select_assets_root
      ~launch_source_root_state:state
      ~configured_assets_dir:(Some configured)
      ~exe_dir:"/repo/_build/default/bin"
      ~is_dir:(fun path -> String.equal path configured)
  in
  check (option string) "unbound uses configured root" (Some configured)
    (select Build_identity.Unbound);
  check (option string) "invalid bound identity fails closed" None
    (select (Build_identity.Bound_invalid Build_identity.Source_root_inode_differs))
;;

(* An installed binary in ~/.local/bin started from $HOME with no
   MASC_ASSETS_DIR has no candidate on disk. The selection is no root, not the
   first candidate: that one (/Users/assets) made every request read a
   directory that does not exist (#55405). *)
let test_unbound_launch_with_no_candidate_on_disk_has_no_root () =
  let selected =
    Web_dashboard.For_testing.select_assets_root
      ~launch_source_root_state:Build_identity.Unbound
      ~configured_assets_dir:None
      ~exe_dir:"/Users/someone/.local/bin"
      ~is_dir:(fun _ -> false)
  in
  check (option string) "no candidate on disk is no root" None selected;
  let configured_missing =
    Web_dashboard.For_testing.select_assets_root
      ~launch_source_root_state:Build_identity.Unbound
      ~configured_assets_dir:(Some "/configured/missing")
      ~exe_dir:"/Users/someone/.local/bin"
      ~is_dir:(fun _ -> false)
  in
  check (option string) "a configured directory that is not there is no root" None
    configured_missing
;;

let test_verified_blob_returns_manifest_bytes_and_rejects_replacement () =
  let snapshot_root = make_temp_dir "verified-blob" |> Unix.realpath in
  Unix.chmod snapshot_root 0o700;
  let path = Filename.concat snapshot_root (String.make 64 'a') in
  let original = "verified dashboard chunk" in
  write_file path original;
  Unix.chmod path 0o600;
  let snapshot_stat = Unix.stat snapshot_root in
  let expected_sha256 = Agent_core_sha256.(digest_string original |> to_hex) in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists path then Sys.remove path;
      if Sys.file_exists snapshot_root then Unix.rmdir snapshot_root)
    (fun () ->
      (match
         Web_dashboard.For_testing.load_and_verify_dashboard_blob
           ~snapshot_root
           ~expected_snapshot_device:snapshot_stat.st_dev
           ~expected_snapshot_inode:snapshot_stat.st_ino
           ~launch_source_root:snapshot_root
           ~expected_source_device:snapshot_stat.st_dev
           ~expected_source_inode:snapshot_stat.st_ino
           path
           ~expected_size:(String.length original)
           ~expected_sha256
       with
       | Ok body -> Alcotest.(check string) "exact manifest bytes" original body
       | Error _ -> Alcotest.fail "verified manifest bytes were rejected");
      write_file path (String.make (String.length original) 'x');
      Unix.chmod path 0o600;
      Alcotest.(check bool)
        "same-size replacement rejected"
        true
        (Result.is_error
           (Web_dashboard.For_testing.load_and_verify_dashboard_blob
              ~snapshot_root
              ~expected_snapshot_device:snapshot_stat.st_dev
              ~expected_snapshot_inode:snapshot_stat.st_ino
              ~launch_source_root:snapshot_root
              ~expected_source_device:snapshot_stat.st_dev
              ~expected_source_inode:snapshot_stat.st_ino
              path
              ~expected_size:(String.length original)
              ~expected_sha256));
      Sys.remove path;
      (match
         Web_dashboard.For_testing.load_and_verify_dashboard_blob
           ~snapshot_root
           ~expected_snapshot_device:snapshot_stat.st_dev
           ~expected_snapshot_inode:snapshot_stat.st_ino
           ~launch_source_root:snapshot_root
           ~expected_source_device:snapshot_stat.st_dev
           ~expected_source_inode:snapshot_stat.st_ino
           path
           ~expected_size:(String.length original)
           ~expected_sha256
       with
       | Error error ->
         Alcotest.(check string)
           "missing manifested blob is 503"
           "503"
           (match Web_dashboard.asset_error_http_status error with
            | `Service_unavailable -> "503"
            | `Not_found -> "404")
       | Ok _ -> Alcotest.fail "missing manifested blob was served"))
;;

let test_verified_blob_rejects_same_path_root_replacement () =
  let snapshot_root = make_temp_dir "replaced-blob-root" in
  Unix.chmod snapshot_root 0o700;
  let displaced_root = snapshot_root ^ ".displaced" in
  let blob_name = String.make 64 'b' in
  let original = "same bytes" in
  let write_blob root =
    let path = Filename.concat root blob_name in
    write_file path original;
    Unix.chmod path 0o600;
    path
  in
  let original_path = write_blob snapshot_root in
  let snapshot_stat = Unix.stat snapshot_root in
  let expected_sha256 = Agent_core_sha256.(digest_string original |> to_hex) in
  Fun.protect
    ~finally:(fun () ->
      let remove_root root =
        let path = Filename.concat root blob_name in
        if Sys.file_exists path then Sys.remove path;
        if Sys.file_exists root then Unix.rmdir root
      in
      remove_root snapshot_root;
      remove_root displaced_root)
    (fun () ->
      Unix.rename snapshot_root displaced_root;
      Unix.mkdir snapshot_root 0o700;
      ignore (write_blob snapshot_root);
      Alcotest.(check bool)
        "same-path replacement root rejected"
        true
        (Result.is_error
           (Web_dashboard.For_testing.load_and_verify_dashboard_blob
              ~snapshot_root:(Unix.realpath snapshot_root)
              ~expected_snapshot_device:snapshot_stat.st_dev
              ~expected_snapshot_inode:snapshot_stat.st_ino
              ~launch_source_root:(Unix.realpath snapshot_root)
              ~expected_source_device:snapshot_stat.st_dev
              ~expected_source_inode:snapshot_stat.st_ino
              (Filename.concat (Unix.realpath snapshot_root) blob_name)
              ~expected_size:(String.length original)
              ~expected_sha256));
      ignore original_path)
;;

let test_verified_blob_rejects_launch_source_replacement () =
  let source_root = make_temp_dir "replaced-source" |> Unix.realpath in
  let displaced_source = source_root ^ ".displaced" in
  let snapshot_root = make_temp_dir "stable-blob-root" |> Unix.realpath in
  Unix.chmod snapshot_root 0o700;
  let source_stat = Unix.stat source_root in
  let snapshot_stat = Unix.stat snapshot_root in
  let body = "stable bytes" in
  let path = Filename.concat snapshot_root (String.make 64 'c') in
  write_file path body;
  Unix.chmod path 0o600;
  let digest = Agent_core_sha256.(digest_string body |> to_hex) in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists path then Sys.remove path;
      if Sys.file_exists snapshot_root then Unix.rmdir snapshot_root;
      if Sys.file_exists source_root then Unix.rmdir source_root;
      if Sys.file_exists displaced_source then Unix.rmdir displaced_source)
    (fun () ->
      Alcotest.(check bool)
        "launch source replacement after exact read rejected"
        true
        (Result.is_error
           (Web_dashboard.For_testing.load_and_verify_dashboard_blob
              ~after_exact_read:(fun () ->
                Unix.rename source_root displaced_source;
                Unix.mkdir source_root 0o755)
              ~snapshot_root
              ~expected_snapshot_device:snapshot_stat.st_dev
              ~expected_snapshot_inode:snapshot_stat.st_ino
              ~launch_source_root:source_root
              ~expected_source_device:source_stat.st_dev
              ~expected_source_inode:source_stat.st_ino
              path
              ~expected_size:(String.length body)
              ~expected_sha256:digest)))
;;

let test_asset_error_http_status_preserves_identity_failures () =
  let status_name = function
    | `Not_found -> "404"
    | `Service_unavailable -> "503"
  in
  let check_status label expected error =
    Alcotest.(check string)
      label
      (status_name expected)
      (status_name (Web_dashboard.asset_error_http_status error))
  in
  check_status "unmanifested is 404" `Not_found Web_dashboard.Asset_not_manifested;
  check_status
    "missing receipt is 503"
    `Service_unavailable
    Web_dashboard.Asset_build_unavailable;
  check_status
    "digest failure is 503"
    `Service_unavailable
    (Web_dashboard.Asset_exact_read_failed "digest")
;;

(* ============================================================
   Asset path safety
   ============================================================ *)

let test_safe_asset_relative_path_accepts_normal () =
  check bool "normal asset path allowed" true
    (Web_dashboard.is_safe_asset_relative_path "index-Dt8oKM_U.js")

let test_safe_asset_relative_path_rejects_parent_traversal () =
  check bool "parent traversal rejected" false
    (Web_dashboard.is_safe_asset_relative_path "../secrets.txt")

let test_safe_asset_relative_path_rejects_nested_parent_traversal () =
  check bool "nested parent traversal rejected" false
    (Web_dashboard.is_safe_asset_relative_path "js/../../etc/passwd")

let test_safe_asset_relative_path_rejects_empty_segment () =
  check bool "double slash rejected" false
    (Web_dashboard.is_safe_asset_relative_path "js//bundle.js")

let test_safe_asset_relative_path_rejects_absolute () =
  check bool "absolute path rejected" false
    (Web_dashboard.is_safe_asset_relative_path "/etc/passwd")

(* The health projection reads actual served identity bytes. Deliberately
   unrelated stamp times must not alter source equality. *)
let source_commit = String.make 40 'a'
let other_commit = String.make 40 'b'

let with_temp_dashboard_root ?identity ?stamp_mtime f =
  let root = make_temp_dashboard_root "provenance" "provenance-marker" in
  let dashboard = Filename.concat root "assets/dashboard" in
  let identity_path = Filename.concat dashboard ".build-identity.json" in
  let stamp = Filename.concat dashboard ".build-stamp" in
  Fun.protect
    (fun () ->
      Option.iter (write_file identity_path) identity;
      Option.iter (fun mtime -> write_file stamp ""; Unix.utimes stamp mtime mtime) stamp_mtime;
      Adopted_workspace.with_adopted None (fun () ->
        with_env ["MASC_ASSETS_DIR", Filename.concat root "assets"] f))
    ~finally:(fun () ->
      List.iter (fun path -> if Sys.file_exists path then Sys.remove path) [identity_path; stamp];
      cleanup_temp_dashboard_root root)

let identity commit = Yojson.Safe.to_string
  (`Assoc ["schema", `String "masc.dashboard-build.v1"; "source_commit", `String commit])

let assoc_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
let status_of json = match assoc_field "status" json with
  | Some (`String status) -> status | _ -> fail "status missing"
let recovery_field name json = Option.bind (assoc_field "recovery" json) (assoc_field name)
let recovery_kind_of json = match recovery_field "kind" json with
  | Some (`String kind) -> kind | _ -> fail "recovery kind missing"
let recovery_reason_of json = match recovery_field "reason" json with
  | Some (`String reason) -> reason | _ -> fail "recovery reason missing"
let restart_required_of json = match recovery_field "restart_required" json with
  | Some (`Bool required) -> required | _ -> fail "restart flag missing"
let health ?(binary_source = Some (source_commit ^ "/clean")) () =
  Web_dashboard.For_testing.surface_status_json ~binary_source Installed_dashboard.Not_installed

let test_surface_source_matches_across_build_times () =
  List.iter (fun stamp_mtime ->
    with_temp_dashboard_root ~identity:(identity source_commit) ~stamp_mtime (fun () ->
      let json = health () in
      check string "same source, independent build time" "ok" (status_of json);
      check string "no repair" "none" (recovery_kind_of json);
      check bool "served index present" true (assoc_field "index_present" json = Some (`Bool true));
      check bool "index digest retained" true
        (match assoc_field "index_sha256" json with Some (`String digest) -> String.length digest = 64 | _ -> false);
      List.iter (fun field -> check bool (field ^ " is projected") true (assoc_field field json <> None))
        ["asset_tree_sha256"; "asset_file_count"; "dashboard_manifest_root";
         "build_input_sha256"; "build_head_tree"; "build_index_tree";
         "build_environment_path_identity_sha256"; "build_environment_path_executable_sha256";
         "build_environment_path_executable_count"; "build_environment_profile_sha256"; "build_runtime"];
      check bool "matching declaration is not verified installation" true
        (assoc_field "installed_release" json = Some `Null);
      check bool "declaration scope is explicit" true
        (assoc_field "source_provenance" json = Some (`String "declared_build_source"));
      check bool "a matching pair names both sources" true
        (assoc_field "dashboard_source_identity" json
         = Some (`String (source_commit ^ "/clean"))
         && assoc_field "binary_source_identity" json
         = Some (`String (source_commit ^ "/clean")))))
    [1.; Unix.gettimeofday () +. 86400.]

let test_surface_source_mismatch () =
  with_temp_dashboard_root ~identity:(identity other_commit) (fun () ->
    let json = health () in
    check string "different sources" "mismatched" (status_of json);
    check bool "actual dashboard source" true
      (assoc_field "dashboard_source_identity" json = Some (`String (other_commit ^ "/clean")));
    check bool "embedded server source" true
      (assoc_field "binary_source_identity" json = Some (`String (source_commit ^ "/clean")));
    check string "CI artifact action" "install_matching_ci_artifacts" (recovery_kind_of json))

let clean_identity commit =
  Yojson.Safe.to_string
    (`Assoc
       [ "schema", `String "masc.dashboard-build.v1"
       ; "source_commit", `String commit
       ; "source_identity", `String (commit ^ "/clean")
       ])

let modified_identity commit digest =
  Yojson.Safe.to_string
    (`Assoc
       [ "schema", `String "masc.dashboard-build.v1"
       ; "source_commit", `Null
       ; "source_identity", `String (commit ^ "/modified:" ^ digest)
       ])

let test_surface_modified_source_identity () =
  let digest_a = String.make 40 'c' in
  let digest_b = String.make 40 'd' in
  let modified_a = source_commit ^ "/modified:" ^ digest_a in
  let modified_b = source_commit ^ "/modified:" ^ digest_b in
  let health_source binary_source =
    Web_dashboard.For_testing.surface_status_json
      ~binary_source:(Some binary_source)
      Installed_dashboard.Not_installed
  in
  with_temp_dashboard_root ~identity:(clean_identity source_commit) (fun () ->
    let matched = health () in
    check string "matching clean source_identity is ok" "ok" (status_of matched);
    check string "matching clean source_identity needs no recovery" "none"
      (recovery_kind_of matched);
    let diff_commit = health ~binary_source:(Some (other_commit ^ "/clean")) () in
    check string "different clean source_identity mismatches" "mismatched"
      (status_of diff_commit);
    check bool "clean source_identity projected on mismatch" true
      (assoc_field "dashboard_source_identity" diff_commit
       = Some (`String (source_commit ^ "/clean"))));
  with_temp_dashboard_root ~identity:(modified_identity source_commit digest_a) (fun () ->
    let matched = health_source modified_a in
    check string "matching modified source identity is ok" "ok" (status_of matched);
    check string "matching modified needs no recovery" "none" (recovery_kind_of matched);
    let diff_edit = health_source modified_b in
    check string "different modified digests mismatch" "mismatched" (status_of diff_edit);
    check bool "dashboard modified identity projected" true
      (assoc_field "dashboard_source_identity" diff_edit = Some (`String modified_a));
    check bool "binary modified identity projected" true
      (assoc_field "binary_source_identity" diff_edit = Some (`String modified_b));
    let clean_server = health () in
    check string "modified dashboard vs clean server at same commit mismatches" "mismatched"
      (status_of clean_server);
    check bool "clean server identity projected" true
      (assoc_field "binary_source_identity" clean_server = Some (`String (source_commit ^ "/clean"))));
  with_temp_dashboard_root ~identity:(identity source_commit) (fun () ->
    let dirty_server = health_source modified_a in
    check string "clean dashboard vs modified server at same commit mismatches" "mismatched"
      (status_of dirty_server))

let test_surface_unknown_identity () =
  List.iter (fun identity ->
    with_temp_dashboard_root ?identity ~stamp_mtime:1. (fun () ->
      let json = health () in
      check string "missing or invalid identity is unknown" "unknown" (status_of json);
      check string "unknown source cause" "unbound_identity_unavailable" (recovery_reason_of json);
      check bool "a bundle without an identity names none" true
        (assoc_field "dashboard_source_identity" json = Some `Null)))
    [None; Some "{"; Some "{}"; Some (identity "");
     Some {|{"schema":"masc.dashboard-build.v1","source_commit":null}|};
     Some {|{"schema":"masc.dashboard-build.v1","source_commit":null,"source_identity":null}|};
     Some (Printf.sprintf {|{"schema":"masc.dashboard-build.v1","source_commit":"%s","source_identity":"%s/modified:%s"}|}
             source_commit source_commit other_commit);
     Some (Printf.sprintf {|{"schema":"masc.dashboard-build.v1","source_commit":"%s","source_identity":"%s/clean"}|}
             source_commit other_commit);
     Some (Printf.sprintf {|{"schema":"masc.dashboard-build.v1","source_commit":null,"source_identity":"%s/clean"}|}
             source_commit);
     Some (Printf.sprintf {|{"schema":"masc.dashboard-build.v1","source_commit":"%s","source_identity":null}|}
             source_commit);
     Some (Printf.sprintf {|{"schema":"masc.dashboard-build.v1","source_commit":"%s","source_commit":"%s"}|}
             source_commit source_commit)];
  with_temp_dashboard_root ~identity:(identity source_commit) (fun () ->
    let json = health ~binary_source:None () in
    check string "missing embedded server identity is unknown" "unknown" (status_of json);
    check bool "a binary without an identity names none" true
      (assoc_field "binary_source_identity" json = Some `Null))

let test_surface_missing_index () =
  with_temp_dashboard_root ~identity:(identity source_commit) (fun () ->
    Sys.remove (Filename.concat (Option.get (Web_dashboard.assets_root ())) "dashboard/index.html");
    check string "missing served index is independent" "missing" (status_of (health ())))

let check_recovery_json ~kind ~reason ~restart_required recovery =
  let json =
    `Assoc
      [ "recovery", Web_dashboard.For_testing.surface_recovery_json recovery ]
  in
  check string "recovery kind" kind (recovery_kind_of json);
  check string "recovery reason" reason (recovery_reason_of json);
  check bool "restart required" restart_required (restart_required_of json)

let test_surface_recovery_exact_states () =
  let unavailable =
    Web_dashboard.For_testing.surface_recovery
      ~asset_resolution:Build_identity.Dashboard_assets_unavailable
      ~loaded_index:(Error Web_dashboard.Asset_build_unavailable)
      ~freshness:Web_dashboard.Unknown_identity
  in
  check_recovery_json
    ~kind:"restart_with_exact_build"
    ~reason:"build_receipt_unavailable"
    ~restart_required:true
    unavailable;
  let invalid =
    Web_dashboard.For_testing.surface_recovery
      ~asset_resolution:
        (Build_identity.Dashboard_assets_invalid
           (Build_identity.Dashboard_source_root_invalid
              Build_identity.Source_root_inode_differs))
      ~loaded_index:
        (Error
           (Web_dashboard.Asset_binding_invalid
              (Build_identity.Dashboard_source_root_invalid
                 Build_identity.Source_root_inode_differs)))
      ~freshness:Web_dashboard.Unknown_identity
  in
  check_recovery_json
    ~kind:"repair_exact_artifacts_and_restart"
    ~reason:"binding_invalid"
    ~restart_required:true
    invalid;
  check_recovery_json
    ~kind:"repair_exact_artifacts_and_restart"
    ~reason:"exact_read_failed"
    ~restart_required:true
    (Web_dashboard.Repair_exact_artifacts_and_restart Web_dashboard.Exact_read_failed)

(* ============================================================
   Test Runners
   ============================================================ *)

let () =
  run "Web_dashboard Coverage" [
    "asset_root", [
      test_case "configured directory is the root without a Dashboard" `Quick
        test_configured_directory_is_the_root_without_a_dashboard;
      test_case "base path is not an assets root" `Quick
        test_runtime_base_path_is_not_an_assets_root;
      test_case "bound worktree assets override common assets" `Quick
        test_bound_worktree_assets_override_valid_common_assets;
      test_case "invalid binding does not fall back" `Quick
        test_invalid_binding_never_falls_back_but_unbound_launch_can;
      test_case "no candidate on disk is no root" `Quick
        test_unbound_launch_with_no_candidate_on_disk_has_no_root;
    ];
    "asset_path_safety", [
      test_case "accept normal" `Quick test_safe_asset_relative_path_accepts_normal;
      test_case "reject parent traversal" `Quick test_safe_asset_relative_path_rejects_parent_traversal;
      test_case "reject nested traversal" `Quick test_safe_asset_relative_path_rejects_nested_parent_traversal;
      test_case "reject empty segment" `Quick test_safe_asset_relative_path_rejects_empty_segment;
      test_case "reject absolute path" `Quick test_safe_asset_relative_path_rejects_absolute;
    ];
    "verified_blob", [
      test_case "verified blob rejects replacement" `Quick
        test_verified_blob_returns_manifest_bytes_and_rejects_replacement;
      test_case "verified blob rejects root replacement" `Quick
        test_verified_blob_rejects_same_path_root_replacement;
      test_case "verified blob rejects launch source replacement" `Quick
        test_verified_blob_rejects_launch_source_replacement;
      test_case "asset error status preserves failures" `Quick
        test_asset_error_http_status_preserves_identity_failures;
    ];
    "source_provenance", [
      test_case "same source at different build times" `Quick test_surface_source_matches_across_build_times;
      test_case "different source commits" `Quick test_surface_source_mismatch;
      test_case "modified source identity parity" `Quick test_surface_modified_source_identity;
      test_case "missing and malformed identity" `Quick test_surface_unknown_identity;
      test_case "missing served index" `Quick test_surface_missing_index;
      test_case "exact recovery actions require restart" `Quick test_surface_recovery_exact_states;
    ];
  ]
