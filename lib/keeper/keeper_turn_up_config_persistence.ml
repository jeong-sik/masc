open Keeper_meta_contract
open Keeper_types_profile

type outcome =
  { path : string
  ; created : bool
  ; revision : revision
  }

and revision =
  | Missing
  | Sha256 of string

type config_revision =
  { manifest : revision
  ; runtime_assignment : Runtime.keeper_assignment_revision
  }

type conflict =
  { expected : config_revision
  ; observed : config_revision
  }

type warning =
  | Runtime_config_parent_sync_unconfirmed of string
  | Lock_release_unconfirmed of string
  | Runtime_config_lock_release_unconfirmed of string
  | Group_config_lock_release_unconfirmed of string

type 'a receipt =
  { value : 'a
  ; warnings : warning list
  }

type reconciliation_observation =
  | Observed_revision of revision
  | Unreadable_manifest of string

type reconciliation =
  { path : string
  ; detail : string
  ; observed : reconciliation_observation
  }

type runtime_reconciliation =
  { path : string option
  ; detail : string
  }

type composite_reconciliation =
  { manifest : reconciliation option
  ; runtime_assignment : runtime_reconciliation option
  }

type error =
  | Io_error of string
  | Revision_conflict of conflict
  | Group_refused of Keeper_group_config.stored_group_error
  | Reconciliation_required of reconciliation
  | Composite_reconciliation_required of composite_reconciliation
  | Publication_exception of
      { path : string
      ; detail : string
      }

type 'a publication =
  | Commit of 'a
  | Commit_then_publish of warning list * (unit -> 'a)
  | Rollback of 'a

type declaration_error =
  | Invalid_keeper_name of string
  | Invalid_declaration of Keeper_types_profile.keeper_toml_load_error
  | Configuration_error of error

let revision_to_yojson = function
  | Missing -> `Assoc [ "state", `String "missing" ]
  | Sha256 value ->
    `Assoc [ "state", `String "sha256"; "value", `String value ]

let revision_of_yojson = function
  | `Assoc [ ("state", `String "missing") ] -> Ok Missing
  | `Assoc
      ([ ("state", `String "sha256"); ("value", `String value) ]
      | [ ("value", `String value); ("state", `String "sha256") ])
    when String_util.is_lowercase_sha256_hex value ->
    Ok (Sha256 value)
  | `Assoc fields ->
    (match List.assoc_opt "state" fields with
     | Some (`String "missing") ->
       Error "config_revision.manifest missing state has unexpected fields"
     | Some (`String "sha256") ->
       Error "config_revision.manifest sha256 state requires only a lowercase SHA-256 value"
     | Some (`String state) ->
       Error (Printf.sprintf "unsupported config_revision.manifest.state: %S" state)
     | Some _ -> Error "config_revision.manifest.state must be a string"
     | None -> Error "config_revision.manifest.state is required")
  | _ -> Error "config_revision.manifest must be an object"

let config_revision_to_yojson (revision : config_revision) =
  `Assoc
    [ "manifest", revision_to_yojson revision.manifest
    ; ( "runtime_assignment"
      , Runtime.keeper_assignment_revision_to_yojson revision.runtime_assignment )
    ]
;;

let config_revision_of_yojson = function
  | `Assoc fields when List.length fields = 2 ->
    let open Result.Syntax in
    let* manifest =
      match List.assoc_opt "manifest" fields with
      | Some value -> revision_of_yojson value
      | None -> Error "expected_config_revision.manifest is required"
    in
    let* runtime_assignment =
      match List.assoc_opt "runtime_assignment" fields with
      | Some value -> Runtime.keeper_assignment_revision_of_yojson value
      | None -> Error "expected_config_revision.runtime_assignment is required"
    in
    Ok ({ manifest; runtime_assignment } : config_revision)
  | `Assoc _ -> Error "expected_config_revision has unexpected fields"
  | _ -> Error "expected_config_revision must be an object"
;;

let revision_display = function
  | Missing -> "missing"
  | Sha256 value -> "sha256:" ^ value

let error_to_string = function
  | Io_error detail -> detail
  | Revision_conflict { expected; observed } ->
    Printf.sprintf
      "keeper config revision conflict (expected %s, observed %s)"
      (Yojson.Safe.to_string (config_revision_to_yojson expected))
      (Yojson.Safe.to_string (config_revision_to_yojson observed))
  | Group_refused error -> Keeper_group_config.stored_group_error_to_string error
  | Reconciliation_required { path; detail; observed } ->
    let observed =
      match observed with
      | Observed_revision revision -> revision_display revision
      | Unreadable_manifest error -> "unreadable:" ^ error
    in
    Printf.sprintf
      "keeper manifest requires reconciliation (path %s, observed %s): %s"
      path
      observed
      detail
  | Composite_reconciliation_required { manifest; runtime_assignment } ->
    let manifest_detail =
      match manifest with
      | None -> []
      | Some state ->
        [ Printf.sprintf "manifest path %s: %s" state.path state.detail ]
    in
    let runtime_detail =
      match runtime_assignment with
      | None -> []
      | Some state ->
        [ Printf.sprintf
            "runtime path %s: %s"
            (Option.value ~default:"unavailable" state.path)
            state.detail
        ]
    in
    "keeper config requires composite reconciliation ("
    ^ String.concat "; " (manifest_detail @ runtime_detail)
    ^ ")"
  | Publication_exception { path; detail } ->
    Printf.sprintf "keeper manifest publication raised (path %s): %s" path detail

let declaration_error_to_string = function
  | Invalid_keeper_name detail -> detail
  | Invalid_declaration error -> keeper_toml_load_error_to_string error
  | Configuration_error error -> error_to_string error

let warning_to_yojson = function
  | Runtime_config_parent_sync_unconfirmed detail ->
    `Assoc
      [ "code", `String "runtime_config_parent_sync_unconfirmed"
      ; "detail", `String detail
      ]
  | Lock_release_unconfirmed detail ->
    `Assoc
      [ "code", `String "keeper_manifest_lock_release_unconfirmed"
      ; "detail", `String detail
      ]
  | Runtime_config_lock_release_unconfirmed detail ->
    Runtime.config_lock_warning_to_yojson (Runtime.Config_lock_release_unconfirmed detail)
  | Group_config_lock_release_unconfirmed detail ->
    `Assoc
      [ "code", `String "group_config_lock_release_unconfirmed"
      ; "detail", `String detail
      ]

