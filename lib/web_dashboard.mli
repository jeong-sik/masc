(** MASC Web Dashboard - Real-time Agent Workspace Visualization *)

(** Resolve the static assets root used by both dashboard serving paths. *)
val assets_root : unit -> string option

(** Path to the dashboard build stamp ([<assets_root>/dashboard/.build-stamp]),
    touched by [scripts/build-dashboard-if-needed.sh] on every successful
    build. *)
val build_stamp_path : unit -> string option

(** Decode the UTF-8 build marker shared by the running server and its local
    installer. [None] means malformed JSON, repeated object members or an
    absent or inconsistent source declaration. *)
val parse_dashboard_source_identity : string -> Source_identity.t option

(** Source identity comparison, independently of file build times. A matching
    declaration does not certify an unbound asset tree's integrity. *)
type bundle_freshness =
  | Fresh
  | Mismatched of
      { dashboard_source_identity : string; binary_source_identity : string }
  | Unknown_identity

val bundle_freshness : unit -> bundle_freshness
val log_bundle_freshness_warning : unit -> unit

(** Health reports source mismatch, unknown provenance and missing assets
    separately. Bound manifests retain their integrity checks. Every status
    carries [binary_source_identity], and [dashboard_source_identity] when the
    bundle declares one. *)
val surface_status_json : unit -> Yojson.Safe.t

(** Validate a public dashboard asset path. A path that could leave the asset
    directory is rejected ({!Executable_provenance.is_asset_path}), and so is
    the report-snapshot namespace, case-insensitively; its access is decided by
    the live artifact API. Unbound asset reads also reject symbolic and
    hard-link aliases. *)
val is_public_asset_relative_path : string -> bool

type asset_load_error =
  | Asset_binding_invalid of Build_identity.dashboard_asset_invalid_reason
  | Asset_installed_invalid of Installed_dashboard.error
  | Asset_build_unavailable
  | Asset_not_manifested
  | Asset_exact_read_failed of string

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

val asset_error_http_status :
  asset_load_error -> [ `Not_found | `Service_unavailable ]

(** What stands for the bytes of one read. Two reads of one file with equal
    versions gave the same bytes, within the limit {!File_snapshot} names. *)
type asset_version =
  | Manifest_sha256 of string
  (** The SHA-256 a launch manifest or an install receipt gives the file.
      The read computed the digest of the bytes and found it equal. *)
  | File_snapshot of Fs_compat.owned_regular_file_snapshot
  (** An unbound source tree has no manifest: the snapshot of the file the
      bytes were read from. The limit is the one
      {!Fs_compat.reload_single_link_regular_file_beneath} documents. *)

val equal_asset_version : asset_version -> asset_version -> bool

type loaded_asset =
  { body : string
  ; version : asset_version
  }

val load_dashboard_asset : string -> (loaded_asset, asset_load_error) result
(** Load one dashboard-relative file. Provenance-bound launches read only the
    immutable content-addressed snapshot and verify size/SHA-256 before
    returning bytes. Invalid/replaced bindings fail closed. *)

type reloaded_asset =
  | Unchanged  (** The file has the version the caller holds. Its bytes were not read. *)
  | Reloaded of loaded_asset

val reload_dashboard_asset
  : held:asset_version -> string -> (reloaded_asset, asset_load_error) result
(** {!load_dashboard_asset} for a caller that holds the bytes of an earlier
    load and their version. Every check of the load runs on every call.
    Under an unbound source tree the read of the bytes is skipped when the
    file has the snapshot [held]. A provenance-bound launch and an installed
    release read and verify the bytes on every call, whatever [held] is. *)

module For_testing : sig
  val surface_status_json :
    ?binary_source:string option ->
    Installed_dashboard.selection ->
    Yojson.Safe.t
  (** Health projection with an explicit, already selected installed authority.
      Performs the real asset and receipt checks afresh on every call.
      [?binary_source] is the declared form, [<commit>/<state>]; a string that
      does not parse is a binary without a declared identity, [None] is one
      that declares nothing, and omitting the argument uses
      [Source_identity.current]. *)

  val select_installed_authority :
    launch_source_root_state:Build_identity.launch_source_root_state ->
    installed:Installed_dashboard.selection -> Installed_dashboard.selection
  (** Explicit source bindings, including invalid ones, take precedence. *)

  val surface_recovery :
    asset_resolution:Build_identity.dashboard_asset_resolution ->
    loaded_index:(string, asset_load_error) result ->
    freshness:bundle_freshness ->
    surface_recovery

  val surface_recovery_json : surface_recovery -> Yojson.Safe.t

  val select_assets_root :
    launch_source_root_state:Build_identity.launch_source_root_state ->
    configured_assets_dir:string option ->
    exe_dir:string ->
    is_dir:(string -> bool) ->
    string option
  (** Pure authority selection used by [assets_root]. A bound launch source
      always wins and does not fall back when its asset directory is absent.
      An unbound launch takes the configured directory, then the assets of the
      checkout a binary was built in, then the assets beside the binary. *)

  val load_and_verify_dashboard_blob :
    ?after_exact_read:(unit -> unit) ->
    snapshot_root:string ->
    expected_snapshot_device:int ->
    expected_snapshot_inode:int ->
    launch_source_root:string ->
    expected_source_device:int ->
    expected_source_inode:int ->
    string ->
    expected_size:int ->
    expected_sha256:string ->
    (string, asset_load_error) result
end
