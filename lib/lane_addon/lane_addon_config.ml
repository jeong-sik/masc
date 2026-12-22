type exact_in_flight = int
let one_exact_at_a_time = 1
let exact_in_flight count = if count >= one_exact_at_a_time then Some count else None

type package_source = Carried of Lane_addon_carried.id | Manifest_path
type authority = Operator_marked | Unmarked

type declaration = {
  id : string;
  enabled : bool;
  run_id : string;
  package_source : package_source;
  manifest_path : string;
  package : Lane_addon_types.package;
  binding : Yojson.Safe.t;
  webhooks : Lane_webhook_config.t list;
  revision : string;
  source_revision : string;
  source_path : string;
  max_exact_in_flight : exact_in_flight;
  authority : authority;
}

type issue_kind =
  | Invalid_declaration
  | Duplicate_id
  | Unreadable
  | Reconciliation_notice

type issue = {
  source_path : string;
  id : string option;
  kind : issue_kind;
  message : string;
}
type snapshot = {
  declarations : declaration list;
  issues : issue list;
  paths : string list;
  complete : bool;
}

type manifest_scope = Within_workspace of string | Declared_authority of string

open Result.Syntax

let absolute_from ~directory path =
  if Filename.is_relative path then Filename.concat directory path else path

let absolute path = absolute_from ~directory:(Sys.getcwd ()) path

let io_message = function
  | Sys_error message -> message
  | Unix.Unix_error (error, call, arg) ->
      call ^ " " ^ arg ^ ": " ^ Unix.error_message error
  | End_of_file -> "declaration changed while reading"
  | exn -> raise exn

module Files = Lane_addon_package_files

