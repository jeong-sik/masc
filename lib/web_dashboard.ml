(** MASC Web Dashboard — SPA (React + HTM)

    The dashboard is now a TypeScript SPA built with Vite.
    Source: dashboard/src/
    Build output: assets/dashboard/

    This module selects the assets root, compares the bundle with the
    running binary and loads the asset files.
    The route handlers that serve them are in lib/server/
    (serve_dashboard_index in server_routes_http_pages.ml).
*)

(* Two places hold the assets of a binary: its checkout, for a binary that
   runs from <checkout>/_build/default/bin, and the directory it is installed
   in. The workspace is the runtime data root for .masc, not a dashboard asset
   root, and the working directory is not searched either: the server is
   started from the workspace, where the installer before #55524 left its
   bundles. *)
let select_assets_root
      ~launch_source_root_state
      ~configured_assets_dir
      ~exe_dir
      ~is_dir
  =
  let inferred_repo_assets =
    let root = Filename.dirname (Filename.dirname (Filename.dirname exe_dir)) in
    Filename.concat root "assets"
  in
  let candidates =
    [ inferred_repo_assets
    ; Filename.concat exe_dir "assets"
    ]
  in
  match launch_source_root_state with
  | Build_identity.Bound_valid source_root -> Some (Filename.concat source_root "assets")
  | Build_identity.Bound_invalid _ -> None
  | Build_identity.Unbound ->
    (* No candidate on disk is no asset root. Naming the first candidate
       anyway made every dashboard request read a directory that is not there
       (an installed binary in ~/.local/bin started from $HOME read
       /Users/assets), and the surface reported a read failure where it should
       report missing assets. *)
    (match configured_assets_dir with
     | Some d when is_dir d -> Some d
     | Some _ | None -> List.find_opt is_dir candidates)
;;

let select_installed_authority ~launch_source_root_state ~installed =
  match launch_source_root_state with
  | Build_identity.Unbound -> installed
  | Build_identity.Bound_valid _ | Build_identity.Bound_invalid _ ->
    Installed_dashboard.Not_installed
;;

let installed_selection () =
  select_installed_authority
    ~launch_source_root_state:(Build_identity.launch_source_root_state ())
    ~installed:(Installed_dashboard.current ())
;;

let assets_root () =
  match installed_selection () with
  | Installed_dashboard.Bound binding -> Some (Installed_dashboard.assets_root binding)
  | Installed_dashboard.Unavailable _ -> None
  | Installed_dashboard.Not_installed ->
  let is_dir path =
    try (Unix.stat path).Unix.st_kind = Unix.S_DIR with
    | Unix.Unix_error _ -> false
  in
  select_assets_root
    ~launch_source_root_state:(Build_identity.launch_source_root_state ())
    ~configured_assets_dir:(Host_config.from_env ()).assets_dir
    ~exe_dir:(Filename.dirname Sys.executable_name)
    ~is_dir
;;

let build_stamp_path () =
  match Build_identity.resolve_dashboard_asset ".build-stamp" with
  | Build_identity.Dashboard_asset_bound { path; _ } -> Some path
  | Build_identity.Dashboard_assets_unbound ->
    Option.map
      (fun root -> Filename.concat (Filename.concat root "dashboard") ".build-stamp")
      (assets_root ())
  | Build_identity.Dashboard_assets_invalid _
  | Build_identity.Dashboard_assets_unavailable
  | Build_identity.Dashboard_asset_not_manifested -> None

let mtime_of path =
  try Some (Unix.stat path).Unix.st_mtime with
  | Unix.Unix_error _ -> None

type asset_load_error =
  | Asset_binding_invalid of Build_identity.dashboard_asset_invalid_reason
  | Asset_installed_invalid of Installed_dashboard.error
  | Asset_build_unavailable
  | Asset_not_manifested
  | Asset_exact_read_failed of string

type asset_version =
  | Manifest_sha256 of string
  | File_snapshot of Fs_compat.owned_regular_file_snapshot

let equal_asset_version left right =
  match left, right with
  | Manifest_sha256 left, Manifest_sha256 right -> String.equal left right
  | File_snapshot left, File_snapshot right ->
    Fs_compat.equal_owned_regular_file_snapshot left right
  | Manifest_sha256 _, File_snapshot _ | File_snapshot _, Manifest_sha256 _ -> false
