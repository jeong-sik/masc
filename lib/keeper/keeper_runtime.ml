(** Keeper_runtime — keeper reconciliation and keepalive bootstrap.
    Runtime-only mutable state stays behind keeper runtime/execution modules. *)

open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile

type boot_meta_resolution = {
  meta : keeper_meta;
  materialized : bool;
}

type boot_meta_failure_cause =
  | Missing_meta
  | Meta_read_error
  | Config_invalid
  | Sandbox_profile_required
  | Sandbox_image_required
  | Sandbox_image_unresolved
  | Materialization_failed

let boot_meta_failure_cause_label = function
  | Missing_meta -> "missing_meta"
  | Meta_read_error -> "meta_read_error"
  | Config_invalid -> "config_invalid"
  | Sandbox_profile_required -> "sandbox_profile_required"
  | Sandbox_image_required -> "sandbox_image_required"
  | Sandbox_image_unresolved -> "sandbox_image_unresolved"
  | Materialization_failed -> "materialization_failed"

type boot_meta_error = {
  cause : boot_meta_failure_cause;
  config_error : keeper_toml_load_error option;
  message : string;
}

let boot_meta_error ?config_error cause message = { cause; config_error; message }

type boot_meta_failure = {
  keeper_name : string;
  base_path : string;
  cause : boot_meta_failure_cause;
  config_error : keeper_toml_load_error option;
  error : string;
  recorded_at : string;
  recorded_at_unix : float;
}

let boot_meta_failures : (string, boot_meta_failure) Hashtbl.t =
  Hashtbl.create 32
let boot_meta_failures_mu = Stdlib.Mutex.create ()

let boot_meta_failure_key ~base_path ~name = base_path ^ "\000" ^ name

let with_boot_meta_failures_lock f =
  Stdlib.Mutex.lock boot_meta_failures_mu;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock boot_meta_failures_mu) f

let record_boot_meta_failure ~base_path ~name ~cause ~config_error ~error =
  let failure =
    {
      keeper_name = name;
      base_path;
      cause;
      config_error;
      error;
      recorded_at = now_iso ();
      recorded_at_unix = Time_compat.now ();
    }
  in
  let key = boot_meta_failure_key ~base_path ~name in
  let previous =
    with_boot_meta_failures_lock (fun () ->
        let previous = Hashtbl.find_opt boot_meta_failures key in
        Hashtbl.replace boot_meta_failures key failure;
        previous)
  in
  (* A refused Keeper gets no registry entry, so no registry change tells the
     open screens to read its row again. The sweep repeats a standing refusal
     every beat; only a new text is told. *)
  match previous with
  | Some told when String.equal told.error error -> ()
  | Some _ | None -> Keeper_row_broadcast.changed ~keeper_name:name

let clear_boot_meta_failure ~base_path ~name =
  with_boot_meta_failures_lock (fun () ->
      Hashtbl.remove boot_meta_failures
        (boot_meta_failure_key ~base_path ~name))

let clear_boot_meta_failures_for_base_path base_path =
  with_boot_meta_failures_lock (fun () ->
      let keys =
        Hashtbl.fold
          (fun key (failure : boot_meta_failure) acc ->
            if String.equal failure.base_path base_path then key :: acc else acc)
          boot_meta_failures
          []
      in
      List.iter (Hashtbl.remove boot_meta_failures) keys)

let boot_meta_failure_for ~base_path ~name =
  with_boot_meta_failures_lock (fun () ->
      Hashtbl.find_opt boot_meta_failures
        (boot_meta_failure_key ~base_path ~name))

let profile_defaults_result_for_config config name =
  load_keeper_profile_defaults_result_for_base_path
    ~base_path:config.Workspace.base_path
    name

let keeper_toml_path_opt_for_config config name =
  keeper_toml_path_opt_for_base_path
    ~base_path:config.Workspace.base_path
    name

let remember_boot_meta_result (config : Workspace.config) name result =
  let base_path = config.base_path in
  match result with
  | Ok value ->
      clear_boot_meta_failure ~base_path ~name;
      Ok value
  | Error { cause; config_error; message } ->
      record_boot_meta_failure ~base_path ~name ~cause ~config_error ~error:message;
      Error message

type autoboot_exclusion_reason =
  | Paused
  | Declarative_autoboot_disabled
  | Autoboot_disabled
  | Shutdown_admission_fence

let autoboot_exclusion_reason_to_string = function
  | Paused -> "paused"
  | Declarative_autoboot_disabled -> "declarative_autoboot_disabled"
  | Autoboot_disabled -> "autoboot_disabled"
  | Shutdown_admission_fence -> "shutdown_admission_fence"

