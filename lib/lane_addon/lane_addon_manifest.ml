open Lane_addon_types
open Result.Syntax
type error = Invalid_manifest of string | Io_failure of string
type execution_kind = Container_runtime of runtime | Host_runtime
let error_to_string = function Invalid_manifest detail | Io_failure detail -> detail

let execution_kind document = match Otoml.find_opt document Fun.id ["runtime"] with
  | None -> Ok (Container_runtime Docker)
  | Some (Otoml.TomlString "host_process") -> Ok Host_runtime
  | Some (Otoml.TomlString value) ->
      Option.to_result ~none:"runtime requires docker, apple_container or host_process" (runtime_of_string value)
      |> Result.map (fun runtime -> Container_runtime runtime)
  | Some (Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
         | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
         | Otoml.TomlTable _ | Otoml.TomlInlineTable _
         | Otoml.TomlTableArray _) ->
      Error "runtime requires docker, apple_container or host_process"

let replacement_check ~tool_invocation ~worker_service ~state_storage ~exported_tools fields =
  let invalid = Error "world.tools.replacement_check needs an exported read, scope and revision fields, and distinct exported tools on a persistent host_context worker" in
  match List.assoc_opt "replacement_check" fields with
  | None -> Ok None
  | Some value ->
      try
        let check = Otoml.get_table value in
        if tool_invocation <> Host_context || worker_service <> Mcp_tools || state_storage <> Persistent
           || List.sort String.compare (List.map fst check) <> ["read";"revision";"scope";"tools"]
        then invalid
        else
          let field key = Otoml.get_string (List.assoc key check) in
          let read_tool = field "read" and scope_field = field "scope" and revision_field = field "revision" in
          let tools = Otoml.get_array Otoml.get_string (List.assoc "tools" check) in
          let* checked_tools = validate_exported_tools ~action_tool:None tools in
          if tools = [] || List.mem read_tool tools || scope_field = revision_field
             || not (List.for_all (fun s -> s <> "" && String.trim s = s) [scope_field;revision_field])
             || not (List.for_all (fun name -> List.mem name exported_tools) (read_tool :: checked_tools))
          then invalid
          else Ok (Some {read_tool;scope_field;revision_field;checked_tools})
      with Otoml.Type_error _ -> invalid

let output_ports world =
  let parse_port (id, value) =
    let* () = if String.trim id = "" then Error "world.outputs has a blank port name" else Ok () in
    let* selection = match value with
      | Otoml.TomlTable ["all_lanes", Otoml.TomlBoolean true]
      | Otoml.TomlInlineTable ["all_lanes", Otoml.TomlBoolean true] -> Ok All_lanes
      | Otoml.TomlTable ["lanes", Otoml.TomlArray values]
      | Otoml.TomlInlineTable ["lanes", Otoml.TomlArray values] ->
          let rec read acc = function
            | [] -> Ok (List.rev acc)
            | Otoml.TomlString lane :: rest when String.trim lane <> "" -> read (lane :: acc) rest
            | ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
              | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
              | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
              | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
              | Otoml.TomlTableArray _ ) :: _ ->
                Error ("world.outputs." ^ id ^ ".lanes requires non-blank lane IDs") in
          let* lanes = read [] values in
          if lanes = [] || List.length lanes <> List.length (List.sort_uniq String.compare lanes)
          then Error ("world.outputs." ^ id ^ ".lanes requires a non-empty list of unique lane IDs")
          else Ok (Selected_lanes (List.sort String.compare lanes))
      | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
      | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
          Error ("world.outputs." ^ id ^ " requires only lanes or all_lanes = true") in
    Ok (id, selection) in
  match List.assoc_opt "outputs" world with
  | None -> Ok []
  | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
      let names = List.map fst fields in
      if fields = [] || List.length names <> List.length (List.sort_uniq String.compare names)
      then Error "world.outputs requires unique named ports"
      else List.fold_left (fun result field ->
        let* ports = result in let* port = parse_port field in Ok (port :: ports)) (Ok []) fields
        |> Result.map (List.sort (fun (a, _) (b, _) -> String.compare a b))
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error "world.outputs must be a table"
(* [world.exact_outputs.<name>] schema = "<path>": the schema file ships in the
   package, so it is read here and becomes part of the package value. The path is
   package-relative like world.skills.directory and must stay inside the package
   after symlinks resolve. *)