let warnings_of_runtime_assignment_write = function
  | Runtime.Assignment_unchanged _ -> []
  | Runtime.Assignment_committed { receipt; _ } ->
    (match receipt.Runtime.durability with
     | Runtime.Durable -> []
     | Runtime.Durability_unconfirmed { detail } ->
       [ Runtime_config_parent_sync_unconfirmed detail ])

type manifest_snapshot =
  | Absent
  | Present of string

let read_snapshot_unlocked path =
  if not (Fs_compat.file_exists path)
  then Ok Absent
  else Safe_ops.read_file_safe path |> Result.map (fun bytes -> Present bytes)

let revision_of_snapshot = function
  | Absent -> Missing
  | Present bytes ->
    Sha256 Agent_core_sha256.(digest_string bytes |> to_hex)

let revision_of_path_unlocked path =
  read_snapshot_unlocked path |> Result.map revision_of_snapshot

let observed_revision_after_failure path =
  match revision_of_path_unlocked path with
  | Ok revision -> Observed_revision revision
  | Error detail -> Unreadable_manifest detail

let reconciliation_required path detail =
  Reconciliation_required
    { path; detail; observed = observed_revision_after_failure path }

let restore_snapshot_unlocked path = function
  | Present bytes ->
    (match Fs_compat.save_file_atomic_strict_staged path bytes with
     | Ok () -> Ok ()
     | Error failure ->
       Error
         (reconciliation_required
            path
            (Fs_compat.atomic_replace_failure_to_string failure)))
  | Absent ->
    if not (Fs_compat.file_exists path)
    then Ok ()
    else
      (try
         Sys.remove path;
         Keeper_fs_durable_directory.fsync_directory (Filename.dirname path);
         Ok ()
       with
       (* The rollback did not fail; it was stopped. Reporting it as a
          reconciliation the operator must perform sends them after a manifest
          that may still be exactly where the next attempt expects it. *)
       | Eio.Cancel.Cancelled _ as error -> raise error
       | exn ->
         Error
           (reconciliation_required
              path
              (Printf.sprintf
                 "cannot durably roll back created keeper manifest: %s"
                 (Printexc.to_string exn))))

let manifest_path ~base_path ~keeper_name =
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  Filename.concat keepers_dir (keeper_name ^ ".toml")

let validate_keeper_name keeper_name =
  if Keeper_config.validate_name keeper_name
  then Ok ()
  else Error (Printf.sprintf "invalid keeper name: %S" keeper_name)

let with_manifest_lock_using observe path f =
  Fs_compat.mkdir_p (Filename.dirname path);
  let lock_path = path ^ ".lock" in
  match observe ~lock_path f with
  | File_lock_eio.Lock_not_acquired error ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed { value; release_error = None } ->
    Ok { value; warnings = [] }
  | File_lock_eio.Body_completed { value; release_error = Some error } ->
    Ok
      { value
      ; warnings =
          [ Lock_release_unconfirmed
              (File_lock_eio.durable_lock_error_to_string error)
          ]
      }

