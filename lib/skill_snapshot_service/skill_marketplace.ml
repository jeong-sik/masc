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

type plugin =
  { name : string
  ; display_name : string option
  ; description : string option
  ; availability : availability
  }

type diagnostic = { entry : string; reason : string }
type catalog = { title : string; plugins : plugin list; warnings : diagnostic list }
type selection =
  { plugin : string
  ; source : Skill_source_config.source
  ; packages : (string list, string) result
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

let inspect_directory ~root position path =
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:root path with
  | Error _ -> Error "Skill 폴더에 심볼릭 링크 또는 잘못된 경로가 있습니다."
  | Ok Fs_compat.Owned_directory_missing -> Ok None
  | Ok (Fs_compat.Owned_directory _) ->
    let document dir = Fs_compat.exact_path_kind ~follow:false (Filename.concat dir "SKILL.md") in
    match document path with
    | Exact_kind Unix.S_REG ->
      (* A path may name one package. Its parent is the source needed by
         the Skill catalog, but no sibling of this package was selected. *)
      if String.equal root path then Error "출처 자체를 단일 스킬로 연결할 수 없습니다."
      else Ok (Some { position; path = Filename.dirname path; packages = [ Filename.basename path ] })
    | Exact_missing ->
      let packages =
        Fs_compat.read_dir path
        |> List.filter (fun name ->
          let package = Filename.concat path name in
          Fs_compat.exact_path_kind ~follow:false package = Fs_compat.Exact_kind Unix.S_DIR
          && document package = Fs_compat.Exact_kind Unix.S_REG)
      in
      if packages = [] then Ok None else Ok (Some { position; path; packages })
    | Exact_unknown | Exact_kind (S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK) ->
      Error "SKILL.md가 일반 파일이 아닙니다."
;;

module Names = Set.Make (String)

let local ~root ~directory folders =
  (* A compact manifest can expand one long root thousands of times.
     Bound the distinct resolved paths by the same byte limit as the
     manifest, before starting the directory reads. *)
  let rec expand seen bytes paths = function
    | [] -> Ok (List.rev paths)
    | raw :: rest ->
      let* path = relative ~root:directory raw in
      if Names.mem path seen then expand seen bytes paths rest
      else if String.length path > bytes then Error "플러그인의 전체 스킬 경로가 파일 크기 제한을 초과합니다."
      else expand (Names.add path seen) (bytes - String.length path) (path :: paths) rest
  in
  let* paths = expand Names.empty Skill_source_config.skill_file_max_bytes [] folders in
  let+ found = Masc_result_list.mapi (inspect_directory ~root) paths in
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
     | "git" | "git-subdir" | "url" | "github" -> Ok None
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

(* Bound display previews in Unicode scalars, with the same budgets as
   Skill names and descriptions. Decode only that prefix. Neither preview
   participates in plugin selection, access checks or package discovery. *)
let preview ~max_chars value =
  let length = String.length value in
  let line = Buffer.create (min length max_chars) in
  let rec append offset left =
    if offset < length && left > 0 then (
      let decoded = String.get_utf_8_uchar value offset in
      let next = offset + Uchar.utf_decode_length decoded in
      let uchar = Uchar.utf_decode_uchar decoded in
      let code = Uchar.to_int uchar in
      (if left = 1 && next < length then Buffer.add_string line "…"
       else if code < 0x20 || (code >= 0x7f && code <= 0x9f) || code = 0x2028 || code = 0x2029
       then Buffer.add_char line ' '
       else Buffer.add_utf_8_uchar line uchar);
      append next (left - 1))
  in
  append 0 max_chars;
  match String.trim (Buffer.contents line) with
  | "" -> None
  | text -> Some text
;;

let present ~name ~entry ?manifest availability =
  let docs = entry :: Option.to_list manifest in
  let text ~max_chars key doc =
    match Fields.member key doc with
    | `String value -> preview ~max_chars value
    | _ -> None
  in
  let in_interface ~max_chars key =
    List.find_map (fun doc -> text ~max_chars key (Fields.member "interface" doc)) docs
  in
  let display_name = in_interface ~max_chars:64 "displayName" in
  let description =
    match in_interface ~max_chars:1024 "shortDescription" with
    | Some _ as value -> value
    | None -> List.find_map (text ~max_chars:1024 "description") docs
  in
  { name; display_name; description; availability }
;;

let plugin ~provider ~root ~prefix ~name entry =
  let* allowed = permitted provider entry in
  if not allowed then Ok (present ~name ~entry (Blocked Disabled)) else
  let* location = plugin_source provider entry in
  match location with
  | None -> Ok (present ~name ~entry (Blocked Remote))
  | Some relative_path ->
    let* directory = relative ~root:prefix relative_path in
    let files =
      match provider with
      | Codex_index -> [ ".codex-plugin/plugin.json"; "plugin.json" ]
      | Claude_index -> [ ".claude-plugin/plugin.json" ]
    in
    let* found = first_manifest ~root ~directory files in
    let* declared =
      match found, provider with
      | None, Codex_index -> Error "로컬 플러그인 매니페스트가 없습니다."
      | None, Claude_index -> Ok []
      | Some manifest, (Codex_index | Claude_index) -> folders manifest
    in
    let* extra = folders entry in
    (* Claude Code's manifest reference, "How entry fields combine with
       plugin.json": a marketplace-root entry can expose a subset of a
       shared skills/ directory. A plugin manifest alone adds to defaults. *)
    let* paths =
      match provider with
      | Codex_index -> Ok ("skills" :: declared @ extra)
      | Claude_index ->
        let* strict = Fields.optional_bool_field entry "strict" in
        let has_skills = Result.is_ok (Fields.required_member entry "skills") in
        if Option.is_some found && strict = Some false && has_skills
        then Error "Claude Code의 플러그인과 목록에 스킬 설정이 충돌합니다."
        else if String.equal directory root && has_skills then Ok extra
        else Ok ("skills" :: declared @ extra)
    in
    let+ availability = local ~root ~directory paths in
    present ~name ~entry ?manifest:found availability
;;

(* An unreadable child has no trustworthy plugin name. Keep a diagnostic
   under its directory or index instead of attributing it to every plugin.
   A duplicate name is ambiguous only for the selection of that name. *)
let collect ~title rows =
  let collect (seen, repeated, plugins, warnings) = function
    | Error warning -> seen, repeated, plugins, warning :: warnings
    | Ok None -> seen, repeated, plugins, warnings
    | Ok (Some plugin) ->
      if Names.mem plugin.name seen
      then seen, Names.add plugin.name repeated, plugins, warnings
      else Names.add plugin.name seen, repeated, plugin :: plugins, warnings
  in
  let _, repeated, plugins, warnings =
    List.fold_left collect (Names.empty, Names.empty, [], []) rows
  in
  let unique plugin =
    if Names.mem plugin.name repeated then
      { plugin with availability = Blocked (Unavailable "한 출처에 이름이 같은 플러그인이 있습니다.") }
    else plugin
  in
  { title; plugins = List.rev_map unique plugins; warnings = List.rev warnings }
;;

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
  let item index entry =
    let+ name = identifier entry
      |> Result.map_error (fun reason -> { entry = Printf.sprintf "plugins[%d]" index; reason }) in
    if wanted name then
      match io (fun () -> plugin ~provider ~root ~prefix ~name entry) with
      | Ok item -> Some item
      | Error reason -> Some (present ~name ~entry (Blocked (Unavailable reason)))
    else None
  in
  Ok (collect ~title (List.mapi item entries))
;;

let antigravity ~root ~wanted =
  let at directory =
    first_manifest ~root ~directory [ ".antigravity-plugin/plugin.json"; "plugin.json" ]
  in
  let item directory name json =
    if wanted name then
      let read () =
        let* declared = folders json in
        local ~root ~directory ("skills" :: declared)
      in
      let availability =
        match io read with Ok state -> state | Error reason -> Blocked (Unavailable reason)
      in
      Some (present ~name ~entry:json availability)
    else None
  in
  let child_entry child =
    let directory = Filename.concat root child in
    let read () =
      match Fs_compat.exact_path_kind ~follow:false directory with
      | Fs_compat.Exact_kind Unix.S_DIR ->
        let* found = at directory in
        (match found with
         | None -> Ok None
         | Some json ->
           let+ name = identifier json in
           item directory name json)
      | Exact_kind S_LNK -> Error "심볼릭 링크는 읽지 않았습니다."
      | Exact_missing | Exact_unknown
      | Exact_kind (Unix.S_REG | S_CHR | S_BLK | S_FIFO | S_SOCK) -> Ok None
    in
    io read |> Result.map_error (fun reason -> { entry = child; reason })
  in
  let* single = at root in
  match single with
  | Some json ->
    let+ title = identifier json in
    { title; plugins = Option.to_list (item root title json); warnings = [] }
  | None ->
    let* children =
      match Fs_compat.inspect_owned_directory_chain ~ownership_root:root root with
      | Ok (Fs_compat.Owned_directory _) -> Ok (Fs_compat.read_dir root)
      | Ok Fs_compat.Owned_directory_missing | Error _ ->
        Error "Antigravity 플러그인 폴더를 열 수 없습니다."
    in
    let catalog = collect ~title:(Filename.basename root) (List.map child_entry children) in
    match catalog.plugins, catalog.warnings with
    | [], [] -> Ok catalog
    | [], warnings ->
      Error (String.concat "\n" (List.map (fun d -> d.entry ^ " · " ^ d.reason) warnings))
    | _ :: _, _ -> Ok catalog
;;

let read ~provider ~path ~wanted =
  io @@ fun () ->
  let* root = Config.root path in
  match provider with
  | Config.Antigravity -> antigravity ~root ~wanted
  | Codex -> indexed ~provider:Codex_index ~root ~wanted
  | Claude -> indexed ~provider:Claude_index ~root ~wanted
;;

let inspect ~provider ~path = read ~provider ~path ~wanted:(Fun.const true)

let selected (market : Config.t) =
  if market.plugins = [] then Ok [] else
  let catalog = read ~provider:market.provider ~path:market.path
                  ~wanted:(fun name -> List.mem name market.plugins) in
  let choose plugin =
    let selection position path packages =
      let id = Config.source_prefix market ^ string_of_int position ^ "." ^ plugin in
      let* id = Skill_source_config.source_id_of_string id in
      let+ source = Skill_source_config.read_only_marketplace_source ~market ~id ~path
        |> Result.map_error Skill_source_config.path_rejection_to_string in
      { plugin; source; packages }
    in
    let unavailable detail = Result.map (fun s -> [ s ]) (selection 0 market.path (Error detail)) in
    match catalog with
    | Error detail -> unavailable detail
    | Ok { plugins; _ } ->
      match List.find_opt (fun p -> String.equal p.name plugin) plugins with
      | None -> unavailable "목록에서 플러그인을 찾지 못했습니다."
      | Some { availability = Available directories; _ } ->
        Masc_result_list.map (fun d -> selection d.position d.path (Ok d.packages)) directories
      | Some { availability = Blocked reason; _ } -> unavailable (unavailable_reason reason)
  in
  Result.map List.concat (Masc_result_list.map choose market.plugins)
;;