let exact_outputs ?tracked_files ?tracked_realpaths ~directory world =
  (* The runtime lane key relies on this name rule, so both read it from one place. *)
  let valid_name = Runtime_schema.exact_output_name_valid in
  let read_schema name path =
    let label = "world.exact_outputs." ^ name ^ ".schema" in
    let* relative = Skill_resource_path.of_string path
      |> Result.map_error (fun error -> label ^ ": " ^ Skill_resource_path.error_to_string error) in
    let raw_path = Skill_resource_path.append_to ~root:directory relative in
    (* A path that does not exist is the package's mistake and names this field;
       any other failure to resolve it stays an I/O failure of the load. *)
    let* resolved = match Unix.realpath raw_path with
      | resolved -> Ok resolved
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR) as error, _, _) ->
          Error (label ^ ": " ^ Unix.error_message error) in
    Option.iter (fun r -> r := (raw_path, resolved) :: !r) tracked_realpaths;
    let* () = if String.starts_with ~prefix:(directory ^ Filename.dir_sep) resolved then Ok ()
      else Error (label ^ " resolves outside the package directory") in
    let* () = match Unix.stat resolved with
      | { Unix.st_kind = Unix.S_REG; _ } as st ->
          Option.iter
            (fun r -> r := (resolved, File_version_cache.Strict.version_of_stats st) :: !r)
            tracked_files;
          Ok ()
      | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
          Error (label ^ " names something that is not a file") in
    let* schema = try Ok (Yojson.Safe.from_file resolved)
      with Yojson.Json_error detail -> Error (label ^ ": " ^ detail) in
    let* () = Lane_addon_action.validate_value_schema schema
      |> Result.map_error (fun detail -> label ^ ": " ^ detail) in
    match schema with
    | `Assoc fields when List.assoc_opt "type" fields = Some (`String "object") -> Ok schema
    | _ -> Error (label ^ " must describe an object") in
  let parse_output (name, value) =
    let* () = if valid_name name then Ok ()
      else Error ("world.exact_outputs." ^ name ^ " requires a name of a-z, 0-9 and _ starting with a letter") in
    match value with
    | Otoml.TomlTable fields | Otoml.TomlInlineTable fields
      when List.for_all (fun (key,_) -> List.mem key ["schema";"request_schema"]) fields
        && List.length fields=List.length (List.sort_uniq String.compare (List.map fst fields)) ->
        let* path = match List.assoc_opt "schema" fields with
          | Some (Otoml.TomlString path) -> Ok path
          | None | Some (Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
              | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
              | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
              | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) ->
              Error ("world.exact_outputs." ^ name ^ " requires a schema path") in
        let* request_schema = match List.assoc_opt "request_schema" fields with
          | None | Some (Otoml.TomlBoolean false) -> Ok Package_schema_only
          | Some (Otoml.TomlBoolean true) -> Ok Consumer_request_schema
          | Some (Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
              | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
              | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
              | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) ->
              Error ("world.exact_outputs." ^ name ^ ".request_schema requires a boolean") in
        let* schema = read_schema name path in Ok { name; schema; request_schema }
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
              | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
    | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
        Error ("world.exact_outputs." ^ name ^ " accepts a schema path and optional request_schema boolean") in
  match List.assoc_opt "exact_outputs" world with
  | None -> Ok []
  | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
      let names = List.map fst fields in
      if fields = [] || List.length names <> List.length (List.sort_uniq String.compare names)
      then Error "world.exact_outputs requires unique named outputs"
      else List.fold_left (fun result field ->
        let* outputs = result in let* output = parse_output field in Ok (output :: outputs)) (Ok []) fields
        |> Result.map (List.sort (fun (a : exact_output) b -> String.compare a.name b.name))
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error "world.exact_outputs must be a table"
(* A row action fills a lane action, so the package must expose an action
   tool. Its lane is matched against rows like a reading's lane: ports
   publish lanes to other installations, and a package also emits lanes no
   port names. *)