let autoboot_exclusion_reason_to_yojson reason =
  `String (autoboot_exclusion_reason_to_string reason)

type autoboot_exclusion = {
  keeper_name : string;
  reason : autoboot_exclusion_reason;
}

(* [profile_snapshot] is the caller's already-read profile table, for a
   reader that answers for the whole fleet in one pass; without one each
   keeper's profile is loaded from its own file, which is what the boot
   path does. Both paths refuse a file whose [keeper.name] differs from its
   file name (#36427); only the snapshot sees across the directory to refuse
   a name claimed by more than one file. *)
let profile_defaults_for ?profile_snapshot config name =
  match profile_snapshot with
  | Some snapshot -> Keeper_types_profile.snapshot_profile_defaults snapshot name
  | None -> profile_defaults_result_for_config config name
;;

(* The rule, over reads the caller already made. The meta decides first: a
   paused keeper is excluded whatever its profile says. A profile that does
   not load admits the keeper, so the boot path reaches it and reports the
   precise error; a reader for which admitting it is the unsafe direction
   inspects [profile] itself when this answers [None]. *)
let autoboot_exclusion_reason_of_reads
    ~(meta : Keeper_meta_contract.keeper_meta option)
    ~(profile : (Keeper_types_profile.keeper_profile_defaults, _) result) =
  match meta, profile with
  | Some { paused = true; _ }, _ -> Some Paused
  | (Some _ | None), Error _ -> None
  | (Some _ | None), Ok defaults ->
    let declared = defaults.activation_mode in
    let stored =
      Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.activation_mode) meta
    in
    if Keeper_activation_mode.(restore_owner (effective ~declared ~stored))
    then None
    else if Option.is_some declared
    then Some Declarative_autoboot_disabled
    else Some Autoboot_disabled
;;

let autoboot_exclusion_reason ?profile_snapshot config name =
  match Runtime_account_access.engine_keeper_admission name with
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain ->
    Some Autoboot_disabled
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _ ->
  match
    read_meta_file_path
      (keeper_meta_path config name)
  with
  | Ok meta ->
    autoboot_exclusion_reason_of_reads
      ~meta
      ~profile:(profile_defaults_for ?profile_snapshot config name)
  | Error _ ->
    (* Preserve existing behavior: corrupt/unreadable meta still enters the
       boot path so load_or_materialize_boot_meta can emit the precise error. *)
    None

(* The registry is read first: a keeper an operator started stays excluded
   from autoboot by its declared mode while it is up. *)
let awaits_operator_start config name =
  (not (Keeper_registry.is_registered ~base_path:config.Workspace.base_path name))
  &&
  match autoboot_exclusion_reason config name with
  | Some (Declarative_autoboot_disabled | Autoboot_disabled) -> true
  | None | Some (Paused | Shutdown_admission_fence) -> false
;;

(* The failure is looked up before the autoboot rule, which reads the
   Keeper's files. *)
let boot_refusal config name =
  let base_path = config.Workspace.base_path in
  if Keeper_registry.is_registered ~base_path name
  then None
  else
    Option.bind (boot_meta_failure_for ~base_path ~name) (fun (failure : boot_meta_failure) ->
      if Option.is_none (autoboot_exclusion_reason config name)
      then Some failure
      else None)
;;

let bootstrap_candidate_keeper_names config =
  configured_keeper_names config
  |> List.filter (fun name -> Option.is_none (autoboot_exclusion_reason config name))

let bootable_keeper_names config =
  bootstrap_candidate_keeper_names config
  |> List.filter (fun name ->
       Result.is_ok (profile_defaults_result_for_config config name))

let autoboot_excluded_keeper_reasons config =
  configured_keeper_names config
  |> List.filter_map (fun name ->
       match autoboot_exclusion_reason config name with
       | Some reason -> Some { keeper_name = name; reason }
       | None -> None)

(** Apply a TOML profile default to a runtime meta value.
    [Some v] from TOML overrides; [None] keeps the current runtime value. *)
let apply_default opt current = match opt with Some v -> v | None -> current

(** Same as [apply_default] but both TOML and meta are option-typed. *)

let profile_defaults_boot_error ~keeper_name error =
  boot_meta_error ~config_error:error Config_invalid
    (Printf.sprintf
       "invalid keeper profile for keeper %s: %s"
       keeper_name
       (keeper_toml_load_error_to_string error))

let sandbox_profile_required_boot_error ~keeper_name ~manifest_path =
  let manifest_hint =
    match manifest_path with
    | Some path -> Printf.sprintf " (loaded from %s)" path
    | None -> ""
  in
  let msg =
    Printf.sprintf
      "keeper %s rejected: sandbox_profile is required (allowed: %s)%s. \
       Add e.g. `sandbox_profile = \"docker\"` to the keeper TOML."
      keeper_name
      (String.concat ", " Keeper_types_profile.valid_sandbox_profile_strings)
      manifest_hint
  in
  Log.Keeper.warn "%s" msg;
  boot_meta_error Sandbox_profile_required msg

(* #37523: the image rule itself lives in
   [Keeper_meta_contract.missing_required_sandbox_image_error] so boot and
   keeper-up refuse the same shapes with the same words. *)
let sandbox_image_required_boot_error ~keeper_name sandbox_profile defaults =
  match
    missing_required_sandbox_image_error ~keeper_name sandbox_profile defaults
  with
  | None -> None
  | Some msg ->
    Log.Keeper.warn "%s" msg;
    Some (boot_meta_error Sandbox_image_required msg)

let drift_if label changed =
  if changed then Some label else None

let keeper_meta_persistent_drift_categories
    ~(current : keeper_meta)
    ~(target : keeper_meta) =
  List.filter_map Fun.id
    [
      drift_if "instructions"
        (not
           (Keeper_runtime_instructions.text_equal
              current.instructions target.instructions));
    ]

let keeper_meta_overlay_drift_categories
    ~(current : keeper_meta)
    ~(target : keeper_meta) =
  List.filter_map Fun.id
    [
      drift_if "activation_mode"
        (current.activation_mode <> target.activation_mode);
      drift_if "mention_targets"
        (current.mention_targets <> target.mention_targets);
      drift_if "board_interests"
        (current.board_interests <> target.board_interests);
      drift_if "sandbox_profile"
        (current.sandbox_profile <> target.sandbox_profile);
      drift_if "sandbox_image" (current.sandbox_image <> target.sandbox_image);
      drift_if "network_mode" (current.network_mode <> target.network_mode);
      drift_if "telemetry_feedback_enabled"
        (current.telemetry_feedback_enabled <> target.telemetry_feedback_enabled);
      drift_if "telemetry_feedback_window_hours"
        (current.telemetry_feedback_window_hours
         <> target.telemetry_feedback_window_hours);
      drift_if "always_allow"
        (current.always_allow <> target.always_allow);
      drift_if "voice_always_allow"
        (current.voice_always_allow <> target.voice_always_allow);
      drift_if "masc_tools_enabled"
        (current.masc_tools_enabled <> target.masc_tools_enabled);
    ]

