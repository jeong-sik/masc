module Item = Settings_item
module Bundle = Settings_bundle
module Capture = Server_settings_capture
module Plan = Server_settings_plan
module Persistence = Keeper_turn_up_config_persistence
module Patch_store = Patchbay_patch_store
module Gate = Server_routes_http_routes_keeper_gate
module Skills = Builtin_skill_package

type outcome =
  | Written
  | Unchanged
  | Refused of string
  | Conflict
  | Unconfirmed of string

type chosen =
  { item : Item.t
  ; name : string
  ; seen : string option
  }

type applied =
  { chosen : chosen
  ; outcome : outcome
  }

open Result.Syntax

type place =
  { config : Workspace.config
  ; agent : string
  ; keeper_caller : Keeper_access.caller
  ; config_root : string
  ; before_replace_patch : Patch_store.replacement_check option
  }

(* One document to write: [here] is the text its judgement was made against. *)
type document =
  { name : string
  ; here : string option
  ; text : string
  }

(* The two ends of a [result] whose either side is already the answer. *)
let settled = function
  | Ok outcome | Error outcome -> outcome
;;

let refuse result = Result.map_error (fun reason -> Refused reason) result
let stem name = Filename.remove_extension name

let file_writes = Cross_context_mutex.create ()

(* For the two items no other screen writes, so the lock keeps two imports
   apart. Both are read again from disk by whoever uses them, so a written file
   is in force. *)
let write_file path { text; here; name = _ } =
  Cross_context_mutex.with_durable_lock file_writes (fun () ->
    match Fs_compat.load_file_opt path with
    | exception Sys_error reason -> Refused reason
    | now when not (Option.equal String.equal now here) -> Conflict
    | Some (_ : string) | None ->
      Fs_compat.mkdir_p (Filename.dirname path);
      (match Fs_compat.save_file_atomic_staged path text with
       | Ok () -> Written
       | Error ({ stage = Fs_compat.Before_rename; _ } as failure) ->
         Refused (Fs_compat.atomic_replace_failure_to_string failure)
       | Error ({ stage = Fs_compat.After_rename; _ } as failure) ->
         Unconfirmed (Fs_compat.atomic_replace_failure_to_string failure)))
;;

let write_group { config; config_root; _ } { name; here; text } =
  let store () =
    let* id = Patchbay_first_class.validate_slug (stem name) |> refuse in
    let* group =
      Keeper_group_config.parse_toml ~id text
      |> Result.map_error (fun error -> Refused (Keeper_group_config.read_error_to_string error))
    in
    match here with
    | None ->
      (match Keeper_group_config.create_atomic ~config_root group with
       | Ok () -> Ok Written
       | Error (Keeper_group_config.Write_refused reason) -> Error (Refused reason)
       | Error (Keeper_group_config.Created_sync_failed reason) -> Error (Unconfirmed reason))
    | Some judged ->
      let path = Filename.concat (Keeper_group_config.groups_dir ~config_root) name in
      let* now = Safe_ops.read_file_safe path |> refuse in
      if String.equal now judged
      then
        Keeper_group_config.save_atomic ~config_root group
        |> refuse
        |> Result.map (fun () -> Written)
      else Error Conflict
  in
  match Keeper_group_config.with_group_config_lock ~base_path:config.base_path store with
  | Error reason -> Refused reason
  | Ok { Keeper_group_config.value; release_error } ->
    Option.iter (Log.Server.warn "settings import: group lock release: %s") release_error;
    settled value
;;

(* The preview's own check has already asked [Keeper_runtime_config], as the
   raw save does before this call. *)
let write_runtime { config; _ } { here; text; name = _ } =
  let base_path = config.base_path in
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match here with
  | None -> Refused "this server has no runtime.toml to replace"
  | Some judged ->
    (match
       Runtime_config_commit.save_config_text_if_current
         ~runtime_config_path:path
         ~key_files:Runtime_config_check.May_follow
         ~expected_source_path:path
         ~expected_source_revision:(Runtime_config_projection.config_source_revision_of_text judged)
         text
     with
     | Error (Runtime_config_projection.Config_source_conflict (_ : Runtime_config_projection.config_observation)) -> Conflict
     | Error (Runtime_config_projection.Config_edit_failed reason) -> Refused reason
     | Ok receipt ->
       (match Server_skill_snapshot_runtime.apply_commit ~base_path receipt with
        | Ok (_ : Server_skill_snapshot_runtime.commit_application) -> ()
        | Error (_ : Server_skill_snapshot_runtime.error) ->
          Log.Server.warn "settings import: the Skill list did not follow runtime.toml");
       (match receipt.durability with
        | Runtime_config_projection.Durable -> Written
        | Runtime_config_projection.Durability_unconfirmed { detail } -> Unconfirmed detail))
