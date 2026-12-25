module Shim = Keeper_sandbox_microvm

type initialization_failure =
  | Startup_shim_missing of Unix.error

type verification_failure =
  | Guest_shim_missing of Unix.error
  | Sidecar_rejected of string
  | Shim_from_other_source of
      { shim : Source_identity.scan
      ; server : Source_identity.t option
      }

type config_failure =
  | Config_missing
  | Config_inspection_failed of Fs_compat.owned_regular_file_read_error
  | Config_not_canonical
  | Config_owner_or_mode_refused
  | Recovery_registry_failed of Fs_compat.Publication_recovery.registry_error
  | Recovery_lane_failed of Fs_compat.Publication_recovery.lane_open_error
  | Recovery_lane_release_failed of
      { primary : error option
      ; release_failure : Fs_compat.Publication_recovery.lane_release_failure
      }
  | Recovery_target_invalid of Fs_compat.capability_publication_target_error
  | Recovery_publication_failed of Fs_compat.capability_write_error
  | Recovery_sync_failed of Fs_compat.owned_regular_file_read_error
  | Recovery_io_failed of exn

and error =
  | Invalid_base_path of Config_dir_resolver.canonical_base_path_error
  | Not_initialized
  | Initialization_conflict
  | Initialization_failed of initialization_failure
  | Verification_failed of verification_failure
  | Verification_invalidated
  | Recovery_context_unavailable
  | Config_unavailable of { image : string; failure : config_failure }

(* These diagnostics cross into Keeper-visible errors. Keep syscall and OS
   cause, but never render the path or arbitrary exception text. *)
let safe_exception = function
  | Unix.Unix_error (error, operation, _) ->
    Printf.sprintf "operation=%s os=%s" operation (Unix.error_message error)
  | Eio.Io (Eio.Fs.E error, _) ->
    (match error with
     | Eio.Fs.Permission_denied _ -> "permission_denied"
     | Eio.Fs.Not_found _ -> "not_found"
     | Eio.Fs.Already_exists _ -> "already_exists"
     | Eio.Fs.File_too_large -> "file_too_large"
     | Eio.Fs.Not_native _ -> "not_native")
  | Eio.Io _ -> "io_error"
  | Sys_error _ -> "system_io_error"
  | _ -> "other_error"

let read_operation = function
  | Fs_compat.Inspect_parent -> "inspect_parent"
  | Inspect_path -> "inspect_path"
  | Open_path -> "open"
  | Inspect_descriptor -> "inspect_descriptor"
  | Read_contents -> "read"
  | Close_descriptor -> "close"

let read_failure (error : Fs_compat.owned_regular_file_read_error) =
  let primary = match error.failure with
    | Ownership_boundary_rejected _ -> "ownership_boundary_rejected"
    | Path_is_not_regular_file {kind; _} -> "not_regular=" ^ Fs_compat.file_kind_to_string kind
    | Filesystem_identity_changed _ -> "identity_changed"
    | Owned_path_owner_mismatch _ -> "owner_mismatch"
    | Owned_path_writable_by_others _ -> "writable_by_others"
    | Owned_file_operation_failed {operation; cause; _} ->
      Printf.sprintf "stage=%s %s" (read_operation operation) (safe_exception cause) in
  match error.close_failure with
  | None -> primary
  | Some cause -> primary ^ "; close=" ^ safe_exception cause