let emit_keeper_meta_overlay_drift ~keeper_name categories =
  match categories with
  | [] -> ()
  | cats ->
    Log.Keeper.debug
      "ensure_keeper_meta: overlaying TOML-only [%s] for %s without writing \
       runtime meta JSON"
      (String.concat "," cats)
      keeper_name;
    List.iter
      (fun field ->
         Otel_metric_store.inc_counter
           Keeper_metrics.(to_string KeeperMetaOverlayDrift)
           ~labels:[("keeper", keeper_name); ("field", field)]
           ())
      cats

(* What one reading of a keeper's stored meta and of its declaration says. *)
type declared_meta =
  | In_step of keeper_profile_defaults * keeper_meta
      (** The stored meta says what the declaration says. The meta here carries
          the fields only the declaration holds. *)
  | Out_of_step of
      { defaults : keeper_profile_defaults
      ; target : keeper_meta
      ; categories : string list
      ; overlay_categories : string list
      }
      (** The stored meta differs in [categories]; [target] is what it should
          hold. [overlay_categories] are the fields it never holds. *)

(* Reads and compares, and writes no file, so a pool worker can do it. The
   overlay of a keeper in step is counted here. One out of step may be read
   once more before it is written, so its overlay is counted by the write. *)
let read_declared_meta config name =
  match read_meta config name with
  | Ok (Some meta) ->
    (
    (* Re-sync ALL declarative keeper fields from profile/env defaults on bootstrap.
       Persisted meta may have stale values from a previous session;
       Keeper config plus explicit env overrides are the source of truth.
       What each field takes when its key is absent is [declared_or_live]'s
       answer for the optional ones. *)
    let defaults_result =
      profile_defaults_result_for_config config meta.name
    in
    match defaults_result with
    | Error error ->
        Error (profile_defaults_boot_error ~keeper_name:meta.name error)
    | Ok defaults ->
    (* --- Keeper instructions --- *)
    let target_instructions = apply_default defaults.instructions meta.instructions in

    (* --- Policy --- *)
    let target_activation_mode =
      apply_default defaults.activation_mode meta.activation_mode in
    let target_mention_targets =
      match defaults.mention_targets with [] -> meta.mention_targets | xs -> xs in
    let target_board_interests = defaults.board_interests in
    (* Defense-in-depth (#11080 sibling): keeper sandbox_profile MUST be
       declared. The behaviour before #32078 fell through to a default that
       named host execution, so an operator who forgot the key got no
       isolation and no error. There is no such default now, and no host arm
       to fall through to; this rejects at reconcile time so the keeper
       visibly fails to boot rather than booting on a profile nobody
       chose.

       Every Keeper must declare a TOML sandbox profile. The
       [Keeper_types_profile.default_sandbox_profile] constant is left
       in place because other read paths (JSON parser, env override,
       turn_up_args) still need a value when reading already-persisted
       meta. *)
    let target_sandbox_profile_result =
      match defaults.sandbox_profile with
      | Some sp -> Ok sp
      | None ->
        Error
          (sandbox_profile_required_boot_error
             ~keeper_name:meta.name
             ~manifest_path:defaults.manifest_path)
    in
    (match target_sandbox_profile_result with
     | Error e -> Error e
     | Ok target_sandbox_profile ->
    match
      sandbox_image_required_boot_error ~keeper_name:meta.name
        target_sandbox_profile defaults
    with
    | Some e -> Error e
    | None ->
    let target_sandbox_image =
      declared_or_live defaults defaults.sandbox_image meta.sandbox_image in
    let target_network_mode =
      apply_default defaults.network_mode
        (Keeper_types_profile.default_network_mode_for_profile target_sandbox_profile) in

    (* --- Telemetry Feedback --- *)
    let target_tf_enabled =
      declared_or_live defaults defaults.telemetry_feedback_enabled meta.telemetry_feedback_enabled in
    let target_tf_window =
      declared_or_live defaults defaults.telemetry_feedback_window_hours meta.telemetry_feedback_window_hours in

    (* --- Always Approve --- *)
    let target_always_allow =
      declared_or_live defaults defaults.always_allow meta.always_allow
    in
    let target_voice_always_allow =
      declared_or_live defaults defaults.voice_always_allow meta.voice_always_allow
    in
    let target_masc_tools_enabled =
      declared_or_live defaults defaults.masc_tools_enabled meta.masc_tools_enabled
    in
    let overlayed =
      { meta with
        instructions = target_instructions;
        activation_mode = target_activation_mode;
        mention_targets = target_mention_targets;
        board_interests = target_board_interests;
        sandbox_profile = target_sandbox_profile;
        sandbox_image = target_sandbox_image;
        docker_limits = Keeper_meta_contract.docker_limits_for
            ~sandbox_profile:target_sandbox_profile defaults;
        network_mode = target_network_mode;
        telemetry_feedback_enabled = target_tf_enabled;
        telemetry_feedback_window_hours = target_tf_window;
        always_allow = target_always_allow;
        voice_always_allow = target_voice_always_allow;
        masc_tools_enabled = target_masc_tools_enabled;
      }
    in
    (* Keep the runtime snapshot honest as well as the live overlay for fields
       that are actually emitted by [meta_to_json].  TOML-only config fields
       (sandbox policy, cadence, etc.) remain overlay-only; if
       they triggered writes here, [meta_to_json]/scrub would drop them from disk
       and the next reconcile tick would see the same drift again. *)
    let overlay_cats =
      keeper_meta_overlay_drift_categories
        ~current:meta
        ~target:overlayed
    in
    (* Keep the runtime snapshot honest as well as the live overlay. *)
    let cats =
      keeper_meta_persistent_drift_categories
        ~current:meta
        ~target:overlayed
    in
    if cats <> []
    then
      Ok
        (Out_of_step
           { defaults
           ; target = overlayed
           ; categories = cats
           ; overlay_categories = overlay_cats
           })
    else (
      emit_keeper_meta_overlay_drift ~keeper_name:meta.name overlay_cats;
      Ok (In_step (defaults, overlayed)))))
  | Ok None ->
    Log.Keeper.warn
      "ensure_keeper_meta: no persistent meta for %s — run keeper_up to initialize" name;
    Error
      (boot_meta_error Missing_meta
         (Printf.sprintf
            "no persistent meta for %s — run keeper_up to initialize"
            name))
  | Error msg -> Error (boot_meta_error Meta_read_error msg)

let write_declared_meta
    (config : Workspace.config)
    ~defaults
    ~(target : keeper_meta)
    ~overlay_categories
    categories
  =
  emit_keeper_meta_overlay_drift ~keeper_name:target.name overlay_categories;
  Log.Keeper.info
    "ensure_keeper_meta: re-syncing [%s] for %s"
    (String.concat "," categories)
    target.name;
  let updated_at = now_iso () in
  let effective_updated = { target with updated_at } in
  let persisted_updated = effective_updated in
  match
    Keeper_owner_registry.apply_meta
      ~base_path:config.base_path
      ~keeper_name:persisted_updated.name
      (Keeper_owner_reducer.Update_profile
         { instructions = persisted_updated.instructions
         ; sandbox_profile = persisted_updated.sandbox_profile
         ; sandbox_image = persisted_updated.sandbox_image
         ; microvm_backend = persisted_updated.microvm_backend
         ; microvm_memory = persisted_updated.microvm_memory
         ; microvm_cpus = persisted_updated.microvm_cpus
         ; docker_limits = persisted_updated.docker_limits
         ; network_mode = persisted_updated.network_mode
         ; mention_targets = persisted_updated.mention_targets
         ; board_interests = persisted_updated.board_interests
         ; max_context_override = persisted_updated.max_context_override
         ; activation_mode = persisted_updated.activation_mode
         ; telemetry_feedback_enabled = persisted_updated.telemetry_feedback_enabled
         ; telemetry_feedback_window_hours =
             persisted_updated.telemetry_feedback_window_hours
         ; always_allow = persisted_updated.always_allow
         ; voice_always_allow = persisted_updated.voice_always_allow
         ; masc_tools_enabled = persisted_updated.masc_tools_enabled
         ; updated_at = persisted_updated.updated_at
         })
  with
  | Ok (Some committed) ->
    Ok (defaults, committed)
  | Ok None ->
    Error
      (boot_meta_error
         Meta_read_error
         (Printf.sprintf
            "ensure_keeper_meta: owner metadata disappeared for %s"
            effective_updated.name))
  | Error error ->
    let detail = Keeper_owner_registry.command_error_to_string error in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string WriteMetaFailures)
      ~labels:[("keeper", effective_updated.name); ("phase", "ensure_meta_resync")]
      ();
    Log.Keeper.warn "ensure_keeper_meta: owner re-sync failed: %s" detail;
    Error (boot_meta_error Meta_read_error detail)

(* The profile defaults travel with the meta so the boot path can make the
   effective meta from the same read of the keeper TOML that produced it. *)
let ensure_keeper_meta_and_defaults config name =
  match read_declared_meta config name with
  | Error error -> Error error
  | Ok (In_step (defaults, meta)) -> Ok (defaults, meta)
  | Ok (Out_of_step { defaults; target; categories; overlay_categories }) ->
    write_declared_meta config ~defaults ~target ~overlay_categories categories

(* Also the running-keeper TOML re-sync in the supervisor sweep, which is why
   the image is not judged here: a running keeper's config re-sync must not
   stop on a catalog change. The boot path judges it, below. *)
let ensure_keeper_meta_with_cause config name =
  Result.map snd (ensure_keeper_meta_and_defaults config name)

(* A keeper whose container would start from a name this host cannot
   resolve does not boot, the same place a missing name is refused (#37523).
   Booting it anyway made every wake fail on the same refusal.

   The store is a property of the effective meta ([microvm_backend] is not in
   durable meta), and the turn resolves on the effective meta, so boot does
   too. A keeper whose effective meta cannot be made at all (a microvm with
   no runtime on this host, a remote_ssh with no endpoint) never runs a turn;
   the supervisor's reconcile of a keeper with meta already refuses to boot
   it, and so does this. *)
let multi_account_keeper_error ~keeper_name (defaults : keeper_profile_defaults) =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper -> Ok ()
  | Runtime_account_access.Owner_disabled _ ->
    Error
      (boot_meta_error Config_invalid
         (Printf.sprintf "person keeper %s owner is disabled in authz.jsonl" keeper_name))
  | Runtime_account_access.Unregistered_keeper ->
    Error
      (boot_meta_error Config_invalid
         (Printf.sprintf "keeper %s is not registered in authz.jsonl" keeper_name))
  | Runtime_account_access.Authz_uncertain ->
    Error
      (boot_meta_error Config_invalid
         (Printf.sprintf
            "keeper %s cannot boot while multi-account authorization zone is uncertain"
            keeper_name))
  | Runtime_account_access.Active_person_keeper _ ->
    if defaults.masc_tools_enabled = Some true
    then
      Error
        (boot_meta_error Config_invalid
           (Printf.sprintf
              "person keeper %s cannot enable tools.masc_enabled"
              keeper_name))
    else
      (match defaults.native_tool_posture with
       | Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) ->
         Error
           (boot_meta_error Config_invalid
              (Printf.sprintf
                 "person keeper %s must keep tools.native = \"none\""
                 keeper_name))
       | None | Some Runtime_native_tools.Native_none -> Ok ())

let admit_boot_meta config ((defaults, meta) : keeper_profile_defaults * keeper_meta) =
  match multi_account_keeper_error ~keeper_name:meta.name defaults with
  | Error _ as err -> err
  | Ok () ->
  match effective_meta_of_profile_defaults defaults meta with
  | Error detail ->
    Error (boot_meta_error Config_invalid detail)
  | Ok effective ->
    (match
       Keeper_sandbox_image_admission.boot_refusal
         ~base_path:config.Workspace.base_path effective
     with
     | None -> Ok meta
     | Some error ->
       let msg =
         Printf.sprintf "keeper %s rejected: %s" meta.name
           (Keeper_sandbox_image_resolver.error_to_string error)
       in
       Error (boot_meta_error Sandbox_image_unresolved msg))

(* The materialization path has no meta yet, so [admit_boot_meta] cannot judge
   it; [declarative_materialization_args] hands keeper up the same TOML these
   defaults were read from, and keeper up resolves the declared image before
   any preflight. Judge it here with the same store rule so the refusal is
   recorded with its typed cause instead of arriving as keeper up's tool body
   wrapped in [Materialization_failed]. *)
let admit_declarative_boot_image config name (defaults : keeper_profile_defaults) =
  let module Sandbox = Keeper_types_profile_sandbox in
  let refusal_of_resolution resolution =
    match resolution with
    | Ok (_ : Keeper_sandbox_image_catalog.pinned) -> None
    | Error error ->
      let msg =
        Printf.sprintf "keeper %s rejected: %s" name
          (Keeper_sandbox_image_resolver.error_to_string error)
      in
      Some (boot_meta_error Sandbox_image_unresolved msg)
  in
  match defaults.sandbox_profile with
  | None | Some Sandbox.Remote_ssh -> None
  | Some Sandbox.Docker ->
    refusal_of_resolution
      (Keeper_sandbox_image_resolver.resolve_in_workspace
         ~base_path:config.Workspace.base_path
         ~store:Keeper_sandbox_image_catalog.Docker_daemon
         defaults.sandbox_image)
  | Some Sandbox.Micro_vm -> (
    match microvm_backend_of_profile_defaults defaults with
    | None ->
      refusal_of_resolution
        (Error
           (Keeper_sandbox_image_resolver.No_image_store
              { keeper = name; sandbox_profile = Sandbox.Micro_vm }))
    | Some backend ->
      refusal_of_resolution
        (Keeper_sandbox_image_resolver.resolve_in_workspace
           ~base_path:config.Workspace.base_path
           ~store:(Keeper_sandbox_image_catalog.Microvm backend)
           defaults.sandbox_image))

let ensure_keeper_meta config name =
  match ensure_keeper_meta_with_cause config name with
  | Ok meta -> Ok meta
  | Error err -> Error err.message

let declarative_materialization_args name _defaults =
  `Assoc [ "name", `String name ]