;;

type loaded_asset =
  { body : string
  ; version : asset_version
  }

type reloaded_asset =
  | Unchanged
  | Reloaded of loaded_asset

let asset_error_http_status = function
  | Asset_not_manifested -> `Not_found
  | Asset_binding_invalid _
  | Asset_installed_invalid _
  | Asset_build_unavailable
  | Asset_exact_read_failed _ -> `Service_unavailable
;;

let snapshot_root_matches ~snapshot_root ~expected_device ~expected_inode =
  try
    let canonical = Unix.realpath snapshot_root in
    let info = Unix.stat canonical in
    String.equal canonical snapshot_root
    && info.st_kind = Unix.S_DIR
    && info.st_uid = Unix.geteuid ()
    && info.st_perm = 0o700
    && info.st_dev = expected_device
    && info.st_ino = expected_inode
  with
  | Sys_error _ | Unix.Unix_error _ -> false
;;

let source_root_matches ~source_root ~expected_device ~expected_inode =
  try
    let canonical = Unix.realpath source_root in
    let info = Unix.stat canonical in
    String.equal canonical source_root
    && info.st_kind = Unix.S_DIR
    && info.st_uid = Unix.geteuid ()
    && info.st_dev = expected_device
    && info.st_ino = expected_inode
  with
  | Sys_error _ | Unix.Unix_error _ -> false
;;

let load_and_verify_dashboard_blob
      ?(after_exact_read = fun () -> ())
      ~snapshot_root
      ~expected_snapshot_device
      ~expected_snapshot_inode
      ~launch_source_root
      ~expected_source_device
      ~expected_source_inode
      path
      ~expected_size
      ~expected_sha256
  =
  let root_matches () =
    snapshot_root_matches
      ~snapshot_root
      ~expected_device:expected_snapshot_device
      ~expected_inode:expected_snapshot_inode
  in
  let source_matches () =
    source_root_matches
      ~source_root:launch_source_root
      ~expected_device:expected_source_device
      ~expected_inode:expected_source_inode
  in
  if not (source_matches ())
  then Error (Asset_exact_read_failed "dashboard launch source root identity differs")
  else if not (root_matches ())
  then Error (Asset_exact_read_failed "dashboard snapshot root identity differs")
  else
  match Fs_compat.load_owned_regular_file_with_snapshot ~ownership_root:snapshot_root path with
  | Error _ -> Error (Asset_exact_read_failed "dashboard snapshot exact read failed")
  | Ok None -> Error (Asset_exact_read_failed "manifested dashboard blob is missing")
  | Ok (Some contents) ->
    after_exact_read ();
    let body = contents.content in
    let actual_sha256 = Agent_core_sha256.hex body in
    if not (source_matches ())
    then Error (Asset_exact_read_failed "dashboard launch source root identity changed")
    else if not (root_matches ())
    then Error (Asset_exact_read_failed "dashboard snapshot root identity changed")
    else if String.length body <> expected_size
    then Error (Asset_exact_read_failed "dashboard asset size differs from launch manifest")
    else if not (String.equal actual_sha256 expected_sha256)
    then Error (Asset_exact_read_failed "dashboard asset digest differs from launch manifest")
    else Ok body
;;

let published_artifacts_component = "published-artifacts"

(* One file of an unbound source tree, taken by [read] after the path is
   found to name an asset. *)
let unbound_dashboard_asset relative_path ~read =
  match assets_root () with
  | None -> Error (Asset_exact_read_failed "dashboard asset root unavailable")
  | Some root ->
    if String.contains relative_path '\\' || String.contains relative_path '\000'
    then Error Asset_not_manifested
    else match Fs_compat.owned_relative_path (String.split_on_char '/' relative_path),
               Fs_compat.owned_relative_path ["assets"; published_artifacts_component] with
    | Error _, (Ok _ | Error _) | Ok _, Error _ -> Error Asset_not_manifested
    | Ok relative, Ok excluded_directory ->
      (match read ~root:(Filename.concat root "dashboard") ~excluded_directory relative with
       | Ok (Some found) -> Ok found
       | Ok None -> Error Asset_not_manifested
       | Error error ->
         Error (Asset_exact_read_failed (Fs_compat.owned_regular_file_read_error_to_string error)))
;;