let write_failure (error : Fs_compat.capability_write_error) =
  let primary = match error.primary_failure with
    | Write_primary_failure {stage; cause} ->
      let reason = match cause with
        | Invalid_recovery_target _ -> "invalid_recovery_target"
        | Mutation_contended -> "mutation_contended"
        | Target_already_exists -> "target_already_exists"
        | Posix_descriptor_unavailable -> "descriptor_unavailable"
        | Unexpected_resource_kind _ -> "unexpected_resource_kind"
        | Resource_identity_unavailable -> "identity_unavailable"
        | Resource_identity_changed -> "identity_changed"
        | Payload_write_failed {exception_; _} | Operation_failed {exception_; _} ->
          safe_exception exception_ in
      Printf.sprintf "stage=%s %s" (Fs_compat.capability_write_stage_to_string stage) reason
    | Recovery_primary_failure failure ->
      Printf.sprintf "recovery_phase=%s recovery_effect=%s"
        (Fs_compat.capability_recovery_failure_phase failure |> Fs_compat.capability_recovery_phase_to_string)
        (Fs_compat.capability_recovery_failure_effect failure |> Fs_compat.capability_recovery_effect_to_string)
    | Recovery_access_primary_failure _ -> "recovery_access_unavailable" in
  Printf.sprintf "operation=%s target_effect=%s %s cleanup_failures=%d"
    (Fs_compat.capability_write_operation_to_string error.operation)
    (Fs_compat.capability_write_target_effect_to_string error.target_effect)
    primary (List.length error.cleanup_failures)

(* RFC host-and-shim-share-one-build-identity. A shim is this server's only
   when it was built from the same source, so the fix is the shim of that
   source. A checkout build makes it from the same checkout. A release
   server's own tag ships it, and the installer keeps a shim already at that
   version unless it is given [--force]. *)
let shim_from_other_source_message ~shim ~server =
  let declared = match shim with
    | Source_identity.Declared identity -> "was built from " ^ Source_identity.to_string identity
    | Source_identity.Undeclared -> "declares no source identity (it was built before shims declared one)"
    | Source_identity.Several identities ->
      "declares several source identities ("
      ^ String.concat ", " (List.map Source_identity.to_string identities) ^ ")" in
  let this_server = match server with
    | Some identity -> "this server was built from " ^ Source_identity.to_string identity
    | None -> "this server was built without a source identity, so it runs no shim" in
  Printf.sprintf
    "microvm_shim_other_source: the mounted guest shim .masc/microvm/shim/%s %s \
     and %s; no guest is booted, adopted or replaced with it. Install the shim \
     built from this server's source. A checkout build: run \
     `scripts/remote-ssh/build-shim.sh --arch arm64` (--arch amd64 on an x86-64 \
     Linux host) in the same checkout, copy \
     dist/remote-ssh/masc-exec-shim-linux-<arch> to .masc/microvm/shim/%s and \
     remove .masc/microvm/shim/%s. A release build: run \
     `scripts/install.sh --version v%s --force --base-path <workspace>` \
     (docs/MICROVM-REMOTE-RUNBOOK.md)"
    Shim.shim_binary_name declared this_server
    Shim.shim_binary_name Shim.shim_sidecar_name Build_version.current

let rec error_message = function
  | Invalid_base_path _ -> "microvm shim base path is invalid"
  | Not_initialized -> "microvm shim startup initialization has not run"
  | Initialization_conflict -> "microvm shim startup image layouts differ from this process initialization"
  | Initialization_failed (Startup_shim_missing _)
  | Verification_failed (Guest_shim_missing _) ->
    "microvm_shim_missing: install the architecture-matched guest shim for this base"
  | Verification_failed (Sidecar_rejected _) -> "microvm shim sidecar verification failed; check the installed binary and sidecar"
  | Verification_failed (Shim_from_other_source {shim; server}) ->
    shim_from_other_source_message ~shim ~server
  | Verification_invalidated -> "microvm shim guest verification was invalidated by guest replacement"
  | Recovery_context_unavailable ->
    "microvm_shim_recovery_context_unavailable: the current server filesystem is unavailable"
  | Config_unavailable {image; failure} ->
    (* Every image's config is checked for every guest (RFC
       guest-shim-config-follows-its-image D3), so the refusal names the image
       whose file is at fault, which may not be the guest's own. *)
    config_failure_message failure ^ " (image " ^ image ^ ")"

