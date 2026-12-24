module Item = Settings_item
module Bundle = Settings_bundle

type secret_place =
  | Provider_inline_key of string
  | Provider_header of
      { provider : string
      ; header : string
      }
  | Repository_url of string

type error =
  | Invalid_base_path of Config_dir_resolver.canonical_base_path_error
  | Config_root_unavailable of string
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Lock_failed of string
  | Owner_unread of string
  | Refused_document of
      { item : Item.t
      ; name : string
      ; detail : string
      }
  | Invalid_bundle of Bundle.error

type receipt =
  { bundle : Bundle.t
  ; secret_places : secret_place list
  ; lock_warnings : string list
  }

let ( let* ) = Result.bind

let error_to_string = function
  | Invalid_base_path error -> Config_dir_resolver.canonical_base_path_error_to_string error
  | Config_root_unavailable path -> "the config folder is missing or empty: " ^ path
  | Read_failed { path; detail } -> Printf.sprintf "could not read %s: %s" path detail
  | Lock_failed detail -> "could not lock the settings for reading: " ^ detail
  | Owner_unread detail -> "could not tell whose Keepers these are: " ^ detail
  | Refused_document { item; name; detail } ->
    Printf.sprintf "%s %s does not read: %s" (Item.to_string item) name detail
  | Invalid_bundle error -> Bundle.error_to_string error
;;

type owner =
  | Operators
  | Persons

(* What reading one item gives. *)
type reading =
  { documents : (string * string) list
  ; left_out : Bundle.left_out list
  ; persons_rows : string list  (** Not for the file: see {!reading_of_rows}. *)
  ; secret_places : secret_place list
  }

let reading ?(left_out = []) ?(persons_rows = []) ?(secret_places = []) documents =
  { documents; left_out; persons_rows; secret_places }
;;

type found =
  | Document of string * string
  | Left_out of Bundle.left_out
  | Bookkeeping

let reading_of_found found =
  reading
    ~left_out:
      (List.filter_map
         (function
           | Left_out left_out -> Some left_out
           | Document _ | Bookkeeping -> None)
         found)
    (List.filter_map
       (function
         | Document (name, content) -> Some (name, content)
         | Left_out _ | Bookkeeping -> None)
       found)
;;

let map_result f items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      let* value = f item in
      loop (value :: acc) rest
  in
  loop [] items
;;

let refused item name detail = Refused_document { item; name; detail }
let first_segment path =
  match String.index_opt path '/' with
  | None -> path
  | Some slash -> String.sub path 0 slash
;;

let unread_item item detail = Read_failed { path = Item.to_string item; detail }
let json_text json = Yojson.Safe.pretty_to_string json ^ "\n"

let owner_of_keeper keeper =
  match Keeper_access.operator_edits_definition ~keeper with
  | Ok () -> Ok Operators
  | Error Keeper_access.Persons_keeper -> Ok Persons
  | Error (Keeper_access.Authorization_unread as refusal) ->
    Error (Owner_unread (Keeper_access.definition_refusal_to_string ~keeper refusal))
;;

(* Files *)

let read_failed path error =
  Read_failed { path; detail = Fs_compat.owned_regular_file_read_error_to_string error }
;;

let read_file ~root path =
  Fs_compat.load_owned_regular_file_with_snapshot
    ~owner_uid:(Unix.geteuid ())
    ~ownership_root:root
    path
  |> Result.map_error (read_failed path)
;;

let read_listed_file ~root path =
  let* contents = read_file ~root path in
  Option.to_result
    ~none:(Read_failed { path; detail = "it was listed and is gone" })
    contents
;;

let names_in ~root directory =
  Fs_compat.read_owned_directory_if_present
    ~owner_uid:(Unix.geteuid ())
    ~ownership_root:root
    directory
  |> Result.map (fun names -> List.sort String.compare (Option.value names ~default:[]))
  |> Result.map_error (read_failed directory)
;;

let toml_suffix = Config_dir_resolver.keeper_toml_suffix

let not_recognized path = Left_out { path; reason = Not_recognized }

(* [owner_by_name] is asked before the file is opened, [judge] after. [beside]
   is what a name that is no declaration counts as. *)