let loaded_unbound_asset (contents : Fs_compat.owned_regular_file_contents) =
  { body = contents.content; version = File_snapshot contents.snapshot }
;;

let load_unbound_dashboard_asset relative_path =
  unbound_dashboard_asset relative_path ~read:(fun ~root ~excluded_directory relative ->
    Result.map
      (Option.map loaded_unbound_asset)
      (Fs_compat.load_single_link_regular_file_beneath ~root ~excluded_directory relative))
;;

let reload_unbound_dashboard_asset ~held relative_path =
  unbound_dashboard_asset relative_path ~read:(fun ~root ~excluded_directory relative ->
    Result.map
      (Option.map (function
         | Fs_compat.Same_file -> Unchanged
         | Fs_compat.Read contents -> Reloaded (loaded_unbound_asset contents)))
      (Fs_compat.reload_single_link_regular_file_beneath ~root ~excluded_directory ~held relative))
;;

(* [of_loaded] and [unbound] give the two entry points their results: a load
   returns the bytes, a reload may answer that the held ones still stand.
   A bound launch and an installed release read and verify on every call. *)
let dashboard_asset_for_selection ~of_loaded ~unbound installed relative_path =
  match installed with
  | Installed_dashboard.Unavailable e -> Error (Asset_installed_invalid e)
  | Installed_dashboard.Bound binding ->
    Result.map_error (function
      | Installed_dashboard.Not_manifested -> Asset_not_manifested
      | (Installed_dashboard.Invalid_receipt | Installed_dashboard.Receipt_identity_mismatch | Installed_dashboard.Binary_commit_unavailable | Installed_dashboard.Root_identity_changed | Installed_dashboard.Binary_commit_mismatch _ | Installed_dashboard.Digest_mismatch _ | Installed_dashboard.Size_mismatch _ | Installed_dashboard.Exact_read_failed _) as e -> Asset_installed_invalid e)
      (Result.map
         (fun (loaded : Installed_dashboard.loaded) ->
            of_loaded
              { body = loaded.Installed_dashboard.body
              ; version = Manifest_sha256 loaded.Installed_dashboard.body_sha256
              })
         (Installed_dashboard.load binding relative_path))
  | Installed_dashboard.Not_installed ->
  match Build_identity.resolve_dashboard_asset relative_path with
  | Build_identity.Dashboard_asset_bound
      { path
      ; launch_source_root
      ; launch_source_device
      ; launch_source_inode
      ; expected_size
      ; expected_sha256
      ; snapshot_root
      ; snapshot_device
      ; snapshot_inode
      ; _
      } ->
    Result.map
      (fun body -> of_loaded { body; version = Manifest_sha256 expected_sha256 })
      (load_and_verify_dashboard_blob
         ~snapshot_root
         ~expected_snapshot_device:snapshot_device
         ~expected_snapshot_inode:snapshot_inode
         ~launch_source_root
         ~expected_source_device:launch_source_device
         ~expected_source_inode:launch_source_inode
         path
         ~expected_size
         ~expected_sha256)
  | Build_identity.Dashboard_assets_unbound -> unbound relative_path
  | Build_identity.Dashboard_assets_invalid reason ->
    Error (Asset_binding_invalid reason)
  | Build_identity.Dashboard_assets_unavailable ->
    Error Asset_build_unavailable
  | Build_identity.Dashboard_asset_not_manifested ->
    Error Asset_not_manifested
;;

let load_dashboard_asset_for_selection installed relative_path =
  dashboard_asset_for_selection
    ~of_loaded:Fun.id
    ~unbound:load_unbound_dashboard_asset
    installed
    relative_path
;;

(* Before a file is read, the folder it is in is looked for on disk or its
   identity is checked, and a bound file's bytes are hashed after. The two
   entry points do all of it in one job: a page asks for many files, and every
   GraphQL request that names a document asks for one. *)
let in_one_job work = Systhread_host.run ~label:"dashboard-asset" work

let load_dashboard_asset relative_path =
  in_one_job
  @@ fun () -> load_dashboard_asset_for_selection (installed_selection ()) relative_path

let reload_dashboard_asset ~held relative_path =
  in_one_job
  @@ fun () ->
  let reloaded loaded = Reloaded loaded in
  dashboard_asset_for_selection
    ~of_loaded:reloaded
    ~unbound:(match held with
      | File_snapshot held -> reload_unbound_dashboard_asset ~held
      | Manifest_sha256 _ ->
        fun relative_path -> Result.map reloaded (load_unbound_dashboard_asset relative_path))
    (installed_selection ())
    relative_path