let declarative_materialization_defaults config name =
  match profile_defaults_result_for_config config name with
  | Error error -> Error (profile_defaults_boot_error ~keeper_name:name error)
  | Ok defaults -> (
      match multi_account_keeper_error ~keeper_name:name defaults with
      | Error _ as err -> err
      | Ok () ->
      match defaults.sandbox_profile with
      | Some sandbox_profile -> (
          match
            sandbox_image_required_boot_error ~keeper_name:name sandbox_profile
              defaults
          with
          | Some e -> Error e
          | None -> Ok defaults)
      | None ->
          Error
            (sandbox_profile_required_boot_error
               ~keeper_name:name
               ~manifest_path:defaults.manifest_path))

let materialization_failed_boot_error ~name ~toml_path ~body =
  boot_meta_error Materialization_failed
    (Printf.sprintf
       "failed to materialize declarative keeper %s from %s: %s"
       name toml_path body)

let materialized_reload_boot_error ~name ~toml_path (err : boot_meta_error) =
  boot_meta_error ?config_error:err.config_error err.cause
    (Printf.sprintf
       "materialized declarative keeper %s from %s but failed to reload meta: %s"
       name toml_path err.message)

(* #29610 reads a meta this binary cannot decode as absent and leaves the
   file in place for the operator — but this boot path then persists a fresh
   meta over that same file, which is how the 2026-08-29 schema cut zeroed
   nine keepers' counters with no copy left. Before re-materialising, move
   the unreadable file aside; parking failure never blocks recovery. *)
