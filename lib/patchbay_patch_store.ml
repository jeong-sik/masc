(* Saving and deleting a patch file: the checks, the patches lock and the
   write. GraphQL [savePatch]/[deletePatch] and the account server's MCP
   patch tools call [save] and [delete]; each caller decides who may call
   and maps the outcome to its own answer. *)

(* The disk step a save or delete could not finish. *)
type storage_step =
  | Make_config_dir
  | Check_config_root
  | Take_patches_lock
  | Read_patch_file
  | Save_step of Patchbay_toml.storage_step
  | Remove_patch_file

(* [detail] is the system error. It names host paths, and Printexc writes a
   path with %S, so no substring rule finds every form of it: only the
   operator reads [detail]. *)
type storage_failure = {
  step : storage_step;
  patch_id : string;
  detail : string;
}

let storage_step_to_string = function
  | Make_config_dir -> "could not create its configuration directory"
  | Check_config_root -> "could not read its configuration directory"
  | Take_patches_lock -> "could not lock the patches directory"
  | Read_patch_file -> "could not read the stored patch file"
  | Save_step Patchbay_toml.Read_patches_dir ->
      "could not read the patches directory"
  | Save_step Patchbay_toml.Make_patches_dir ->
      "could not create the patches directory"
  | Save_step Patchbay_toml.Write_patch_file -> "could not write the patch file"
  | Remove_patch_file -> "could not remove the patch file"

let storage_failure_reason ~via ~(caller : Patchbay_toml.caller)
    ~(outcome : [ `Saved | `Deleted ]) (failure : storage_failure) =
  Log.Keeper.warn "patchbay_patch_store: %s storage failure patch=%s step=%s: %s"
    via failure.patch_id
    (storage_step_to_string failure.step)
    failure.detail;
  let sentence =
    Printf.sprintf "the server %s, so patch '%s' was not %s"
      (storage_step_to_string failure.step)
      failure.patch_id
      (match outcome with `Saved -> "saved" | `Deleted -> "deleted")
  in
  match caller with
  | Patchbay_toml.Operator _ -> sentence ^ ": " ^ failure.detail
  | Patchbay_toml.Person _ | Patchbay_toml.Service -> sentence

(* ------------------------------------------------------------------------- *)
(* Config root and file loading                                              *)
(* ------------------------------------------------------------------------- *)

let config_root_of (config : Workspace_utils.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

let is_enoent_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) -> code = Unix.ENOENT
  | (_ : Unix.stats) -> false

let ensure_dir dir =
  match Fs_compat.mkdir_p dir with
  | () -> Ok ()
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "mkdir %s: %s" dir (Unix.error_message code))
  | exception Sys_error msg -> Error msg

type regular_file_read =
  | File_absent
  | File_contents of string
  | File_read_error of string

