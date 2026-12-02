(** Keeper_runtime — keeper reconciliation and keepalive bootstrap.
    Runtime-only mutable state stays behind keeper runtime/execution modules. *)

open Keeper_types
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
  with_boot_meta_failures_lock (fun () ->
      Hashtbl.replace boot_meta_failures
        (boot_meta_failure_key ~base_path ~name)
        failure)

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

let remember_boot_meta_result ctx name result =
  let base_path = ctx.config.base_path in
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

let autoboot_exclusion_reason_opt_to_yojson = function
  | Some reason -> autoboot_exclusion_reason_to_yojson reason
  | None -> `Null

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
  | Some meta, Ok defaults ->
    (match defaults.activation_mode with
     | Some (Keeper_activation_mode.On_demand | Autonomous) -> None
     | Some Keeper_activation_mode.Manual -> Some Declarative_autoboot_disabled
     | None ->
       if Keeper_activation_mode.restore_owner meta.activation_mode
       then None
       else Some Autoboot_disabled)
  | None, Ok defaults ->
    (match defaults.activation_mode with
     | Some Keeper_activation_mode.Manual -> Some Declarative_autoboot_disabled
     | Some (Keeper_activation_mode.On_demand | Autonomous) | None -> None)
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
let apply_default_opt opt current = match opt with Some _ -> opt | None -> current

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

let effective_declarative_runtime_id
    (_defaults : Keeper_types_profile.keeper_profile_defaults)
    (meta : keeper_meta) =
  (* The keeper's runtime is assigned in runtime.toml,
     not in [defaults].  Delegate to {!Keeper_meta_contract.runtime_id_of_meta}
     (the dispatcher) so the declare/status view and the wire share ONE source
     by construction — divergence is structurally impossible, not convention-
     enforced (prevents the reconcile re-sync storm, cf. #10061).  [_defaults]
     is retained in the signature for caller call-sites but no longer carries a
     runtime selection. *)
  runtime_id_of_meta meta

let drift_if label changed =
  if changed then Some label else None

let keeper_meta_persistent_drift_categories
    ~(defaults : Keeper_types_profile.keeper_profile_defaults)
    ~(current : keeper_meta)
    ~(target : keeper_meta) =
  List.filter_map Fun.id
    [
      drift_if "instructions"
        (not
           (Keeper_runtime_instructions.text_equal
              current.instructions target.instructions));
      drift_if "agent_core_env" (current.agent_core_env <> target.agent_core_env);
    ]

let keeper_meta_overlay_drift_categories
    ~(defaults : Keeper_types_profile.keeper_profile_defaults)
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

(* The profile defaults travel with the meta so the boot path can make the
   effective meta from the same read of the keeper TOML that produced it. *)
let ensure_keeper_meta_and_defaults config name =
  match read_meta config name with
  | Ok (Some meta) ->
    (
    (* Re-sync ALL declarative keeper fields from profile/env defaults on bootstrap.
       Persisted meta may have stale values from a previous session;
       Keeper config plus explicit env overrides are the source of truth.
       Fields where TOML has [Some v] are overwritten; [None] keeps runtime value. *)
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
      apply_default_opt defaults.sandbox_image meta.sandbox_image in
    let target_network_mode =
      apply_default defaults.network_mode
        (Keeper_types_profile.default_network_mode_for_profile target_sandbox_profile) in

    (* --- Telemetry Feedback --- *)
    let target_tf_enabled =
      apply_default_opt defaults.telemetry_feedback_enabled meta.telemetry_feedback_enabled in
    let target_tf_window =
      apply_default_opt defaults.telemetry_feedback_window_hours meta.telemetry_feedback_window_hours in

    (* --- Always Approve --- *)
    let target_always_allow =
      apply_default_opt defaults.always_allow meta.always_allow
    in
    let target_voice_always_allow =
      apply_default_opt defaults.voice_always_allow meta.voice_always_allow
    in
    let target_masc_tools_enabled =
      apply_default_opt defaults.masc_tools_enabled meta.masc_tools_enabled
    in
    (* --- AGENT_CORE Env --- *)
    let target_agent_core_env =
      match defaults.agent_core_env with
      | [] -> meta.agent_core_env
      | env -> env
    in
    let overlayed =
      { meta with
        instructions = target_instructions;
        activation_mode = target_activation_mode;
        mention_targets = target_mention_targets;
        board_interests = target_board_interests;
        sandbox_profile = target_sandbox_profile;
        sandbox_image = target_sandbox_image;
        network_mode = target_network_mode;
        telemetry_feedback_enabled = target_tf_enabled;
        telemetry_feedback_window_hours = target_tf_window;
        always_allow = target_always_allow;
        voice_always_allow = target_voice_always_allow;
        masc_tools_enabled = target_masc_tools_enabled;
        agent_core_env = target_agent_core_env;
      }
    in
    (* Keep the runtime snapshot honest as well as the live overlay for fields
       that are actually emitted by [meta_to_json].  TOML-only config fields
       (sandbox policy, cadence, etc.) remain overlay-only; if
       they triggered writes here, [meta_to_json]/scrub would drop them from disk
       and the next reconcile tick would see the same drift again. *)
    let overlay_cats =
      keeper_meta_overlay_drift_categories
        ~defaults
        ~current:meta
        ~target:overlayed
    in
    emit_keeper_meta_overlay_drift ~keeper_name:meta.name overlay_cats;
    (* Keep the runtime snapshot honest as well as the live overlay. *)
    let cats =
      keeper_meta_persistent_drift_categories
        ~defaults
        ~current:meta
        ~target:overlayed
    in
    if cats <> [] then begin
      Log.Keeper.info
        "ensure_keeper_meta: re-syncing [%s] for %s"
        (String.concat "," cats)
        meta.name;
      let updated_at = now_iso () in
      let effective_updated = { overlayed with updated_at } in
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
             ; agent_core_env = persisted_updated.agent_core_env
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
    end
    else Ok (defaults, overlayed)))
  | Ok None ->
    Log.Keeper.warn
      "ensure_keeper_meta: no persistent meta for %s — run keeper_up to initialize" name;
    Error
      (boot_meta_error Missing_meta
         (Printf.sprintf
            "no persistent meta for %s — run keeper_up to initialize"
            name))
  | Error msg -> Error (boot_meta_error Meta_read_error msg)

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

let load_or_materialize_boot_meta (ctx : _ context) name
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
            park_unreadable_meta_before_rematerialization ctx.config name;
            match declarative_materialization_defaults ctx.config name with
            | Error err -> Error err
            | Ok defaults -> (
              match admit_declarative_boot_image ctx.config name defaults with
              | Some refusal -> Error refusal
              | None ->
              let result =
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
  remember_boot_meta_result ctx name result

(** Start the supervisor sweep Pulse loop.
    Runs alongside server-owned autoboot, scanning for zombie fibers and
    restarting them with exponential backoff. *)
type supervisor_sweep_slot =
  | Starting of Pulse.t
  | Running of Pulse.t

let supervisor_sweeps : (string, supervisor_sweep_slot) Hashtbl.t =
  Hashtbl.create 4
let supervisor_sweeps_mu = Eio.Mutex.create ()

let with_sweeps_ro f = Eio_guard.with_mutex_ro supervisor_sweeps_mu f
let with_sweeps_rw f = Eio_guard.with_mutex supervisor_sweeps_mu f

let supervisor_sweep_running base_path =
  with_sweeps_ro (fun () ->
    match Hashtbl.find_opt supervisor_sweeps base_path with
    | Some (Starting _) -> true
    | Some (Running pulse) -> Pulse.is_alive pulse
    | None -> false)

let stop_supervisor_sweep base_path =
  with_sweeps_rw (fun () ->
    match Hashtbl.find_opt supervisor_sweeps base_path with
    | Some (Starting pulse | Running pulse) ->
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
            Keeper_registry.all ~base_path ()
            |> List.iter (fun (entry : Keeper_registry.registry_entry) ->
              let active_admission =
                match Runtime_account_access.engine_keeper_admission entry.name with
                | Runtime_account_access.Registered_operator_keeper
                | Runtime_account_access.Active_person_keeper _ -> true
                | Runtime_account_access.Owner_disabled _
                | Runtime_account_access.Unregistered_keeper
                | Runtime_account_access.Authz_uncertain -> false
              in
              if not active_admission
              then Keeper_keepalive.stop_keepalive ~base_path entry.name
              else
              (* Enumerate every phase so the compiler flags any new
                 variant added to [Keeper_state_machine.phase]. TOML
                 hot-reload reconciles a Running keeper with no failure
                 observation; the other phases skip (a Stopped/Crashed
                 keeper has no in-memory meta to update; Offline / Paused /
                 Draining / Restarting are all transient or paused states).
                 A Running keeper whose turns or heartbeats are failing
                 skips too (RFC keeper-health-is-computed-not-stored 3.4;
                 its open question 3 asks whether this skip should stay).
                 A future phase (e.g. Migrating, Healing) would
                 silently skip reconcile under [_ -> ()] without a review
                 point. Same FSM Sparse Match anti-pattern as PR #14857. *)
              match entry.phase with
              | Keeper_state_machine.Running ->
                (match Keeper_registry.failure_observation entry with
                 | Keeper_registry.Failure_observed _ -> ()
                 | Keeper_registry.No_failure_observed ->
                  (match
                     remember_boot_meta_result
                       ctx
                       entry.name
                       (ensure_keeper_meta_with_cause ctx.config entry.name)
                   with
                   | Ok _ -> ()
                   | Error e ->
                       Log.Keeper.warn
                         "TOML reconcile failed for %s: %s"
                         entry.name
                         e))
              | Keeper_state_machine.Offline
              | Keeper_state_machine.Draining
              | Keeper_state_machine.Paused
              | Keeper_state_machine.Stopped
              | Keeper_state_machine.Crashed
              | Keeper_state_machine.Restarting -> ())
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
          Otel_metric_store.set_gauge
            Keeper_metrics.(to_string SupervisorLastSweepUnixtime)
            ~labels:[ ("base_path", base_path) ]
            (Unix.gettimeofday ());
          Ok ()
      end)
    in
    let sweep_sec = Runtime_params.get Runtime_settings.keeper_supervisor_sweep_sec in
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
        | Some (Running existing) when Pulse.is_alive existing -> false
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
            Hashtbl.replace supervisor_sweeps base_path (Running p);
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
        (* Initialize the liveness gauge to "now" so dashboards do not
           start at unixtime=0 (which would look infinitely stale).  The
           on_beat will overwrite this on every subsequent sweep. *)
        Otel_metric_store.set_gauge
          Keeper_metrics.(to_string SupervisorLastSweepUnixtime)
          ~labels:[ ("base_path", base_path) ]
          (Unix.gettimeofday ());
        Log.Keeper.info "keeper supervisor sweep started (interval %.0fs)" sweep_sec
      end
    end
  end

let stop_keepalive ?base_path name =
  Keeper_keepalive.stop_keepalive ?base_path name

let reset_test_state base_path =
  stop_supervisor_sweep base_path;
  clear_boot_meta_failures_for_base_path base_path