let park_unreadable_meta_before_rematerialization ?(now = Unix.time ()) config name =
  let path = Keeper_types_profile.keeper_meta_path config name in
  if Fs_compat.file_exists path
  then (
    try
      (* Reserve a fresh sibling atomically: rename may replace only our own
         empty reservation, never an earlier recovery copy from this second. *)
      let parked =
        Filename.temp_file
          ~temp_dir:(Filename.dirname path)
          (Printf.sprintf "%s.rejected-%d-" (Filename.basename path) (int_of_float now))
          ""
      in
      (match Sys.rename path parked with
       | () -> ()
       | exception (Sys_error _ as error) ->
         (try Sys.remove parked with Sys_error _ -> ());
         raise error);
      (* The Keeper left the stored metas, which name the Keepers the runtime
         document lists. A re-materialisation that fails leaves it out. *)
      Keeper_row_broadcast.roster_changed ();
      Log.Keeper.warn
        "parked unreadable keeper meta %s -> %s (counters preserved for operator recovery)"
        path
        parked
    with Sys_error detail ->
      Log.Keeper.error
        "could not park unreadable keeper meta %s before re-materialization: %s"
        path
        detail)
;;

module For_testing = struct
  let park_unreadable_meta_before_rematerialization ~now config name =
    park_unreadable_meta_before_rematerialization ~now config name
