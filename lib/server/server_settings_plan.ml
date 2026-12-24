module Item = Settings_item
module Bundle = Settings_bundle
module Arrival = Settings_arrival
module Capture = Server_settings_capture
module Patch_store = Patchbay_patch_store

type standing =
  | Add
  | Same
  | Change of { diff : string }
  | Refused of string

type missing =
  | Key_file
  | Environment of string
  | Login

type note =
  | Needs_group of string
  | Needs_keeper of string
  | Needs_services of string list
  | Accounts_not_ready of (string * missing) list

type row =
  { item : Item.t
  ; name : Bundle.Document_name.t
  ; standing : standing
  ; seen : string option
  ; changes : Arrival.change list
  ; notes : note list
  }

let ( let* ) = Result.bind

(* What a document would be written as. *)
type arriving =
  { arrival : Arrival.t
  ; notes : note list
  }

let unchanged text = { arrival = { Arrival.text; changes = [] }; notes = [] }

type context =
  { config : Workspace.config
  ; runtime_config_path : string
  ; bundle : Bundle.t
  ; groups_here : (string list, string) result Lazy.t
  ; keepers_here : (string list, string) result Lazy.t
  ; ended_schedules : (string list, string) result Lazy.t
  }

let toml_suffix = Config_dir_resolver.keeper_toml_suffix

let stem name =
  Filename.chop_suffix_opt ~suffix:toml_suffix name
  |> Option.to_result ~none:("the name does not end in " ^ toml_suffix)
;;

let the_only_name expected name =
  if String.equal expected name then Ok () else Error ("the only document here is " ^ expected)
;;

let in_file context item name =
  match Bundle.find_section context.bundle item with
  | None -> false
  | Some section ->
    List.exists
      (fun (document : Bundle.document) ->
        String.equal (Bundle.Document_name.to_string document.name) name)
      section.documents
;;

let identity_override ~name content =
  let* id = stem name in
  Keeper_oauth_provider.load ~file_name:id ~contents:content
  |> Result.map (fun (_ : Keeper_oauth_provider.t) -> unchanged content)
  |> Result.map_error Keeper_oauth_provider.error_to_string
;;

let group context ~name content =
  let* id = stem name in
  let* id = Patchbay_first_class.validate_slug id in
  let* goals =
    Goal_store.load_goals_by_id_result context.config
    |> Result.map_error (fun (_ : Goal_store.unavailable) -> "the Goals here could not be read")
  in
  let known_goal goal = Goal_store.Goal_id_map.mem goal goals in
  let* arrival = Arrival.group ~known_goal ~id content in
  let* group =
    Keeper_group_config.parse_toml ~id arrival.text
    |> Result.map_error Keeper_group_config.read_error_to_string
  in
  let coming, missing =
    Graphql_patchbay_groups.unknown_group_identities group.required_identities
    |> List.partition (fun service ->
      in_file context Item.Identity_overrides (service ^ toml_suffix))
  in
  match missing, coming with
  | _ :: _, _ -> Error (Graphql_patchbay_groups.unknown_group_identities_message missing)
  | [], [] -> Ok { arrival; notes = [] }
  | [], _ :: _ -> Ok { arrival; notes = [ Needs_services coming ] }
;;

let first_setting_error (report : Keeper_runtime_config.validation_report) =
  List.find_map
    (fun (issue : Keeper_runtime_config.validation_issue) ->
      match issue.severity with
      | Keeper_runtime_config.Error -> Some (issue.key ^ ": " ^ issue.detail)
      | Keeper_runtime_config.Warning -> None)
    report.issues
;;

(* The two checks of the raw runtime.toml save, in its order. The second alone
   accepts a file the next boot refuses. *)
let check_runtime context text =
  let* report = Keeper_runtime_config.validate_source_text text in
  let* () =
    if Keeper_runtime_config.validation_report_is_valid report
    then Ok ()
    else
      Error (Option.value (first_setting_error report) ~default:"a Keeper runtime setting is invalid")
  in
  Runtime_config_commit.validate_config_text
    ~runtime_config_path:context.runtime_config_path
    ~key_files:Runtime_config_check.May_follow
    text
;;