let read_toml_folder
      ?(owner_by_name = fun (_ : string) -> Ok Operators)
      ?(beside = not_recognized)
      ~root
      ~judge
      directory
  =
  let shown name = Filename.basename directory ^ "/" ^ name in
  let* names = names_in ~root directory in
  let* found =
    map_result
      (fun name ->
        if Fs_compat.is_lock_name name
        then Ok Bookkeeping
        else (
          match Filename.chop_suffix_opt ~suffix:toml_suffix name with
          | None -> Ok (beside (shown name))
          | Some stem ->
            let persons_own = Left_out { path = shown name; reason = Persons_own } in
            let* owner = owner_by_name stem in
            (match owner with
             | Persons -> Ok persons_own
             | Operators ->
               let* file = read_listed_file ~root (Filename.concat directory name) in
               let* owner = judge ~name ~stem file.content in
               (match owner with
                | Persons -> Ok persons_own
                | Operators -> Ok (Document (name, file.content))))))
      names
  in
  Ok (reading_of_found found)
;;

(* Every regular file below [directory], named from [prefix]. *)
let rec read_tree ~root ~prefix ~check directory =
  let* names = names_in ~root directory in
  let* files =
    map_result
      (fun name ->
        let path = Filename.concat directory name in
        let shown = prefix ^ "/" ^ name in
        match Fs_compat.exact_path_kind ~follow:false path with
        | Exact_kind Unix.S_DIR -> read_tree ~root ~prefix:shown ~check path
        | Exact_kind Unix.S_REG ->
          let* file = read_listed_file ~root path in
          let* () = check ~name:shown file in
          Ok [ shown, file.content ]
        | Exact_kind (Unix.S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK)
        | Exact_missing
        | Exact_unknown ->
          Error (Read_failed { path; detail = "it is not a regular file or folder" }))
      names
  in
  Ok (List.concat files)
;;

let package_documents = List.map (fun (name, content) -> Document (name, content))

(* [prefix] is the folder a path was named from. *)
let below ~prefix path =
  let start = String.length prefix + 1 in
  String.sub path start (String.length path - start)
;;

(* Each folder directly below [directory] is one package. *)
let read_packages ~root ~read_package directory =
  let* names = names_in ~root directory in
  let* found =
    map_result
      (fun name ->
        let path = Filename.concat directory name in
        match Fs_compat.exact_path_kind ~follow:false path with
        | Exact_kind Unix.S_DIR -> read_package ~name path
        | Exact_kind (Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK)
        | Exact_missing
        | Exact_unknown ->
          Ok [ not_recognized (Filename.basename directory ^ "/" ^ name) ])
      names
  in
  Ok (reading_of_found (List.concat found))
;;

let any_file ~name:(_ : string) (_ : Fs_compat.owned_regular_file_contents) = Ok ()

(* Rows of a store. A person's rows are counted out under the item's name: an
   id can hold words of the person who made it. *)
let reading_of_rows item rows =
  let* judged =
    map_result
      (fun (keeper, name, content) ->
        match keeper with
        | None -> Ok (Operators, (name, content))
        | Some keeper ->
          let* owner = owner_of_keeper keeper in
          Ok (owner, (name, content)))
      rows
  in
  let persons, operators =
    List.partition_map
      (function
        | Persons, (name, (_ : string)) -> Left name
        | Operators, document -> Right document)
      judged
  in
  let left_out =
    match persons with
    | [] -> []
    | _ :: _ -> [ { Bundle.path = Item.to_string item; reason = Persons_own } ]
  in
  Ok (reading ~left_out ~persons_rows:persons operators)
;;

(* Items *)

let read_identity_overrides ~config_root =
  read_toml_folder
    ~root:config_root
    ~judge:(fun ~name ~stem content ->
      Keeper_oauth_provider.load ~file_name:stem ~contents:content
      |> Result.map (fun (_ : Keeper_oauth_provider.t) -> Operators)
      |> Result.map_error (fun error ->
        refused Item.Identity_overrides name (Keeper_oauth_provider.error_to_string error)))
    (Filename.concat config_root Common.identity_overrides_dirname)
;;