end

(* The periodic sweep and a just-saved declaration can arrive together.
   The mutex is in memory, outside the manifest and intake locks. The second
   reader must see the first one's metadata before deciding to materialize. *)
let with_boot_lock config name =
  File_lock_eio.with_mutex (keeper_meta_path config name ^ ".autoboot")

let load_boot_meta_locked ?saved_sha256 (ctx : _ context) name
    : (boot_meta_resolution, string) result =
  let result =
    match ensure_keeper_meta_and_defaults ctx.config name with
    | Ok resolved ->
      Result.map
        (fun meta -> { meta; materialized = false })
        (admit_boot_meta ctx.config resolved)
    | Error ({ cause = Missing_meta; _ } as original_error) -> (
        match keeper_toml_path_opt_for_config ctx.config name with
        | None -> Error original_error
        | Some toml_path -> (
            Log.Keeper.info
              "bootstrapping declarative keeper %s from %s"
              name toml_path;
            if Option.is_none saved_sha256 then
              park_unreadable_meta_before_rematerialization ctx.config name;
            match declarative_materialization_defaults ctx.config name with
            | Error err -> Error err
            | Ok defaults -> (
              match admit_declarative_boot_image ctx.config name defaults with
              | Some refusal -> Error refusal
              | None ->
              let result =
                match saved_sha256 with
                | Some sha256 -> Keeper_turn_up.start_declaration ctx ~name ~sha256
                | None ->
                  Keeper_turn.handle_keeper_up ctx
                    (declarative_materialization_args name defaults)
              in
            if not (tool_result_success result) then
              Error
                (materialization_failed_boot_error
                   ~name
                   ~toml_path
                   ~body:(tool_result_body result))
            else
              match read_meta ctx.config name with
              | Ok None ->
                  Error
                    (boot_meta_error Missing_meta
                       (Printf.sprintf
                          "materialized declarative keeper %s from %s but no meta was written"
                          name toml_path))
              | Error msg ->
                  Error
                    (boot_meta_error Meta_read_error
                       (Printf.sprintf
                          "materialized declarative keeper %s from %s but failed to reload meta: %s"
                          name toml_path msg))
              | Ok (Some _) -> (
                  match ensure_keeper_meta_and_defaults ctx.config name with
                  | Ok resolved ->
                    Result.map
                      (fun meta -> { meta; materialized = true })
                      (admit_boot_meta ctx.config resolved)
                  | Error msg ->
                      Error (materialized_reload_boot_error ~name ~toml_path msg)))))
    | Error
        ({ cause =
             ( Meta_read_error
             | Config_invalid
             | Sandbox_profile_required
             | Sandbox_image_required
             | Sandbox_image_unresolved
             | Materialization_failed )
         ; _
         } as original_error) -> Error original_error
  in
  remember_boot_meta_result ctx.config name result

let load_or_materialize_boot_meta (ctx : _ context) name =
  with_boot_lock ctx.config name (fun () -> load_boot_meta_locked ctx name)

let saved_declaration_allows_start ~base_path ~name ~sha256 =
  match load_declarative_materialization_defaults_or_merged ~base_path ~name ~toml_edits:[] with
  | Error error ->
    Log.Keeper.warn ~keeper_name:name "cannot read the new Keeper's declaration: %s"
      (keeper_toml_load_error_to_string error);
    false
  | Ok { manifest_snapshot = Declarative_manifest_missing; _ } -> false
  | Ok { manifest_snapshot = Declarative_manifest_present saved; profile_defaults } ->
    String.equal saved.sha256 sha256
    && Option.is_none (autoboot_exclusion_reason_of_reads ~meta:None ~profile:(Ok profile_defaults))

(* After a deletion the process may keep an empty Owner for this name. *)
let can_create_owner_meta ~base_path ~name =
  match Keeper_owner_registry.get ~base_path ~keeper_name:name with
  | Ok owner ->
    let projection = Keeper_owner.projection owner in
    Option.is_none projection.meta && not projection.stopping
    && not (Keeper_owner.meta_write_unsettled owner)
    && Option.is_none (Keeper_owner.shutdown_operation_id owner)
  | Error (Owner_not_found _) -> true
  | Error (Inventory_not_installed _ | Inventory_stopping
           | Owner_unavailable _ | Owner_initialization_failed _) -> false

let start_new_operator (ctx : _ context) ~name ~sha256 =
  let config = ctx.config in
  let base_path = config.base_path in
  match Runtime_account_access.engine_keeper_admission name with
  | Runtime_account_access.Unregistered_keeper | Owner_disabled _
  | Authz_uncertain | Active_person_keeper _ -> ()
  | Registered_operator_keeper ->
    if can_create_owner_meta ~base_path ~name then
      match read_meta_presence config name with
      | Error detail ->
        Log.Keeper.warn ~keeper_name:name "cannot check the new Keeper's metadata: %s" detail
      | Ok (Meta_present _ | Meta_not_current _) -> ()
      | Ok Meta_absent ->
        if not (Keeper_registry.is_registered ~base_path name)
           && Option.is_none (Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name:name)
           && saved_declaration_allows_start ~base_path ~name ~sha256
        then
          match load_boot_meta_locked ~saved_sha256:sha256 ctx name with
          | Ok _ -> ()
          | Error detail ->
            (* An explicit start can win while this visit is in preflight. *)
            match Keeper_registry.get ~base_path name with
            | Some _ -> clear_boot_meta_failure ~base_path ~name
            | None ->
              Log.Keeper.warn ~keeper_name:name "could not start the saved declaration: %s" detail

let start_created_keeper (ctx : _ context) ~name ~sha256 =
  let base_path = ctx.config.base_path in
  (* The route can already take writes while the server's first roster scan
     is still running. Use its startup policy without waiting for a sweep. *)
  try
    with_boot_lock ctx.config name (fun () ->
      match Runtime_startup_state.get () with
      | Setup_required _ | Not_initialized -> ()
      | Available ->
        if (Server_startup_state.snapshot ()).state_ready
           && Env_config.KeeperBootstrap.enabled ()
        then start_new_operator ctx ~name ~sha256)
  with exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    (* The declaration is durable. The client needs its write receipt even
       if boot fails, and the roster needs the reason it failed. *)
    let error = Printexc.to_string exn in
    record_boot_meta_failure ~base_path ~name ~cause:Materialization_failed ~config_error:None ~error;
    Log.Keeper.error ~keeper_name:name "start after saving the declaration raised: %s" error

(* The running keepers a sweep keeps in step with their TOML. One that is no
   longer admitted is stopped here instead.

   Enumerate every phase so the compiler flags any new variant added to
   [Keeper_state_machine.phase]. TOML hot-reload reconciles every Running
   keeper, including one whose turns or heartbeats are failing: a failing
   keeper keeps running turns, and the TOML edit may be the fix for the
   failure. The other phases skip (a Stopped/Crashed keeper has no in-memory
   meta to update; Offline / Paused / Draining / Restarting are all transient
   or paused states). *)
let running_keepers_to_sync ~base_path =
  Keeper_registry.all ~base_path ()
  |> List.filter_map (fun (entry : Keeper_registry.registry_entry) ->
    match Runtime_account_access.engine_keeper_admission entry.name with
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Unregistered_keeper
    | Runtime_account_access.Authz_uncertain ->
      Keeper_keepalive.stop_keepalive ~base_path entry.name;
      None
    | Runtime_account_access.Registered_operator_keeper
    | Runtime_account_access.Active_person_keeper _ ->
      (match entry.phase with
       | Keeper_state_machine.Running -> Some entry.name
       | Keeper_state_machine.Offline
       | Keeper_state_machine.Draining
       | Keeper_state_machine.Paused
       | Keeper_state_machine.Stopped
       | Keeper_state_machine.Crashed
       | Keeper_state_machine.Restarting -> None))
;;

(* Almost every keeper is in step on almost every sweep, and two files of each
   have to be asked to know, so the fleet is read in one pool job. A keeper
   that is out of step is read again here before it is written: its owner may
   have written it while the job ran. One that stopped running meanwhile is
   the boot path's, which records its own result. A read or a write that
   raises is that keeper's failure and leaves the others their turn. *)
let sync_running_declarations (config : Workspace.config) names =
  let own_failure step name =
    match step config name with
    | answer -> answer
    | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as stop) ->
      raise stop
    | exception exn -> Error (boot_meta_error Meta_read_error (Printexc.to_string exn))
  in
  let read =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      List.map (fun name -> name, own_failure read_declared_meta name) names)
  in
  List.iter
    (fun (name, declared) ->
       if Keeper_registry.is_running ~base_path:config.base_path name
       then (
         let result =
           match declared with
           | Ok (In_step (_, meta)) -> Ok meta
           | Error error -> Error error
           | Ok (Out_of_step _) -> own_failure ensure_keeper_meta_with_cause name
         in
         match remember_boot_meta_result config name result with
         | Ok (_ : keeper_meta) -> ()
         | Error detail -> Log.Keeper.warn "TOML reconcile failed for %s: %s" name detail))
    read