let check_row_actions ~action_tool (presentation : Lane_addon_presentation.t) =
  match presentation.Lane_addon_presentation.actions, action_tool with
  | [], (Some _ | None) | _ :: _, Some _ -> Ok ()
  | _ :: _, None -> Error "presentation actions require a world.actions.tool"
type cached_manifest = {
  resolved_path : string;
  tracked_realpaths : (string * string) list;
  tracked_files : (string * File_version_cache.Strict.version) list;
  package : Lane_addon_types.package;
}

let manifest_cache_max_entries = 64
let manifest_cache_mu = Stdlib.Mutex.create ()
let manifest_cache : (string, cached_manifest) Hashtbl.t = Hashtbl.create 16

let realpaths_still_match pairs =
  List.for_all
    (fun (raw, expected) ->
       match Unix.realpath raw with
       | resolved -> String.equal resolved expected
       | exception Unix.Unix_error _ -> false)
    pairs

let tracked_manifest_files_match files =
  List.for_all
    (fun (path, expected) ->
       match File_version_cache.Strict.stat_regular path with
       | Some current -> File_version_cache.Strict.same_version expected current
       | None -> false)
    files

let cached_manifest_valid ~path (entry : cached_manifest) =
  (match Unix.realpath path with
   | resolved -> String.equal resolved entry.resolved_path
   | exception Unix.Unix_error _ -> false)
  && realpaths_still_match entry.tracked_realpaths
  && tracked_manifest_files_match entry.tracked_files