(* A key that is not here yet is read from where the import of its secret puts it. *)
let key_file context ~here_text provider =
  let here = List.assoc_opt provider (Arrival.key_files (Option.value here_text ~default:"")) in
  let moved =
    Runtime_setup_credentials.moved_key_path
      ~base_path:context.config.base_path
      ~provider_id:provider
  in
  let is_read path = Result.is_ok (Runtime_api_key_file.read_file path) in
  match List.find_opt is_read (List.filter_map Fun.id [ here; moved ]) with
  | Some path -> Some path
  | None -> moved
;;

(* What an account needs from this machine and does not find. *)
let missing_here (provider : Runtime_schema.provider) =
  let credential =
    match provider.credentials with
    | None | Some (Runtime_schema.Inline _) -> []
    | Some (Runtime_schema.File _ as credential) ->
      if Result.is_ok (Runtime_credential_selection.resolve_explicit credential)
      then []
      else [ Key_file ]
    | Some (Runtime_schema.Env name as credential) ->
      if Result.is_ok (Runtime_credential_selection.resolve_explicit credential)
      then []
      else [ Environment name ]
  in
  let login =
    match provider.account_home with
    | Some home when not (Sys.file_exists home) -> [ Login ]
    | Some (_ : string) | None -> []
  in
  if provider.enabled
  then List.map (fun missing -> provider.id, missing) (credential @ login)
  else []
;;

let runtime context ~here_text ~name content =
  let* () = the_only_name Config_dir_resolver.runtime_toml_filename name in
  let* _ =
    Option.to_result ~none:"this server has no runtime.toml to replace" here_text
  in
  let* arrival =
    Arrival.runtime ~here:here_text ~key_file:(key_file context ~here_text) content
  in
  let* () = check_runtime context arrival.text in
  let* parsed =
    Runtime_toml.parse_string arrival.text
    |> Result.map_error (fun errors ->
      String.concat
        "; "
        (List.map (fun ({ path; message } : Runtime_toml.parse_error) -> path ^ ": " ^ message) errors))
  in
  let notes =
    match List.concat_map missing_here parsed.providers with
    | [] -> []
    | missing -> [ Accounts_not_ready missing ]
  in
  Ok { arrival; notes }
;;

let prompt_override ~name content =
  Prompt_registry.saved_override_text name content |> Result.map unchanged
;;

let keeper_defaults ~name content =
  Keeper_types_profile.materialization_defaults_of_content ~path:name content
  |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string
;;

let group_note context (defaults : Keeper_types_profile.keeper_profile_defaults) =
  match defaults.group with
  | None -> Ok []
  | Some group ->
    let* here = Lazy.force context.groups_here in
    let file = group ^ toml_suffix in
    if List.mem file here
    then Ok []
    else if in_file context Item.Groups file
    then Ok [ Needs_group group ]
    else Error (Printf.sprintf "its group %s is neither here nor in the file" group)
;;

let not_a_persons keeper =
  Keeper_access.operator_edits_definition ~keeper
  |> Result.map_error (Keeper_access.definition_refusal_to_string ~keeper)
;;

let keeper context ~name content =
  let* keeper = stem name in
  let* () =
    if Keeper_config.validate_name keeper then Ok () else Error "it is not a Keeper name"
  in
  let* () = not_a_persons keeper in
  let* defaults = keeper_defaults ~name content in
  let* () =
    if Person_keeper_declaration.written_for_a_person content
    then Error "it was written for a person's Keeper"
    else Ok ()
  in
  let* notes = group_note context defaults in
  Ok { (unchanged content) with notes }
;;

(* A row left for a name that no Keeper has would be taken over by whoever
   makes one of that name later. *)
let keeper_note context keeper =
  let* () = not_a_persons keeper in
  let* here = Lazy.force context.keepers_here in
  let file = keeper ^ toml_suffix in
  if List.mem file here
  then Ok []
  else if in_file context Item.Keepers file
  then Ok [ Needs_keeper keeper ]
  else Error (Printf.sprintf "its Keeper %s is neither here nor in the file" keeper)
;;

let parse_patch ~id text =
  Patchbay_toml.parse_stored ~id text |> Result.map_error Patchbay_toml.parse_error_to_string
;;

(* The store takes a patch that says nothing of approval rules for one whose
   rules were forgotten, so one that has none says that. *)
let patch_submission ~id text =
  parse_patch ~id text
  |> Result.map (fun (patch : Patchbay_toml.patch_doc) ->
    match patch.outside_text with
    | [] -> "outside_text = []\n" ^ text
    | _ :: _ -> text)
;;