let read_regular_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then File_absent
      else
        File_read_error
          (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | st ->
      if st.Unix.st_kind <> Unix.S_REG then
        File_read_error (Printf.sprintf "%s is not a regular file" path)
      else (
        match Fs_compat.load_file path with
        | content -> File_contents content
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then File_absent
            else
              File_read_error
                (Printf.sprintf "read %s: %s" path (Unix.error_message code))
        | exception Sys_error msg ->
            if is_enoent_path path then File_absent else File_read_error msg)

type patch_read_error =
  | Patch_io_error of string
  | Patch_parse_error of string  (* Original contents for the independent rule check. *)

let load_patch_one ~config_root ~id :
    (Patchbay_toml.patch_doc option, patch_read_error) result =
  let path = Patchbay_toml.patch_file_path ~config_root ~id in
  match read_regular_file path with
  | File_absent -> Ok None
  | File_read_error msg -> Error (Patch_io_error msg)
  | File_contents content -> (
      match Patchbay_toml.parse_stored ~id content with
      | Ok doc -> Ok (Some doc)
      | Error _ -> Error (Patch_parse_error content))

(* The Keepers of a group as the routing engine's rosters name them now. *)
let group_members_now ~(config : Workspace_utils.config) ~config_root =
  let groups =
    Patchbay_group_rosters.load_group_members ~base_path:config.base_path
      ~config_root
  in
  fun group ->
    match
      List.find_opt
        (fun (id, (_ : string list)) ->
          Patchbay_first_class.equal_slug id group)
        groups
    with
    | Some ((_ : Patchbay_first_class.slug), names) -> names
    | None -> []

(* A walk borrows an operator Keeper. The authorization records decide
   eligibility as for a running turn. A missing record, a person's Keeper
   or an unreadable zone cannot establish operator authority. *)
let is_operator_keeper keeper_name =
  match Keeper_access.caller_of_keeper_turn keeper_name with
  | Keeper_access.Operator_keeper_turn -> true
  | Keeper_access.Caller (_ : Auth_gate.authenticated)
  | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Keeper_access.Unresolved_turn
  | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
      false

(* A Keeper's refusal over a stored patch that does not parse. The parse
   error quotes the file's values (a cover path, an address), which can name
   host paths, so the sentence holds only the patch id. The operator is not
   refused here and reads the parse error from Query.patchbay. *)
let unparsable_stored_patch_reason ~id ~action =
  Printf.sprintf
    "stored patch '%s' does not parse, so only the Operator may %s it" id
    action

(* A Keeper's draft that [Patchbay_toml.parse_toml] refuses for what only an
   Operator declares answers as an authority refusal: read from the raw TOML,
   any [[walks]], [[judges]] or [[outside_text]] table or any cable into an operator port
   ([Patchbay_toml.needs_operator_authority] on the parsed patch). *)
let pairs_declare_tables key pairs =
  match List.assoc_opt key pairs with
  | Some (Otoml.TomlTableArray (_ :: _) | Otoml.TomlArray (_ :: _)) -> true
  | Some
      ( Otoml.TomlTableArray [] | Otoml.TomlArray [] | Otoml.TomlString _
      | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlTable _
      | Otoml.TomlInlineTable _ )
  | None ->
      false

let root_pairs content =
  match Otoml_strings.parse content with
  | Ok (Otoml.TomlTable pairs) -> Some pairs
  | Ok
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
      | Otoml.TomlTableArray _ )
  | Error _ ->
      None

(* Whether the jack a cable writes under [key] is one only an operator wires. *)
let names_operator_port fields key parse needs_operator =
  match List.assoc_opt key fields with
  | Some (Otoml.TomlString raw) -> (
      match parse raw with Ok jack -> needs_operator jack | Error _ -> false)
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ )
  | None ->
      false

let toml_declares_operator_parts toml =
  match root_pairs toml with
  | None -> false
  | Some pairs -> (
      List.exists
        (fun table -> pairs_declare_tables table pairs)
        [ "walks"; "judges"; "outside_text" ]
      ||
      match List.assoc_opt "cables" pairs with
      | Some (Otoml.TomlArray items | Otoml.TomlTableArray items) ->
          List.exists
            (function
              | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
                  names_operator_port fields "to" Patchbay_first_class.parse_in_jack
                    (fun jack ->
                      Patchbay_first_class.requires_operator_authority_in_port
                        jack.Patchbay_first_class.port)
                  || names_operator_port fields "from"
                       Patchbay_first_class.parse_out_jack (fun jack ->
                         Patchbay_first_class.requires_operator_authority_out_port
                           jack.Patchbay_first_class.port)
              | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
              | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
              | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
              | Otoml.TomlLocalTime _ | Otoml.TomlArray _
              | Otoml.TomlTableArray _ ->
                  false)
            items
      | Some
          ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
          | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
          | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ )
      | None ->
          false)