let with_manifest_lock path f =
  with_manifest_lock_using File_lock_eio.with_durable_lock_observed path f

let runtime_lock_warning = function
  | Runtime.Config_lock_release_unconfirmed detail ->
    Runtime_config_lock_release_unconfirmed detail
;;

(* The body reads only [base_path]: a caller that has no [Workspace.config]
   (the multi-account account server) must be able to ask the same questions
   without dressing a base path up as a workspace. *)
let with_current_config_revision_at_base_path ~base_path ~keeper_name project =
  let open Result.Syntax in
  let* () = validate_keeper_name keeper_name in
  let path = manifest_path ~base_path ~keeper_name in
  match
    with_manifest_lock path (fun () ->
      let open Result.Syntax in
      let* manifest = revision_of_path_unlocked path in
      let runtime_config_path =
        Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
      in
      let* runtime =
        Runtime.observe_keeper_assignment ~runtime_config_path ~keeper_name ()
      in
      Ok
        ( project
            ({ manifest; runtime_assignment = runtime.value } : config_revision)
        , List.map runtime_lock_warning runtime.warnings ))
  with
  | Error _ as error -> error
  | Ok { value = Error detail; _ } -> Error detail
  | Ok { value = Ok (value, runtime_warnings); warnings } ->
    Ok { value; warnings = warnings @ runtime_warnings }

let with_current_config_revision ~(config : Workspace.config) ~keeper_name project =
  with_current_config_revision_at_base_path
    ~base_path:config.base_path
    ~keeper_name
    project

let current_config_revision ~(config : Workspace.config) ~keeper_name =
  with_current_config_revision ~config ~keeper_name Fun.id
  |> Result.map (fun receipt -> receipt.value)

let current_config_revision_at_base_path ~base_path ~keeper_name =
  with_current_config_revision_at_base_path ~base_path ~keeper_name Fun.id
  |> Result.map (fun receipt -> receipt.value)

let full_fields
      (parsed : Keeper_turn_up_args.parsed_args)
      (meta : keeper_meta)
  =
  let fields =
    [ "name", Keeper_toml_loader.Toml_string meta.name
    ; "instructions", Keeper_toml_loader.Toml_string meta.instructions
    ; ( "sandbox_profile"
      , Keeper_toml_loader.Toml_string
          (sandbox_profile_to_string meta.sandbox_profile) )
    ; ( "network_mode"
      , Keeper_toml_loader.Toml_string
          (network_mode_to_string meta.network_mode) )
    ; "mention_targets", Keeper_toml_loader.Toml_string_array meta.mention_targets
    ; "board_interests", Keeper_toml_loader.Toml_string_array meta.board_interests
    ; "activation_mode", Keeper_toml_loader.Toml_string (Keeper_activation_mode.to_string meta.activation_mode)
    ]
  in
  let fields = match meta.sandbox_image with
    | None -> fields
    | Some image -> ("sandbox_image", Keeper_toml_loader.Toml_string image) :: fields in
  let fields =
    match meta.microvm_backend with
    | None -> fields
    | Some backend ->
      ("microvm_backend", Keeper_toml_loader.Toml_string
         (Keeper_microvm_backend.to_string backend)) :: fields
  in
  let fields =
    match meta.microvm_memory with
    | None -> fields
    | Some memory ->
      ("microvm_memory", Keeper_toml_loader.Toml_string
         (Keeper_microvm_guest_size.memory_argv memory)) :: fields
  in
  let fields =
    match meta.microvm_cpus with
    | None -> fields
    | Some cpus ->
      ("microvm_cpus", Keeper_toml_loader.Toml_int
         (Keeper_microvm_guest_size.cpus_count cpus)) :: fields
  in
  let fields =
    match meta.max_context_override with
    | Some value ->
      ("max_context_override", Keeper_toml_loader.Toml_int value) :: fields
    | None -> fields
  in
  let fields =
    match
      if parsed.remote_endpoint_present
      then parsed.remote_endpoint_opt
      else parsed.profile_defaults.remote_endpoint
    with
    | Some endpoint ->
      ("remote_endpoint", Keeper_toml_loader.Toml_string endpoint) :: fields
    | None -> fields
  in
  let fields =
    match
      if parsed.group_present
      then parsed.group_opt
      else parsed.profile_defaults.group
    with
    | Some group -> ("group", Keeper_toml_loader.Toml_string group) :: fields
    | None -> fields
  in
  let fields =
    match
      if parsed.skill_names_present
      then parsed.skill_names_opt
      else parsed.profile_defaults.skill_names
    with
    | Some names -> ("skills.names", Keeper_toml_loader.Toml_string_array names) :: fields
    | None -> fields
  in
  (* Carried straight from the profile: this axis has no
     [masc_keeper_up] argument, so the file is its only source. Leaving it out
     of this list would delete an operator's selection the next time anything
     called keeper_up on this Keeper, with nothing said. *)
  let fields =
    match parsed.profile_defaults.attached_tool_allow with
    | Some names ->
      ("tools.attached_allow", Keeper_toml_loader.Toml_string_array names) :: fields
    | None -> fields
  in
  (* Same carry rule as [tools.attached_allow]: no [masc_keeper_up] argument
     names this axis, so the file is its only source and dropping it here
     would silently re-expose tools the operator denied. *)
  let fields =
    match parsed.profile_defaults.tool_deny with
    | [] -> fields
    | names -> ("tools.deny", Keeper_toml_loader.Toml_string_array names) :: fields
  in
  (* Same carry rule: the file is the only source of the declared servers. *)
  let fields =
    List.fold_left
      (fun fields server ->
         ( "tools.mcp_servers." ^ Runtime_external_mcp_server.name server
         , Keeper_toml_loader.Toml_string (Runtime_external_mcp_server.url server) )
         :: fields)
      fields
      parsed.profile_defaults.mcp_servers
  in
  let fields =
    match
      if parsed.native_tool_posture_present
      then parsed.native_tool_posture_opt
      else parsed.profile_defaults.native_tool_posture
    with
    | Some posture ->
      ( "tools.native"
      , Keeper_toml_loader.Toml_string
          (Runtime_native_tools.to_string posture) )
      :: fields
    | None -> fields
  in
  let fields =
    match
      if parsed.masc_tools_enabled_present
      then parsed.masc_tools_enabled_opt
      else parsed.profile_defaults.masc_tools_enabled
    with
    | Some enabled ->
      ( "tools.masc_enabled"
      , Keeper_toml_loader.Toml_bool enabled )
      :: fields
    | None -> fields
  in
  fields

