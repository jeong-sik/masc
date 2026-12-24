module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Patch_store = Patchbay_patch_store
module Offered_jacks = Patchbay_offered_jacks

(* ------------------------------------------------------------------------- *)
(* Payload-free enum projections                                             *)
(*                                                                           *)
(* graphql 0.14.0 compares enum values with physical equality (==), so every *)
(* type given to Schema.enum MUST contain only 0-argument constructors.      *)
(* ------------------------------------------------------------------------- *)

type member_status =
  | Member_idle
  | Member_busy
  | Member_stopped
[@@deriving enumerate]

let member_status_of : Patchbay_engine.member_status -> member_status = function
  | Patchbay_engine.Member_idle -> Member_idle
  | Patchbay_engine.Member_busy -> Member_busy
  | Patchbay_engine.Member_stopped -> Member_stopped

let member_status_name = function
  | Member_idle -> "IDLE"
  | Member_busy -> "BUSY"
  | Member_stopped -> "STOPPED"

(* ------------------------------------------------------------------------- *)
(* Internal projection records                                               *)
(* ------------------------------------------------------------------------- *)

type group_member_view = {
  member_name : string;
  member_status : member_status;
}

type group_view = {
  group_id : Patchbay_first_class.slug;
  group_name : string;
  group_description : string;
  group_instructions : string;
  group_goals : string list;
  group_required_identities : string list;
  group_checks : Keeper_group_check.t list;
  members : group_member_view list;
  group_out_jacks : Offered_jacks.out_jack_view list;
}

type group_has_members_view = {
  conflict_group_id : string;
  conflict_members : string list;
}

type save_group_outcome =
  | Save_group_ok of group_view
  | Save_group_validation_failure of string
  | Save_group_created_sync_failed of string

type delete_group_outcome =
  | Delete_group_ok of string
  | Delete_group_not_found of string
  | Delete_group_has_members of group_has_members_view
  | Delete_group_validation_failure of string

type set_group_success_view = {
  assigned_keeper_name : string;
  assigned_group_id : string option;
}

type set_group_outcome =
  | Set_group_ok of set_group_success_view
  | Set_group_not_found of string
  | Set_group_profile_not_found of string
  | Set_group_validation_failure of string

(* ------------------------------------------------------------------------- *)
(* Projection builders                                                       *)
(* ------------------------------------------------------------------------- *)