and config_failure_message = function
  | Config_missing ->
    "microvm_shim_config_missing: the host shim config disappeared during recovery"
  | Config_not_canonical | Config_owner_or_mode_refused ->
    "microvm_shim_config_conflict: the existing host shim config is not the expected safe config; it was preserved"
  | Config_inspection_failed error ->
    "microvm_shim_config_unreadable: " ^ read_failure error
  | Recovery_sync_failed error ->
    "microvm_shim_config_sync_failed: " ^ read_failure error
  | Recovery_publication_failed error ->
    "microvm_shim_config_publication_failed: " ^ write_failure error
  | Recovery_lane_release_failed {primary; release_failure} ->
    "microvm_shim_config_recovery_lane_release_failed: "
    ^ Fs_compat.Publication_recovery.safe_lane_release_failure release_failure
    ^ (match primary with
       | None -> ""
       (* The lane body fails only with its own image's config, which the
          outer message names. *)
       | Some (Config_unavailable {image = _; failure}) -> "; primary=" ^ config_failure_message failure
       | Some
           (( Invalid_base_path _ | Not_initialized | Initialization_conflict
            | Initialization_failed _ | Verification_failed _ | Verification_invalidated
            | Recovery_context_unavailable ) as error) -> "; primary=" ^ error_message error)
  | Recovery_io_failed error ->
    "microvm_shim_config_recovery_io_failed: " ^ safe_exception error
  | Recovery_registry_failed error ->
    "microvm_shim_config_recovery_registry_failed: "
    ^ Fs_compat.Publication_recovery.safe_registry_error error
  | Recovery_lane_failed error ->
    "microvm_shim_config_recovery_lane_failed: "
    ^ Fs_compat.Publication_recovery.safe_lane_open_error error
  | Recovery_target_invalid _ -> "microvm_shim_config_recovery_target_invalid"

open Result.Syntax

let protect_work f =
  match Fs_compat.execution_context () with
  | Fs_compat.Non_eio -> f ()
  | Fs_compat.Eio_fiber -> Eio.Cancel.protect f

let base_key ~base_path =
  let* base = Config_dir_resolver.canonical_base_path base_path
    |> Result.map_error (fun error -> Invalid_base_path error) in
  Ok (Eio_guard.run_in_systhread ~label:"microvm-shim-base-identity"
    (fun () -> Fs_compat.realpath_lenient base))

(* One image's config: what the host writes for it, and whether its last
   publication must be reconciled before a matching file can be admitted. *)
type image_config =
  { image : string
  ; content : string
  ; recovery_required : bool ref
  }

type initialization =
  { images : image_config list
  ; outcome : (unit, error) result option Atomic.t
  ; work : (unit, error) result Eio.Lazy.t
  ; config_lock : Eio.Mutex.t
  }

let unavailable (config : image_config) failure =
  Config_unavailable {image = config.image; failure}

let config_dir ~base (config : image_config) =
  Keeper_sandbox_microvm.shim_config_host_dir ~base_path:base ~image:config.image

(* The directories are made here rather than by the installer: an image name
   can appear in the shipped catalog with any release. One that exists is
   left alone, so a parent this server may not write is not touched. *)
let make_config_dir dir =
  Eio_guard.run_in_systhread ~label:"microvm-shim-config-dir" (fun () ->
    let mkdir path =
      if not (Sys.file_exists path) then
        try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> () in
    mkdir (Filename.dirname dir);
    mkdir dir)

let initializations : (string * initialization) list Atomic.t = Atomic.make []

let check_startup_binary ~base =
  Eio_guard.run_in_systhread ~label:"microvm-shim-startup-binary" (fun () ->
    let binary = Filename.concat
        (Config_dir_resolver.microvm_shim_dir ~base_path:base) Shim.shim_binary_name in
    match Unix.access binary [Unix.X_OK] with
    | exception Unix.Unix_error (error, _, _) ->
      Error (Initialization_failed (Startup_shim_missing error))
    | () -> Ok ())

let recovery_namespace = "microvm-shim-recovery"