let explicit_edits (parsed : Keeper_turn_up_args.parsed_args) =
  Keeper_types_profile.toml_edits_of_patch
    ({ instructions = parsed.instructions_arg
     ; sandbox_profile = parsed.sandbox_profile_opt
     ; network_mode = parsed.network_mode_opt
     ; mention_targets = parsed.mention_targets_opt
     ; board_interests = parsed.board_interests_opt
     ; activation_mode = parsed.activation_mode_opt
     ; sandbox_image = parsed.sandbox_image_patch
     ; microvm_backend = parsed.microvm_backend_patch
     ; remote_endpoint_present = parsed.remote_endpoint_present
     ; remote_endpoint = parsed.remote_endpoint_opt
     ; group_present = parsed.group_present
     ; group = parsed.group_opt
     ; max_context_override_present = parsed.max_context_override_present
     ; max_context_override = parsed.max_context_override_opt
     ; skill_names_present = parsed.skill_names_present
     ; skill_names = parsed.skill_names_opt
     ; native_tool_posture_present = parsed.native_tool_posture_present
     ; native_tool_posture = parsed.native_tool_posture_opt
     ; masc_tools_enabled_present = parsed.masc_tools_enabled_present
     ; masc_tools_enabled = parsed.masc_tools_enabled_opt
     } : Keeper_types_profile.toml_field_patch)

let strict_write_result = function
  | Ok () -> Ok []
  | Error
      (({ stage = Fs_compat.Before_rename; _ } :
          Fs_compat.atomic_replace_failure) as failure) ->
    Error (Io_error (Fs_compat.atomic_replace_failure_to_string failure))
  | Error
      (({ stage = Fs_compat.After_rename; _ } :
          Fs_compat.atomic_replace_failure) as failure) ->
    Error (Io_error (Fs_compat.atomic_replace_failure_to_string failure))