let load ~path =
  let cached =
    Stdlib.Mutex.protect manifest_cache_mu (fun () ->
      Hashtbl.find_opt manifest_cache path)
  in
  match cached with
  | Some entry when cached_manifest_valid ~path entry -> Ok entry.package
  | Some _ | None ->
    let tracked_files = ref [] in
    let tracked_realpaths = ref [] in
    let resolved_path_ref = ref None in
    let manifest_tracked = ref false in
    let parse () =
      let path = Unix.realpath path in
      resolved_path_ref := Some path;
      (match File_version_cache.Strict.stat_regular path with
       | Some v ->
         manifest_tracked := true;
         tracked_files := (path, v) :: !tracked_files
       | None -> ());
      let document = Otoml.Parser.from_file path in
    let read key convert =
      try match Otoml.find_opt document convert key with
        | Some value -> Ok value
        | None -> Error ("missing " ^ String.concat "." key)
      with Otoml.Type_error message -> Error (String.concat "." key ^ ": " ^ message)
         | Not_found -> Error ("missing " ^ String.concat "." key)
    in
    let text key =
      let* value = read key Otoml.get_string in
      if String.trim value = "" then Error (String.concat "." key ^ " is blank") else Ok value
    in
    let* ui_category = match Otoml.find_opt document Fun.id ["ui_category"] with
      | None -> Ok None
      | Some (Otoml.TomlString value) -> Lane_addon_category.of_string value
          |> Result.map Option.some
      | Some (Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
          | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
          | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) ->
          Error "ui_category must be a supported string" in
    let* worker_service = match Otoml.find_opt document Fun.id ["service"] with
      | None | Some (Otoml.TomlString "tools") -> Ok Mcp_tools
      | Some (Otoml.TomlString "browser") ->
          (* A browser package names the one source its worker serves. *)
          (match Otoml.find_opt document Fun.id ["browser_backend"] with
           | None -> Error ("service = \"browser\" requires browser_backend, one of " ^ Browser_lane.Backend.expected)
           | Some (Otoml.TomlString wire) ->
               (match Browser_lane.Backend.of_wire wire with
                | Some backend -> Ok (Browser_service backend)
                | None -> Error ("browser_backend must be one of " ^ Browser_lane.Backend.expected))
           | Some (Otoml.TomlInteger _ | Otoml.TomlFloat _
               | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
               | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
               | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) ->
               Error "browser_backend must be a string")
      | Some (Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
          | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
          | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
          | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) ->
          Error "service must be tools or browser" in
    let* () = match worker_service, Otoml.find_opt document Fun.id ["browser_backend"] with
      | Mcp_tools, Some _ -> Error "browser_backend requires service = \"browser\""
      | Mcp_tools, None | Browser_service _, (None | Some _) -> Ok () in
    let* world = match Otoml.find_opt document Fun.id ["world"] with
      | None -> Ok []
      | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
          let names = List.map fst fields in
          if List.length names <> List.length (List.sort_uniq String.compare names)
             || List.exists (fun key -> not (List.mem key ["skills"; "actions"; "outputs"; "tools"; "state"; "exact_outputs"; "exact_protocol"; "asks"; "web_search"; "shared_storage"; "host_request_pages"])) names
          then Error "world accepts skills, actions, outputs, tools, state, exact_outputs, exact_protocol, asks, web_search, shared_storage and host_request_pages" else Ok fields
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error "world must be a table" in
    let nested_text section key = match List.assoc_opt section world with
      | None -> Ok None
      | Some (Otoml.TomlTable [field, Otoml.TomlString value]
          | Otoml.TomlInlineTable [field, Otoml.TomlString value])
          when field = key && String.trim value <> "" -> Ok (Some value)
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTable _)
      | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error ("world." ^ section ^ " requires only a non-blank " ^ key ^ " string") in
    let* skills = nested_text "skills" "directory" in
    let* skills_directory = match skills with
      | None -> Ok None
      | Some value -> Skill_resource_path.of_string value |> Result.map Option.some
          |> Result.map_error (fun error -> "world.skills.directory: " ^ Skill_resource_path.error_to_string error) in
    let* action_tool = nested_text "actions" "tool" in
    let* tool_fields = match List.assoc_opt "tools" world with
      | None -> Ok []
      | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields)
        when List.for_all (fun (key,_) -> List.mem key ["export";"invocation";"hooks";"replacement_check"]) fields
          && List.length fields = List.length (List.sort_uniq String.compare (List.map fst fields)) -> Ok fields
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ) -> Error "world.tools accepts export, invocation, hooks and replacement_check only" in
    let* tool_hooks = match List.assoc_opt "hooks" tool_fields with
      | None -> Ok []
      | Some (Otoml.TomlArray values) ->
          let* hooks = List.fold_left (fun result value ->
            let* hooks = result in
            let* hook = match value with
              | Otoml.TomlString name -> (match Lane_addon_tool_hooks.hook_of_string name with
                  | Some hook -> Ok hook | None -> Error ("unknown world.tools hook: " ^ name))
              | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
              | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
              | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
              | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> Error "world.tools.hooks requires names" in
            if List.mem hook hooks then Error "duplicate world.tools hook" else Ok (hook :: hooks)) (Ok []) values in
          Ok (List.rev hooks)
      | Some (Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
        | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
        | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlTable _
        | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _) -> Error "world.tools.hooks requires an array" in
    let* tool_invocation = match List.assoc_opt "invocation" tool_fields with
      | None | Some (Otoml.TomlString "direct") -> Ok Direct
      | Some (Otoml.TomlString "host_context") -> Ok Host_context
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTable _)
      | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "world.tools.invocation requires direct or host_context" in
    let* exported_tools = match List.assoc_opt "export" tool_fields with
      | None when tool_fields = [] -> Ok []
      | Some (Otoml.TomlArray values) ->
          let* names = List.fold_left (fun result value ->
            let* names = result in match value with
            | Otoml.TomlString name -> Ok (name :: names)
            | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
            | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
            | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
            | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> Error "world.tools.export requires tool names") (Ok []) values in
          validate_exported_tools ~action_tool names
      | None
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) ->
          Error "world.tools requires an export array" in
    let* state_storage = match List.assoc_opt "state" world with
      | None -> Ok Ephemeral
      | Some (Otoml.TomlTable [("mode", Otoml.TomlString "persistent")]
             | Otoml.TomlInlineTable [("mode", Otoml.TomlString "persistent")]) -> Ok Persistent
      | Some (Otoml.TomlTable [("mode", Otoml.TomlString "ephemeral")]
             | Otoml.TomlInlineTable [("mode", Otoml.TomlString "ephemeral")]) -> Ok Ephemeral
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTable _)
      | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "world.state requires only mode = persistent or ephemeral" in
    let* replacement_check = replacement_check ~tool_invocation ~worker_service ~state_storage ~exported_tools tool_fields in
    let* outputs = output_ports world in
    let* exact_outputs =
      exact_outputs ~tracked_files ~tracked_realpaths ~directory:(Filename.dirname path) world
    in
    (* RFC server-carries-its-exact-worker-packages 3.4: a package that
       declares exact outputs is attached only when it was written for the
       protocol this server speaks, so a server never reads an answer it does
       not know or sends an argument the worker does not know. *)
    let* () = match List.assoc_opt "exact_protocol" world, exact_outputs with
      | None, [] -> Ok ()
      | Some (Otoml.TomlInteger declared), _ :: _ when declared = Lane_addon_types.exact_protocol -> Ok ()
      | Some (Otoml.TomlInteger declared), _ :: _ ->
          Error (Printf.sprintf "world.exact_protocol is %d; this server speaks Exact protocol %d"
            declared Lane_addon_types.exact_protocol)
      | None, _ :: _ ->
          Error (Printf.sprintf "world.exact_protocol is missing; this server speaks Exact protocol %d"
            Lane_addon_types.exact_protocol)
      | Some (Otoml.TomlInteger _), [] -> Error "world.exact_protocol requires exact_outputs"
      | Some ( Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
             | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ), _ -> Error "world.exact_protocol requires an integer" in
    let world_flag key = match List.assoc_opt key world with
      | None -> Ok false
      | Some (Otoml.TomlBoolean enabled) -> Ok enabled
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ) -> Error ("world." ^ key ^ " requires true or false") in
    let* web_search = world_flag "web_search" in
    let* shared_storage = world_flag "shared_storage" in
    let* host_request_listing = match List.assoc_opt "host_request_pages" world with
      | None | Some (Otoml.TomlBoolean false) -> Ok One_answer
      | Some (Otoml.TomlBoolean true) -> Ok Pages
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ) -> Error "world.host_request_pages requires true or false" in
    let* operator_asks = match List.assoc_opt "asks" world with
      | None -> Ok false
      | Some (Otoml.TomlTable [("operator", Otoml.TomlBoolean operator)]
             | Otoml.TomlInlineTable [("operator", Otoml.TomlBoolean operator)]) -> Ok operator
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ) -> Error "world.asks requires only operator = true or false" in
    let* interface = match Otoml.find_opt document Fun.id ["interface"] with
      | None -> Ok []
      | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields)
        when List.for_all (fun (key,_) -> List.mem key ["binding_schema";"presentation";"refresh_policy";"model_access"]) fields -> Ok fields
      | Some ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
             | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
             | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ) ->
          Error "interface accepts binding_schema, presentation, refresh_policy and model_access" in
    let* model_access = match List.assoc_opt "model_access" interface with
      | None | Some (Otoml.TomlString "disabled") -> Ok Model_disabled
      | Some (Otoml.TomlString "host_sampling") -> Ok Host_sampling
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTable _)
      | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "interface.model_access requires disabled or host_sampling" in
    let* refresh_policy = match List.assoc_opt "refresh_policy" interface with
      | None | Some (Otoml.TomlString "every_hint") -> Ok Every_hint
      | Some (Otoml.TomlString "source_changes") -> Ok Source_changes
      | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
      | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
      | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
      | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTable _)
      | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "interface.refresh_policy requires every_hint or source_changes" in
    let json name = match List.assoc_opt name interface with
      | None -> Ok None
      | Some (Otoml.TomlString bytes) ->
          (try Ok (Some (Yojson.Safe.from_string bytes)) with Yojson.Json_error error -> Error error)
      | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _) | Some (Otoml.TomlBoolean _)
      | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
      | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
      | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error ("interface." ^ name ^ " must contain JSON text") in
    let* binding_schema = json "binding_schema" in
    let* () = match binding_schema with
      | None -> Ok ()
      | Some schema ->
          let* () = Lane_addon_action.validate_value_schema schema in
          (match schema with `Assoc fields when List.assoc_opt "type" fields=Some (`String "object") -> Ok ()
           | _ -> Error "binding_schema must describe an object") in
    let* presentation = json "presentation" in
    let* presentation = match presentation with None -> Ok Lane_addon_presentation.empty
      | Some value -> Lane_addon_presentation.of_json value in
    let* () = check_row_actions ~action_tool presentation in
    let* id = text ["id"] in
    let* revision = text ["revision"] in
    let* title = text ["title"] in
    let* runtime = execution_kind document in
    let* command = read ["command"] (Otoml.get_array Otoml.get_string) in
    let* names = read ["contributions"] (Otoml.get_array Otoml.get_string) in
    let* contributions =
      List.fold_left (fun acc name ->
        let* acc = acc in
        match name with
        | "observe" -> Ok (Observe :: acc) | "derive" -> Ok (Derive :: acc)
        | "act" -> Ok (Act :: acc)
        | _ -> Error ("unsupported contribution: " ^ name)) (Ok []) names
    in
    let* () = match List.mem Act contributions, action_tool with
      | true, Some tool when tool <> "lane_observe" -> Ok ()
      | false, None -> Ok ()
      | _ -> Error "act contribution requires a distinct world.actions.tool, and vice versa" in
    let* max_reply_bytes = read ["resources"; "max_reply_bytes"] Otoml.get_integer in
    let* execution = match runtime with
      | Host_runtime ->
          let* () = match Otoml.find_opt document Fun.id ["image"] with
            | None -> Ok ()
            | Some _ -> Error "host_process must omit image" in
          let* () = match Otoml.find_opt document Fun.id ["resources"] with
            | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
                (match fields with ["max_reply_bytes", _] -> Ok ()
                 | _ -> Error "host_process resources accept only max_reply_bytes")
            | None | Some (Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
              | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
              | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
              | Otoml.TomlTableArray _) -> Error "host_process resources accept only max_reply_bytes" in
          if max_reply_bytes <= 0 then Error "max_reply_bytes must be positive"
          else Ok (Host_process {max_reply_bytes; command_lookup = As_written})
      | Container_runtime runtime ->
          let* image = text ["image"] in
          let* cpus = read ["resources"; "cpus"] (Otoml.get_float ~strict:false) in
          let* memory = read ["resources"; "memory_bytes"] Otoml.get_integer in
          let* pids = match Otoml.find_opt document Fun.id ["resources"; "pids"] with
            | None -> Ok None
            | Some (Otoml.TomlInteger value) -> Ok (Some value)
            | Some (Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                   | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
                   | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
                   | Otoml.TomlTable _ | Otoml.TomlInlineTable _
                   | Otoml.TomlTableArray _) -> Error "resources.pids requires an integer" in
          let resources = {cpus;memory_bytes=Int64.of_int memory;pids;max_reply_bytes} in
          let* () = check_resources ~runtime resources in
          Ok (Container {runtime;image;resources;image_label=None}) in
    let* () = match worker_service with
      | Mcp_tools -> Ok ()
      | Browser_service _ ->
          let* () = match execution with Host_process _ -> Ok ()
            | Container _ -> Error "browser service requires native execution" in
          let* () = match state_storage with Ephemeral -> Ok ()
            | Persistent -> Error "browser service requires ephemeral execution" in
          let* () = match model_access with Model_disabled -> Ok ()
            | Host_sampling -> Error "browser service sampling is not attached" in
          let* () = match exact_outputs,operator_asks with [],false -> Ok ()
            | (_ :: _),_ | [],true -> Error "browser service must omit exact_outputs and asks" in
          let* ()=match action_tool with None -> Ok ()
            | Some _ -> Error "browser service must omit MCP actions" in
          (match exported_tools,tool_invocation with [],(Direct|Host_context) | (_::_),Host_context -> Ok ()
           | (_::_),Direct -> Error "browser service exports require host_context invocation") in
    let* () =
      let whole = List.length (List.filter (String.equal state_directory_placeholder) command) in
      match execution, state_storage with
      | Host_process _, Persistent ->
          (* The host chooses the directory, so the package can only receive it
             as an argument. A persistent package without one would keep its
             state wherever the worker happens to write. *)
          if whole = 1 && state_directory_arguments command = 1 then Ok ()
          else Error (Printf.sprintf
            "a persistent host_process command requires exactly one %s argument after the executable"
            state_directory_placeholder)
      | Host_process _, Ephemeral | Container _, (Ephemeral | Persistent) ->
          if whole = 0 then Ok ()
          else Error (Printf.sprintf "%s is replaced only in the command of a persistent host_process package"
            state_directory_placeholder) in
    let* () = match command with
      | executable :: _ when String.equal executable max_reply_bytes_placeholder ->
          Error (Printf.sprintf "%s is replaced only in the arguments after the executable"
            max_reply_bytes_placeholder)
      | _ :: _ | [] -> Ok () in
    if command = [] || List.exists (fun arg -> String.trim arg = "" || String.contains arg '\000') command
    then Error "command requires non-blank argv entries without NUL"
    else if contributions = [] then Error "at least one contribution is required"
    else
      let package = { id; revision; title; ui_category; contributions = List.rev contributions; execution; worker_service; command;
        directory = Filename.dirname path; skills_directory; action_tool; state_storage;
        tool_invocation; replacement_check; exported_tools; tool_hooks; outputs; refresh_policy; model_access;
        binding_schema; presentation; exact_outputs; operator_asks; web_search; shared_storage; host_request_listing } in
      match host_request_listing with
      | Pages when not (uses_host_requests package) ->
          Error "world.host_request_pages requires exact_outputs, asks, web_search or shared_storage"
      | One_answer | Pages -> Ok package
  in
  let result =
    try Result.map_error (fun detail -> Invalid_manifest detail) (parse ()) with
    | Sys_error message -> Error (Io_failure message)
    | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR) as error, call, arg) ->
        Error (Invalid_manifest (call ^ " " ^ arg ^ ": " ^ Unix.error_message error))
    | Unix.Unix_error (error, call, arg) ->
        Error (Io_failure (call ^ " " ^ arg ^ ": " ^ Unix.error_message error))
    | Otoml.Parse_error (_, message) -> Error (Invalid_manifest message)
    | Otoml.Duplicate_key message -> Error (Invalid_manifest message)
  in
  (match result, !resolved_path_ref with
   | Ok package, Some resolved_path
     when !manifest_tracked ->
       let entry =
         { resolved_path
         ; tracked_realpaths = !tracked_realpaths
         ; tracked_files = !tracked_files
         ; package
         }
       in
       if cached_manifest_valid ~path entry then
         Stdlib.Mutex.protect manifest_cache_mu (fun () ->
           if not (Hashtbl.mem manifest_cache path)
              && Hashtbl.length manifest_cache >= manifest_cache_max_entries
           then Hashtbl.clear manifest_cache;
           Hashtbl.replace manifest_cache path entry)
       else
         Stdlib.Mutex.protect manifest_cache_mu (fun () ->
           Hashtbl.remove manifest_cache path)
   | Ok _, (Some _ | None) | Error _, (Some _ | None) ->
       Stdlib.Mutex.protect manifest_cache_mu (fun () ->
         Hashtbl.remove manifest_cache path));
  result

let resolve_in_workspace ~workspace path =
  let absolute =
    if Filename.is_relative path then Filename.concat workspace path else path
  in
  match Unix.realpath workspace, Unix.realpath absolute with
  | root, resolved when Exec_policy_paths.is_within_dir ~dir:root resolved -> Some resolved
  | _ -> None
  | exception Unix.Unix_error _ -> None

let outside_workspace = "manifest_path must name a file inside the workspace"