let check_enabled_panel_wiring (patch : Patchbay_toml.patch_doc) =
  let open Result.Syntax in
  let utilities = patch.utilities in
  match Patchbay_panel_wiring.presets ~utilities with
  | [] -> Ok ()
  | _ when not patch.enabled -> Ok ()
  | presets ->
      let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
      let orders = List.map Runtime_lane.id snapshot.rs_lanes in
      let check preset =
        let wiring = Patchbay_panel_wiring.of_patch ~utilities ~cables:patch.cables ~preset in
        let* plan =
          Patchbay_panel_wiring.plan ~default_order:snapshot.rs_default_route wiring
          |> Result.map_error Panel_seat_graph.error_to_string
        in
        let unknown_order (step : Panel_seat_graph.step) =
          match step.kind with
          | Model model | Compare model ->
              if List.mem model.order orders then None else Some (step.id, model.order)
          | Input | Collect _ | Output -> None
        in
        match List.find_map (List.find_map unknown_order) plan.waves with
        | None -> Ok ()
        | Some (id, name) ->
            Error (Printf.sprintf "패치 %s의 패널 %s에서 %s에 지정한 모델 순서 %s가 없습니다."
              patch.id (Patchbay_first_class.slug_to_string preset) id name)
      in
      List.fold_left (fun result preset -> Result.bind result (fun () -> check preset)) (Ok ()) presets

(* The operator can install a policy before the first launch, so a declaration is
   enough. The owner registry is authoritative in account mode, even for a stopped
   Keeper. *)