let read_groups ~config_root =
  read_toml_folder
    ~root:config_root
    ~judge:(fun ~name ~stem content ->
      let* id =
        Patchbay_first_class.validate_slug stem |> Result.map_error (refused Item.Groups name)
      in
      Keeper_group_config.parse_toml ~id content
      |> Result.map (fun (_ : Keeper_group_config.t) -> Operators)
      |> Result.map_error (fun error ->
        refused Item.Groups name (Keeper_group_config.read_error_to_string error)))
    (Keeper_group_config.groups_dir ~config_root)
;;

let provider_secret_places (provider : Runtime_schema.provider) =
  let key =
    match provider.credentials with
    | Some (Runtime_schema.Inline _) -> [ Provider_inline_key provider.id ]
    | Some (Runtime_schema.Env _ | Runtime_schema.File _) | None -> []
  in
  let headers =
    Option.value provider.headers ~default:[]
    |> List.map (fun (header, (_ : string)) ->
      Provider_header { provider = provider.id; header })
  in
  key @ headers
;;

let read_runtime ~config_root =
  let name = Config_dir_resolver.runtime_toml_filename in
  let* file = read_file ~root:config_root (Filename.concat config_root name) in
  match file with
  | None -> Ok (reading [])
  | Some { content; snapshot = _ } ->
    (match Runtime_toml.parse_string content with
     | Error errors ->
       let detail =
         errors
         |> List.map (fun ({ path; message } : Runtime_toml.parse_error) -> path ^ ": " ^ message)
         |> String.concat "; "
       in
       Error (refused Item.Runtime name detail)
     | Ok parsed ->
       Ok
         (reading
            ~secret_places:(List.concat_map provider_secret_places parsed.providers)
            [ name, content ]))
;;

let read_prompt_overrides ~masc_root =
  let name = Prompt_override_persistence.filename in
  let* file = read_file ~root:masc_root (Filename.concat masc_root name) in
  match file with
  | None -> Ok (reading [])
  | Some { content; snapshot = _ } ->
    Prompt_override_persistence.of_string content
    |> Result.map (fun entries ->
      reading
        (List.map
           (fun (entry : Prompt_override_persistence.entry) -> entry.key, entry.value)
           entries))
    |> Result.map_error (fun error ->
      refused Item.Prompt_overrides name (Prompt_override_persistence.error_to_string error))
;;

