module Config = Skill_marketplace_config
module Fields = Json_decode_fields
open Result.Syntax

type directory =
  { position : int
  ; path : string
  ; packages : string list
  }

type obstruction =
  | No_skills
  | Remote
  | Disabled
  | Unavailable of string

type availability = Available of directory list | Blocked of obstruction

type plugin = { name : string; availability : availability }
type catalog = { title : string; plugins : plugin list }
type selection =
  { plugin : string
  ; source : Skill_source_config.source
  ; problem : string option
  }

let unavailable_reason = function
  | No_skills -> "로컬 Skill 폴더에 SKILL.md가 없습니다."
  | Remote -> "외부 저장소의 플러그인입니다. 로컬에 있는 플러그인만 연결할 수 있습니다."
  | Disabled -> "마켓플레이스 정책이 설치를 허용하지 않습니다."
  | Unavailable detail -> detail
;;

let io fn =
  try
    match Fs_compat.execution_context () with
    | Fs_compat.Non_eio -> fn ()
    | Eio_fiber -> Systhread_host.run ~label:"read local Skill marketplace" fn
  with
  | Sys_error _ | Unix.Unix_error _ -> Error "마켓플레이스 폴더를 읽을 수 없습니다."
;;

let manifest ~root path =
  match Fs_compat.load_owned_regular_file_prefix ~ownership_root:root
          ~max_bytes:Skill_source_config.skill_file_max_bytes path with
  | Error _ -> Error "매니페스트 파일 또는 상위 경로를 안전하게 읽을 수 없습니다."
  | Ok None -> Ok None
  | Ok (Some file) when file.truncated -> Error "매니페스트가 Skill 파일 크기 제한을 초과합니다."
  | Ok (Some file) ->
    (try
       match Yojson.Safe.from_string file.content with
       | `Assoc _ as json -> Ok (Some json)
       | _ -> Error "매니페스트는 JSON 객체여야 합니다."
     with Yojson.Json_error _ -> Error "매니페스트 JSON 형식이 올바르지 않습니다.")
;;

let rec first_manifest ~root ~directory = function
  | [] -> Ok None
  | file :: rest ->
    let* found = manifest ~root (Filename.concat directory file) in
    match found with
    | None -> first_manifest ~root ~directory rest
    | Some _ -> Ok found
;;

(* Provider paths may have a leading ./ and a trailing slash. Validate
   every remaining component, including those in a custom skills field. *)
let relative ~root path =
  if path = "." || path = "./" then Ok root else
  let path =
    if String.starts_with ~prefix:"./" path then String.sub path 2 (String.length path - 2)
    else path
  in
  let path =
    if String.ends_with ~suffix:"/" path then String.sub path 0 (String.length path - 1)
    else path
  in
  Skill_resource_path.of_string path
  |> Result.map (Skill_resource_path.append_to ~root)
  |> Result.map_error (fun _ -> "출처 안의 상대 경로만 허용됩니다.")
;;

let folders json =
  match Fields.member "skills" json with
  | `Null -> Ok []
  | `String path -> Ok [ path ]
  | `List _ -> Fields.require_string_list json "skills"
  | _ -> Error "skills에는 폴더 경로나 경로 배열이 필요합니다."
;;

let inspect_directory ~root (position, path) =
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:root path with
  | Error _ -> Error "Skill 폴더에 심볼릭 링크 또는 잘못된 경로가 있습니다."
  | Ok Fs_compat.Owned_directory_missing -> Ok None
  | Ok (Fs_compat.Owned_directory _) ->
    let packages =
      Fs_compat.read_dir path
      |> List.filter (fun name ->
        let package = Filename.concat path name in
        Fs_compat.exact_path_kind ~follow:false package = Fs_compat.Exact_kind Unix.S_DIR
        && Fs_compat.exact_path_kind ~follow:false (Filename.concat package "SKILL.md")
           = Fs_compat.Exact_kind Unix.S_REG)
      |> List.sort String.compare
    in
    if packages = [] then Ok None else Ok (Some { position; path; packages })
;;

let local ~root ~directory ~extra manifest =
  let* declared = folders manifest in
  let* paths = Masc_result_list.map (relative ~root:directory) ("skills" :: declared @ extra) in
  let unique =
    List.fold_left (fun seen path -> if List.mem path seen then seen else path :: seen) [] paths
    |> List.rev
  in
  let+ found =
    Masc_result_list.map (inspect_directory ~root) (List.mapi (fun i path -> i, path) unique)
  in
  match List.filter_map Fun.id found with
  | [] -> Blocked No_skills
  | directories -> Available directories
;;

let identifier json =
  let* name = Fields.required_string_field json "name" in
  if Safe_identifier.is_portable_name name then Ok name
  else Error "플러그인 이름이 올바르지 않습니다."
;;

type index = Codex_index | Claude_index

let plugin_source provider entry =
  let* source = Fields.required_member entry "source" in
  match provider, source with
  | Claude_index, `String path -> Ok (Some path)
  | Codex_index, `Assoc _ ->
    let* kind = Fields.required_string_field source "source" in
    (match kind with
     | "local" -> Result.map Option.some (Fields.required_string_field source "path")
     | "git" | "url" | "github" -> Ok None
     | _ -> Error "지원하지 않는 Codex 출처입니다.")
  | Claude_index, `Assoc _ -> Ok None
  | (Codex_index | Claude_index), _ -> Error "플러그인 출처 형식이 올바르지 않습니다."
;;

let permitted provider entry =
  match provider, Fields.member "policy" entry with
  | Codex_index, (`Assoc _ as policy) ->
    (match Fields.member "installation" policy with
     | `String ("AVAILABLE" | "INSTALLED_BY_DEFAULT") | `Null -> Ok true
     | `String "NOT_AVAILABLE" -> Ok false
     | _ -> Error "알 수 없는 Codex 설치 정책입니다.")
  | Codex_index, `Null | Claude_index, _ -> Ok true
  | Codex_index, _ -> Error "Codex 설치 정책 형식이 올바르지 않습니다."
;;

let plugin ~provider ~root ~prefix entry =
  let* allowed = permitted provider entry in
  if not allowed then Ok (Blocked Disabled) else
  let* location = plugin_source provider entry in
  match location with
  | None -> Ok (Blocked Remote)
  | Some relative_path ->
    let* directory = relative ~root:prefix relative_path in
    let files =
      match provider with
      | Codex_index -> [ ".codex-plugin/plugin.json"; "plugin.json" ]
      | Claude_index -> [ ".claude-plugin/plugin.json" ]
    in
    let* found = first_manifest ~root ~directory files in
    let* extra = folders entry in
    (match found, provider with
     | None, Codex_index -> Error "로컬 플러그인 매니페스트가 없습니다."
     | None, Claude_index -> local ~root ~directory ~extra (`Assoc [])
     | Some manifest, (Codex_index | Claude_index) -> local ~root ~directory ~extra manifest)
;;

let availability read = match io read with Ok state -> state | Error e -> Blocked (Unavailable e)

let indexed ~provider ~root ~wanted =
  let file =
    match provider with
    | Codex_index -> ".agents/plugins/marketplace.json"
    | Claude_index -> ".claude-plugin/marketplace.json"
  in
  let* found = manifest ~root (Filename.concat root file) in
  let* json = Option.to_result ~none:(file ^ " 파일이 없습니다.") found in
  let* title = Fields.required_nonempty_string_field json "name" in
  let* entries = Fields.required_list_field json "plugins" in
  let* prefix =
    match provider, Fields.member "metadata" json with
    | Claude_index, (`Assoc _ as metadata) ->
      let* path = Fields.optional_string_field metadata "pluginRoot" in
      relative ~root (Option.value path ~default:".")
    | (Codex_index | Claude_index), _ -> Ok root
  in
  let+ plugins =
    Masc_result_list.map (fun entry ->
      let+ name = identifier entry in
      if wanted name then
        let availability = availability (fun () -> plugin ~provider ~root ~prefix entry) in
        Some { name; availability }
      else None) entries
  in
  { title; plugins = List.filter_map Fun.id plugins }
;;

let antigravity ~root ~wanted =
  let at directory =
    first_manifest ~root ~directory [ ".antigravity-plugin/plugin.json"; "plugin.json" ]
  in
  let item directory json =
    let+ name = identifier json in
    if wanted name then
      let availability = availability (fun () -> local ~root ~directory ~extra:[] json) in
      Some { name; availability }
    else None
  in
  let* single = at root in
  match single with
  | Some json ->
    let* title = identifier json in
    let+ found = item root json in
    { title; plugins = Option.to_list found }
  | None ->
    let* plugins =
      Fs_compat.read_dir root |> List.sort String.compare
      |> Masc_result_list.map (fun child ->
        let directory = Filename.concat root child in
        match Fs_compat.exact_path_kind ~follow:false directory with
        | Fs_compat.Exact_kind Unix.S_DIR ->
          let* found = at directory in
          (match found with None -> Ok None | Some json -> item directory json)
        | Fs_compat.Exact_missing | Exact_unknown
        | Exact_kind (Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK) -> Ok None)
    in
    (match List.filter_map Fun.id plugins with
     | [] -> Error "Antigravity 플러그인의 plugin.json 파일을 찾지 못했습니다."
     | plugins -> Ok { title = Filename.basename root; plugins })
;;

let read ~provider ~path ~wanted =
  io @@ fun () ->
  let* root = Config.root path in
  let* catalog =
    match provider with
    | Config.Antigravity -> antigravity ~root ~wanted
    | Codex -> indexed ~provider:Codex_index ~root ~wanted
    | Claude -> indexed ~provider:Claude_index ~root ~wanted
  in
  let names = List.map (fun plugin -> plugin.name) catalog.plugins in
  if List.length names <> List.length (List.sort_uniq String.compare names)
  then Error "한 출처 안에 이름이 같은 플러그인이 있습니다."
  else Ok catalog
;;

let inspect ~provider ~path = read ~provider ~path ~wanted:(Fun.const true)

let selected (market : Config.t) =
  if market.plugins = [] then Ok [] else
  let catalog = read ~provider:market.provider ~path:market.path
                  ~wanted:(fun name -> List.mem name market.plugins) in
  let choose plugin =
    let selection position path problem =
      let id = Config.source_prefix market ^ string_of_int position ^ "." ^ plugin in
      let* id = Skill_source_config.source_id_of_string id in
      let+ source = Skill_source_config.read_only_absolute_source ~id ~path
        |> Result.map_error Skill_source_config.path_rejection_to_string in
      { plugin; source; problem }
    in
    let unavailable detail = Result.map (fun s -> [ s ]) (selection 0 market.path (Some detail)) in
    match catalog with
    | Error detail -> unavailable detail
    | Ok { plugins; _ } ->
      match List.find_opt (fun p -> String.equal p.name plugin) plugins with
      | None -> unavailable "목록에서 플러그인을 찾지 못했습니다."
      | Some { availability = Available directories; _ } ->
        Masc_result_list.map (fun d -> selection d.position d.path None) directories
      | Some { availability = Blocked reason; _ } -> unavailable (unavailable_reason reason)
  in
  Result.map List.concat (Masc_result_list.map choose market.plugins)
;;