let project_group ~base_path ~member_names (group : Keeper_group_config.t) :
    group_view =
  let members =
    member_names
    |> List.sort_uniq String.compare
    |> List.map (fun name ->
           {
             member_name = name;
             member_status =
               member_status_of (Patchbay_group_rosters.keeper_status ~base_path name);
           })
  in
  {
    group_id = group.id;
    group_name = group.name;
    group_description = group.description;
    group_instructions = group.instructions;
    group_goals = group.goals;
    group_required_identities = group.required_identities;
    group_checks = group.checks;
    members;
    group_out_jacks =
      (* A group's ports name no add-on, so no installation decides them. *)
      Offered_jacks.offered_out_jacks_of_owner
        ~rings:(Offered_jacks.rings_outside_patch ~installed:[])
        (Patchbay_first_class.Mod_group group.id);
  }

let keeper_references_for_group ~exact_slug ~base_path
    (gid : Patchbay_first_class.slug) =
  let target = Patchbay_first_class.slug_to_string gid in
  let snap = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let names = (Keeper_types_profile.snapshot_configured_keeper_names snap :> string list) in
  let matches_group raw =
    if exact_slug then
      match Patchbay_first_class.validate_slug raw with
      | Ok parsed -> Patchbay_first_class.equal_slug parsed gid
      | Error _ -> false
    else String.equal (String.trim raw) target
  in
  List.fold_left
    (fun (refs_acc, unreadable_acc) keeper_name ->
      match Keeper_types_profile.snapshot_keeper_declaration snap keeper_name with
      | Error _ -> (refs_acc, keeper_name :: unreadable_acc)
      | Ok decl -> (
          match decl.declared_group with
          | Some raw when matches_group raw ->
              (keeper_name :: refs_acc, unreadable_acc)
          | Some _ | None -> (refs_acc, unreadable_acc)))
    ([], []) names
  |> fun (refs, unreadable) ->
  (List.sort_uniq String.compare refs, List.sort_uniq String.compare unreadable)

type group_goal_check =
  | Group_goals_exist
  | Group_goals_missing of string list
  | Group_goals_unverifiable of Goal_store.unavailable

(* RFC keeper-group-is-a-config-file-that-names-its-goals D4: a group save
   refuses a goal id the Goal store does not hold. A store that cannot be read
   refuses it too, because nothing then shows the ids exist. A save that names
   no goal reads nothing. Blank ids are left to [Keeper_group_config.save_atomic],
   which refuses them. *)
let check_group_goals ~(config : Workspace_utils.config) goals =
  let named =
    goals |> List.map String.trim
    |> List.filter (fun goal_id -> not (String.equal goal_id ""))
  in
  match named with
  | [] -> Group_goals_exist
  | _ :: _ -> (
      match Goal_store.load_goals_by_id_result config with
      | Error err -> Group_goals_unverifiable err
      | Ok goals_by_id -> (
          match
            named
            |> List.filter (fun goal_id ->
                   not (Goal_store.Goal_id_map.mem goal_id goals_by_id))
            |> List.sort_uniq String.compare
          with
          | [] -> Group_goals_exist
          | missing -> Group_goals_missing missing))

(* RFC a-production-template-brings-qualified-desks-and-typed-checks D2: a
   group write refuses an identity id no [config/identity/<id>.toml] declares,
   so a typo is not stored as a requirement nobody can meet. A declaration that
   does not read still names its id, so it is not refused here. *)
let unknown_group_identities required =
  let declared =
    Keeper_oauth_declarations.all () |> List.map Keeper_oauth_declarations.id_of
  in
  required
  |> List.map String.trim
  |> List.filter (fun id -> not (String.equal id "" || List.mem id declared))
  |> List.sort_uniq String.compare

let unknown_group_identities_message unknown =
  Printf.sprintf "%s names services that are not declared: %s"
    Keeper_group_config.required_identities_field (String.concat ", " unknown)

(* What a save stores in [[requires]]. A save that passes no list keeps what
   the file it replaces holds, so a client that edits a group without knowing
   the table does not erase it. A file that is there and does not read cannot
   be kept from, so that save has to pass the list. Only a list the caller
   passes is checked against the declared services: a kept one was checked
   when it was written, and a service a later release stops shipping must not
   block a rename. *)
let required_identities_to_store ~kept required_identities =
  match required_identities with
  | Some required -> (
      match unknown_group_identities required with
      | [] -> Ok required
      | _ :: _ as unknown -> Error (unknown_group_identities_message unknown))
  | None -> (
      match Lazy.force kept with
      | Ok None -> Ok []
      | Ok (Some (existing : Keeper_group_config.t)) ->
          Ok existing.required_identities
      | Error _ as err -> err)

(* The group a save replaces, read once for everything the save keeps from
   it, and only when the save leaves something out. [Ok None] when there is
   nothing to keep: a create, or no file yet. A file that does not read
   cannot be kept from, so the save has to pass every list it holds. *)
let group_to_keep ~config_root ~create_only ~id =
  lazy
    (if create_only then Ok None
     else
       match Keeper_group_config.load_one ~config_root ~id with
       | Ok existing -> Ok existing
       | Error err ->
           Error
             (Printf.sprintf
                "the group file does not read, so what it holds cannot be kept; pass requiredIdentities and checks to replace it (%s)"
                (Keeper_group_config.read_error_to_string err)))

(* One definition as saveKeeperGroup takes it, before
   {!Keeper_group_check.make} reads it. *)
type check_input = {
  check_name : string;
  check_runner : string option;
  check_harness_sha256 : string option;
  check_timeout_sec : int option;
  check_argv : string list;
  check_steps : string list;
}

let check_input_arg =
  Arg.obj "PatchbayGroupCheckInput"
    ~doc:"One [check.<name>] table of a group file, as saveKeeperGroup stores it."
    ~fields:
      Arg.
        [ arg "name" ~doc:"The check's name, with the group id's grammar."
            ~typ:(non_null string)
        ; arg "runner"
            ~doc:"The checker box: an SSH endpoint name from runtime.toml. Omit it while no box is chosen; the check cannot run until one is."
            ~typ:string
        ; arg "harnessSha256"
            ~doc:"The SHA-256 of a harness bundle in the config folder's check-harnesses, as uploadCheckHarness returns it. Omit it while there is none; the check cannot run until there is."
            ~typ:string
        ; arg "timeoutSec"
            ~doc:"Seconds after which masc cuts the run, at least 1. Omit it while there is none; the check cannot run until there is."
            ~typ:int
        ; arg "argv" ~doc:"The command. Its first word names the program."
            ~typ:(non_null (list (non_null string)))
        ; arg "steps" ~doc:"The failure steps the check may report, each named once."
            ~typ:(non_null (list (non_null string)))
        ]
    ~coerce:(fun check_name check_runner check_harness_sha256 check_timeout_sec check_argv
               check_steps ->
      { check_name; check_runner; check_harness_sha256; check_timeout_sec; check_argv;
        check_steps })

(* What a save stores as [[check.<name>]] tables, kept or passed the way
   {!required_identities_to_store} keeps [[requires]]: a client that edits a
   group without knowing the tables does not erase them, and [] clears them.
   A passed list is read by the rule a group file is read by. *)
let checks_to_store ~kept checks =
  match checks with
  | Some inputs ->
      let rec make acc = function
        | [] -> Keeper_group_check.validate_list (List.rev acc)
        | input :: rest -> (
            match
              Keeper_group_check.make ~name:input.check_name ~runner:input.check_runner
                ~harness_sha256:input.check_harness_sha256
                ~timeout_sec:input.check_timeout_sec ~argv:input.check_argv
                ~steps:input.check_steps
            with
            | Ok check -> make (check :: acc) rest
            | Error _ as err -> err)
      in
      make [] inputs
  | None -> (
      match Lazy.force kept with
      | Ok None -> Ok []
      | Ok (Some (existing : Keeper_group_config.t)) -> Ok existing.checks
      | Error _ as err -> err)

(* The GraphQL group save, delete and assignment hold the group config lock
   ([Keeper_group_config.with_group_config_lock]) from their read through their
   write.
   - A save reads omitted lists inside it, so two saves that set different
     lists cannot write back each other's old list.
   - A delete holds it from the member check through the unlink, so no save,
     config patch, assignment, keeper_up or declaration commit can land in
     between and bring the group file back or join the group unseen. It
     also refuses while a Keeper config journal awaits recovery, because
     recovery writes a Keeper file back without this lock.
   - An assignment holds it from its group check through its write, like
     keeper_up and the Keeper declaration commit.
   A Keeper file edited outside the server can still name a group with no
   file. Readers resolve it as [Keeper_group_config.Missing_group].
   A failed release is logged here; the write it followed stands. *)
let with_group_config_lock ~base_path f =
  match Keeper_group_config.with_group_config_lock ~base_path f with
  | Error _ as error -> error
  | Ok { Keeper_group_config.value; release_error } ->
      Option.iter
        (fun detail ->
          Log.Keeper.warn "graphql_patchbay: group lock release warning: %s"
            detail)
        release_error;
      Ok value

let save_keeper_group ~(config : Workspace_utils.config) ~create_only ~id ~name ~description
    ~instructions ~goals ~required_identities ~checks : save_group_outcome =
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  match Patchbay_first_class.validate_slug id with
  | Error reason -> Save_group_validation_failure reason
  | Ok valid_id -> (
      match check_group_goals ~config goals with
      | Group_goals_unverifiable err ->
          Save_group_validation_failure
            (Printf.sprintf "cannot verify [group].goals: %s"
               (Goal_store.unavailable_to_string err))
      | Group_goals_missing missing ->
          Save_group_validation_failure
            (Printf.sprintf "[group].goals names goal ids that do not exist: %s"
               (String.concat ", " missing))
      | Group_goals_exist ->
        let store () =
          let kept = group_to_keep ~config_root ~create_only ~id:valid_id in
          match required_identities_to_store ~kept required_identities with
          | Error reason -> Error (Save_group_validation_failure reason)
          | Ok required_identities -> (
              match checks_to_store ~kept checks with
              | Error reason -> Error (Save_group_validation_failure reason)
              | Ok checks ->
              let group =
                {
                  Keeper_group_config.id = valid_id;
                  name;
                  description;
                  instructions;
                  goals;
                  required_identities;
                  checks;
                }
              in
              let saved =
                if create_only then
                  Keeper_group_config.create_atomic ~config_root group
                else
                  Keeper_group_config.save_atomic ~config_root group
                  |> Result.map_error (fun reason ->
                         Keeper_group_config.Write_refused reason)
              in
              match saved with
              | Error (Keeper_group_config.Write_refused reason) ->
                  Error (Save_group_validation_failure reason)
              | Error (Keeper_group_config.Created_sync_failed reason) ->
                  Error (Save_group_created_sync_failed reason)
              | Ok () -> Ok group)
        in
        (match with_group_config_lock ~base_path store with
         | Error reason -> Save_group_validation_failure reason
         | Ok (Error outcome) -> outcome
         | Ok (Ok group) ->
              let normalized =
                {
                  group with
                  Keeper_group_config.name = String.trim name;
                  goals = List.map String.trim goals;
                  required_identities =
                    List.map String.trim group.required_identities;
                }
              in
              let member_names, _ =
                keeper_references_for_group ~exact_slug:true ~base_path
                  valid_id
              in
              Save_group_ok
                (project_group ~base_path ~member_names normalized)))

let delete_keeper_group ~(config : Workspace_utils.config) ~id :
    delete_group_outcome =
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  match Patchbay_first_class.validate_slug id with
  | Error reason -> Delete_group_validation_failure reason
  | Ok valid_id -> (
      let delete_unreferenced () =
        let referenced_by, unreadable =
          keeper_references_for_group ~exact_slug:false ~base_path valid_id
        in
        match (referenced_by, unreadable) with
        | [], _ :: _ ->
            Delete_group_validation_failure
              (Printf.sprintf
                 "cannot verify whether unreadable keeper declarations \
                  reference group '%s': %s"
                 (Patchbay_first_class.slug_to_string valid_id)
                 (String.concat ", " unreadable))
        | _ :: _, _ | [], [] -> (
            match
              Keeper_group_config.delete_group ~config_root ~referenced_by
                ~id:valid_id
            with
            | Ok () ->
                Delete_group_ok (Patchbay_first_class.slug_to_string valid_id)
            | Error (Keeper_group_config.Group_not_found gid) ->
                Delete_group_not_found
                  (Patchbay_first_class.slug_to_string gid)
            | Error
                (Keeper_group_config.Group_has_members { id = gid; members }) ->
                Delete_group_has_members
                  {
                    conflict_group_id = Patchbay_first_class.slug_to_string gid;
                    conflict_members = members;
                  }
            | Error (Keeper_group_config.Delete_io_error msg) ->
                Delete_group_validation_failure msg)
      in
      (* A Keeper config journal that awaits recovery writes its
         before-image back on restart, and that file can name this group
         while no Keeper file does now. Every journal is staged by a commit
         that holds the group config lock, so none appears while this delete
         holds it. [check_resolved] also confirms that a cleared journal
         stays cleared. *)
      let delete () =
        let refused reason =
          Delete_group_validation_failure
            (Printf.sprintf "group '%s' cannot be deleted: %s"
               (Patchbay_first_class.slug_to_string valid_id)
               reason)
        in
        match
          Keeper_config_journal.check_resolved
            ~runtime_config_path:
              (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
        with
        | Ok () -> delete_unreferenced ()
        | Error (Keeper_config_journal.Pending record) ->
            refused
              (Printf.sprintf
                 "a Keeper configuration write awaits recovery (tx=%s \
                  keeper=%s), and recovery may write that Keeper file back \
                  naming this group; restart the server to recover"
                 record.Keeper_config_journal.tx_id
                 record.Keeper_config_journal.keeper_name)
        | Error (Keeper_config_journal.Unreadable detail) ->
            refused
              ("the Keeper configuration journal cannot be read: " ^ detail)
        | Error (Keeper_config_journal.Retirement_unconfirmed detail) ->
            refused
              ("clearing the Keeper configuration journal is unconfirmed: "
             ^ detail)
      in
      match with_group_config_lock ~base_path delete with
      | Error reason -> Delete_group_validation_failure reason
      | Ok outcome -> outcome)

let set_keeper_group ~(config : Workspace_utils.config) ~keeper_name ~group_id :
    set_group_outcome =
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  match Keeper_id.Keeper_name.of_string keeper_name with
  | Error reason ->
      Set_group_validation_failure
        (Printf.sprintf "invalid keeper name %S: %s" keeper_name reason)
  | Ok valid_keeper -> (
      let valid_keeper_name = Keeper_id.Keeper_name.to_string valid_keeper in
      let keeper_path =
        Config_dir_resolver.keeper_toml_path_for_base_path ~base_path
          valid_keeper_name
      in
      let profile_file () =
        match Unix.lstat keeper_path with
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then Error `Not_found
            else
              Error
                (`Validation
                  (Printf.sprintf "cannot inspect keeper profile '%s': %s"
                     valid_keeper_name (Unix.error_message code)))
        | st ->
            if st.Unix.st_kind <> Unix.S_REG then
              Error
                (`Validation
                  (Printf.sprintf "keeper profile '%s' is not a regular file"
                     valid_keeper_name))
            else Ok ()
      in
      let profile_check () =
        match
          Keeper_access.operator_edits_definition ~keeper:valid_keeper_name
        with
        | Error refusal ->
            Error
              (`Validation
                (Keeper_access.definition_refusal_to_string
                   ~keeper:valid_keeper_name refusal))
        | Ok () -> profile_file ()
      in
      let group_edit () =
        match group_id with
        | None -> Ok (("group", Keeper_toml_loader.Remove), None)
        | Some raw ->
            if String.equal (String.trim raw) "" then
              Error
                (`Validation "groupId must not be blank; pass null to unassign")
            else (
              match Keeper_group_config.resolve_stored_group ~config_root raw with
              | Error (Keeper_group_config.No_group_file gid) ->
                  Error
                    (`Group_not_found (Patchbay_first_class.slug_to_string gid))
              | Error
                  (( Keeper_group_config.Not_a_group_id _
                   | Keeper_group_config.Unreadable_group_file _ ) as error) ->
                  Error
                    (`Validation
                      (Keeper_group_config.stored_group_error_to_string error))
              | Ok gid ->
                  let gid_str = Patchbay_first_class.slug_to_string gid in
                  Ok
                    ( ( "group"
                      , Keeper_toml_loader.Set
                          (Keeper_toml_loader.Toml_string gid_str) )
                    , Some gid_str ))
      in
      (* A manifest-only write takes the Keeper manifest lock and the runtime
         config lock the way keeper_up, preset restore and removal do, so none
         of them writes the same file in between. The profile is checked again
         inside the lock: a removal may have deleted the file since the first
         check, which runs before the lock so an unknown name leaves no lock
         file behind. *)
      let write_group_field field_edit resolved_group_id =
        match
          Runtime_config_file.with_manifest_config_lock ~manifest_path:keeper_path
            ~runtime_config_path:
              (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
            (fun () ->
              Ok
                (match profile_check () with
                | Error missing -> Error missing
                | Ok () ->
                    Ok
                      (Keeper_toml_loader.edit_keeper_toml_fields_strict_staged
                         ~path:keeper_path [ field_edit ])))
        with
        | Error reason -> Set_group_validation_failure reason
        | Ok (Error `Not_found) -> Set_group_profile_not_found valid_keeper_name
        | Ok (Error (`Validation reason)) -> Set_group_validation_failure reason
        | Ok (Ok (Ok ())) ->
            Keeper_types_profile.invalidate_keeper_profile_snapshots ();
            Set_group_ok
              {
                assigned_keeper_name = valid_keeper_name;
                assigned_group_id = resolved_group_id;
              }
        | Ok (Ok (Error failure)) ->
            (match failure.stage with
            | Fs_compat.After_rename ->
                Keeper_types_profile.invalidate_keeper_profile_snapshots ()
            | Fs_compat.Before_rename -> ());
            Set_group_validation_failure
              (Fs_compat.atomic_replace_failure_to_string failure)
      in
      let assign () =
        match profile_check () with
        | Error `Not_found -> Set_group_profile_not_found valid_keeper_name
        | Error (`Validation reason) -> Set_group_validation_failure reason
        | Ok () -> (
            match group_edit () with
            | Error (`Group_not_found missing_id) ->
                Set_group_not_found missing_id
            | Error (`Validation reason) -> Set_group_validation_failure reason
            | Ok (field_edit, resolved_group_id) ->
                write_group_field field_edit resolved_group_id)
      in
      match with_group_config_lock ~base_path assign with
      | Error reason -> Set_group_validation_failure reason
      | Ok outcome -> outcome)