;;

let write_prompt_override { config; _ } { name; text; here } =
  match
    Prompt_override_write.set_if_current
      ~refresh_curator:Server_workspace_memory_curator.request
      ~base_path:config.base_path
      ~expected:here
      name
      text
  with
  | Ok (Prompt_override_write.Written _) -> Written
  | Ok Prompt_override_write.Moved -> Conflict
  | Error
      ( Prompt_override_write.Validation reason
      | Prompt_override_write.Persistence reason ) -> Refused reason
;;

(* A commit compares the declaration and the whole of runtime.toml. The import
   may have written the second a moment ago, so that half is read now and only
   the declaration is held to what was judged. *)
let write_keeper { config; _ } { name; here; text } =
  let keeper_name = stem name in
  let judged =
    match here with
    | None -> Persistence.Missing
    | Some text -> Persistence.Sha256 (Plan.digest text)
  in
  match Persistence.current_config_revision ~config ~keeper_name with
  | Error reason -> Refused reason
  | Ok current when current.manifest <> judged -> Conflict
  | Ok current ->
    (match
       Persistence.commit_declaration
         ~expected_revision:current
         ~config
         ~keeper_name
         ~content:text
         ~publish:(fun (_ : Persistence.outcome) (_ : Persistence.config_revision) -> ())
         ()
     with
     | Ok { Persistence.value = (); warnings } ->
       List.iter
         (fun warning ->
           Log.Server.warn
             "settings import: %s: %s"
             name
             (Yojson.Safe.to_string (Persistence.warning_to_yojson warning)))
         warnings;
       Written
     | Error (Persistence.Configuration_error (Persistence.Revision_conflict _)) -> Conflict
     | Error
         (( Persistence.Invalid_keeper_name _
          | Persistence.Invalid_declaration _
          | Persistence.Configuration_error
              (Persistence.Io_error _ | Persistence.Group_refused _) ) as error) ->
       Refused (Persistence.declaration_error_to_string error)
     | Error
         (Persistence.Configuration_error
            ( Persistence.Reconciliation_required _
            | Persistence.Composite_reconciliation_required _
            | Persistence.Publication_exception _ ) as error) ->
       Unconfirmed (Persistence.declaration_error_to_string error))
;;

let patch_revision ~id text =
  Patchbay_toml.parse_stored ~id text
  |> Result.map Patch_store.revision
  |> Result.map_error (fun error -> Refused (Patchbay_toml.parse_error_to_string error))
;;