(* The patch by itself, as if it were off. When it is on, its own save also
   asks for the Keepers, the peers and the Fusion presets it works with. Those
   can be in the same file and are written before it, so the save answers that. *)
let check_patch context ~here ~id patch =
  let* toml =
    patch_submission ~id (Patchbay_toml.to_toml_string { patch with Patchbay_toml.enabled = false })
  in
  let caller = Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "settings import") in
  let replaces =
    match here with
    | None -> Patch_store.Nothing
    | Some (_ : Patchbay_toml.patch_doc) -> Patch_store.Whatever_is_stored
  in
  match Patch_store.check ~config:context.config ~caller ~replaces ~id ~toml with
  | Patch_store.Saved (_ : Patchbay_toml.patch_doc) -> Ok ()
  | Patch_store.Save_validation_failure reason
  | Patch_store.Save_jack_refused reason
  | Patch_store.Save_authority_denied reason -> Error reason
  | Patch_store.Save_walk_law_failure refusals ->
    Error (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
  | Patch_store.Save_already_exists (_ : string)
  | Patch_store.Save_revision_conflict (_ : string) -> Error "it was saved here a moment ago"
  | Patch_store.Save_storage_failure failure ->
    Error (Patch_store.storage_failure_reason ~via:"settings import" ~caller ~outcome:`Saved failure)
;;

let patch context ~here_text ~name content =
  let* id = stem name in
  let* (_ : Patchbay_first_class.slug) = Patchbay_toml.validate_patch_slug id in
  let* here =
    match here_text with
    | None -> Ok None
    | Some text -> parse_patch ~id text |> Result.map Option.some
  in
  let* patch = parse_patch ~id content in
  let* () =
    match patch.authority with
    | Patchbay_toml.Owned (_ : Patchbay_toml.Owner.t) -> Error "it is a person's patch"
    | Patchbay_toml.Operator_authority | Patchbay_toml.Shared -> Ok ()
  in
  let text = Patchbay_toml.to_toml_string patch in
  let same =
    Option.fold
      ~none:false
      ~some:(fun here -> String.equal (Patchbay_toml.to_toml_string here) text)
      here
  in
  let* () = if same then Ok () else check_patch context ~here ~id patch in
  Ok (unchanged text)
;;

let candle_policy ~name content =
  let* () = the_only_name Config_dir_resolver.candle_toml_filename name in
  match Candle_config.of_toml_string content with
  | Candle_config.Disabled { reason } -> Error reason
  | Candle_config.Off | Candle_config.Enabled _ -> Ok (unchanged content)
;;

let live_parameter ~name content =
  match Yojson.Safe.from_string content with
  | value -> Runtime_params.check_by_key name value |> Result.map (fun () -> unchanged content)
  | exception Yojson.Json_error _ -> Error "the value is not JSON"
;;

(* An Add-on whose package is not installed here, or that asks for something
   this server does not have, is refused as its own save would. *)
let lane_addon context ~name content =
  let* (_ : string) = stem name in
  let base_path = context.config.base_path in
  let directory = Lane_addon_declaration_files.configuration_directory context.config in
  (* The loader tells a Keeper only that a path is not in its workspace. An
     import is an Admin's, who has to know which package to install. *)
  let* manifest = Lane_addon_config.source_manifest ~directory content in
  let* () =
    match manifest with
    | Some path when not (Sys.file_exists path) ->
      Error ("its package is not on this server: " ^ path)
    | Some (_ : string) | None -> Ok ()
  in
  let* (_ : Lane_addon_config.declaration) =
    Lane_addon_config.load_source
      ~packages:(Config_dir_resolver.packages_dir ~base_path)
      ~manifest_scope:(Lane_addon_config.Declared_authority base_path)
      ~source_path:(Filename.concat directory name)
      ~source_text:content
  in
  Ok (unchanged content)
;;

let repository context ~name:id content =
  let* base_path =
    Config_dir_resolver.canonical_base_path context.config.base_path
    |> Result.map_error Config_dir_resolver.canonical_base_path_error_to_string
  in
  let* () =
    if String.contains id '/' then Error "a repository id holds no slash" else Ok ()
  in
  let* repository = Settings_repository.of_text ~id content in
  let* () = Repo_git.validate_argument ~field:"url" repository.url in
  let* () = Repo_git.validate_argument ~field:"default_branch" repository.default_branch in
  let* (_ : string) =
    Server_routes_http_routes_repositories.validate_http_local_path
      ~base_path
      repository.local_path
  in
  Ok (unchanged (Settings_repository.to_text ~base_path repository))
;;

let approval_mode context ~name content =
  let read notes = function
    | Some _ -> Ok { (unchanged content) with notes }
    | None -> Error (Printf.sprintf "%S is not an approval mode" content)
  in
  match Capture.approval_of_name name with
  | None -> Error "this release has no such approval mode"
  | Some (Capture.Workspace_calls | Capture.External_services) ->
    read [] (Keeper_gate_mode.of_string content)
  | Some (Capture.Keeper_tools keeper) ->
    let* notes = keeper_note context keeper in
    read notes (Keeper_tool_approval_mode.mode_of_string content)
;;

let lane_subscription context ~name content =
  let* json =
    match Yojson.Safe.from_string content with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error detail
  in
  let* subscription = Lane_addon_subscription.decode json in
  let* () =
    if String.equal (Lane_addon_subscription.key subscription) name
    then Ok ()
    else Error "the row is another subscription than its name"
  in
  let* notes = keeper_note context subscription.keeper_name in
  Ok { (unchanged (Capture.subscription_text subscription)) with notes }
;;

let channel_binding context ~name content =
  let* binding = Capture.channel_binding_of_document ~name content in
  let* notes = keeper_note context (Capture.channel_binding_keeper binding) in
  Ok { (unchanged (snd (Capture.channel_binding_document binding))) with notes }
;;

let schedule context ~here_text ~name:id content =
  let* request = Arrival.schedule_of_text ~id content in
  let* ended = Lazy.force context.ended_schedules in
  let* () =
    if List.mem id ended
    then Error "this schedule ran out or was cancelled here, and its record stays"
    else Ok ()
  in
  let* keeper = Capture.schedule_keeper ~config:context.config request in
  let* notes = Option.fold ~none:(Ok []) ~some:(keeper_note context) keeper in
  let* here =
    match here_text with
    | None -> Ok None
    | Some text -> Arrival.schedule_of_text ~id text |> Result.map Option.some
  in
  let* arrival = Arrival.schedule ~now:(Unix.gettimeofday ()) ~here request in
  Ok { arrival; notes }
;;

(* A group and a patch are rendered when they are saved, so the text here is
   compared as its own save would render it. *)
let as_saved item ~name text =
  match item with
  | Item.Groups ->
    let* id = stem name in
    let* id = Patchbay_first_class.validate_slug id in
    Keeper_group_config.parse_toml ~id text
    |> Result.map Keeper_group_config.to_toml_string
    |> Result.map_error Keeper_group_config.read_error_to_string
  | Item.Patches ->
    let* id = stem name in
    parse_patch ~id text |> Result.map Patchbay_toml.to_toml_string
  | Item.Identity_overrides
  | Item.Runtime
  | Item.Prompt_overrides
  | Item.Skills
  | Item.Keepers
  | Item.Lane_addons
  | Item.Candle_policy
  | Item.Live_parameters
  | Item.Repositories
  | Item.Presets
  | Item.Approval_modes
  | Item.Lane_subscriptions
  | Item.Channel_bindings
  | Item.Schedules -> Ok text
;;

let text_diff ~label ~before ~after =
  let diff, (_ : Yojson.Safe.t list) =
    Server_dashboard_http_candle_config.compute_unified_diff
      ~before_label:label
      ~after_label:label
      ~before
      ~after
  in
  diff
;;

let standing item ~name ~here_text text =
  match here_text with
  | None -> Ok Add
  | Some here ->
    let* here = as_saved item ~name here in
    if String.equal here text
    then Ok Same
    else Ok (Change { diff = text_diff ~label:name ~before:here ~after:text })
;;

let digest text = Agent_core_sha256.(digest_string text |> to_hex)

type write =
  | Document of
      { here : string option
      ; text : string
      }
  | Skill of
      { installed_revision : string option
      ; package : Builtin_skill_package.package
      }
  | Preset of
      { replaces : string option
      ; snapshot : Prompt_preset.snapshot
      }

type judged =
  { row : row
  ; to_write : write option
  }

(* A Keeper without a row of its own is on the default, so there is always a
   mode to compare with and a looser one shows as a change. *)
let in_force item ~name here_text =
  match here_text with
  | Some (_ : string) -> here_text
  | None ->
    if item <> Item.Approval_modes
    then None
    else (
      match Capture.approval_of_name name with
      | Some (Capture.Keeper_tools (_ : string)) ->
        Some Keeper_tool_approval_mode.(mode_to_string Auto)
      | Some (Capture.Workspace_calls | Capture.External_services) | None -> None)
;;

let judge_document item (here : Capture.here) write (document : Bundle.document) =
  let name = Bundle.Document_name.to_string document.name in
  let here_text = List.assoc_opt name here.documents |> in_force item ~name in
  let row standing changes notes =
    { item
    ; name = document.name
    ; standing
    ; seen = Option.map digest here_text
    ; changes
    ; notes
    }
  in
  let judged =
    let* () =
      if List.mem name here.persons_own then Error "a person's has this name here" else Ok ()
    in
    let* arriving = write ~here_text ~name document.content in
    let* standing = standing item ~name ~here_text arriving.arrival.text in
    Ok (standing, arriving)
  in
  match judged with
  | Error reason -> { row = row (Refused reason) [] []; to_write = None }
  | Ok (((Same | Refused _) as standing), { arrival = (_ : Arrival.t); notes }) ->
    (* A runtime.toml that is here already can still wait for a key. *)
    { row = row standing [] notes; to_write = None }
  | Ok (((Add | Change _) as standing), { arrival; notes }) ->
    { row = row standing arrival.changes notes
    ; to_write = Some (Document { here = here_text; text = arrival.text })
    }
;;

(* The documents of a Skill and of a preset are the files of one folder. Half
   of either is broken, so the folder is what is chosen and written. A file
   outside a folder keeps [None]. *)
let folders (section : Bundle.section) =
  let placed =
    List.map
      (fun (document : Bundle.document) ->
        match Bundle.Document_name.folder document.name with
        | Some (folder, path) -> folder, Some (path, document.content)
        | None -> document.name, None)
      section.documents
  in
  let names =
    List.fold_left
      (fun names (name, _) -> if List.mem name names then names else name :: names)
      []
      placed
    |> List.rev
  in
  List.map
    (fun folder ->
      ( folder
      , List.filter_map
          (fun (name, file) -> if name = folder then Some file else None)
          placed ))
    names
;;

let by_path files = List.sort (fun (left, _) (right, _) -> String.compare left right) files

let folder_diff ~here ~coming =
  List.map fst (here @ coming)
  |> List.sort_uniq String.compare
  |> List.filter_map (fun path ->
    match List.assoc_opt path here, List.assoc_opt path coming with
    | None, None -> None
    (* A file with nothing in it has no lines to show. *)
    | None, Some "" -> Some (Printf.sprintf "+++ %s (an empty file)" path)
    | Some "", None -> Some (Printf.sprintf "--- %s (an empty file)" path)
    | before, after ->
      let before = Option.value before ~default:""
      and after = Option.value after ~default:"" in
      if String.equal before after then None else Some (text_diff ~label:path ~before ~after))
  |> String.concat "\n"
;;

let folder_standing ~here ~coming =
  match here with
  | None -> Add
  | Some here when by_path here = by_path coming -> Same
  | Some here -> Change { diff = folder_diff ~here ~coming }
;;

type judged_folder =
  { standing : standing
  ; seen : string option
  ; write : write
  }

(* The revision covers every path, byte and permission of the folder, and the
   publication compares it again under the installer's lock. *)
let skill context ~name files =
  let* package = Builtin_skill_package.make ~name ~files in
  let* here =
    Capture.skill_here ~config:context.config name |> Result.map_error Capture.error_to_string
  in
  let* inspection =
    Builtin_skill_package.inspect ~base_path:context.config.base_path package
    |> Result.map_error Builtin_skill_package.error_message
  in
  let installed_revision =
    match inspection with
    | Builtin_skill_package.Missing -> None
    | Builtin_skill_package.Present { revision; _ } -> Some revision
  in
  Ok
    { standing = folder_standing ~here ~coming:files
    ; seen = installed_revision
    ; write = Skill { installed_revision; package }
    }
;;

let preset_revision files =
  `Assoc (List.map (fun (path, content) -> path, `String content) (by_path files))
  |> Yojson.Safe.to_string
  |> digest
;;

(* A preset is rendered again when it is saved, so two folders of the same
   snapshot are the same preset. *)
let preset context ~name files =
  let* snapshot = Prompt_preset.snapshot_of_files ~name files in
  let* here =
    Capture.preset_here ~config:context.config name |> Result.map_error Capture.error_to_string
  in
  let* anothers =
    Option.fold ~none:(Ok false) ~some:Capture.preset_holds_a_persons_words here
    |> Result.map_error Capture.error_to_string
  in
  let* () =
    if anothers
    then Error "the preset of this name here holds the instructions of a person's Keeper"
    else Ok ()
  in
  let standing =
    match Option.map (Prompt_preset.snapshot_of_files ~name) here with
    | Some (Ok saved) when saved = snapshot -> Same
    | Some (Ok _ | Error _) | None -> folder_standing ~here ~coming:files
  in
  let seen = Option.map preset_revision here in
  Ok { standing; seen; write = Preset { replaces = seen; snapshot } }
;;

let judge_folder item judge (folder, files) =
  let row standing seen = { item; name = folder; standing; seen; changes = []; notes = [] } in
  let judged =
    if List.exists Option.is_none files
    then Error "a file here belongs in a folder of its own"
    else judge ~name:(Bundle.Document_name.to_string folder) (List.filter_map Fun.id files)
  in
  match judged with
  | Error reason -> { row = row (Refused reason) None; to_write = None }
  | Ok { standing; seen; write } ->
    { row = row standing seen
    ; to_write =
        (match standing with
         | Add | Change _ -> Some write
         | Same | Refused _ -> None)
    }
;;

let judge_section context ~bundled_skills (section : Bundle.section) =
  let item = section.item in
  let every standing =
    List.map
      (fun (document : Bundle.document) ->
        { row = { item; name = document.name; standing; seen = None; changes = []; notes = [] }
        ; to_write = None
        })
      section.documents
  in
  let documents write =
    match Capture.read_here ~config:context.config ~bundled_skills item with
    | Error error -> every (Refused (Capture.error_to_string error))
    | Ok here -> List.map (judge_document item here write) section.documents
  in
  let alone write ~here_text:_ ~name content = write ~name content in
  match item with
  | Item.Identity_overrides -> documents (alone identity_override)
  | Item.Groups -> documents (alone (group context))
  | Item.Runtime -> documents (runtime context)
  | Item.Prompt_overrides -> documents (alone prompt_override)
  | Item.Skills -> List.map (judge_folder item (skill context)) (folders section)
  | Item.Keepers -> documents (alone (keeper context))
  | Item.Patches -> documents (patch context)
  | Item.Lane_addons -> documents (alone (lane_addon context))
  | Item.Candle_policy -> documents (alone candle_policy)
  | Item.Live_parameters -> documents (alone live_parameter)
  | Item.Repositories -> documents (alone (repository context))
  | Item.Presets -> List.map (judge_folder item (preset context)) (folders section)
  | Item.Approval_modes -> documents (alone (approval_mode context))
  | Item.Lane_subscriptions -> documents (alone (lane_subscription context))
  | Item.Channel_bindings -> documents (alone (channel_binding context))
  | Item.Schedules -> documents (schedule context)
;;

let context ~(config : Workspace.config) ~bundled_skills bundle =
  let names_here item =
    lazy
      (Capture.read_here ~config ~bundled_skills item
       |> Result.map (fun (here : Capture.here) -> List.map fst here.documents)
       |> Result.map_error Capture.error_to_string)
  in
  let runtime_config_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.base_path
  in
  { config
  ; runtime_config_path
  ; bundle
  ; groups_here = names_here Item.Groups
  ; keepers_here = names_here Item.Keepers
  ; ended_schedules =
      lazy
        (Schedule_store.read_state_result config
         |> Result.map (fun (state : Schedule_store.state) ->
           List.filter_map
             (fun (request : Schedule_domain.schedule_request) ->
               if Schedule_domain.is_terminal request.status then Some request.schedule_id else None)
             state.schedules)
         |> Result.map_error Schedule_store.read_error_to_string)
  }
;;

let judge ~config ~bundled_skills bundle item =
  match Bundle.find_section bundle item with
  | None -> []
  | Some section -> judge_section (context ~config ~bundled_skills bundle) ~bundled_skills section
;;

let plan ~config ~bundled_skills (bundle : Bundle.t) =
  let context = context ~config ~bundled_skills bundle in
  List.concat_map (judge_section context ~bundled_skills) bundle.sections
  |> List.map (fun judged -> judged.row)
;;