(* Startup replacement and missing-file creation use the same durable owner.
   Each image's file has its own owner, so a record one image's publication
   left unresolved blocks only that image, and the refusal names it (RFC
   guest-shim-config-follows-its-image D3). A fresh registry is opened for
   each attempted publication: a cached ready registry cannot discover an
   obligation created by a failed attempt. *)
let lane_owner config = "microvm-shim-config-" ^ config.image

let with_config_lane ~fs ~base config f =
  let dir = config_dir ~base config in
  let registry_root = Config_dir_resolver.masc_root ~base_path:base in
  try
    make_config_dir dir;
    Eio.Switch.run @@ fun sw ->
    Eio.Path.with_open_dir Eio.Path.(fs / dir) (fun parent ->
      let stat = Eio.Path.stat ~follow:true parent in
      let* target = Fs_compat.capability_publication_target
          ~allowed_root_path:dir ~allowed_root_device:stat.dev ~allowed_root_inode:stat.ino
          ~parent_components:[] ~target_leaf:Shim.shim_config_name ~permissions:0o600
        |> Result.map_error (fun error -> unavailable config (Recovery_target_invalid error)) in
      let* registry = Fs_compat.Publication_recovery.open_namespaced_registry ~sw ~fs
          ~registry_root:Eio.Path.(fs / registry_root) ~namespace:recovery_namespace
        |> Result.map_error (fun error -> unavailable config (Recovery_registry_failed error)) in
      match Fs_compat.Publication_recovery.with_lane ~registry ~owner:(lane_owner config)
          (fun recovery -> f ~sw ~parent ~target ~recovery) with
      | Error error -> Error (unavailable config (Recovery_lane_failed error))
      | Ok (Fs_compat.Publication_recovery.Lane_released result) -> result
      | Ok (Fs_compat.Publication_recovery.Lane_release_failed {value; release_failure}) ->
        let primary = match value with Ok () -> None | Error error -> Some error in
        Error (unavailable config (Recovery_lane_release_failed {primary; release_failure})))
  with
  | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
  | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | Invalid_argument _) as error ->
    Error (unavailable config (Recovery_io_failed error))

type config_observation = Config_absent | Config_canonical

(* An image directory nobody has made yet holds no config: it is absent, and
   recovery makes the directory before it publishes. *)
let inspect_config ~base config =
  let dir = config_dir ~base config in
  let path = Filename.concat dir Shim.shim_config_name in
  let expected = config.content in
  let* observed = Eio_guard.run_in_systhread ~label:"microvm-shim-config-inspect" (fun () ->
      if not (Sys.file_exists dir) then Ok None
      else
        Fs_compat.load_owned_regular_file_range ~ownership_root:dir ~offset:0
          ~max_bytes:(String.length expected + 1) path)
    |> Result.map_error (fun error -> unavailable config (Config_inspection_failed error)) in
  match observed with
  | None -> Ok Config_absent
  | Some {content; snapshot} ->
    if snapshot.owner_uid <> 0 && snapshot.owner_uid <> Unix.geteuid ()
       || snapshot.permissions land 0o022 <> 0
    then Error (unavailable config Config_owner_or_mode_refused)
    else if snapshot.file_size <> String.length expected || not (String.equal content expected)
    then Error (unavailable config Config_not_canonical)
    else Ok Config_canonical

let competing_create (error : Fs_compat.capability_write_error) =
  error.target_effect = Fs_compat.Target_unchanged
  && error.cleanup_failures = []
  && match error.primary_failure with
     | Recovery_primary_failure _ | Recovery_access_primary_failure _ -> false
     | Write_primary_failure {stage = _; cause} ->
       (match cause with
        | Target_already_exists -> true
        | Operation_failed _ | Invalid_recovery_target _ | Mutation_contended
        | Posix_descriptor_unavailable | Unexpected_resource_kind _
        | Resource_identity_unavailable | Resource_identity_changed
        | Payload_write_failed _ -> false)