let keeper_standing ~base_path keeper_name =
  let declared () =
    Sys.file_exists
      (Filename.concat
         (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
         (keeper_name ^ Config_dir_resolver.keeper_toml_suffix))
  in
  match Runtime_account_access.keeper_access_environment () with
  | Multi_account_zone _ ->
    (match Runtime_account_access.engine_keeper_admission keeper_name with
     | Registered_operator_keeper | Active_person_keeper _ -> `Registered
     | Unregistered_keeper -> if declared () then `Declared else `Absent
     | Owner_disabled _ | Authz_uncertain -> `Absent)
  | Test_operator_access | No_keeper_access ->
    if Keeper_registry.is_registered ~base_path keeper_name then `Registered
    else if declared () then `Declared
    else `Absent

let inspect_outside_text ~base_path rows =
  let notices = ref [] in
  let keeper keeper_name : Patchbay_toml.outside_text_keeper =
    match keeper_standing ~base_path keeper_name with
    | `Absent -> Not_registered
    | `Declared ->
      (* Keeper_native_posture rechecks the patch at launch. *)
      Registered Outside_text_laws.No_client
    | `Registered ->
      if Option.is_none (Keeper_meta_contract.runtime_route_of_keeper_name keeper_name) then
        (* No client yet. Keeper_native_posture rechecks the patch at launch. *)
        Registered Outside_text_laws.No_client
      else
        match Keeper_effective_tool_surface.approval_surface ~base_path ~keeper_name with
        | Error _ -> Posture_unavailable
        | Ok { strongest_posture; direct_mcp } ->
          if direct_mcp then
            notices :=
              Printf.sprintf
                "%s의 Claude Code가 외부 MCP 서버에 직접 보내는 요청은 MASC에서 승인할 수 없습니다. \
                 승인 규칙이 켜져 있는 동안 직접 연결을 끕니다. MASC를 거치는 도구는 계속 사용할 수 있습니다."
                keeper_name :: !notices;
          Registered (match strongest_posture with
            | Runtime_native_tools.Native_none -> Outside_text_laws.Native_none
            | Native_read -> Outside_text_laws.Native_read
            | Native_full -> Outside_text_laws.Native_full)
  in
  let errors = Patchbay_toml.outside_text_problems ~keeper rows in
  errors, List.rev !notices

let outside_text_problems ~base_path rows =
  let errors, notices = inspect_outside_text ~base_path rows in
  errors @ notices

let check_outside_text ~base_path (doc : Patchbay_toml.patch_doc) =
  (* Turning a patch off must still work after a Keeper changes or leaves. *)
  if not doc.enabled then Ok ()
  else
    match inspect_outside_text ~base_path doc.outside_text with
    | [], _ -> Ok ()
    | first :: _, _ -> Error first

(* Nothing is delivered along a tool cable, so no failed delivery tells that its
   Keeper does not exist or that its judge has no model left to ask. A patch that
   is off takes no call, and a judge that no cable names is asked about none. So
   turning the patch off or taking the cable out must still work after a Keeper or
   an order is renamed or gone. *)
let tool_cable_problems ~base_path (doc : Patchbay_toml.patch_doc) =
  let missing_keeper ({ keeper; patch_id } : Patchbay_tool_cables.wired_keeper) =
    match keeper_standing ~base_path keeper with
    | `Registered | `Declared -> None
    | `Absent ->
        Some
          (Printf.sprintf
             "패치 %s의 도구 케이블이 가리키는 %s가 등록된 Keeper 목록에 없습니다."
             patch_id keeper)
  in
  let missing_order orders (judge : Patchbay_judges.judge) =
    match judge.order with
    | Some name when not (List.exists (String.equal name) orders) ->
        Some
          (Printf.sprintf
             "패치 %s의 심판 %s에 적힌 모델 순서 %s가 없습니다. 이대로면 심판이 답하지 못해, 맡은 도구 호출이 모두 멈춥니다."
             doc.id (Patchbay_first_class.slug_to_string judge.id) name)
    | Some (_ : string) | None -> None
  in
  if not doc.enabled then []
  else
    let orders = List.map Runtime_lane.id (Runtime.lanes ()) in
    let asked = Patchbay_tool_cables.judges_asked ~patch_id:doc.id doc.cables in
    let is_asked (judge : Patchbay_judges.judge) =
      List.exists (Patchbay_first_class.equal_slug judge.id) asked
    in
    List.filter_map missing_keeper (Patchbay_tool_cables.wired ~patch_id:doc.id doc.cables)
    @ List.filter_map (missing_order orders) (List.filter is_asked doc.judges)

let check_tool_cables ~base_path doc =
  match tool_cable_problems ~base_path doc with
  | [] -> Ok ()
  | first :: _ -> Error first

let revision_of_canonical_toml toml = Agent_core_sha256.digest_string toml

let revision doc = revision_of_canonical_toml (Patchbay_toml.to_toml_string doc)

type replaces =
  | Whatever_is_stored
  | Nothing
  | Revision of Agent_core_sha256.t

let replacement ~create_only ~expected_revision =
  match create_only, expected_revision with
  | true, Some _ -> None
  | true, None -> Some Nothing
  | false, Some value -> Some (Revision value)
  | false, None -> Some Whatever_is_stored

type 'a submission =
  | Saved of 'a
  | Save_validation_failure of string
  | Save_jack_refused of string
  | Save_walk_law_failure of Patchbay_wiring.refusal list
  | Save_authority_denied of string
  | Save_already_exists of string
  | Save_revision_conflict of string
  | Save_storage_failure of storage_failure

type save_outcome = Patchbay_toml.patch_doc submission

let refused_document (err : Patchbay_toml.parse_error) =
  let reason = Patchbay_toml.parse_error_to_string err in
  match err with
  | Patchbay_toml.Unknown_jack _ -> Save_jack_refused reason
  | Patchbay_toml.Invalid_toml _ | Patchbay_toml.Invalid_schema _
  | Patchbay_toml.Invalid_graph _ ->
      Save_validation_failure reason

(* What the stored patch has, or may have, and the edit does not name. Both are
   said at once: who follows a refusal about the rules alone would write over
   judges that nobody mentioned. *)
let left_out ~(stored : Patchbay_toml.sections) ~(edit : Patchbay_toml.sections) =
  let missing what sections =
    Some
      (Printf.sprintf
         "The stored %s are missing from this edit or could not be read. \
          Copy your edits, discard the draft and reload Rack to review the stored patch. \
          To remove all of them in TOML, put %s before [patch]."
         what sections)
  in
  match
    ( stored.has_rules && not edit.has_rules,
      stored.has_judges && not edit.has_judges )
  with
  | false, false -> None
  | true, false -> missing "approval rules" "outside_text = []"
  | false, true -> missing "judges" "judges = []"
  | true, true ->
      missing "approval rules and judges" "outside_text = [] and judges = []"

(* [replaces] is checked against the file read inside the lock that the write
   takes. The id may have been taken, or the patch saved by someone else,
   since the caller last listed the patches. A file that does not parse is
   not in that list at all, so it is neither nothing nor the revision the
   caller read. *)
let submit ~publish ~accepted ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~replaces ~id ~toml =
  let config_root = config_root_of config in
  match Patchbay_toml.validate_patch_id id with
  | Error reason -> Save_validation_failure reason
  | Ok valid_id -> (
      let storage step detail =
        { step; patch_id = valid_id; detail }
      in
      match ensure_dir config_root with
      | Error detail -> Save_storage_failure (storage Make_config_dir detail)
      | Ok () -> (
          let write_res =
            Patchbay_patch_files.with_lock ~config_root (fun () ->
                let replacing (doc : Patchbay_toml.patch_doc) =
                  Ok
                    ( Some doc,
                      { Patchbay_toml.has_rules = not (List.is_empty doc.outside_text);
                        has_judges = not (List.is_empty doc.judges) } )
                in
                let existing_res =
                  match load_patch_one ~config_root ~id:valid_id, replaces with
                  | Error (Patch_io_error detail), (Whatever_is_stored | Nothing | Revision _) ->
                      Error (`Storage (storage Read_patch_file detail))
                  | Ok None, (Whatever_is_stored | Nothing) ->
                      Ok (None, { Patchbay_toml.has_rules = false; has_judges = false })
                  | Ok None, Revision _ -> Error `Revision_conflict
                  | (Ok (Some _) | Error (Patch_parse_error _)), Nothing ->
                      Error `Already_exists
                  | Ok (Some existing), Whatever_is_stored -> replacing existing
                  | Ok (Some existing), Revision read ->
                      if Agent_core_sha256.equal (revision existing) read then
                        replacing existing
                      else Error `Revision_conflict
                  | Error (Patch_parse_error _), Revision _ ->
                      Error `Revision_conflict
                  | Error (Patch_parse_error contents), Whatever_is_stored -> (
                      match caller with
                      | Patchbay_toml.Operator _ ->
                          Ok
                            ( None,
                              { Patchbay_toml.has_rules =
                                  Patchbay_toml.refused_patch_may_have_rules contents;
                                has_judges =
                                  Patchbay_toml.refused_patch_may_have_judges contents } )
                      | Patchbay_toml.Person _ | Patchbay_toml.Service ->
                          Error
                            (`Authority
                              (unparsable_stored_patch_reason ~id:valid_id
                                 ~action:"overwrite")))
                in
                match existing_res with
                | Error `Already_exists ->
                    Error (Save_already_exists valid_id)
                | Error `Revision_conflict ->
                    Error (Save_revision_conflict valid_id)
                | Error (`Storage failure) ->
                    Error (Save_storage_failure failure)
                | Error (`Authority reason) ->
                    Error (Save_authority_denied reason)
                | Ok (existing, stored) -> (
                    match Patchbay_toml.parse_submission ~id:valid_id toml with
                    | Error
                        (( Patchbay_toml.Invalid_schema _
                         | Patchbay_toml.Unknown_jack _ ) as err) -> (
                        match caller with
                        | (Patchbay_toml.Person _ | Patchbay_toml.Service)
                          when toml_declares_operator_parts toml ->
                            Error
                              (Save_authority_denied
                                 (Patchbay_toml.auth_error_to_string
                                    Patchbay_toml.operator_parts_need_operator))
                        | Patchbay_toml.Person _ | Patchbay_toml.Service
                        | Patchbay_toml.Operator _ ->
                            Error (refused_document err))
                    | Error
                        (( Patchbay_toml.Invalid_toml _
                         | Patchbay_toml.Invalid_graph _ ) as err) ->
                        Error (refused_document err)
                    | Ok (candidate, edit) -> (
                        match
                          Patchbay_toml.authorize_write
                            ~receiver:Patchbay_keeper_delivery.keeper_receiver ~caller
                            ~existing ~candidate,
                          left_out ~stored ~edit
                        with
                        | Error auth_err, (_ : string option) ->
                            Error
                              (Save_authority_denied
                                 (Patchbay_toml.auth_error_to_string auth_err))
                        | Ok _, Some reason -> Error (Save_validation_failure reason)
                        | Ok candidate, None -> (
                            let checked =
                              let open Result.Syntax in
                              (let* () = check_outside_text ~base_path:config.base_path candidate in
                               let* () =
                                 check_enabled_panel_wiring candidate in
                               check_tool_cables ~base_path:config.base_path candidate)
                              |> Result.map_error (fun detail -> Patchbay_toml.Save_rejected detail) in
                            match Result.bind checked (fun () ->
                              publish ~config_root ~caller
                                ~existing
                                ~group_members:
                                  (group_members_now ~config ~config_root)
                                ~is_operator_keeper
                                ~receiver:Patchbay_keeper_delivery.keeper_receiver
                                candidate)
                            with
                            | Error (Patchbay_toml.Save_rejected reason) ->
                                Error (Save_validation_failure reason)
                            | Error (Patchbay_toml.Save_unproduced_cables errs) ->
                                Error
                                  (Save_jack_refused
                                     (errs
                                     |> List.map
                                          Patchbay_toml.unproduced_cable_to_string
                                     |> String.concat "; "))
                            | Error (Patchbay_toml.Save_walk_refused refusals) ->
                                Error (Save_walk_law_failure refusals)
                            | Error
                                (Patchbay_toml.Save_storage_failed { step; detail })
                              ->
                                Error
                                  (Save_storage_failure
                                     (storage (Save_step step) detail))
                            | Ok () -> Ok (candidate, existing)))))
          in
          match write_res with
          | Error lock_err ->
              Save_storage_failure (storage Take_patches_lock lock_err)
          | Ok (Error outcome) -> outcome
          | Ok (Ok (candidate, existing)) ->
              let doc =
                {
                  candidate with
                  Patchbay_toml.id = valid_id;
                  name = String.trim candidate.name;
                } in
              Saved (accepted doc existing)))

type replacement_check =
  existing:Patchbay_toml.patch_doc -> candidate:Patchbay_toml.patch_doc -> (unit, string) result

(* A write whose end could not be confirmed may have changed the file, so it
   counts as a change. *)
let save_with_check ~(before_replace : replacement_check) ~config ~caller ~replaces ~id ~toml =
  let publish ~config_root ~caller ~existing ~group_members ~is_operator_keeper ~receiver candidate =
    let check =
      match existing with
      | None -> Ok ()
      | Some existing -> before_replace ~existing ~candidate
    in
    match check with
    | Error reason -> Error (Patchbay_toml.Save_rejected reason)
    | Ok () ->
        Patchbay_toml.save_atomic ~config_root ~caller ~existing ~group_members
          ~is_operator_keeper ~receiver candidate
  in
  let outcome =
    submit ~publish ~accepted:(fun doc _ -> doc)
      ~config ~caller ~replaces ~id ~toml
  in
  (match outcome with
  | Saved (_ : Patchbay_toml.patch_doc)
  | Save_storage_failure (_ : storage_failure) ->
      Lane_addon_configuration_pass.routes_changed ~config
  | Save_already_exists _ | Save_revision_conflict _
  | Save_validation_failure _ | Save_jack_refused _ | Save_walk_law_failure _
  | Save_authority_denied _ ->
      ());
  outcome

let save = save_with_check ~before_replace:(fun ~existing:_ ~candidate:_ -> Ok ())

let check ~config ~caller ~replaces ~id ~toml =
  submit ~publish:Patchbay_toml.check_save ~accepted:(fun doc _ -> doc)
    ~config ~caller ~replaces ~id ~toml

let check_with_base ~config ~caller ~replaces ~id ~toml =
  submit ~publish:Patchbay_toml.check_save ~accepted:(fun doc existing -> doc, existing)
    ~config ~caller ~replaces ~id ~toml

type delete_outcome =
  | Deleted of string
  | Delete_not_found of string
  | Delete_revision_conflict of string
  | Delete_authority_denied of string
  | Delete_validation_failure of string
  | Delete_storage_failure of storage_failure

let unlink_patch_file ~config_root ~id : delete_outcome =
  let path = Patchbay_toml.patch_file_path ~config_root ~id in
  match Unix.unlink path with
  | () -> Deleted id
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then Delete_not_found id
      else
        Delete_storage_failure
          {
            step = Remove_patch_file;
            patch_id = id;
            detail =
              Printf.sprintf "unlink %s: %s" path (Unix.error_message code);
          }

let remove_patch ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~id ~expected_revision : delete_outcome =
  let config_root = config_root_of config in
  match Patchbay_toml.validate_patch_id id with
  | Error reason -> Delete_validation_failure reason
  | Ok valid_id -> (
      let storage step detail =
        Delete_storage_failure { step; patch_id = valid_id; detail }
      in
      match Unix.lstat config_root with
      | exception Unix.Unix_error (code, _, _) ->
          if code = Unix.ENOENT then Delete_not_found valid_id
          else
            storage Check_config_root
              (Printf.sprintf "stat %s: %s" config_root
                 (Unix.error_message code))
      | st when st.Unix.st_kind <> Unix.S_DIR ->
          storage Check_config_root
            (Printf.sprintf "%s is not a directory" config_root)
      | (_ : Unix.stats) -> (
          match
            Patchbay_patch_files.with_lock ~config_root (fun () ->
                let remove existing =
                  match expected_revision, existing with
                  | None, _ -> unlink_patch_file ~config_root ~id:valid_id
                  | Some read, Some doc when Agent_core_sha256.equal read (revision doc) ->
                      unlink_patch_file ~config_root ~id:valid_id
                  | Some _, _ -> Delete_revision_conflict valid_id
                in
                match load_patch_one ~config_root ~id:valid_id with
                | Ok None -> Delete_not_found valid_id
                | Error (Patch_io_error detail) -> storage Read_patch_file detail
                | Error (Patch_parse_error _) -> (
                    match caller with
                    | Patchbay_toml.Operator _ -> remove None
                    | Patchbay_toml.Person _ | Patchbay_toml.Service ->
                        Delete_authority_denied
                          (unparsable_stored_patch_reason ~id:valid_id
                             ~action:"delete"))
                | Ok (Some existing) -> (
                    match Patchbay_toml.authorize_delete ~caller ~existing with
                    | Error auth_err ->
                        Delete_authority_denied
                          (Patchbay_toml.auth_error_to_string auth_err)
                    | Ok () -> remove (Some existing)))
          with
          | Error lock_err -> storage Take_patches_lock lock_err
          | Ok outcome -> outcome))

let delete ~config ~caller ~id ~expected_revision =
  let outcome = remove_patch ~config ~caller ~id ~expected_revision in
  (match outcome with
  | Deleted (_ : string) | Delete_storage_failure (_ : storage_failure) ->
      Lane_addon_configuration_pass.routes_changed ~config
  | Delete_not_found _ | Delete_revision_conflict _ | Delete_authority_denied _
  | Delete_validation_failure _ ->
      ());
  outcome