let read_document path =
  try Ok (Files.read path)
  with
  | Unix.Unix_error (Unix.EINVAL, _, _) -> Error "declaration must be a regular file"
  | (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn -> Error (io_message exn)

let rec json_of_toml ~path : Otoml.t -> (Yojson.Safe.t, string) result = function
  | Otoml.TomlString value -> Ok (`String value)
  | Otoml.TomlInteger value -> Ok (`Int value)
  | Otoml.TomlBoolean value -> Ok (`Bool value)
  | Otoml.TomlFloat value when Float.is_finite value -> Ok (`Float value)
  | Otoml.TomlFloat _ -> Error (path ^ ": non-finite numbers are not supported")
  | Otoml.TomlArray values | Otoml.TomlTableArray values ->
      let rec loop index acc = function
        | [] -> Ok (`List (List.rev acc))
        | value :: rest ->
            let* value = json_of_toml ~path:(Printf.sprintf "%s[%d]" path index) value in
            loop (index + 1) (value :: acc) rest
      in
      loop 0 [] values
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
      let rec loop acc = function
        | [] -> Ok (`Assoc (List.rev acc))
        | (key, value) :: rest ->
            let* value = json_of_toml ~path:(path ^ "." ^ key) value in
            loop ((key, value) :: acc) rest
      in
      loop [] fields
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ ->
      Error (path ^ ": TOML date/time values are unsupported; use an explicit string")

let text fields key =
  match List.assoc_opt key fields with
  | Some (Otoml.TomlString value) when String.trim value <> "" -> Ok value
  | Some (Otoml.TomlInteger _ | (Otoml.TomlFloat _ | (Otoml.TomlBoolean _ | (Otoml.TomlOffsetDateTime _ | (Otoml.TomlLocalDateTime _ | (Otoml.TomlLocalDate _ | (Otoml.TomlLocalTime _ | (Otoml.TomlArray _ | (Otoml.TomlTable _ | (Otoml.TomlInlineTable _ | Otoml.TomlTableArray _))))))))))
  | None | Some (TomlString _) -> Error (key ^ " requires a non-blank string")

let resolve_snapshot_paths ~directory = function
  | `Assoc fields ->
      let resolve = function
        | `Assoc source ->
            (match List.assoc_opt "kind" source, List.assoc_opt "path" source with
             | Some (`String "snapshot_file"), Some (`String path)
               when String.trim path <> "" ->
                 `Assoc (("path", `String (absolute_from ~directory path))
                   :: List.remove_assoc "path" source)
             | _ -> `Assoc source)
        | value -> value
      in
      (match List.assoc_opt "sources" fields with
       | Some (`List sources) ->
           `Assoc (("sources", `List (List.map resolve sources))
             :: List.remove_assoc "sources" fields)
       | _ -> `Assoc fields)
  | value -> value

let select_exact_outputs declared = function
  | `List values ->
      let rec names selected = function
        | [] -> Ok selected
        | `String name :: rest ->
            if List.mem name selected then Error ("duplicate exact output selection: " ^ name)
            else if not (List.exists (fun (output:Lane_addon_types.exact_output) ->
              String.equal output.name name) declared) then
              Error ("exact_outputs selects an undeclared package output: " ^ name)
            else names (name::selected) rest
        | _::_ -> Error "exact_outputs requires an array of declared output names" in
      let* selected = names [] values in
      Ok (List.filter (fun (output:Lane_addon_types.exact_output) ->
        List.mem output.name selected) declared)
  | _ -> Error "exact_outputs requires an array of declared output names"

(* RFC server-carries-its-exact-worker-packages 3.2: a declaration names
   either a package this server carries or a manifest path. *)
let package_source_of_fields fields =
  match List.assoc_opt "package" fields, List.assoc_opt "manifest_path" fields with
  | Some _, Some _ -> Error "declaration names both package and manifest_path"
  | None, None -> Error "declaration requires package or manifest_path"
  | Some (Otoml.TomlString value), None ->
      (match Lane_addon_carried.of_name value with
       | Some carried -> Ok (Carried carried)
       | None ->
           Error (Printf.sprintf "package %S is not one this server carries: %s" value
             (String.concat ", " (List.map Lane_addon_carried.name Lane_addon_carried.all))))
  | Some ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
         | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ), None ->
      Error "package requires the name of a package this server carries"
  | None, Some _ -> Ok Manifest_path

let authority_of_fields fields = match List.assoc_opt "operator_authority" fields with
  | None | Some (Otoml.TomlBoolean false) -> Ok Unmarked
  | Some (Otoml.TomlBoolean true) -> Ok Operator_marked
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
  | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
  | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) ->
      Error "operator_authority requires a boolean"

type reference =
  | Installed of Lane_addon_carried.id
  | Operator_path of string
  | Confined of {workspace : string; path : string}

type resolved = {
  reference : reference;
  files : Files.t list;
  declaration : declaration;
}

let within ~workspace path =
  Lane_addon_manifest.resolve_in_workspace ~workspace path
  |> Option.to_result ~none:Lane_addon_manifest.outside_workspace

let resolve_manifest ~packages = function
  | Installed carried -> Lane_addon_carried.observe_manifest ~packages carried
  | Operator_path path -> Lane_addon_manifest.observe ~path
  | Confined {workspace; path} ->
      let* approved = within ~workspace path
        |> Result.map_error (fun detail -> Lane_addon_manifest.Invalid_manifest detail) in
      let inputs = if String.equal path approved then []
        else [Files.alias ~path ~resolved:approved] in
      let* observed = Lane_addon_manifest.observe_with ~inputs ~path:approved in
      if String.equal observed.manifest_path approved then Ok observed
      else Error (Lane_addon_manifest.Io_failure "manifest path changed while reading")

let decode ~packages ~manifest_scope ~source_path ~source_revision ~id fields =
  let allowed = ["id"; "enabled"; "run_id"; "package"; "manifest_path"; "binding"; "tool_hooks"; "exact_outputs";
    "max_exact_in_flight"; "operator_authority"; "webhooks"] in
  let* () = match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
    | None -> Ok () | Some (key, _) -> Error ("unknown declaration field: " ^ key) in
  let* enabled = match List.assoc_opt "enabled" fields with
    | None -> Ok true (* Accepting deployment stage; existing declarations still run. *)
    | Some (Otoml.TomlBoolean enabled) -> Ok enabled
    | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
    | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
    | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
    | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "enabled requires a boolean" in
  let* max_exact_in_flight =
    let refused = Error "max_exact_in_flight requires an integer of 1 or more" in
    match List.assoc_opt "max_exact_in_flight" fields with
    | None -> Ok one_exact_at_a_time
    | Some (Otoml.TomlInteger count) -> Option.fold ~none:refused ~some:Result.ok (exact_in_flight count)
    | Some (Otoml.TomlString _) | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlFloat _)
    | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
    | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
    | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> refused in
  let* authority = authority_of_fields fields in
  let* run_id = text fields "run_id" in
  let directory = Filename.dirname source_path in
  (* A carried package resolves only to the folder holding exactly this
     binary's copy, so its worker speaks this server's Exact protocol. *)
  let* package_source = package_source_of_fields fields in
  let* reference = match package_source with
    | Carried carried -> Ok (Installed carried)
    | Manifest_path ->
        let+ supplied = text fields "manifest_path" in
        let path = absolute_from ~directory supplied in
        (* RFC lane-declaration-operator-authority 6.3. The caller may
           restrict even an operator-authored declaration to its workspace. *)
        match manifest_scope, authority with
        | Declared_authority _, Operator_marked -> Operator_path path
        | Declared_authority workspace, Unmarked
        | Within_workspace workspace, (Operator_marked | Unmarked) ->
            Confined {workspace; path}
  in
  let* observed =
    match resolve_manifest ~packages reference with
    | Ok observed -> Ok observed
    | Error (Invalid_manifest detail) -> Error detail
    | Error (Io_failure detail) -> raise (Sys_error detail)
  in
  let manifest_path = observed.manifest_path and files = observed.files in
  let package = observed.package in
  (* The worker of a carried package is the one this server's install
     provides: a container starts only from an image built from this server's
     own copy of the image inputs (RFC server-carries-its-exact-worker-packages
     3.3), and a host worker only from the file beside the MASC executable (RFC
     server-carries-its-machine-addon-packages 3.4). *)
  let* package = match package_source, package.execution with
    | Manifest_path, (Lane_addon_types.Container _ | Lane_addon_types.Host_process _) -> Ok package
    | Carried carried, Lane_addon_types.Container container ->
        (match Lane_addon_carried.image carried with
         | None ->
             Error (Printf.sprintf "package %s runs in a container but carries no Dockerfile"
               (Lane_addon_carried.name carried))
         | Some image ->
             let image_label : Lane_addon_types.image_label =
               { label_key = Lane_addon_carried.image_label; label_value = image.Lane_addon_carried.image_digest } in
             Ok { package with execution =
                    Lane_addon_types.Container { container with image_label = Some image_label } })
    | Carried _, Lane_addon_types.Host_process host ->
        Ok { package with execution =
               Lane_addon_types.Host_process { host with command_lookup = Lane_addon_types.Beside_masc } } in
  let* package = match List.assoc_opt "tool_hooks" fields with
    | None -> Ok package
    | Some value ->
        let* json = json_of_toml ~path:"tool_hooks" value in
        let* tool_hooks = Lane_addon_tool_hooks.selection_of_json json in
        Ok {package with tool_hooks} in
  let* package = match List.assoc_opt "exact_outputs" fields with
    | None -> Ok package
    | Some value ->
        let* json = json_of_toml ~path:"exact_outputs" value in
        let* exact_outputs = select_exact_outputs package.exact_outputs json in
        Ok {package with exact_outputs} in
  let* binding = match List.assoc_opt "binding" fields with
    | Some (Otoml.TomlTable _ | Otoml.TomlInlineTable _ as value) ->
        json_of_toml ~path:"binding" value
    | Some (Otoml.TomlString _ | (Otoml.TomlInteger _ | (Otoml.TomlFloat _ | (Otoml.TomlBoolean _ | (Otoml.TomlOffsetDateTime _ | (Otoml.TomlLocalDateTime _ | (Otoml.TomlLocalDate _ | (Otoml.TomlLocalTime _ | (Otoml.TomlArray _ | Otoml.TomlTableArray _)))))))))
    | None -> Error "binding requires a table" in
  let binding = resolve_snapshot_paths ~directory binding in
  let* () = Lane_addon_sources.validate binding in
  (* Grant shape is checked here so a wrong grant is refused when it is
     saved, not when a replacement worker is attached. Ownership is not known
     here; attach checks it (RFC operator-quiz §4.5). *)
  let* (_ : Lane_addon_records.grant list) =
    Lane_addon_records.grants_of_binding binding
    |> Result.map_error (fun message -> "binding.records: " ^ message) in
  let* () = match package.binding_schema with
    | None -> Ok ()
    | Some schema -> Lane_addon_action.validate_value ~schema ~name:"lane binding" binding |> Result.map (fun _ -> ()) in
  let* () = Browser_ego_installation.validate package.worker_service binding in
  let* webhooks = match List.assoc_opt "webhooks" fields with
    | None -> Ok []
    | Some raw -> let* json = json_of_toml ~path:"webhooks" raw in Lane_webhook_config.parse json in
  let* () = Lane_webhook_config.validate_ports
      ~allow_dynamic_ports:(Lane_webhook_config.is_dynamic_port_package package.id)
      ~run_id ~installation_id:id ~outputs:package.outputs
      ~action_ids:(Option.to_list package.action_tool @ package.exported_tools) webhooks in
  (* This revision names worker inputs. Desired activity is separate, so an
     accepting deployment does not replace unchanged workers and on/off does
     not change the identity of preserved inputs or their document owner.
     Navigation category is also separate: changing it updates declaration
     metadata without replacing a worker or its immutable package snapshot. *)
  let canonical =
    `Assoc ["id", `String id; "run_id", `String run_id;
      "manifest_path", `String manifest_path;
      "package", Lane_addon_types.execution_package_json package; "binding", binding]
    |> Yojson.Safe.sort |> Yojson.Safe.to_string
  in
  let revision = Agent_core_sha256.(to_hex (digest_string canonical)) in
  let declaration =
    { id; enabled; run_id; package_source; manifest_path; package; binding; revision;
      source_revision; source_path; max_exact_in_flight; authority; webhooks } in
  Ok { reference; files; declaration }

let toml_table bytes =
  match Otoml.Parser.from_string_result bytes with
  | Error message -> Error message
  | Ok (Otoml.TomlTable fields) -> Ok fields
  | Ok ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
       | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
       | Otoml.TomlTableArray _ ) -> Error "declaration requires a TOML table"
  | exception Otoml.Duplicate_key message -> Error message

let current entry =
  let admitted = match entry.reference with
    | Operator_path _ | Installed _ -> true
    | Confined {workspace; path} ->
        match within ~workspace path with
        | Ok resolved -> String.equal resolved entry.declaration.manifest_path
        | Error _ -> false in
  admitted && Files.current entry.files

let parse_declaration ?source ~packages ~manifest_scope ~source_path bytes =
  let failure ?id kind message = Error {source_path; id; kind; message} in
  let invalid msg = {source_path; id = None; kind = Invalid_declaration; message = msg} in
  let* fields = toml_table bytes |> Result.map_error invalid in
  let* id = text fields "id" |> Result.map_error invalid in
  try
    let source_revision = Agent_core_sha256.(to_hex (digest_string bytes)) in
    match decode ~packages ~manifest_scope ~source_path ~source_revision ~id fields with
    | Error detail -> failure ~id Invalid_declaration detail
    | Ok entry ->
        (* Return only a declaration assembled from compatible inputs.
           A change during the read leaves reconciliation incomplete. *)
        let entry = match source with
          | None -> entry
          | Some file -> {entry with files = file :: entry.files} in
        if current entry then Ok entry
        else failure ~id Unreadable "declaration or package changed while reading"
  with (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn ->
    failure ~id Unreadable (io_message exn)

let declaration_cache_max_entries = 64
let declaration_cache_mu = Stdlib.Mutex.create ()
let declaration_cache : (string * string * string, resolved) Hashtbl.t = Hashtbl.create 16

let load_source ~packages ~manifest_scope ~source_path ~source_text =
  parse_declaration ~packages ~manifest_scope ~source_path:(absolute source_path) source_text
  |> Result.map (fun entry -> entry.declaration)
  |> Result.map_error (fun issue -> issue.message)

let read_declaration ~packages ~workspace ~path =
  let source_path = absolute path in
  let key = packages, workspace, source_path in
  let cached =
    Stdlib.Mutex.protect declaration_cache_mu (fun () ->
      Hashtbl.find_opt declaration_cache key)
  in
  match cached with
  | Some entry when current entry -> Ok entry.declaration
  | Some _ | None ->
      let* source, bytes =
        read_document source_path
        |> Result.map_error (fun message -> {source_path; id = None; kind = Unreadable; message}) in
      let* entry =
        parse_declaration ~source ~packages ~manifest_scope:(Declared_authority workspace)
          ~source_path bytes in
      Stdlib.Mutex.protect declaration_cache_mu (fun () ->
        if not (Hashtbl.mem declaration_cache key)
           && Hashtbl.length declaration_cache >= declaration_cache_max_entries
        then Hashtbl.clear declaration_cache;
        Hashtbl.replace declaration_cache key entry);
      Ok entry.declaration

let load_file ~packages ~workspace ~path =
  read_declaration ~packages ~workspace ~path |> Result.map_error (fun issue -> issue.message)

(* The declaration files of [directory], in name order. *)
let declaration_paths directory =
  try
    Ok (Sys.readdir directory |> Array.to_list
      |> List.filter (fun name -> Filename.check_suffix name Declaration_file.suffix)
      |> List.sort String.compare
      |> List.map (Filename.concat directory))
  with
  | Sys_error message ->
      (* [Sys.readdir] loses the errno. [stat] distinguishes a missing directory
         from a failed directory read; neither an empty default nor a string
         match may authorize removal of an existing installation. *)
      (match (Unix.stat directory).Unix.st_kind with
       | Unix.S_DIR -> Error message
       | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> Error "configuration path is not a directory"
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
       | exception Unix.Unix_error _ -> Error message)

let load ~packages ~workspace ~directory =
  let directory = absolute directory in
  match declaration_paths directory with
  | Error message ->
      { declarations = []; issues = [{source_path = directory; id = None; kind = Unreadable; message}];
        paths = []; complete = false }
  | Ok paths ->
      let results = List.map (fun path -> path, read_declaration ~packages ~workspace ~path) paths in
      let id_of_result = function
        | Ok (declaration : declaration) -> Some declaration.id
        | Error issue -> issue.id in
      let ids = List.filter_map (fun (_, result) -> id_of_result result) results in
      let duplicates = ids |> List.sort String.compare |> List.fold_left
        (fun (previous, duplicates) id ->
           if previous = Some id then Some id, id :: duplicates
           else Some id, duplicates) (None, []) |> snd |> List.sort_uniq String.compare in
      let declarations, issues, complete = List.fold_left
        (fun (declarations, issues, complete) (source_path, result) ->
           let id = id_of_result result in
           let duplicate = Option.exists (fun id -> List.mem id duplicates) id in
           let issues = if duplicate then
               {source_path; id; kind = Duplicate_id; message = "duplicate declaration id"} :: issues else issues in
           match result with
           | Ok declaration when not duplicate -> declaration :: declarations, issues, complete
           | Ok _ -> declarations, issues, complete
           | Error issue -> declarations, issue :: issues, complete && issue.kind <> Unreadable)
        ([], [], true) results in
      {declarations = List.rev declarations; issues = List.rev issues; paths; complete}

let source_authority source_text = Result.bind (toml_table source_text) authority_of_fields

let declared_carried ~directory =
  let directory = absolute directory in
  match declaration_paths directory with
  | Error message -> [], [{ source_path = directory; id = None; kind = Unreadable; message }]
  | Ok paths ->
      let named, issues = List.fold_left (fun (named, issues) source_path ->
          match read_document source_path with
          | Error message -> named, { source_path; id = None; kind = Unreadable; message } :: issues
          | Ok (file, _) when not (Files.current [file]) ->
              named, {source_path; id = None; kind = Unreadable;
                      message = "declaration changed while reading"} :: issues
          | Ok (_, bytes) ->
              (match Result.bind (toml_table bytes) package_source_of_fields with
               | Ok (Carried carried) -> carried :: named, issues
               | Ok Manifest_path -> named, issues
               | Error message ->
                   named, { source_path; id = None; kind = Invalid_declaration; message } :: issues))
        ([], []) paths in
      List.filter (fun carried -> List.mem carried named) Lane_addon_carried.all, List.rev issues

let browser_source (d : declaration) = match d.package.worker_service with
  | Lane_addon_types.Browser_service served -> Some served
  | Lane_addon_types.Mcp_tools -> None

let directory ~config_root = Filename.concat config_root "lane-addons"