let same_config_stat (left : Eio.File.Stat.t) (right : Eio.File.Stat.t) =
  left.dev = right.dev && left.ino = right.ino && left.kind = right.kind
  && left.uid = right.uid && left.gid = right.gid && left.perm = right.perm
  && left.nlink = right.nlink && left.size = right.size
  && left.mtime = right.mtime && left.ctime = right.ctime

(* Reconciliation can preserve an uncertain publication without proving the
   target's directory sync. Read and sync the same owned descriptor, keeping
   the byte comparison bound to its snapshot throughout. *)
let sync_canonical_config ~sw ~parent config =
  let* reader = Fs_compat.open_owned_reader ~sw ~parent ~leaf:Shim.shim_config_name
    |> Result.map_error (fun error -> unavailable config (Recovery_sync_failed error)) in
  let before = Fs_compat.owned_reader_stat reader in
  let expected = config.content in
  let content = Fs_compat.owned_reader_pread reader ~offset:0L ~length:(String.length expected + 1) in
  let after_read = Fs_compat.owned_reader_stat reader in
  if not (same_config_stat before after_read) || not (String.equal content expected)
  then Error (unavailable config Config_not_canonical)
  else
    let* () = Fs_compat.sync_owned_reader ~parent ~leaf:Shim.shim_config_name reader
      |> Result.map_error (fun error -> unavailable config (Recovery_sync_failed error)) in
    let after_sync = Fs_compat.owned_reader_stat reader in
    if same_config_stat before after_sync then Ok ()
    else Error (unavailable config Config_not_canonical)

let ensure_config_in_lane ~base config ~sw ~parent ~target ~recovery =
  let* observed = inspect_config ~base config in
  match observed with
  | Config_canonical -> sync_canonical_config ~sw ~parent config
  | Config_absent ->
    let publication = Fs_compat.create_capability_file_exclusive
        ~recovery ~parent ~target config.content in
    let* () = match publication with
      | Ok () -> Ok ()
      | Error error when competing_create error -> Ok ()
      | Error error -> Error (unavailable config (Recovery_publication_failed error)) in
    let* observed = inspect_config ~base config in
    (match observed with
     | Config_canonical -> sync_canonical_config ~sw ~parent config
     | Config_absent -> Error (unavailable config Config_missing))

(* The caller holds [config_lock]. Existing unexpected files are never
   replaced during recovery. A failed publication requires a fresh lane
   before even an apparently matching target can be admitted. Every image's
   file is checked, in catalog order, and the first one at fault is the
   answer (RFC guest-shim-config-follows-its-image D3). *)
let ensure_image_config_locked ~fs ~base config =
  let recover () =
    config.recovery_required := true;
    let result = with_config_lane ~fs ~base config (ensure_config_in_lane ~base config) in
    (match result with Ok () -> config.recovery_required := false | Error _ -> ());
    result in
  if !(config.recovery_required) then recover ()
  else
    let* observed = inspect_config ~base config in
    match observed with Config_canonical -> Ok () | Config_absent -> recover ()

let ensure_config_locked entry ~fs ~base =
  List.fold_left
    (fun checked config ->
       let* () = checked in
       ensure_image_config_locked ~fs ~base config)
    (Ok ()) entry.images

(* Every image's file is written even when an earlier one fails. Recovery
   only creates a missing file and never replaces one, so a file this start
   skipped would keep a previous release's bytes and refuse every guest until
   the next start. The first failure is the answer. *)
let initialize_files ~fs ~base images =
  let* () = check_startup_binary ~base in
  let write config =
    let* () = with_config_lane ~fs ~base config (fun ~sw:_ ~parent ~target ~recovery ->
        Fs_compat.replace_capability_file ~recovery ~parent ~target config.content
        |> Result.map_error (fun error -> unavailable config (Recovery_publication_failed error))) in
    config.recovery_required := false;
    Ok () in
  List.fold_left
    (fun first config ->
       let written = write config in
       match first with Error _ -> first | Ok () -> written)
    (Ok ()) images