let persist_manifest_with_publication_using ~write_manifest ~with_lock ~restore_snapshot ~restore_runtime
    ~read_revision ~stored_group
    ~expected_revision ~base_path
    ~keeper_name ~instructions_result ~publish () =
  let path = manifest_path ~base_path ~keeper_name in
  let transaction () =
    match with_lock path (fun () ->
    match
      Runtime.with_keeper_assignment_transaction
        ~runtime_config_path:
          (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
        ~keeper_name
        (fun runtime_transaction ->
      let open Result.Syntax in
      let* () = instructions_result |> Result.map_error (fun error -> Io_error error) in
      let* snapshot =
        read_snapshot_unlocked path |> Result.map_error (fun error -> Io_error error)
      in
      let observed_manifest = revision_of_snapshot snapshot in
      let observed : config_revision =
        { manifest = observed_manifest
        ; runtime_assignment =
            Runtime.keeper_assignment_revision runtime_transaction
        }
      in
      let* () =
        if expected_revision <> observed
        then Error (Revision_conflict { expected = expected_revision; observed })
        else Ok ()
      in
      let created = observed_manifest = Missing in
      (* [stored_group ~created] is the group this write stores, if it
         stores one. It has to name a group file that reads. The group
         config lock is held around this whole transaction, so no group
         delete can come between this check and the write. Nothing has been
         written yet, so a refusal leaves both files as they were. *)
      let* () =
        match stored_group ~created with
        | None -> Ok ()
        | Some group ->
          Keeper_group_config.resolve_stored_group
            ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
            group
          |> Result.map (fun (_ : Patchbay_first_class.slug) -> ())
          |> Result.map_error (fun error -> Group_refused error)
      in
      (* Crash-window closure (#31180): stage the before-image pair while
         both locks are held and BEFORE the first rename. From here until
         the journal is cleared, any process death leaves a journal on
         disk and startup recovery rolls both files back to the
         pre-request state. The journal's mere presence is the recovery
         trigger — intermediate phases are bookkeeping, not authority. *)
      let journal_path =
        Keeper_config_journal.journal_path_for_base_path ~base_path
      in
      let runtime_toml =
        Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
      in
      let* runtime_before =
          Keeper_config_journal.read_before_image ~path:runtime_toml
          |> Result.map (function
               | Some bytes -> Some (Keeper_config_journal.Runtime_bytes bytes)
               | None -> Some Keeper_config_journal.Runtime_absent)
          |> Result.map_error (fun detail ->
               Io_error
                 (Printf.sprintf
                    "cannot read runtime.toml before write: %s"
                    detail))
      in
      let journal_record : Keeper_config_journal.record =
        { tx_id = Printf.sprintf "tx-%.0f" (Time_compat.now () *. 1000.0)
        ; keeper_name
        ; manifest_before =
            (match snapshot with
             | Absent -> Keeper_config_journal.Manifest_absent
             | Present bytes -> Keeper_config_journal.Manifest_bytes bytes)
        ; runtime_before
        ; manifest_path = path
        ; runtime_path = Some runtime_toml
        ; started_at_unix = Time_compat.now ()
        ; phase = Prepared
        }
      in
      let* () =
        Keeper_config_journal.stage ~base_path journal_record
        |> Result.map_error (fun detail ->
          Io_error ("config journal stage failed: " ^ detail))
      in
      let clear_journal () =
        match Keeper_config_journal.clear ~journal_path with
        | Ok () -> Ok ()
        | Error detail ->
          Error (Composite_reconciliation_required
            { manifest = Some
                { path; detail = "journal retirement failed: " ^ detail
                ; observed = observed_revision_after_failure path }
            ; runtime_assignment = Some
                { path = Some runtime_toml; detail = "journal retirement failed: " ^ detail } })
      in

      let restore_publication_state () =
        (* The original durable before-images remain authoritative throughout
           compensation. Recovery needs no additional phase write. *)
        let runtime_restore =
          match restore_runtime runtime_transaction with
          | Ok
              (Runtime.Assignment_committed
                { receipt = { durability = Runtime.Durability_unconfirmed { detail }; _ }
                ; _
                }) ->
            Error ("runtime assignment restore durability unconfirmed: " ^ detail)
          | Ok (Runtime.Assignment_unchanged _)
          | Ok
              (Runtime.Assignment_committed
                { receipt = { durability = Runtime.Durable; _ }; _ }) -> Ok ()
          | Error detail -> Error detail
        in
        let manifest_restore = restore_snapshot path snapshot in
        (* After both restores: a snapshot read between the write and here
           held the rolled-back declaration, and a reader the invalidation
           wakes has to see the restored one. *)
        Keeper_types_profile.invalidate_keeper_profile_snapshots ();
        match manifest_restore, runtime_restore with
        | Ok (), Ok _ -> Ok ()
        | ((Ok () | Error _) as manifest_result), ((Ok _ | Error _) as runtime_result) ->
          let manifest =
            match manifest_result with
            | Ok () -> None
            | Error (Reconciliation_required state) -> Some state
            | Error
                ((Io_error _
                 | Revision_conflict _
                 | Group_refused _
                 | Composite_reconciliation_required _
                 | Publication_exception _) as error) ->
              Some
                { path
                ; detail = error_to_string error
                ; observed = observed_revision_after_failure path
                }
          in
          let runtime_assignment =
            match runtime_result with
            | Ok _ -> None
            | Error detail ->
              Some
                { path = Runtime.keeper_assignment_transaction_path runtime_transaction
                ; detail
                }
          in
          Error
            (Composite_reconciliation_required { manifest; runtime_assignment })
      in
      let rollback error =
        match restore_publication_state () with
        | Ok () ->
          (* Compensation succeeded, so the request has converged to its
             pre-request state: the journal's authority ends here too.
             Keeping it would let startup recovery overwrite LATER
             successful writes with this request's stale before-images. *)
          (match clear_journal () with
           | Ok () -> Error error
           | Error (Io_error detail) ->
             Error
               (Io_error
                  (Printf.sprintf "%s (original error: %s)" detail
                     (error_to_string error)))
           | Error
               ((Revision_conflict _
                | Group_refused _
                | Reconciliation_required _
                | Composite_reconciliation_required _
                | Publication_exception _) as other) -> Error other)
        | Error reconciliation -> Error reconciliation
      in
      let manifest_written, write_result =
        let manifest_written, written = write_manifest ~created path in
        manifest_written, strict_write_result written
      in
      match write_result with
      | Error error -> rollback error
      | Ok write_warnings ->
      (match read_revision path with
       | Error detail ->
         rollback
           (Io_error
              (Printf.sprintf
                 "cannot read keeper manifest revision after replacement: %s"
                 detail))
       | Ok revision ->
         let outcome = { path; created; revision } in
         let publication =
           match publish runtime_transaction outcome with
           | decision -> Ok decision
           | exception (Eio.Cancel.Cancelled _ as exn) ->
             let backtrace = Printexc.get_raw_backtrace () in
             (match rollback (Io_error "publication cancelled") with
              | Error
                  ((Reconciliation_required _ | Composite_reconciliation_required _)
                    as error) ->
                Log.Keeper.error
                  "keeper manifest rollback failed during cancellation: %s"
                  (error_to_string error)
              | Error (Io_error _) | Ok _ | Error (Revision_conflict _)
              | Error (Group_refused _) | Error (Publication_exception _) -> ());
             Printexc.raise_with_backtrace exn backtrace
           | exception exn -> (* cancel-guard-ok: PROVISIONAL, delete with #37372. The arm above matches Eio.Cancel.Cancelled and re-throws it after rollback. The site is correct; the marker exists only because the guard reads three lines back. *)
             let backtrace = Printexc.get_raw_backtrace () in
             Error
               (Publication_exception
                  { path
                  ; detail =
                      Printexc.to_string exn
                      ^ "\n"
                      ^ Printexc.raw_backtrace_to_string backtrace
                  })
         in
         let finish_commit publication_warnings after_commit =
           match List.find_opt
               (function
                 | Runtime_config_parent_sync_unconfirmed _ -> true
                 | Lock_release_unconfirmed _ | Runtime_config_lock_release_unconfirmed _
                 | Group_config_lock_release_unconfirmed _ -> false)
               publication_warnings with
           | Some (Runtime_config_parent_sync_unconfirmed detail) ->
             rollback (Io_error ("runtime assignment durability unconfirmed: " ^ detail))
           | None | Some (Lock_release_unconfirmed _)
           | Some (Runtime_config_lock_release_unconfirmed _)
           | Some (Group_config_lock_release_unconfirmed _) ->
             Keeper_types_profile.invalidate_keeper_profile_snapshots ();
             (* The memory health row lists the Keepers whose manifest is on
                disk, under the name it declares. *)
             if manifest_written
             then
               Keeper_memory_health_input.written
                 ~keepers_dir:(Filename.dirname path) ~keeper_id:keeper_name;
             let* () = clear_journal () in
             Ok { value = after_commit (); warnings = write_warnings @ publication_warnings }
         in
         (match publication with
          | Error error -> rollback error
          | Ok (Commit value) ->
            finish_commit [] (fun () -> value)
          | Ok (Commit_then_publish (publication_warnings, after_commit)) ->
            finish_commit publication_warnings after_commit
          | Ok (Rollback value) ->
            let* () = restore_publication_state () in
            let* () = clear_journal () in
            Ok { value; warnings = [] })))
    with
    | Error detail -> Error (Io_error detail)
    | Ok { value = Error error; _ } -> Error error
    | Ok { value = Ok receipt; warnings } ->
      Ok
        { receipt with
          warnings = receipt.warnings @ List.map runtime_lock_warning warnings
        })
  with
  | Error error -> Error (Io_error error)
  | Ok { value = Error error; _ } -> Error error
  | Ok
      { value = Ok { value; warnings = write_warnings }
      ; warnings = lock_warnings
      } ->
    Ok { value; warnings = write_warnings @ lock_warnings }
  in
  (* Lock order: the group config lock, then the manifest lock and the
     runtime config lock inside [transaction]. The group check inside needs
     the first; see [Keeper_group_config.with_group_config_lock]. *)
  let group_locked_transaction () =
    match Keeper_group_config.with_group_config_lock ~base_path transaction with
    | Error detail -> Error (Io_error detail)
    | Ok { Keeper_group_config.value = Error _ as error; release_error } ->
      Option.iter
        (fun detail ->
          Log.Keeper.warn "keeper config commit: group config lock release unconfirmed: %s"
            detail)
        release_error;
      error
    | Ok { Keeper_group_config.value = Ok receipt; release_error } ->
      let release_warnings =
        match release_error with
        | None -> []
        | Some detail -> [ Group_config_lock_release_unconfirmed detail ]
      in
      Ok { receipt with warnings = receipt.warnings @ release_warnings }
  in
  match validate_keeper_name keeper_name with
  | Error detail -> Error (Io_error detail)
  | Ok () -> group_locked_transaction ()

let persist_with_publication_using ?write_manifest ~with_lock ~restore_snapshot
    ~restore_runtime ~read_revision ~expected_revision
    ~(config : Workspace.config)
    ~(parsed : Keeper_turn_up_args.parsed_args) ~(meta : keeper_meta) ~publish () =
  let write_manifest ~created path =
    match write_manifest with
    | Some write -> true, write path
    | None ->
      if created
      then
        true,
        Keeper_toml_loader.create_keeper_toml_file_strict_staged
          ~path (full_fields parsed meta)
      else
        let edits = explicit_edits parsed in
        if edits = [] then false, Ok ()
        else
          true,
          Keeper_toml_loader.edit_keeper_toml_fields_strict_staged ~path edits
  in
  let instructions_result =
    if String.trim meta.instructions = ""
    then Error "keeper instructions are required"
    else Ok ()
  in
  (* A create writes [full_fields], an update [explicit_edits]; the group
     either one stores is the one this picks. *)
  let stored_group ~created =
    Group_membership_laws.group_to_check
      (Group_membership_laws.keeper_up_edit
         parsed.group_present
         created
         parsed.group_opt
         parsed.profile_defaults.group)
  in
  persist_manifest_with_publication_using ~write_manifest ~with_lock
    ~restore_snapshot ~restore_runtime ~read_revision ~stored_group
    ~expected_revision ~base_path:config.base_path
    ~keeper_name:meta.name ~instructions_result ~publish ()

let persist_with_publication ~expected_revision ~config ~parsed ~meta ~publish () =
  persist_with_publication_using
    ~with_lock:with_manifest_lock
    ~restore_snapshot:restore_snapshot_unlocked
    ~restore_runtime:Runtime.restore_keeper_assignment_transaction
    ~read_revision:revision_of_path_unlocked
    ~expected_revision
    ~config
    ~parsed
    ~meta
    ~publish
    ()

let commit_configuration ~expected_revision ~config
    ~(parsed : Keeper_turn_up_args.parsed_args) ~meta ~publish () =
  match persist_with_publication ~expected_revision ~config ~parsed ~meta
      ~publish:(fun transaction outcome ->
        let runtime_id = match parsed.runtime_id_opt with
          | Some runtime_id -> Some runtime_id
          | None ->
            match Runtime.keeper_assignment_revision transaction with
            | Runtime.Runtime_config_missing -> None
            | Runtime.Runtime_config_present { assignment = Assignment_missing; _ } -> None
            | Runtime.Runtime_config_present { assignment = Assignment_present runtime_id; _ } ->
              Some runtime_id
        in
        match Runtime.commit_keeper_assignment ?egress_allow:parsed.egress_allow_opt
                transaction ~runtime_id with
        | Error detail -> Rollback (Error detail)
        | Ok write ->
          let runtime_assignment = match write with
            | Runtime.Assignment_unchanged revision -> revision
            | Runtime.Assignment_committed { revision; _ } -> revision in
          Commit_then_publish
            (warnings_of_runtime_assignment_write write,
             fun () -> Ok (publish outcome
               ({ manifest = outcome.revision; runtime_assignment } : config_revision)))) () with
  | Error _ as error -> error
  | Ok { value = Error detail; _ } -> Error (Io_error detail)
  | Ok { value = Ok value; warnings } -> Ok { value; warnings }
;;

let commit_declaration_at_base_path
      ~expected_revision
      ~base_path
      ~keeper_name
      ~content
      ~publish
      ()
  =
  match validate_keeper_name keeper_name with
  | Error detail -> Error (Invalid_keeper_name detail)
  | Ok () ->
    let path = manifest_path ~base_path ~keeper_name in
    match materialization_defaults_of_content ~path content with
    | Error error -> Error (Invalid_declaration error)
    | Ok defaults ->
      persist_manifest_with_publication_using
        ~write_manifest:(fun ~created:_ path ->
          true, Fs_compat.save_file_atomic_strict_staged path content)
        ~with_lock:with_manifest_lock
        ~restore_snapshot:restore_snapshot_unlocked
        ~restore_runtime:Runtime.restore_keeper_assignment_transaction
        ~read_revision:revision_of_path_unlocked
        (* The declaration is the whole file this commit stores, so its group
           is the group this commit stores, created or not. *)
        ~stored_group:(fun ~created:_ ->
          Group_membership_laws.group_to_check
            (Group_membership_laws.declaration_edit defaults.group))
        ~expected_revision ~base_path ~keeper_name ~instructions_result:(Ok ())
        ~publish:(fun transaction outcome ->
          let revision : config_revision =
            { manifest = outcome.revision
            ; runtime_assignment = Runtime.keeper_assignment_revision transaction
            }
          in
          Commit_then_publish ([], fun () -> publish outcome revision)) ()
      |> Result.map_error (fun error -> Configuration_error error)
;;

let commit_declaration ~expected_revision ~(config : Workspace.config) ~keeper_name
      ~content ~publish () =
  commit_declaration_at_base_path
    ~expected_revision
    ~base_path:config.base_path
    ~keeper_name
    ~content
    ~publish
    ()
;;

let persist ~expected_revision ~config ~parsed ~meta () =
  persist_with_publication ~expected_revision ~config ~parsed ~meta
    ~publish:(fun _runtime_transaction outcome -> Commit outcome) ()

module For_testing = struct
  let persist_with_faults ?write_manifest ~on_restore ~expected_revision ~config
      ~parsed ~meta ~publish () =
    persist_with_publication_using ?write_manifest
      ~with_lock:with_manifest_lock
      ~restore_snapshot:(fun path snapshot ->
        on_restore ();
        restore_snapshot_unlocked path snapshot)
      ~restore_runtime:Runtime.restore_keeper_assignment_transaction
      ~read_revision:revision_of_path_unlocked
      ~expected_revision ~config ~parsed ~meta ~publish ()
  ;;

  let persist_with_release_failure ~release_failure ~expected_revision ~config
      ~parsed ~meta () =
    let with_lock path f =
      let observe ~lock_path body =
        File_lock_eio.For_testing.with_durable_lock_observed_with_release_failure
          ~release_failure
          ~lock_path
          body
      in
      with_manifest_lock_using observe path f
    in
    persist_with_publication_using
      ~with_lock
      ~restore_snapshot:restore_snapshot_unlocked
      ~restore_runtime:Runtime.restore_keeper_assignment_transaction
      ~read_revision:revision_of_path_unlocked
      ~expected_revision
      ~config
      ~parsed
      ~meta
      ~publish:(fun _runtime_transaction outcome -> Commit outcome)
      ()
  ;;

  let persist_with_rollback_parent_sync_failure ~expected_revision ~config
      ~parsed ~meta () =
    let restore_snapshot path = function
      | Absent -> restore_snapshot_unlocked path Absent
      | Present bytes ->
        (match
           Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
             ~sync_parent:(fun _ -> raise (Failure "injected rollback parent sync"))
             path
             bytes
         with
         | Ok () -> failwith "rollback parent sync injection was not observed"
         | Error failure ->
           Error
             (reconciliation_required
                path
                (Fs_compat.atomic_replace_failure_to_string failure)))
    in
    persist_with_publication_using
      ~with_lock:with_manifest_lock
      ~restore_snapshot
      ~restore_runtime:Runtime.restore_keeper_assignment_transaction
      ~read_revision:revision_of_path_unlocked
      ~expected_revision
      ~config
      ~parsed
      ~meta
      ~publish:(fun _runtime_transaction _ -> Rollback ())
      ()
  ;;

  let persist_with_post_write_revision_failure ~expected_revision ~config
      ~parsed ~meta () =
    persist_with_publication_using
      ~with_lock:with_manifest_lock
      ~restore_snapshot:restore_snapshot_unlocked
      ~restore_runtime:Runtime.restore_keeper_assignment_transaction
      ~read_revision:(fun _ -> Error "injected post-write revision read failure")
      ~expected_revision
      ~config
      ~parsed
      ~meta
      ~publish:(fun _runtime_transaction outcome -> Commit outcome)
      ()
  ;;

  let persist_with_runtime_restore_replace_file ~replace_file
      ~expected_revision ~config ~parsed ~meta ~publish () =
    persist_with_publication_using
      ~with_lock:with_manifest_lock
      ~restore_snapshot:restore_snapshot_unlocked
      ~restore_runtime:
        (Runtime.Assignment_for_testing.restore_with_replace_file ~replace_file)
      ~read_revision:revision_of_path_unlocked
      ~expected_revision
      ~config
      ~parsed
      ~meta
      ~publish
      ()
  ;;
end