;;

let dashboard_asset_root () =
  match Build_identity.resolve_dashboard_asset "index.html" with
  | Build_identity.Dashboard_asset_bound { snapshot_root; _ } -> Some snapshot_root
  | Build_identity.Dashboard_assets_unbound ->
    Option.map (fun root -> Filename.concat root "dashboard") (assets_root ())
  | Build_identity.Dashboard_assets_invalid _
  | Build_identity.Dashboard_assets_unavailable
  | Build_identity.Dashboard_asset_not_manifested -> None
;;

type bundle_freshness =
  | Fresh
  | Mismatched of
      { dashboard_source_identity : string; binary_source_identity : string }
  | Unknown_identity

(* The identity an unbound bundle declares, with the verdict on it. A source
   manifest, an installed release and a bundle without a valid declaration
   declare nothing here. *)
type source_verdict =
  { freshness : bundle_freshness; dashboard_source : Source_identity.t option }

let declares_nothing = { freshness = Unknown_identity; dashboard_source = None }

(* Jsonm validates quoted names, escapes and UTF-8 before Yojson projects
   the fields. Check names as decoded, including inside extension objects. *)
let valid_marker_json body =
  let module Names = Set.Make (String) in
  let decoder = Jsonm.decoder ~encoding:`UTF_8 (`String body) in
  let rec read scopes =
    match Jsonm.decode decoder with
    | `Lexeme `Os -> read (Names.empty :: scopes)
    | `Lexeme `Oe ->
        (match scopes with [] -> false | _ :: rest -> read rest)
    | `Lexeme (`Name name) ->
        (match scopes with
         | [] -> false
         | scope :: rest ->
             not (Names.mem name scope) && read (Names.add name scope :: rest))
    | `Lexeme (`As | `Ae | `Bool _ | `Null | `Float _ | `String _) -> read scopes
    | `End -> scopes = []
    | `Await | `Error _ -> false
  in
  read []
;;