(* Hold [config_lock] without Eio.Mutex poisoning while keeping the critical
   section cancel-protected: [Eio.Mutex.use_rw] always poisons the mutex on any
   escaping exception regardless of [~protect], and [~protect:false] would also
   let cancellation abort an in-flight publication lane. [ensure_config_locked]
   arms [recovery_required := true] before opening a lane and clears it only on
   [Ok ()], so unlocking without poisoning lets subsequent [ensure_config] and
   [verify] calls recover cleanly while callers still observe pending
   cancellation via [Eio_guard.check_if_ready ()] right after unlocking. *)
let with_config_lock mu f =
  Eio.Mutex.lock mu;
  Fun.protect
    ~finally:(fun () -> Eio.Mutex.unlock mu)
    (fun () -> protect_work f)

let new_initialization ~fs ~base ~configs =
  let outcome = Atomic.make None in
  let config_lock = Eio.Mutex.create () in
  let images = List.map (fun (image, content) ->
      {image; content; recovery_required = ref true}) configs in
  let work = Eio.Lazy.from_fun ~cancel:`Record (fun () ->
    protect_work (fun () ->
      with_config_lock config_lock (fun () ->
        let result = initialize_files ~fs ~base images in
        Atomic.set outcome (Some result);
        result))) in
  {images; outcome; work; config_lock}

let configs_of entry = List.map (fun config -> config.image, config.content) entry.images

let recover_initialization entry ~fs ~base =
  with_config_lock entry.config_lock (fun () ->
    match Atomic.get entry.outcome with
    | Some (Ok ()) -> Ok ()
    | None -> Error Not_initialized
    | Some (Error _) ->
      let* () = check_startup_binary ~base in
      let* () = ensure_config_locked entry ~fs ~base in
      Atomic.set entry.outcome (Some (Ok ()));
      Ok ())

let initialize ~fs ~base_path ~images =
  Eio_guard.check_if_ready ();
  let* base = base_key ~base_path in
  let configs = List.map (fun (image, layout) -> image, Shim.shim_config_content layout) images in
  let candidate = new_initialization ~fs ~base ~configs in
  let rec select () =
    let observed = Atomic.get initializations in
    match List.assoc_opt base observed with
    | Some entry when configs_of entry <> configs -> Error Initialization_conflict
    | Some entry -> Ok entry
    | None ->
      if Atomic.compare_and_set initializations observed ((base, candidate) :: observed)
      then Ok candidate else select () in
  let* entry = select () in
  let result = match Atomic.get entry.outcome with
    | None -> Eio.Lazy.force entry.work
    | Some (Ok ()) -> Ok ()
    | Some (Error _) -> recover_initialization entry ~fs ~base in
  Eio_guard.check_if_ready ();
  result

type key = string * Keeper_microvm_backend.t * string
type verification = { token : unit ref; work : (unit, error) result Eio.Lazy.t }
let verifications : (key * verification) list Atomic.t = Atomic.make []

let same_key (base, backend, guest) (other_base, other_backend, other_guest) =
  String.equal base other_base && backend = other_backend && String.equal guest other_guest

let current_token key token =
  List.exists (fun (candidate, entry) -> same_key key candidate && entry.token == token)
    (Atomic.get verifications)

let rec retire key token =
  let observed = Atomic.get verifications in
  let updated = List.filter (fun (candidate, entry) ->
    not (same_key key candidate && entry.token == token)) observed in
  if not (Atomic.compare_and_set verifications observed updated) then retire key token

let verify_files ~base =
  let dir = Config_dir_resolver.microvm_shim_dir ~base_path:base in
  let* () = Eio_guard.run_in_systhread ~label:"microvm-shim-executable" (fun () ->
    match Unix.access (Filename.concat dir Shim.shim_binary_name) [Unix.X_OK] with
    | () -> Ok ()
    | exception Unix.Unix_error (error, _, _) -> Error (Verification_failed (Guest_shim_missing error))) in
  let* {Shim.provenance; source} = Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
    Eio_guard.run_in_systhread ~label:"microvm-shim-sidecar" (fun () -> Shim.inspect_shim ~dir))
    |> Result.map_error (fun detail -> Verification_failed (Sidecar_rejected detail)) in
  (match provenance with
   | Shim.Shim_verified {sha256} ->
     Log.Keeper.info "microvm guest shim verified against its sidecar: sha256 %s"
       (Agent_core_sha256.to_hex sha256)
   | Shim.Shim_unverified ->
     Log.Keeper.info "microvm guest shim has no sidecar; running a hand-built shim unverified");
  let server = Source_identity.current in
  let other_source = Error (Verification_failed (Shim_from_other_source {shim = source; server})) in
  match source, server with
  | Source_identity.Declared shim, Some server ->
    if Source_identity.equal shim server then Ok () else other_source
  | Source_identity.Declared _, None
  | (Source_identity.Undeclared | Source_identity.Several _), (Some _ | None) -> other_source

let new_verification key =
  let base, _, _ = key in
  let token = ref () in
  let work = Eio.Lazy.from_fun ~cancel:`Record (fun () ->
    protect_work (fun () ->
      match verify_files ~base with
      | Ok () as result -> result
      | Error _ as result -> retire key token; result
      | exception error ->
        let backtrace = Printexc.get_raw_backtrace () in
        retire key token;
        Printexc.raise_with_backtrace error backtrace)) in
  {token; work}