;;

(** Start the supervisor sweep Pulse loop.
    Runs alongside server-owned autoboot, scanning for zombie fibers and
    restarting them with exponential backoff. *)
type supervisor_sweep_slot =
  | Starting of Pulse.t
  | Running of { pulse : Pulse.t; last_pass : float option Atomic.t }

type supervisor_observation =
  | Not_registered
  | Launching
  | Sweeping of float option
  | Sweep_stopped of float option

let supervisor_sweeps : (string, supervisor_sweep_slot) Hashtbl.t =
  Hashtbl.create 4
let supervisor_sweeps_mu = Eio.Mutex.create ()

let with_sweeps_ro f = Eio_guard.with_mutex_ro supervisor_sweeps_mu f
let with_sweeps_rw f = Eio_guard.with_mutex supervisor_sweeps_mu f

let supervisor_observation ~base_path =
  with_sweeps_ro (fun () ->
    match Hashtbl.find_opt supervisor_sweeps base_path with
    | Some (Starting _) -> Launching
    | Some (Running { pulse; last_pass }) ->
      let at = Atomic.get last_pass in
      if Pulse.is_alive pulse then Sweeping at else Sweep_stopped at
    | None -> Not_registered)
;;

let supervisor_sweep_running base_path =
  match supervisor_observation ~base_path with
  | Launching | Sweeping _ -> true
  | Not_registered | Sweep_stopped _ -> false
;;

