module Item = Settings_item
module Bundle = Settings_bundle
module Arrival = Settings_arrival
module Capture = Server_settings_capture

type standing =
  | Add
  | Same
  | Change of { diff : string }
  | Refused of string
  | Not_importable_yet

type note =
  | Needs_group of string
  | Needs_services of string list
  | Allows_every_tool
  | Everyone_reads_transcripts
  | Approval_rules_off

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

let unchanged ?(notes = []) text = { arrival = { Arrival.text; changes = [] }; notes }

type context =
  { config : Workspace.config
  ; runtime_config_path : string
  ; bundle : Bundle.t
  ; groups_here : (string list, string) result Lazy.t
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
    Graphql_patchbay.unknown_group_identities group.required_identities
    |> List.partition (fun service ->
      in_file context Item.Identity_overrides (service ^ toml_suffix))
  in
  match missing, coming with
  | _ :: _, _ -> Error (Graphql_patchbay.unknown_group_identities_message missing)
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
  Runtime.validate_config_text ~runtime_config_path:context.runtime_config_path text
;;

let runtime context ~here_text ~name content =
  let* () = the_only_name Config_dir_resolver.runtime_toml_filename name in
  let* _ =
    Option.to_result ~none:"this server has no runtime.toml to replace" here_text
  in
  let* arrival = Arrival.runtime ~here:here_text content in
  let* () = check_runtime context arrival.text in
  let* parsed =
    Runtime_toml.parse_string arrival.text
    |> Result.map_error (fun errors ->
      String.concat
        "; "
        (List.map (fun ({ path; message } : Runtime_toml.parse_error) -> path ^ ": " ^ message) errors))
  in
  let notes =
    match parsed.operator_keeper_readers with
    | Runtime_keeper_readers.Everyone -> [ Everyone_reads_transcripts ]
    | Runtime_keeper_readers.Admins -> []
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

let keeper context ~here_text ~name content =
  let* keeper = stem name in
  let* () =
    if Keeper_config.validate_name keeper then Ok () else Error "it is not a Keeper name"
  in
  let* () =
    Keeper_access.operator_edits_definition ~keeper
    |> Result.map_error (Keeper_access.definition_refusal_to_string ~keeper)
  in
  let registered =
    match Runtime_account_access.engine_keeper_admission keeper with
    | Runtime_account_access.Unregistered_keeper -> false
    | Runtime_account_access.Registered_operator_keeper
    | Runtime_account_access.Active_person_keeper _
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Authz_uncertain -> true
  in
  let* here =
    match here_text with
    | None -> Ok None
    | Some text ->
      keeper_defaults ~name text
      |> Result.map (fun (defaults : Keeper_types_profile.keeper_profile_defaults) ->
        Some defaults.activation_mode)
  in
  let* arrival = Arrival.keeper ~here ~registered ~name content in
  let* defaults = keeper_defaults ~name arrival.text in
  let* group_note = group_note context defaults in
  let allows =
    match defaults.always_allow with
    | Some true -> [ Allows_every_tool ]
    | Some false | None -> []
  in
  Ok { arrival; notes = group_note @ allows }
;;

let parse_patch ~id text =
  Patchbay_toml.parse_stored ~id text |> Result.map_error Patchbay_toml.parse_error_to_string
;;

let patch ~(here : Capture.here) ~here_text ~name content =
  let* id = stem name in
  let* (_ : Patchbay_first_class.slug) = Patchbay_toml.validate_patch_slug id in
  let* () =
    if List.mem name here.persons_own
    then Error "a person's patch has this id here"
    else Ok ()
  in
  let* enabled_here =
    match here_text with
    | None -> Ok None
    | Some text ->
      parse_patch ~id text |> Result.map (fun (patch : Patchbay_toml.patch_doc) -> Some patch.enabled)
  in
  let* arrival = Arrival.patch ~here:enabled_here ~id content in
  let* patch = parse_patch ~id arrival.text in
  let notes =
    match patch.enabled, patch.outside_text with
    | false, _ :: _ -> [ Approval_rules_off ]
    | false, [] | true, _ -> []
  in
  Ok { arrival; notes }
;;

let candle_policy ~name content =
  let* () = the_only_name Config_dir_resolver.candle_toml_filename name in
  match Candle_config.of_toml_string content with
  | Candle_config.Disabled { reason } -> Error reason
  | Candle_config.Off | Candle_config.Enabled _ -> Ok (unchanged content)
;;

let live_parameter ~name content =
  let known =
    List.exists
      (fun (key, _, _, _, (_ : Runtime_params.param_meta option)) -> String.equal key name)
      (Runtime_params.registry ())
  in
  if not known
  then Error "this release has no such parameter"
  else (
    match Yojson.Safe.from_string content with
    | (_ : Yojson.Safe.t) -> Ok (unchanged content)
    | exception Yojson.Json_error _ -> Error "the value is not JSON")
;;

type writer =
  | Writer of (here_text:string option -> name:string -> string -> (arriving, string) result)
  | No_writer_yet

let writer context (here : Capture.here) = function
  | Item.Identity_overrides ->
    Writer (fun ~here_text:_ ~name content -> identity_override ~name content)
  | Item.Groups -> Writer (fun ~here_text:_ ~name content -> group context ~name content)
  | Item.Runtime -> Writer (runtime context)
  | Item.Prompt_overrides ->
    Writer (fun ~here_text:_ ~name content -> prompt_override ~name content)
  | Item.Keepers -> Writer (keeper context)
  | Item.Patches -> Writer (patch ~here)
  | Item.Candle_policy -> Writer (fun ~here_text:_ ~name content -> candle_policy ~name content)
  | Item.Live_parameters ->
    Writer (fun ~here_text:_ ~name content -> live_parameter ~name content)
  | Item.Skills
  | Item.Lane_addons
  | Item.Repositories
  | Item.Presets
  | Item.Approval_modes
  | Item.Lane_subscriptions
  | Item.Channel_bindings
  | Item.Schedules -> No_writer_yet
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

let standing item ~name ~here_text text =
  match here_text with
  | None -> Ok Add
  | Some here ->
    let* here = as_saved item ~name here in
    if String.equal here text
    then Ok Same
    else (
      let diff, (_ : Yojson.Safe.t list) =
        Server_dashboard_http_candle_config.compute_unified_diff
          ~before_label:name
          ~after_label:name
          ~before:here
          ~after:text
      in
      Ok (Change { diff }))
;;

let digest text = Agent_core_sha256.(digest_string text |> to_hex)

type judged =
  { row : row
  ; here : string option
  ; to_write : string option
  }

let judge_document item (here : Capture.here) write (document : Bundle.document) =
  let name = Bundle.Document_name.to_string document.name in
  let here_text = List.assoc_opt name here.documents in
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
    let* arriving = write ~here_text ~name document.content in
    let* standing = standing item ~name ~here_text arriving.arrival.text in
    Ok (standing, arriving)
  in
  let row, to_write =
    match judged with
    | Error reason -> row (Refused reason) [] [], None
    | Ok (Same, (_ : arriving)) -> row Same [] [], None
    | Ok (((Add | Change _) as standing), { arrival; notes }) ->
      row standing arrival.changes notes, Some arrival.text
    | Ok (((Refused _ | Not_importable_yet) as standing), (_ : arriving)) ->
      row standing [] [], None
  in
  { row; here = here_text; to_write }
;;

let judge_section context ~bundled_skills (section : Bundle.section) =
  let every standing =
    List.map
      (fun (document : Bundle.document) ->
        { row =
            { item = section.item
            ; name = document.name
            ; standing
            ; seen = None
            ; changes = []
            ; notes = []
            }
        ; here = None
        ; to_write = None
        })
      section.documents
  in
  match Capture.read_here ~config:context.config ~bundled_skills section.item with
  | Error error -> every (Refused (Capture.error_to_string error))
  | Ok here ->
    (match writer context here section.item with
     | No_writer_yet -> every Not_importable_yet
     | Writer write -> List.map (judge_document section.item here write) section.documents)
;;

let context ~(config : Workspace.config) ~bundled_skills bundle =
  let groups_here =
    lazy
      (Capture.read_here ~config ~bundled_skills Item.Groups
       |> Result.map (fun (here : Capture.here) -> List.map fst here.documents)
       |> Result.map_error Capture.error_to_string)
  in
  let runtime_config_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.base_path
  in
  { config; runtime_config_path; bundle; groups_here }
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