let current_fs () =
  match Fs_compat.execution_context (), Fs_compat.get_fs_opt () with
  | Fs_compat.Eio_fiber, Some fs -> Ok fs
  | Fs_compat.Non_eio, _ | Fs_compat.Eio_fiber, None ->
    Error Recovery_context_unavailable

let ensure_entry entry ~fs ~base =
  let* () = match Atomic.get entry.outcome with
    | None -> Eio.Lazy.force entry.work
    | Some (Ok ()) -> Ok ()
    | Some (Error _) -> recover_initialization entry ~fs ~base in
  with_config_lock entry.config_lock (fun () ->
    ensure_config_locked entry ~fs ~base)

let ensure_config ~fs ~base_path =
  Eio_guard.check_if_ready ();
  let* base = base_key ~base_path in
  let* entry = match List.assoc_opt base (Atomic.get initializations) with
    | None -> Error Not_initialized
    | Some entry -> Ok entry in
  let result = ensure_entry entry ~fs ~base in
  Eio_guard.check_if_ready ();
  result

let verify ~fs ~base_path ~backend ~guest_name =
  Eio_guard.check_if_ready ();
  let* base = base_key ~base_path in
  let* initialization = match List.assoc_opt base (Atomic.get initializations) with
    | None -> Error Not_initialized
    | Some entry -> Ok entry in
  let readiness = ensure_entry initialization ~fs ~base in
  Eio_guard.check_if_ready ();
  let* () = readiness in
  let key = base, backend, guest_name in
  let candidate = new_verification key in
  let rec select () =
    let observed = Atomic.get verifications in
    match List.find_opt (fun (existing, _) -> same_key key existing) observed with
    | Some (_, entry) -> entry
    | None ->
      if Atomic.compare_and_set verifications observed ((key, candidate) :: observed)
      then candidate else select () in
  let entry = select () in
  let result = Eio.Lazy.force entry.work in
  Eio_guard.check_if_ready ();
  let* () = result in
  if current_token key entry.token then Ok () else Error Verification_invalidated

let rec forget ~backend ~guest_name =
  let observed = Atomic.get verifications in
  let updated = List.filter (fun ((_, other_backend, other_guest), _) ->
    not (backend = other_backend && String.equal guest_name other_guest)) observed in
  if not (Atomic.compare_and_set verifications observed updated)
  then forget ~backend ~guest_name