let stop_supervisor_sweep base_path =
  with_sweeps_rw (fun () ->
    match Hashtbl.find_opt supervisor_sweeps base_path with
    | Some (Starting pulse | Running { pulse; _ }) ->
      Pulse.shutdown pulse;
      Hashtbl.remove supervisor_sweeps base_path
    | None -> ())

let start_supervisor_sweep ctx =
  let base_path = ctx.config.base_path in
  if supervisor_sweep_running base_path then ()
  else begin
    let load_or_materialize_keeper_meta ctx name =
      match load_or_materialize_boot_meta ctx name with
      | Ok { meta; _ } -> Ok (Some meta)
      | Error err -> Error err
    in
    let last_pass = Atomic.make None in
    let consumer : (module Pulse.Consumer) =
      (module struct
        let name = "keeper-supervisor-sweep"
        let should_act _beat = true
        let on_beat _beat =
          (try
            Keeper_registry.all ~base_path ()
            |> List.iter (fun (entry : Keeper_registry.registry_entry) ->
              match Runtime_account_access.engine_keeper_admission entry.name with
              | Runtime_account_access.Registered_operator_keeper
              | Runtime_account_access.Active_person_keeper _ -> ()
              | Runtime_account_access.Owner_disabled _
              | Runtime_account_access.Unregistered_keeper
              | Runtime_account_access.Authz_uncertain ->
                Keeper_keepalive.stop_keepalive ~base_path entry.name)
           with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
             Log.Keeper.error "supervisor admission stop failed: %s"
               (Printexc.to_string exn));
          (try
             Keeper_supervisor.sweep_and_recover
               ~load_or_materialize_keeper_meta
               ctx
           with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
             Otel_metric_store.inc_counter
               Keeper_metrics.(to_string SupervisorSweepFailures)
               ~labels:[("origin", "keeper_runtime")]
               ();
             Log.Keeper.error "supervisor sweep failed: %s"
               (Printexc.to_string exn));
          (* TOML hot-reload: re-sync declarative fields for running keepers.
             Runs after sweep_and_recover so TOML edits take effect within
             one sweep cycle (~30s) without server restart. *)
          (try
             running_keepers_to_sync ~base_path
             |> sync_running_declarations ctx.config
           with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
             Otel_metric_store.inc_counter
               Keeper_metrics.(to_string TomlReconcileSweepFailures)
               ~labels:[("origin", "keeper_runtime")]
               ();
             Log.Keeper.error "TOML reconcile sweep failed: %s"
               (Printexc.to_string exn));
          (* #10125: advance the supervisor liveness gauge after a
             completed beat.  Stale gauge (now - last > 2 × interval)
             tells operators the sweep stopped. *)
          let at = Time_compat.now () in
          Atomic.set last_pass (Some at);
          Otel_metric_store.set_gauge
            Keeper_metrics.(to_string SupervisorLastSweepUnixtime)
            ~labels:[ ("base_path", base_path) ]
            at;
          Ok ()
      end)
    in
    let sweep_sec = Env_config_keeper.KeeperSupervisor.sweep_interval_sec () in
    let p = Pulse.create
      ~clock:ctx.clock
      ~rhythm:{ Pulse.base_s = sweep_sec;
                 min_s = sweep_sec;
                 max_s = sweep_sec;
                 quiet = (0, 0) }
      ~consumers:[consumer]
    in
    let protect_cancel f =
      match Eio_guard.execution_context () with
      | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
      | Eio_guard.Non_eio -> f ()
    in
    let claimed =
      with_sweeps_rw (fun () ->
        match Hashtbl.find_opt supervisor_sweeps base_path with
        | Some (Starting _) -> false
        | Some (Running { pulse; _ }) when Pulse.is_alive pulse -> false
        | Some (Running _) | None ->
          Hashtbl.replace supervisor_sweeps base_path (Starting p);
          true)
    in
    if claimed then begin
      (* The sweep is owned by the context that constructed it. Detached
         lifecycle workers use [Keeper_process_switch]; this context-bound
         producer must not silently substitute one switch authority for the
         other. *)
      (match Pulse.run ~sw:ctx.sw p with
       | () -> ()
       | exception exn ->
         let bt = Printexc.get_raw_backtrace () in
         protect_cancel (fun () ->
           with_sweeps_rw (fun () ->
             match Hashtbl.find_opt supervisor_sweeps base_path with
             | Some (Starting cur) when cur == p ->
               Hashtbl.remove supervisor_sweeps base_path
             | Some (Starting _) | Some (Running _) | None -> ());
           Pulse.shutdown p);
         Printexc.raise_with_backtrace exn bt);
      let still_owned =
        with_sweeps_rw (fun () ->
          match Hashtbl.find_opt supervisor_sweeps base_path with
          | Some (Starting cur) when cur == p ->
            Hashtbl.replace supervisor_sweeps base_path (Running { pulse = p; last_pass });
            true
          | Some (Starting _) | Some (Running _) | None -> false)
      in
      if not still_owned then Pulse.shutdown p
      else begin
        (* #10125: counter increments once per actual Pulse start.
           After a server restart, if this stays at 0 the supervisor
           never came up — operators alert on absence of advancement. *)
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string SupervisorSweepStarts)
          ~labels:[ ("base_path", base_path) ]
          ();
        (* The last-sweep metric is only updated by a completed beat. *)
        Log.Keeper.info "keeper supervisor sweep started (interval %.0fs)" sweep_sec
      end
    end
  end

let stop_keepalive ?base_path name =
  Keeper_keepalive.stop_keepalive ?base_path name

let reset_test_state base_path =
  stop_supervisor_sweep base_path;
  clear_boot_meta_failures_for_base_path base_path