(* Each Keeper's Memory and conversation files lie beside its declaration:
   records, which stay here, under names that can be a person's. *)
let read_keepers ~config_root ~keepers_dir =
  read_toml_folder
    ~root:config_root
    ~owner_by_name:owner_of_keeper
    ~beside:(fun (_ : string) -> Bookkeeping)
    ~judge:(fun ~name ~stem content ->
      if not (Keeper_config.validate_name stem)
      then Error (refused Item.Keepers name "the file name is not a Keeper name")
      else
        Keeper_types_profile.materialization_defaults_of_content ~path:name content
        |> Result.map (fun (_ : Keeper_types_profile.keeper_profile_defaults) ->
          (* The log may no longer name a person's Keeper whose file is left. *)
          if Person_keeper_declaration.written_for_a_person content then Persons else Operators)
        |> Result.map_error (fun error ->
          refused Item.Keepers name (Keeper_types_profile.keeper_toml_load_error_to_string error)))
    keepers_dir
;;

let read_patches ~config_root =
  read_toml_folder
    ~root:config_root
    ~judge:(fun ~name ~stem content ->
      Patchbay_toml.parse_stored ~id:stem content
      |> Result.map (fun (patch : Patchbay_toml.patch_doc) ->
        match patch.authority with
        | Patchbay_toml.Owned _ -> Persons
        | Patchbay_toml.Operator_authority | Patchbay_toml.Shared -> Operators)
      |> Result.map_error (fun error ->
        refused Item.Patches name (Patchbay_toml.parse_error_to_string error)))
    (Patchbay_toml.patches_dir ~config_root)
;;

(* The package is not resolved: whether it is installed is a question for the
   server that receives the declaration. *)
let read_lane_addons ~config_root =
  read_toml_folder
    ~root:config_root
    ~judge:(fun ~name ~stem:(_ : string) content ->
      Lane_addon_config.source_authority content
      |> Result.map (fun (_ : Lane_addon_config.authority) -> Operators)
      |> Result.map_error (refused Item.Lane_addons name))
    (Lane_addon_config.directory ~config_root)
;;

let read_candle_policy ~config_root =
  let name = Config_dir_resolver.candle_toml_filename in
  let* file = read_file ~root:config_root (Filename.concat config_root name) in
  match file with
  | None -> Ok (reading [])
  | Some { content; snapshot = _ } ->
    (match Candle_config.of_toml_string content with
     | Candle_config.Disabled { reason } -> Error (refused Item.Candle_policy name reason)
     | Candle_config.Off | Candle_config.Enabled _ -> Ok (reading [ name, content ]))
;;

let execute_bits = 0o111

(* The file is JSON, which has no place for a mode. A script that lost its
   execute bit would fail on the other server with nothing saying why. *)
let refuse_executable ~name (file : Fs_compat.owned_regular_file_contents) =
  if file.snapshot.permissions land execute_bits = 0
  then Ok ()
  else Error (refused Item.Skills name "an executable file cannot be moved in the settings file")
;;

let as_the_server_installed ~base_path ~bundled_skills name =
  match
    List.find_opt
      (fun package -> String.equal (Builtin_skill_package.name package) name)
      bundled_skills
  with
  | None -> Ok false
  | Some package ->
    Builtin_skill_package.inspect ~base_path package
    |> Result.map (function
      | Builtin_skill_package.Missing -> false
      | Builtin_skill_package.Present { revision; bundled_revision; ownership } ->
        (match ownership with
         | Builtin_skill_package.Recorded -> true
         | Builtin_skill_package.Untracked | Builtin_skill_package.Modified ->
           String.equal revision bundled_revision))
    |> Result.map_error (fun error ->
      refused Item.Skills name (Builtin_skill_package.error_message error))
;;

let read_skills ~base_path ~masc_root ~bundled_skills =
  read_packages
    ~root:masc_root
    ~read_package:(fun ~name directory ->
      let* untouched = as_the_server_installed ~base_path ~bundled_skills name in
      if untouched
      then Ok []
      else
        read_tree ~root:masc_root ~prefix:name ~check:refuse_executable directory
        |> Result.map package_documents)
    (Filename.concat masc_root Builtin_skill_package.skills_dirname)
;;

(* A preset saved earlier or by hand may hold a person's instructions. The files
   that would go are asked about, not the manifest, which may leave one out. A
   preset does not read without a file it names, so the whole folder stays. *)
let read_presets ~base_path ~masc_root =
  read_packages
    ~root:masc_root
    ~read_package:(fun ~name directory ->
      let* (_ : Prompt_preset.snapshot) =
        Prompt_preset.load ~base_path name |> Result.map_error (refused Item.Presets name)
      in
      let* files = read_tree ~root:masc_root ~prefix:name ~check:any_file directory in
      let* anothers =
        List.map (fun (path, (_ : string)) -> below ~prefix:name path) files
        |> Prompt_preset.holds_anothers_words
        |> Result.map_error (fun detail -> Owner_unread detail)
      in
      if anothers
      then
        Ok
          [ Left_out { path = Prompt_preset.presets_dirname ^ "/" ^ name; reason = Persons_own } ]
      else Ok (package_documents files))
    (Filename.concat masc_root Prompt_preset.presets_dirname)
;;

(* The values in force, not the file: a save the disk refused is only logged. *)
let read_live_parameters () =
  Runtime_params.registry ()
  |> List.filter_map
       (fun
           ( key
           , current
           , (_ : Yojson.Safe.t)
           , has_override
           , (_ : Runtime_params.param_meta option) )
         -> if has_override then Some (key, json_text current) else None)
  |> fun documents -> Ok (reading documents)
;;

(* A lone user name is an account for a web URL, where a token is written so,
   and the plain login of [ssh://git@host]. *)
let url_holds_an_account url =
  let uri = Uri.of_string url in
  match Uri.password uri with
  | Some (_ : string) -> true
  | None ->
    (match Uri.scheme uri with
     | Some ("http" | "https") -> Option.is_some (Uri.userinfo uri)
     | Some (_ : string) | None -> false)
;;

let read_repositories ~base_path =
  let* repositories =
    Repo_store.load_all ~base_path
    |> Result.map_error
         (refused
            Item.Repositories
            (Filename.basename (Config_dir_resolver.repositories_toml_path ~base_path)))
  in
  let secret_places =
    List.filter_map
      (fun (repository : Repo_manager_types.repository) ->
        if url_holds_an_account repository.url then Some (Repository_url repository.id) else None)
      repositories
  in
  Ok
    (reading
       ~secret_places
       (List.map
          (fun (repository : Repo_manager_types.repository) ->
            repository.id, Settings_repository.to_text ~base_path repository)
          repositories))
;;

type approval =
  | Workspace_calls
  | External_services
  | Keeper_tools of string

let keeper_tools_prefix = "keepers/"

let approval_name = function
  | Workspace_calls -> "workspace"
  | External_services -> "external-services"
  | Keeper_tools keeper -> keeper_tools_prefix ^ keeper
;;

let approval_of_name name =
  match
    List.find_opt
      (fun lane -> String.equal (approval_name lane) name)
      [ Workspace_calls; External_services ]
  with
  | Some lane -> Some lane
  | None ->
    if String.starts_with ~prefix:keeper_tools_prefix name
    then (
      let start = String.length keeper_tools_prefix in
      Some (Keeper_tools (String.sub name start (String.length name - start))))
    else None
;;

let read_approval_modes ~base_path =
  let item = Item.Approval_modes in
  let lane lane read =
    let name = approval_name lane in
    let* mode = read ~base_path |> Result.map_error (refused item name) in
    Ok (None, name, Keeper_gate_mode.to_string mode)
  in
  let* workspace = lane Workspace_calls Keeper_gate_mode.read in
  let* external_services = lane External_services Keeper_gate_mode.read_external in
  let* overrides =
    Keeper_tool_approval_mode.keeper_overrides ~base_path
    |> Result.map_error (refused item "keepers")
  in
  let keepers =
    List.map
      (fun (row : Keeper_tool_approval_mode.override_row) ->
        ( Some row.keeper_name
        , approval_name (Keeper_tools row.keeper_name)
        , Keeper_tool_approval_mode.mode_to_string row.mode ))
      overrides
  in
  reading_of_rows item (workspace :: external_services :: keepers)
;;

let subscription_text subscription = json_text (Lane_addon_subscription.json subscription)

let read_lane_subscriptions ~config =
  let item = Item.Lane_subscriptions in
  let* subscriptions =
    Lane_addon_subscription.configured ~config
    |> Result.map_error (refused item Lane_addon_subscription.filename)
  in
  reading_of_rows
    item
    (List.map
       (fun (subscription : Lane_addon_subscription.subscription) ->
         ( Some subscription.keeper_name
         , Lane_addon_subscription.key subscription
         , subscription_text subscription ))
       subscriptions)
;;

let read_json_file ~root ~refused path =
  let* file = read_file ~root path in
  match file with
  | None -> Ok None
  | Some { content; snapshot = _ } ->
    (match Yojson.Safe.from_string content with
     | json -> Ok (Some json)
     | exception Yojson.Json_error _ -> Error (refused "it is not JSON"))
;;

module Discord = Channel_gate_discord_binding
module Bindings = Channel_gate_binding_store

type channel_binding =
  | Discord_row of Discord.row
  | Telegram_row of Bindings.binding
  | Imessage_row of Bindings.binding

let discord = "discord"
let telegram = "telegram"
let imessage = "imessage"

let channel_binding_keeper = function
  | Discord_row { keeper_name; _ } | Telegram_row { keeper_name; _ } | Imessage_row { keeper_name; _ }
    -> keeper_name
;;

let channel_binding_document binding =
  let shared connector ({ channel_id; keeper_name } : Bindings.binding) =
    ( String.concat "/" [ connector; "channel"; channel_id ]
    , json_text (`Assoc [ channel_id, `String keeper_name ]) )
  in
  match binding with
  | Discord_row row ->
    ( String.concat "/" [ discord; Discord.target_kind row.target; Discord.target_id row.target ]
    , json_text (Discord.encode [ row ]) )
  | Telegram_row row -> shared telegram row
  | Imessage_row row -> shared imessage row
;;

let channel_bindings_of_json connector json =
  let shared wrap = Bindings.normalize_bindings_json json |> Result.map (List.map wrap) in
  match connector with
  | `Discord -> Discord.decode json |> Result.map (List.map (fun row -> Discord_row row))
  | `Telegram -> shared (fun row -> Telegram_row row)
  | `Imessage -> shared (fun row -> Imessage_row row)
;;

let channel_binding_error path error =
  Bindings.binding_store_error_to_string (Bindings.Binding_store_decode_failed { path; error })
;;

let channel_binding_of_document ~name text =
  let* connector =
    let shown = first_segment name in
    List.assoc_opt shown [ discord, `Discord; telegram, `Telegram; imessage, `Imessage ]
    |> Option.to_result ~none:("this release has no channel rows for " ^ shown)
  in
  let* json =
    match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error detail
  in
  let* bindings =
    channel_bindings_of_json connector json |> Result.map_error (channel_binding_error name)
  in
  match bindings with
  | [ binding ] when String.equal (fst (channel_binding_document binding)) name -> Ok binding
  | [ (_ : channel_binding) ] -> Error "the row is of another channel than its name"
  | [] | _ :: _ :: _ -> Error "a document is one row"
;;

let read_channel_bindings ~base_path ~masc_root =
  let item = Item.Channel_bindings in
  let rows state connector shown =
    let path =
      Filename.concat
        (Common.connector_state_dir_of_base ~base_path state)
        Common.connector_bindings_filename
    in
    let* json = read_json_file ~root:masc_root ~refused:(refused item shown) path in
    match json with
    | None -> Ok []
    | Some json ->
      channel_bindings_of_json connector json
      |> Result.map_error (fun error -> refused item shown (channel_binding_error path error))
      |> Result.map
           (List.map (fun binding ->
              let name, text = channel_binding_document binding in
              Some (channel_binding_keeper binding), name, text))
  in
  let* discord_rows = rows Common.Connector_discord `Discord discord in
  let* telegram_rows = rows Common.Connector_telegram `Telegram telegram in
  let* imessage_rows = rows Common.Connector_imessage `Imessage imessage in
  (* Slack keeps no binding rows: every Keeper speaks through its own app. *)
  reading_of_rows item (List.concat [ discord_rows; telegram_rows; imessage_rows ])
;;

let schedule_keeper ~config request =
  let* wake = Schedule_payload_projection.wake_keeper_name_result request in
  match wake with
  | Some keeper -> Ok (Some keeper)
  | None ->
    let* installation = Schedule_payload_projection.lane_act_installation_id_result request in
    (match installation with
     | None -> Ok None
     | Some installation_id ->
       Lane_addon_installation_keeper.installation_keeper_owner ~config ~installation_id)
;;

(* Every row that can still run. One caught between [Due] and its next time is
   a recurring schedule like any other. *)
let read_schedules ~config =
  let item = Item.Schedules in
  let* state =
    Schedule_store.read_state_result config
    |> Result.map_error (fun error ->
      unread_item item (Schedule_store.read_error_to_string error))
  in
  let* rows =
    state.schedules
    |> List.filter (fun (request : Schedule_domain.schedule_request) ->
      not (Schedule_domain.is_terminal request.status))
    |> map_result (fun (request : Schedule_domain.schedule_request) ->
      let* keeper =
        schedule_keeper ~config request
        |> Result.map_error (refused item request.schedule_id)
      in
      Ok
        ( keeper
        , request.schedule_id
        , Settings_arrival.schedule_text request ))
  in
  reading_of_rows item rows
;;

type place =
  { config : Workspace.config
  ; base_path : string
  ; masc_root : string
  ; config_root : string
  ; keepers_dir : string
  ; bundled_skills : Builtin_skill_package.package list
  }

let read_item { config; base_path; masc_root; config_root; keepers_dir; bundled_skills } =
  function
  | Item.Identity_overrides -> read_identity_overrides ~config_root
  | Item.Groups -> read_groups ~config_root
  | Item.Runtime -> read_runtime ~config_root
  | Item.Prompt_overrides -> read_prompt_overrides ~masc_root
  | Item.Skills -> read_skills ~base_path ~masc_root ~bundled_skills
  | Item.Keepers -> read_keepers ~config_root ~keepers_dir
  | Item.Patches -> read_patches ~config_root
  | Item.Lane_addons -> read_lane_addons ~config_root
  | Item.Candle_policy -> read_candle_policy ~config_root
  | Item.Live_parameters -> read_live_parameters ()
  | Item.Repositories -> read_repositories ~base_path
  | Item.Presets -> read_presets ~base_path ~masc_root
  | Item.Approval_modes -> read_approval_modes ~base_path
  | Item.Lane_subscriptions -> read_lane_subscriptions ~config
  | Item.Channel_bindings -> read_channel_bindings ~base_path ~masc_root
  | Item.Schedules -> read_schedules ~config
;;

(* The items that name each other across files: a Keeper its group, and
   runtime.toml its Keepers. *)
let read_under_locks = function
  | Item.Groups | Item.Runtime | Item.Prompt_overrides | Item.Keepers -> true
  | Item.Identity_overrides
  | Item.Skills
  | Item.Patches
  | Item.Lane_addons
  | Item.Candle_policy
  | Item.Live_parameters
  | Item.Repositories
  | Item.Presets
  | Item.Approval_modes
  | Item.Lane_subscriptions
  | Item.Channel_bindings
  | Item.Schedules -> false
;;

let with_setting_locks ~base_path ~config_root body =
  let runtime_config_path =
    Filename.concat config_root Config_dir_resolver.runtime_toml_filename
  in
  let* (held : _ Keeper_group_config.held) =
    Keeper_group_config.with_group_config_lock ~base_path (fun () ->
      Runtime_config_file.with_config_lock_observed ~runtime_config_path (fun () ->
        Prompt_registry.with_override_snapshot body))
    |> Result.map_error (fun detail -> Lock_failed detail)
  in
  let* { Runtime_config_projection.value; warnings } =
    held.value |> Result.map_error (fun detail -> Lock_failed detail)
  in
  let* value = value in
  let warnings =
    List.map (fun (Runtime_config_projection.Config_lock_release_unconfirmed detail) -> detail) warnings
  in
  Ok (value, Option.to_list held.release_error @ warnings)
;;

(* What sits in the config folder and is accounted for: an item, a file this
   program ships, or this server's own record. *)
let accounted_names ~base_path ~config_root ~keepers_dir =
  List.map
    Filename.basename
    [ Common.identity_overrides_dirname
    ; Keeper_group_config.groups_dir ~config_root
    ; Config_dir_resolver.runtime_toml_filename
    ; keepers_dir
    ; Patchbay_toml.patches_dir ~config_root
    ; Lane_addon_config.directory ~config_root
    ; Lane_addon_subscription.filename
    ; Config_dir_resolver.candle_toml_filename
    ; Config_dir_resolver.repositories_toml_path ~base_path
    ; Keeper_sandbox_image_catalog.file_name
    ; Patchbay_runtime.goal_producer_file_path ~config_root
    ]
  @ List.map first_segment Embedded_config.file_list
;;

let unaccounted ~base_path ~config_root ~keepers_dir =
  let accounted = accounted_names ~base_path ~config_root ~keepers_dir in
  let* names = names_in ~root:config_root config_root in
  Ok
    (List.filter_map
       (fun name ->
         if Fs_compat.is_lock_name name || List.mem name accounted
         then None
         else Some { Bundle.path = name; reason = Not_recognized })
       names)
;;

let place ~(config : Workspace.config) ~bundled_skills =
  let* base_path =
    Config_dir_resolver.canonical_base_path config.base_path
    |> Result.map_error (fun error -> Invalid_base_path error)
  in
  let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
  let config_root = resolved.config_root.path in
  if not resolved.config_root.exists
  then Error (Config_root_unavailable config_root)
  else
    Ok
      { config
      ; base_path
      ; masc_root = Config_dir_resolver.masc_root ~base_path
      ; config_root
      ; keepers_dir = resolved.keepers.path
      ; bundled_skills
      }
;;

let capture ~config ~masc_version ~bundled_skills items =
  let* place = place ~config ~bundled_skills in
  let { base_path; config_root; keepers_dir; _ } = place in
  let read items =
    map_result
      (fun item ->
        let* reading = read_item place item in
        Ok (item, reading))
      items
  in
  let locked, unlocked = List.partition read_under_locks (List.sort_uniq Item.compare items) in
  let* locked, lock_warnings =
    match locked with
    | [] -> Ok ([], [])
    | _ :: _ -> with_setting_locks ~base_path ~config_root (fun () -> read locked)
  in
  let* unlocked = read unlocked in
  let* unaccounted = unaccounted ~base_path ~config_root ~keepers_dir in
  let readings = locked @ unlocked in
  let left_out = List.concat_map (fun (_, reading) -> reading.left_out) readings @ unaccounted in
  let* bundle =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Bundle.make
        ~origin:{ masc_version; base_path; config_root }
        ~left_out
        (List.map (fun (item, reading) -> item, reading.documents) readings))
    |> Result.map_error (fun error -> Invalid_bundle error)
  in
  Ok
    { bundle
    ; secret_places = List.concat_map (fun (_, reading) -> reading.secret_places) readings
    ; lock_warnings
    }
;;

type here =
  { documents : (string * string) list
  ; persons_own : string list
  }

let read_here ~config ~bundled_skills item =
  let* place = place ~config ~bundled_skills in
  let* ({ documents; left_out; persons_rows; secret_places = _ } : reading) =
    read_item place item
  in
  let persons_own =
    List.filter_map
      (fun ({ path; reason } : Bundle.left_out) ->
        match reason with
        | Bundle.Persons_own -> Some (Filename.basename path)
        | Bundle.Not_recognized -> None)
      left_out
  in
  Ok { documents; persons_own = persons_own @ persons_rows }
;;

(* A folder that would be replaced whole. A file the preview could not show
   would be gone without anyone having seen it. *)
let folder_here ~config ~item ~dirname ~check name =
  let* place = place ~config ~bundled_skills:[] in
  let root = place.masc_root in
  let directory = Filename.concat (Filename.concat root dirname) name in
  let check ~name (file : Fs_compat.owned_regular_file_contents) =
    if String.is_valid_utf_8 file.content
    then check ~name file
    else Error (refused item name "this server has a file here that is not text")
  in
  match Fs_compat.exact_path_kind ~follow:false directory with
  | Exact_missing -> Ok None
  | Exact_kind Unix.S_DIR ->
    let* files = read_tree ~root ~prefix:name ~check directory in
    Ok (Some (List.map (fun (path, content) -> below ~prefix:name path, content) files))
  | Exact_kind (Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK) | Exact_unknown ->
    Error (Read_failed { path = directory; detail = "it is not a folder" })
;;

let skill_here ~config name =
  folder_here
    ~config
    ~item:Item.Skills
    ~dirname:Builtin_skill_package.skills_dirname
    ~check:refuse_executable
    name
;;

let preset_here ~config name =
  folder_here
    ~config
    ~item:Item.Presets
    ~dirname:Prompt_preset.presets_dirname
    ~check:any_file
    name
;;

(* A Keeper nobody started here is an operator's for now, as it is for the
   declarations. [Prompt_preset.holds_anothers_words] would count it as
   another's, and a new server could not take a preset twice. *)
let preset_holds_a_persons_words files =
  Prompt_preset.instructed_keepers (List.map fst files)
  |> List.fold_left
       (fun found keeper ->
         let* found = found in
         let* owner = owner_of_keeper keeper in
         match owner with
         | Persons -> Ok true
         | Operators -> Ok found)
       (Ok false)
;;

(* The files of a Skill and of a preset are chosen and written as one. *)
let count item documents =
  match item with
  | Item.Skills | Item.Presets ->
    List.map (fun (path, (_ : string)) -> first_segment path) documents
    |> List.sort_uniq String.compare
    |> List.length
  | Item.Identity_overrides
  | Item.Groups
  | Item.Runtime
  | Item.Prompt_overrides
  | Item.Keepers
  | Item.Patches
  | Item.Lane_addons
  | Item.Candle_policy
  | Item.Live_parameters
  | Item.Repositories
  | Item.Approval_modes
  | Item.Lane_subscriptions
  | Item.Channel_bindings
  | Item.Schedules -> List.length documents
;;

let survey ~config ~bundled_skills =
  List.map
    (fun item ->
      ( item
      , read_here ~config ~bundled_skills item
        |> Result.map (fun here -> count item here.documents) ))
    Item.all
;;