let write_patch { config; agent; before_replace_patch; _ } { name; here; text } =
  let id = stem name in
  let caller = Patchbay_toml.Operator (Patchbay_toml.Owner.of_string agent) in
  let store () =
    let* replaces =
      match here with
      | None -> Ok Patch_store.Nothing
      | Some judged ->
        patch_revision ~id judged |> Result.map (fun revision -> Patch_store.Revision revision)
    in
    let* toml = Plan.patch_submission ~id text |> refuse in
    let save =
      match before_replace_patch with
      | None -> Patch_store.save
      | Some before_replace -> Patch_store.save_with_check ~before_replace
    in
    match save ~config ~caller ~replaces ~id ~toml with
    | Patch_store.Saved (_ : Patchbay_toml.patch_doc) -> Ok Written
    | Patch_store.Save_already_exists _ | Patch_store.Save_revision_conflict _ -> Error Conflict
    | Patch_store.Save_validation_failure reason
    | Patch_store.Save_jack_refused reason
    | Patch_store.Save_authority_denied reason -> Error (Refused reason)
    | Patch_store.Save_walk_law_failure refusals ->
      Error (Refused (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals)))
    | Patch_store.Save_storage_failure failure ->
      let reason =
        Patch_store.storage_failure_reason ~via:"settings import" ~caller ~outcome:`Saved failure
      in
      (match failure.step with
       | Patch_store.Save_step Patchbay_toml.Write_patch_file -> Error (Unconfirmed reason)
       | Patch_store.Save_step (Patchbay_toml.Read_patches_dir | Patchbay_toml.Make_patches_dir)
       | Patch_store.Make_config_dir
       | Patch_store.Check_config_root
       | Patch_store.Take_patches_lock
       | Patch_store.Read_patch_file
       | Patch_store.Remove_patch_file -> Error (Refused reason))
  in
  settled (store ())
;;

(* Its own save, as the operator: it checks the declaration again and asks the
   running Add-ons to follow it. *)
let write_lane_addon { config; _ } { name; here; text } =
  let expected =
    match here with
    | None -> [ "mode", `String "create" ]
    | Some judged ->
      [ "mode", `String "save"; "expected_source_revision", `String (Plan.digest judged) ]
  in
  match
    Lane_addon_declaration_files.save_declaration_receipt
      ~access:Lane_addon_sources.Operator_configuration
      ~config
      (`Assoc (("file_name", `String name) :: ("source_text", `String text) :: expected))
  with
  | Ok (Lane_addon_declaration_files.Owner_unconfirmed _) ->
      Unconfirmed "The declaration was published. Recheck its current ownership before editing again."
  | Ok (Verified { durability = Lane_addon_declaration.Durable; _ }) -> Written
  | Ok (Verified { durability = Lane_addon_declaration.Unconfirmed reason; _ }) -> Unconfirmed reason
  | Error { code; message; current = _ } ->
    (match code with
     | Lane_addon_declaration.Revision_conflict -> Conflict
     | Lane_addon_declaration.Invalid_request
     | Lane_addon_declaration.Not_found
     | Lane_addon_declaration.Invalid_declaration -> Refused message
     | Lane_addon_declaration.Io_error -> Unconfirmed message)
;;

let write_repository { config; _ } { name = id; here; text } =
  let base_path = config.base_path in
  let store () =
    let* repository = Settings_repository.of_text ~id text |> refuse in
    (* The store does not say whether a failure came after the new list was in
       place, so the list is asked. *)
    let saved = function
      | Ok outcome -> Ok outcome
      | Error reason ->
        (match Repo_store.find ~base_path id with
         | Ok now when String.equal (Settings_repository.to_text ~base_path now) text ->
           Error (Unconfirmed reason)
         | Ok (_ : Repo_manager_types.repository) | Error (_ : string) -> Error (Refused reason))
    in
    match here with
    | None ->
      Repo_store.add ~base_path repository
      |> Result.map (fun (_ : Repo_manager_types.repository) -> Written)
      |> saved
    | Some judged ->
      let matches now = String.equal (Settings_repository.to_text ~base_path now) judged in
      Repo_store.update_if_current ~base_path id ~matches repository
      |> Result.map (fun updated -> if Option.is_some updated then Written else Conflict)
      |> saved
  in
  settled (store ())
;;

let write_approval_mode { config; agent; _ } { name; text; here } =
  let modes of_string =
    match of_string text, Option.bind here of_string with
    | None, _ -> Error (Refused "it is not an approval mode")
    | Some _, None -> Error (Refused "the approval mode in force here is not known")
    | Some mode, Some expected -> Ok (mode, expected)
  in
  let gate lane =
    let* mode, expected = modes Keeper_gate_mode.of_string in
    match Gate.save_mode ~expected ~config ~actor:agent lane mode with
    | Ok ((_ : Keeper_gate_mode.change), (_ : Gate.gate_mode_recovery)) -> Ok Written
    | Error Gate.Another_mode_in_force -> Error Conflict
    | Error (Gate.Auto_judge_unavailable reason | Gate.Mode_not_saved reason) ->
      Error (Refused reason)
  in
  settled
    (match Capture.approval_of_name name with
     | None -> Error (Refused "this release has no such approval mode")
     | Some Capture.Workspace_calls -> gate Gate.Workspace_calls
     | Some Capture.External_services -> gate Gate.External_services
     | Some (Capture.Keeper_tools keeper_name) ->
       let* mode, expected = modes Keeper_tool_approval_mode.mode_of_string in
       let* outcome =
         Keeper_tool_approval_mode.set_if_current
           (Keeper_tool_approval_mode.shared ())
           ~base_path:config.base_path
           ~actor:agent
           ~keeper_name
           ~expected
           mode
         |> refuse
       in
       (match outcome with
        | None -> Error Conflict
        | Some Keeper_tool_approval_mode.Applied -> Ok Written
        | Some (Keeper_tool_approval_mode.Applied_audit_failed reason) ->
          Log.Server.warn "settings import: %s: no audit record: %s" name reason;
          Ok Written))
;;

let write_subscription { config; agent; keeper_caller; _ } { text; here; name = _ } =
  let store () =
    let row text =
      Lane_addon_subscription.decode (Yojson.Safe.from_string text) |> refuse
    in
    let* subscription = row text in
    let* replaces =
      match here with
      | None -> Ok None
      | Some judged -> row judged |> Result.map Option.some
    in
    let* added =
      Lane_addon_subscription.add
        ~access:Lane_addon_sources.Operator_configuration
        ~keeper_caller
        ~config
        ~caller:agent
        ~replaces
        subscription
      |> Result.map_error Lane_addon_subscription.error_to_string
      |> refuse
    in
    Ok (match added with
      | None -> Conflict
      | Some Lane_addon_subscription.Durable -> Written
      | Some (Lane_addon_subscription.Unconfirmed detail) -> Unconfirmed detail)
  in
  settled (store ())
;;

let write_channel_binding { agent = actor_name; _ } { name; text; here } =
  let judged row =
    Option.map (fun row -> snd (Capture.channel_binding_document row)) row
    |> fun now -> Option.equal String.equal now here
  in
  let store () =
    let* binding = Capture.channel_binding_of_document ~name text |> refuse in
    (match binding with
     | Capture.Discord_row { target; keeper_name; stance } ->
       Channel_gate_discord_state.bind_target_if
         ~still:(fun row -> judged (Option.map (fun row -> Capture.Discord_row row) row))
         ~target
         ~keeper_name
         ~stance
         ~actor_name
     | Capture.Telegram_row { channel_id; keeper_name } ->
       Channel_gate_telegram_state.bind_if
         ~still:(fun row -> judged (Option.map (fun row -> Capture.Telegram_row row) row))
         ~channel_id
         ~keeper_name
         ~actor_name
     | Capture.Imessage_row { channel_id; keeper_name } ->
       Channel_gate_imessage_state.bind_if
         ~still:(fun row -> judged (Option.map (fun row -> Capture.Imessage_row row) row))
         ~channel_id
         ~keeper_name
         ~actor_name)
    |> Result.map (fun () -> Written)
    |> Result.map_error (fun error ->
      let reason = Channel_gate_binding_store.mutation_error_to_string error in
      match error with
      | Channel_gate_binding_store.Mutation_superseded -> Conflict
      | Channel_gate_binding_store.Mutation_audit_failed { binding_rollback_error = Some _; _ } ->
        Unconfirmed reason
      | Channel_gate_binding_store.Mutation_audit_failed { binding_rollback_error = None; _ }
      | Channel_gate_binding_store.Mutation_refused _
      | Channel_gate_binding_store.Mutation_read_failed _
      | Channel_gate_binding_store.Mutation_write_failed _ -> Refused reason)
  in
  settled (store ())
;;

(* Accounts do not move, so the id of an operator there is nobody here. A
   schedule's Lane act runs as its scheduler, and an operator's schedule is the
   one of the administrator who brings it. *)
let operator_here ~agent (actor : Schedule_domain.actor) =
  match actor.kind with
  | Schedule_domain.Human_operator ->
    { actor with Schedule_domain.id = agent; display_name = None }
  | Schedule_domain.Automated_actor | Schedule_domain.System -> actor
;;

let schedule_failure = function
  | Schedule_service.Store_error (Schedule_store.Schedule_already_exists | Schedule_store.Stale_instance _) ->
    Conflict
  | Schedule_service.Store_error (Schedule_store.Persistence_failed _) as error ->
    Unconfirmed (Schedule_service.service_error_to_string error)
  | ( Schedule_service.Invalid_request _
     | Schedule_service.Creation_rejected _
     | Schedule_service.Due_already_past _
     | Schedule_service.Store_error
         ( Schedule_store.Schedule_not_found
         | Schedule_store.Not_schedule_owner _
         | Schedule_store.Invalid_initial_status _
         | Schedule_store.Invalid_timing _
         | Schedule_store.Transition_refused _
         | Schedule_store.Occurrence_may_have_begun _
         | Schedule_store.Changed_due_already_past _
         | Schedule_store.Interval_below_runner_tick _
         | Schedule_store.Expiry_before_reachable_due _
         | Schedule_store.Running_wake_absent _
         | Schedule_store.Running_wake_settled _
         | Schedule_store.Schedule_not_due_candidate
         | Schedule_store.Running_attempt_superseded _
         | Schedule_store.Running_attempt_unavailable _
         | Schedule_store.Queued_wake_withdrawal_failed _
         | Schedule_store.Primary_ledger_unavailable _
         | Schedule_store.Corrupt_ledger _ ) ) as error ->
    Refused (Schedule_service.service_error_to_string error)
;;

let write_schedule { config; agent; _ } { name = id; text; here = _ } =
  let store () =
    let* request = Settings_arrival.schedule_of_text ~id text |> refuse in
    let passes_per_run =
      Option.bind
        (Schedule_payload_projection.kind request)
        Schedule_payload_projection.classify_kind
      |> Option.map Schedule_payload_projection.runner_passes_per_run
    in
    match
      Schedule_service.create
        config
        ~now:(Unix.gettimeofday ())
        ~runner_tick_sec:(Env_config_runtime_services.ScheduleRunner.interval_sec_live ())
        ?passes_per_run
        ~schedule_id:id
        ~requested_at:request.requested_at
        ?expires_at:request.expires_at
        ~requested_by:(operator_here ~agent request.requested_by)
        ~scheduled_by:(operator_here ~agent request.scheduled_by)
        ~due_at:request.due_at
        ~payload:(Schedule_domain.payload_to_yojson request.payload)
        ~source:request.source
        ~recurrence:request.recurrence
        ()
    with
    | Ok (_ : Schedule_domain.schedule_request) -> Ok Written
    | Error err -> Error (schedule_failure err)
  in
  settled (store ())
;;

(* The Skill list is read again so that a Keeper can use what arrived. *)
let write_skill { config; _ } ~installed_revision package =
  let base_path = config.base_path in
  let on_wait lock = Log.Server.info "settings import: waiting for %s" lock in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Skills.publish_operators ~on_wait ~base_path ~installed_revision package)
  with
  | Error (Skills.Revision_conflict (_ : Skills.inspection)) -> Conflict
  | Error (Skills.Published_but_unrecorded _ as error) -> Unconfirmed (Skills.error_message error)
  | Error
      (( Skills.Invalid_path _
       | Skills.Bundled_revision_conflict _
       | Skills.Io_error _
       | Skills.Exported_but_unsynced _
       | Skills.Retired_but_unrecorded _
       | Skills.Backup_move_pending _
       | Skills.Backup_move_unresolved _ ) as error) -> Refused (Skills.error_message error)
  | Ok (_ : string option) ->
    (match Server_skill_snapshot_runtime.refresh ~base_path with
     | Ok (_ : Skill_catalog_snapshot_service.publication) -> Written
     | Error reason ->
       Unconfirmed ("the Skill is saved and the Skill list did not follow: " ^ reason))
;;

let write_preset { config; _ } ~replaces (snapshot : Prompt_preset.snapshot) =
  let base_path = config.base_path in
  match replaces with
  | Some judged ->
    let still () =
      match Capture.preset_here ~config snapshot.name with
      | Ok (Some files) -> String.equal (Plan.preset_revision files) judged
      | Ok None | Error (_ : Capture.error) -> false
    in
    (match Prompt_preset.replace ~base_path ~still snapshot with
     | Ok true -> Written
     | Ok false -> Conflict
     | Error reason -> Refused reason)
  | None ->
    (match Prompt_preset.create ~base_path snapshot with
     | Ok () -> Written
     | Error (Prompt_preset.Already_exists (_ : string)) -> Conflict
     | Error ((Prompt_preset.Invalid_name _ | Prompt_preset.Failed _) as error) ->
       Refused (Prompt_preset.create_error_to_string error))
;;

(* An item [Server_settings_plan] gives no text for never gets here. *)
let write_document place item document =
  match item with
  | Item.Identity_overrides ->
    let directory = Filename.concat place.config_root Common.identity_overrides_dirname in
    write_file (Filename.concat directory document.name) document
  | Item.Groups -> write_group place document
  | Item.Runtime -> write_runtime place document
  | Item.Prompt_overrides -> write_prompt_override place document
  | Item.Keepers -> write_keeper place document
  | Item.Patches -> write_patch place document
  | Item.Candle_policy ->
    write_file
      (Config_dir_resolver.candle_toml_path_for_base_path ~base_path:place.config.base_path)
      document
  | Item.Lane_addons -> write_lane_addon place document
  | Item.Repositories -> write_repository place document
  | Item.Approval_modes -> write_approval_mode place document
  | Item.Skills | Item.Presets -> Refused "a folder is written whole"
  | Item.Lane_subscriptions -> write_subscription place document
  | Item.Channel_bindings -> write_channel_binding place document
  | Item.Schedules -> write_schedule place document
;;

let write place item ~name = function
  | Plan.Document { here; text } -> write_document place item { name; here; text }
  | Plan.Skill { installed_revision; package } -> write_skill place ~installed_revision package
  | Plan.Preset { replaces; snapshot } -> write_preset place ~replaces snapshot
;;

(* The rows were judged again a moment ago. What a document needs and only the
   file has was left out, or was refused before it. *)
let still_in_the_file = function
  | Plan.Needs_group group -> Some (Printf.sprintf "its group %s is not here yet" group)
  | Plan.Needs_keeper keeper -> Some (Printf.sprintf "its Keeper %s is not here yet" keeper)
  | Plan.Needs_services services ->
    Some ("the services it requires are not here yet: " ^ String.concat ", " services)
  | Plan.Accounts_not_ready _ -> None
;;

let decide place ({ item; name; seen } : chosen) (judged : Plan.judged option) =
  match judged with
  | None -> Refused "the file has no such document"
  | Some { row; to_write } ->
    if not (Option.equal String.equal seen row.seen)
    then Conflict
    else (
      match row.standing, to_write with
      | Plan.Refused reason, _ -> Refused reason
      | Plan.Same, _ -> Unchanged
      | (Plan.Add | Plan.Change _), None -> Refused "there is nothing to write"
      | (Plan.Add | Plan.Change _), Some arriving ->
        (match List.find_map still_in_the_file row.notes with
         | Some reason -> Refused reason
         | None -> write place item ~name arriving))
;;

let outcome_label = function
  | Written -> "written"
  | Unchanged -> "unchanged"
  | Refused _ -> "refused"
  | Conflict -> "conflict"
  | Unconfirmed _ -> "unconfirmed"
;;

(* A reason can quote the document, so the log gets the label alone. *)
let record ~config ~agent ~item ~name outcome =
  let label = outcome_label outcome in
  match
    Audit_log.log_action
      config
      ~agent_id:agent
      ~action:(Audit_log.Custom "settings_import")
      ~details:
        (`Assoc
            [ "item", `String item
            ; "name", `String name
            ; "outcome", `String label
            ])
      ~outcome:
        (match outcome with
         | Written | Unchanged -> Audit_log.Success
         | Refused _ | Conflict | Unconfirmed _ -> Audit_log.Failure label)
      ()
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Server.warn "settings import: no audit record of %s: %s" name (Printexc.to_string exn)
;;

(* A request that goes away does not stop a document halfway, or leave one
   written and unrecorded. A save that raises is this document's answer: the
   answers of the ones before it must still reach the operator. *)
let apply_document place (judged : Plan.judged list) (chosen : chosen) =
  Eio.Cancel.protect (fun () ->
    let of_this_name (judged : Plan.judged) =
      String.equal (Bundle.Document_name.to_string judged.row.name) chosen.name
    in
    let outcome =
      match decide place chosen (List.find_opt of_this_name judged) with
      | outcome -> outcome
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn -> Unconfirmed (Printexc.to_string exn)
    in
    record
      ~config:place.config
      ~agent:place.agent
      ~item:(Item.to_string chosen.item)
      ~name:chosen.name
      outcome;
    { chosen; outcome })
;;

let apply ?before_replace_patch ~(config : Workspace.config) ~agent ~keeper_caller ~bundled_skills bundle chosen =
  let place =
    { config
    ; agent
    ; keeper_caller
    ; before_replace_patch
    ; config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path:config.base_path
    }
  in
  List.concat_map
    (fun item ->
      match List.filter (fun (chosen : chosen) -> chosen.item = item) chosen with
      | [] -> []
      | chosen ->
        let judged =
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Plan.judge ~config ~bundled_skills bundle item)
        in
        List.map (apply_document place judged) chosen)
    Item.all
;;