let parse_dashboard_source_identity body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields when valid_marker_json body ->
      (match List.assoc_opt "schema" fields with
       | Some (`String "masc.dashboard-build.v1") ->
         let source_commit = List.assoc_opt "source_commit" fields in
         let source_identity = List.assoc_opt "source_identity" fields in
         (match source_identity with
          | Some (`String raw) ->
            (match Source_identity.of_string raw with
             | Some ({ Source_identity.commit; state = Clean } as id) ->
               (match source_commit with
                | Some (`String c) when String.equal c commit -> Some id
                | _ -> None)
             | Some ({ Source_identity.state = Modified _; _ } as id) ->
               (match source_commit with
                | None | Some `Null -> Some id
                | Some _ -> None)
             | None -> None)
          | Some _ -> None
          | None ->
            (match source_commit with
             | Some (`String c) -> Source_identity.of_string (c ^ "/clean")
             | None | Some _ -> None))
       | _ -> None)
    | _ -> None
  with Yojson.Json_error _ -> None
;;

(* Unbound assets declare their build source; this does not verify the served
   asset tree. Installed and source-bound manifests retain their own integrity
   checks. File timestamps are observations, never source identity. *)
let source_bundle_verdict ~binary_source () =
  match Build_identity.resolve_dashboard_asset "index.html" with
  | Build_identity.Dashboard_asset_bound _ ->
    (match Build_identity.resolve_dashboard_asset ".build-stamp" with
     | Build_identity.Dashboard_asset_bound _ ->
       { freshness = Fresh; dashboard_source = None }
     | Build_identity.Dashboard_assets_unbound | Build_identity.Dashboard_assets_unavailable
     | Build_identity.Dashboard_asset_not_manifested | Build_identity.Dashboard_assets_invalid _ ->
       declares_nothing)
  | Build_identity.Dashboard_assets_invalid _
  | Build_identity.Dashboard_assets_unavailable
  | Build_identity.Dashboard_asset_not_manifested -> declares_nothing
  | Build_identity.Dashboard_assets_unbound ->
    (match binary_source,
           load_dashboard_asset_for_selection Installed_dashboard.Not_installed
             ".build-identity.json" with
     | Some binary_source, Ok { body; version = _ } ->
       (match parse_dashboard_source_identity body with
        | Some dashboard_source ->
          let dashboard_source_identity = Source_identity.to_string dashboard_source in
          let binary_source_identity = Source_identity.to_string binary_source in
          { dashboard_source = Some dashboard_source
          ; freshness =
              (if Source_identity.equal dashboard_source binary_source then Fresh
               else Mismatched { dashboard_source_identity; binary_source_identity })
          }
        | None -> declares_nothing)
     | None, (Ok _ | Error _) | Some _, Error _ -> declares_nothing)

(* Request-local observation: installed freshness and the final health verdict
   share one fully verified stamp read, never a result from an earlier request. *)
type bundle_observation =
  | Source_bundle of source_verdict
  | Installed_unavailable of Installed_dashboard.error
  | Installed_stamp of (unit, Installed_dashboard.error) result

let observe_bundle ~binary_source = function
  | Installed_dashboard.Not_installed -> Source_bundle (source_bundle_verdict ~binary_source ())
  | Installed_dashboard.Unavailable e -> Installed_unavailable e
  | Installed_dashboard.Bound binding ->
    Installed_stamp
      (Result.map (fun _ -> ()) (Installed_dashboard.load binding ".build-stamp"))

let observed_freshness = function
  | Source_bundle { freshness; _ } -> freshness
  | Installed_stamp (Ok ()) -> Fresh
  | Installed_stamp (Error _) | Installed_unavailable _ -> Unknown_identity

let bundle_freshness () =
  observed_freshness (observe_bundle ~binary_source:Source_identity.current (installed_selection ()))

(** Emit the same provenance verdict exposed by health. *)
let log_bundle_freshness_warning () =
  match bundle_freshness () with
  | Fresh -> ()
  | Unknown_identity ->
    Log.Dashboard.warn
      "dashboard source identity unavailable — inspect /health dashboard_surface.recovery with the workspace credential"
  | Mismatched { dashboard_source_identity; binary_source_identity } ->
    Log.Dashboard.warn
      "dashboard source %s differs from server source %s — inspect /health dashboard_surface.recovery with the workspace credential"
      dashboard_source_identity binary_source_identity

type recovery_reason =
  | Unbound_assets_missing
  | Unbound_source_mismatch
  | Unbound_identity_unavailable
  | Build_receipt_unavailable
  | Binding_invalid
  | Manifest_entry_missing
  | Exact_read_failed
  | Bound_assets_incomplete

type surface_recovery =
  | No_recovery
  | Install_matching_ci_artifacts of recovery_reason
  | Restart_with_exact_build
  | Repair_exact_artifacts_and_restart of recovery_reason

let surface_recovery
      ~asset_resolution
      ~loaded_index
      ~freshness
  =
  match asset_resolution with
  | Build_identity.Dashboard_assets_unbound ->
    (match loaded_index, freshness with
     | Ok _, Fresh -> No_recovery
     | Error _, _ -> Install_matching_ci_artifacts Unbound_assets_missing
     | Ok _, Mismatched _ -> Install_matching_ci_artifacts Unbound_source_mismatch
     | Ok _, Unknown_identity -> Install_matching_ci_artifacts Unbound_identity_unavailable)
  | Build_identity.Dashboard_assets_unavailable -> Restart_with_exact_build
  | Build_identity.Dashboard_assets_invalid _ ->
    Repair_exact_artifacts_and_restart Binding_invalid
  | Build_identity.Dashboard_asset_not_manifested ->
    Repair_exact_artifacts_and_restart Manifest_entry_missing
  | Build_identity.Dashboard_asset_bound _ ->
    (match loaded_index, freshness with
     | Ok _, Fresh -> No_recovery
     | Error (Asset_binding_invalid _), _
     | Error (Asset_installed_invalid _), _ ->
       Repair_exact_artifacts_and_restart Binding_invalid
     | Error Asset_not_manifested, _ ->
       Repair_exact_artifacts_and_restart Manifest_entry_missing
     | Error (Asset_exact_read_failed _), _ ->
       Repair_exact_artifacts_and_restart Exact_read_failed
     | Error Asset_build_unavailable, _ -> Restart_with_exact_build
     | Ok _, (Unknown_identity | Mismatched _) ->
       Repair_exact_artifacts_and_restart Bound_assets_incomplete)
;;

let recovery_reason_string = function
  | Unbound_assets_missing -> "unbound_assets_missing"
  | Unbound_source_mismatch -> "unbound_source_mismatch"
  | Unbound_identity_unavailable -> "unbound_identity_unavailable"
  | Build_receipt_unavailable -> "build_receipt_unavailable"
  | Binding_invalid -> "binding_invalid"
  | Manifest_entry_missing -> "manifest_entry_missing"
  | Exact_read_failed -> "exact_read_failed"
  | Bound_assets_incomplete -> "bound_assets_incomplete"
;;

let surface_recovery_json = function
  | No_recovery ->
    `Assoc
      [ "kind", `String "none"
      ; "reason", `String "surface_ready"
      ; "restart_required", `Bool false
      ]
  | Install_matching_ci_artifacts reason ->
    `Assoc
      [ "kind", `String "install_matching_ci_artifacts"
      ; "reason", `String (recovery_reason_string reason)
      ; "restart_required", `Bool false
      ]
  | Restart_with_exact_build ->
    `Assoc
      [ "kind", `String "restart_with_exact_build"
      ; "reason", `String (recovery_reason_string Build_receipt_unavailable)
      ; "restart_required", `Bool true
      ]
  | Repair_exact_artifacts_and_restart reason ->
    `Assoc
      [ "kind", `String "repair_exact_artifacts_and_restart"
      ; "reason", `String (recovery_reason_string reason)
      ; "restart_required", `Bool true
      ]
;;

(* What the launcher checked of the dashboard it was built with. Without one,
   health names the same fields and has [null] in each. *)
let verified_dashboard_fields dashboard =
  let open Executable_provenance in
  List.map
    (fun (name, of_dashboard) -> name, Option.fold ~none:`Null ~some:of_dashboard dashboard)
    [ "asset_tree_sha256", (fun { tree_sha256; _ } -> `String tree_sha256)
    ; "asset_file_count", (fun { files; _ } -> `Int (List.length files))
    ; "build_input_sha256", (fun { build; _ } -> `String build.input_sha256)
    ; "build_source_commit", (fun { build; _ } -> `String build.source_commit)
    ; "build_head_tree", (fun { build; _ } -> `String build.head_tree)
    ; "build_index_tree", (fun { build; _ } -> `String build.index_tree)
    ; "build_input_file_count", (fun { build; _ } -> `Int build.input_file_count)
    ; "build_input_matches_head", (fun { build; _ } -> `Bool build.input_matches_head)
    ; "build_lock_sha256", (fun { build; _ } -> `String build.lock_sha256)
    ; ( "build_environment_profile_sha256"
      , fun { build; _ } -> `String build.environment_profile_sha256 )
    ; ( "build_environment_path_identity_sha256"
      , fun { build; _ } -> `String build.environment_path_identity_sha256 )
    ; ( "build_environment_path_executable_sha256"
      , fun { build; _ } -> `String build.environment_path_executable_sha256 )
    ; ( "build_environment_path_executable_count"
      , fun { build; _ } -> `Int build.environment_path_executable_count )
    ; "build_producer", (fun _ -> `String dashboard_build_producer)
    ; ( "build_runtime"
      , fun { build; _ } ->
          `Assoc
            [ "node", `String build.node_version
            ; "node_platform", `String build.node_platform
            ; "node_arch", `String build.node_arch
            ; ( "package_manager_kind"
              , `String (package_manager_to_string build.package_manager) )
            ; "pnpm", `String build.pnpm_version
            ; "vite", `String build.vite_version
            ; ( "installed_graph_metadata_sha256"
              , `String build.installed_graph_metadata_sha256 )
            ; "installed_graph_metadata_count", `Int build.installed_graph_metadata_count
            ; "mode", `String dashboard_build_mode
            ] )
    ]
;;

(** Source identity and asset availability remain separate in health. *)
type surface_files =
  { surface_assets_root : string option
  ; surface_dashboard_root : string option
  ; surface_stamp : string option
  }

let surface_files = function
  | Installed_dashboard.Bound binding ->
    let root = Installed_dashboard.assets_root binding in
    { surface_assets_root = Some root
    ; surface_dashboard_root = Some (Filename.concat root "dashboard")
    ; surface_stamp = Installed_dashboard.asset_path binding ".build-stamp"
    }
  | Installed_dashboard.Unavailable _ ->
    { surface_assets_root = None; surface_dashboard_root = None; surface_stamp = None }
  | Installed_dashboard.Not_installed ->
    { surface_assets_root = assets_root ()
    ; surface_dashboard_root = dashboard_asset_root ()
    ; surface_stamp = build_stamp_path ()
    }
;;

(* The status, and the health section that carries it. *)
let surface_status_for_selection
      ?binary_source
      installed =
  let binary_source =
    match binary_source with
    | Some binary_source -> binary_source
    | None -> Source_identity.current
  in
  let asset_resolution = Build_identity.resolve_dashboard_asset "index.html" in
  let manifest_identity = Build_identity.dashboard_manifest_identity () in
  let loaded_index =
    Result.map
      (fun (asset : loaded_asset) -> asset.body)
      (load_dashboard_asset_for_selection installed "index.html")
  in
  let bundle = observe_bundle ~binary_source installed in
  let freshness = observed_freshness bundle in
  (* Every status names both sources it knows, so one health body tells the
     pair's two builds apart without waiting for a mismatch to report them. *)
  let binary_source_identity = Option.map Source_identity.to_string binary_source in
  let dashboard_source_identity =
    match bundle with
    | Source_bundle { dashboard_source = Some dashboard_source; _ } ->
      Some (Source_identity.to_string dashboard_source)
    | Source_bundle { dashboard_source = None; _ }
    | Installed_unavailable _ | Installed_stamp _ -> None
  in
  let index_present = Result.is_ok loaded_index in
  let bound_invalid =
    match asset_resolution with
    | Build_identity.Dashboard_assets_invalid _
    | Build_identity.Dashboard_assets_unavailable -> true
    | Build_identity.Dashboard_assets_unbound
    | Build_identity.Dashboard_asset_not_manifested
    | Build_identity.Dashboard_asset_bound _ -> false
  in
  let freshness_status, freshness_fields =
    match freshness with
    | Unknown_identity -> ("unknown", [])
    | Mismatched _ -> ("mismatched", [])
    | Fresh ->
      let stamp = match installed with
        | Installed_dashboard.Bound binding -> Installed_dashboard.build_stamp_mtime binding
        | Installed_dashboard.Unavailable _ -> None
        | Installed_dashboard.Not_installed -> Option.bind (build_stamp_path ()) mtime_of in
      ("ok", match stamp with
       | Some stamp -> ["build_stamp_at", `String (Time_codec.rfc3339_of_unix stamp)]
       | None -> [])
  in
  (* A missing index.html trumps freshness: the index is what actually
     serves, so a stale-or-fresh stamp without it is still a dark surface. *)
  let status =
    if bound_invalid then "unavailable"
    else if index_present then freshness_status
    else "missing"
  in
  let status, recovery, installed_evidence =
    match bundle with
    | Source_bundle _ ->
      status, surface_recovery ~asset_resolution ~loaded_index ~freshness, `Null
    | Installed_unavailable _ ->
      "unavailable", Repair_exact_artifacts_and_restart Binding_invalid,
      Installed_dashboard.evidence installed
    | Installed_stamp loaded_stamp ->
      let verified = match loaded_index with
        | Error (Asset_installed_invalid e) -> Error e
        | Error (Asset_binding_invalid _) | Error (Asset_build_unavailable)
        | Error (Asset_not_manifested) | Error (Asset_exact_read_failed _) -> Error Installed_dashboard.Not_manifested
        | Ok _ -> loaded_stamp in
      (match verified with
       | Ok () -> "ok", No_recovery, Installed_dashboard.evidence installed
       | Error e -> "unavailable", Repair_exact_artifacts_and_restart Exact_read_failed,
           Installed_dashboard.evidence (Installed_dashboard.Unavailable e))
  in
  let { surface_assets_root; surface_dashboard_root; surface_stamp } =
    surface_files installed
  in
  status,
  `Assoc
    ([ ("schema", `String "masc.dashboard_surface.v1")
     ; ("installed_release", installed_evidence)
     ; ("status", `String status)
     ; ("binary_source_identity", Json_encode.string_opt binary_source_identity)
     ; ("dashboard_source_identity", Json_encode.string_opt dashboard_source_identity)
     ; ("source_provenance", `String
          (match installed, asset_resolution with
           | Installed_dashboard.Bound _, _ -> "installed_manifest"
           | ( ( Installed_dashboard.Not_installed
               | Installed_dashboard.Unavailable _ )
             , Build_identity.Dashboard_asset_bound _ ) -> "source_manifest"
           | ( ( Installed_dashboard.Not_installed
               | Installed_dashboard.Unavailable _ )
             , ( Build_identity.Dashboard_assets_unbound
               | Build_identity.Dashboard_assets_invalid _
               | Build_identity.Dashboard_assets_unavailable
               | Build_identity.Dashboard_asset_not_manifested ) ) ->
             (match freshness with
             | Unknown_identity -> "unknown"
             | Fresh | Mismatched _ -> "declared_build_source")))
     ; ("index_present", `Bool index_present)
     ; ("assets_root", Json_encode.string_opt surface_assets_root)
     ; ("dashboard_asset_root", Json_encode.string_opt surface_dashboard_root)
     ; ( "dashboard_manifest_root"
       , Json_encode.string_opt
           (Option.map
              (fun (dashboard : Executable_provenance.dashboard) ->
                dashboard.snapshot.path)
              manifest_identity) )
     ; ("build_stamp_path", Json_encode.string_opt surface_stamp)
     ; ( "index_sha256"
       , Json_encode.string_opt
           (match loaded_index with
            | Ok body -> Some (Agent_core_sha256.hex body)
            | Error _ -> None) )
     ]
     @ verified_dashboard_fields manifest_identity
     @ [ ("recovery", surface_recovery_json recovery) ]
     @ freshness_fields)

let kept_surface : (string list, Yojson.Safe.t) File_version_cache.Strict.Paths.t =
  File_version_cache.Strict.Paths.create ~max_entries:4 ()

(* Every health probe asks, and an answer hashes the index. Only an [ok] is
   kept: any other status may come from a read that failed once. *)
let surface_status_json () =
  let installed = installed_selection () in
  let files = surface_files installed in
  let identity =
    match installed with
    | Installed_dashboard.Bound binding -> Installed_dashboard.identity_paths binding
    | Installed_dashboard.Not_installed | Installed_dashboard.Unavailable _ -> []
  in
  let index =
    Option.map (fun root -> Filename.concat root "index.html") files.surface_dashboard_root
  in
  let paths = List.filter_map Fun.id [ index; files.surface_stamp ] @ identity in
  match
    File_version_cache.Strict.Paths.load kept_surface paths
      ~paths:(fun () -> Some paths)
      ~decode:(fun () ->
        match surface_status_for_selection installed with
        | "ok", json -> Ok json
        | _, json -> Error json)
  with
  | Ok json | Error json -> json

let public_asset_component component =
  let folded = Buffer.create (String.length component) in
  let rec add offset =
    if offset = String.length component then
      not (String.equal (Buffer.contents folded) published_artifacts_component)
    else
      let decoded = String.get_utf_8_uchar component offset in
      if not (Uchar.utf_decode_is_valid decoded) then false
      else begin
        let scalar = Uchar.utf_decode_uchar decoded in
        (match Uucp.Case.Nfkc_fold.fold scalar with
         | `Self -> Buffer.add_utf_8_uchar folded scalar
         | `Uchars scalars -> List.iter (Buffer.add_utf_8_uchar folded) scalars);
        add (offset + Uchar.utf_decode_length decoded)
      end in
  add 0

let is_public_asset_relative_path rel =
  Executable_provenance.is_asset_path rel
  && match String.split_on_char '/' rel with
     | first :: _ -> public_asset_component first
     | [] -> false

module For_testing = struct
  (* [?binary_source] is the declared form, `<commit>/<state>`. None is a
     binary without a declared identity; omitting the argument is this
     binary. *)
  let surface_status_json ?binary_source installed =
    let binary_source =
      match binary_source with
      | None -> Source_identity.current
      | Some None -> None
      | Some (Some raw) -> Source_identity.of_string raw
    in
    snd (surface_status_for_selection ~binary_source installed)
  let select_installed_authority = select_installed_authority
  let surface_recovery = surface_recovery
  let surface_recovery_json = surface_recovery_json
  let select_assets_root = select_assets_root
  let load_and_verify_dashboard_blob = load_and_verify_dashboard_blob
end
