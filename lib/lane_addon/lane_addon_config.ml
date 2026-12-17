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

let read_document path =
  try
    let fd = Unix.openfile path [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
    let channel = Unix.in_channel_of_descr fd in
    Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
      let before = Unix.fstat fd in
      if before.Unix.st_kind <> Unix.S_REG then
        Error "declaration must be a regular file"
      else
        let bytes = really_input_string channel before.Unix.st_size in
        let after = Unix.fstat fd in
        if before.Unix.st_size <> after.Unix.st_size
           || before.Unix.st_mtime <> after.Unix.st_mtime
           || before.Unix.st_ctime <> after.Unix.st_ctime
        then Error "declaration changed while reading"
        else Ok bytes)
  with (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn -> Error (io_message exn)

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

let decode ?on_manifest_loaded ~packages ~manifest_scope ~source_path ~source_revision ~id fields =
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
  let* raw_manifest_path, load_path = match package_source with
    | Carried carried ->
        let+ path =
          Lane_addon_carried.installed_manifest ~packages carried
          |> Result.map_error (Lane_addon_carried.installation_error_to_string carried)
        in
        path, path
    | Manifest_path ->
        let* raw_path = text fields "manifest_path" in
        let raw_manifest_path = absolute_from ~directory raw_path in
        (* RFC lane-declaration-operator-authority 6.3: only the operator's
           line lets a declaration file point outside the workspace. *)
        let+ load_path =
          match manifest_scope, authority with
          | Declared_authority _, Operator_marked -> Ok raw_manifest_path
          | Declared_authority workspace, Unmarked
          | Within_workspace workspace, (Operator_marked | Unmarked) ->
              Lane_addon_manifest.resolve_in_workspace ~workspace raw_manifest_path
              |> Option.to_result ~none:Lane_addon_manifest.outside_workspace
        in
        raw_manifest_path, load_path in
  let* package = Lane_addon_manifest.load ~path:load_path
    |> Result.map_error Lane_addon_manifest.error_to_string in
  Option.iter (fun f -> f ~raw_manifest_path ~raw_package:package) on_manifest_loaded;
  let manifest_path = load_path in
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
  let manifest_path = Unix.realpath manifest_path in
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
  Ok { id; enabled; run_id; package_source; manifest_path; package; binding; revision; source_revision; source_path;
       max_exact_in_flight; authority; webhooks }

let parse_declaration ?on_manifest_loaded ~packages ~manifest_scope ~source_path bytes =
  let failure ?id kind message = Error { source_path; id; kind; message } in
  try
      (match Otoml.Parser.from_string_result bytes with
       | Error message -> failure Invalid_declaration message
       | Ok (Otoml.TomlTable fields) ->
           (match text fields "id" with
            | Error message -> failure Invalid_declaration message
            | Ok id ->
                try
                  let source_revision = Agent_core_sha256.(to_hex (digest_string bytes)) in
                  match decode ?on_manifest_loaded ~packages ~manifest_scope ~source_path ~source_revision ~id fields with
                  | Ok declaration -> Ok declaration
                  | Error message -> failure ~id Invalid_declaration message
                with (Sys_error _ | Unix.Unix_error _) as exn ->
                  failure ~id Unreadable (io_message exn))
       | Ok (Otoml.TomlString _) | Ok (Otoml.TomlInteger _) | Ok (Otoml.TomlFloat _)
       | Ok (Otoml.TomlBoolean _) | Ok (Otoml.TomlOffsetDateTime _) | Ok (Otoml.TomlLocalDateTime _)
       | Ok (Otoml.TomlLocalDate _) | Ok (Otoml.TomlLocalTime _) | Ok (Otoml.TomlArray _)
       | Ok (Otoml.TomlInlineTable _) | Ok (Otoml.TomlTableArray _) -> failure Invalid_declaration "declaration requires a TOML table")
  with Otoml.Duplicate_key message -> failure Invalid_declaration message

type cached_declaration = {
  source_version : File_version_cache.Strict.version;
  raw_manifest_path : string;
  raw_package : Lane_addon_types.package;
  declaration : declaration;
}

let declaration_cache_max_entries = 64
let declaration_cache_mu = Stdlib.Mutex.create ()
let declaration_cache : (string * string * string, cached_declaration) Hashtbl.t =
  Hashtbl.create 16

let cached_declaration_valid ~packages ~workspace ~source_path (entry : cached_declaration) =
  let source_ok =
    match File_version_cache.Strict.stat_regular source_path with
    | Some current -> File_version_cache.Strict.same_version entry.source_version current
    | None -> false
  in
  if not source_ok then false
  else
    let resolved_load_path =
      match entry.declaration.package_source with
      | Carried carried ->
          (match Lane_addon_carried.installed_manifest ~packages carried with
           | Ok path when String.equal path entry.raw_manifest_path -> Some path
           | Ok _ | Error _ -> None)
      | Manifest_path ->
          (match entry.declaration.authority with
           | Operator_marked ->
               (match Unix.realpath entry.raw_manifest_path with
                | resolved when String.equal resolved entry.declaration.manifest_path ->
                    Some entry.raw_manifest_path
                | _ -> None
                | exception Unix.Unix_error _ -> None)
           | Unmarked ->
               (match Lane_addon_manifest.resolve_in_workspace ~workspace entry.raw_manifest_path with
                | Some resolved when String.equal resolved entry.declaration.manifest_path ->
                    Some resolved
                | Some _ | None -> None))
    in
    match resolved_load_path with
    | None -> false
    | Some load_path ->
        match Lane_addon_manifest.load ~path:load_path with
        | Ok pkg -> pkg == entry.raw_package
        | Error _ -> false

let load_source ~packages ~manifest_scope ~source_path ~source_text =
  parse_declaration ~packages ~manifest_scope ~source_path:(absolute source_path) source_text
  |> Result.map_error (fun issue -> issue.message)

let read_declaration ~packages ~workspace ~path =
  let source_path = absolute path in
  let key = packages, workspace, source_path in
  let cached =
    Stdlib.Mutex.protect declaration_cache_mu (fun () ->
      Hashtbl.find_opt declaration_cache key)
  in
  match cached with
  | Some entry when cached_declaration_valid ~packages ~workspace ~source_path entry ->
      Ok entry.declaration
  | Some _ | None ->
      let source_before = File_version_cache.Strict.stat_regular source_path in
      let loaded_manifest = ref None in
      let result =
        match read_document source_path with
        | Error message -> Error { source_path; id = None; kind = Unreadable; message }
        | Ok bytes ->
            parse_declaration
              ~on_manifest_loaded:(fun ~raw_manifest_path ~raw_package ->
                loaded_manifest := Some (raw_manifest_path, raw_package))
              ~packages
              ~manifest_scope:(Declared_authority workspace)
              ~source_path
              bytes
      in
      (match result, source_before, !loaded_manifest with
       | Ok declaration, Some source_version, Some (raw_manifest_path, raw_package) ->
           let entry = { source_version; raw_manifest_path; raw_package; declaration } in
           if cached_declaration_valid ~packages ~workspace ~source_path entry then
             Stdlib.Mutex.protect declaration_cache_mu (fun () ->
               if not (Hashtbl.mem declaration_cache key)
                  && Hashtbl.length declaration_cache >= declaration_cache_max_entries
               then Hashtbl.clear declaration_cache;
               Hashtbl.replace declaration_cache key entry)
           else
             Stdlib.Mutex.protect declaration_cache_mu (fun () ->
               Hashtbl.remove declaration_cache key)
       | Ok _, (Some _ | None), (Some _ | None)
       | Error _, (Some _ | None), (Some _ | None) ->
           Stdlib.Mutex.protect declaration_cache_mu (fun () ->
             Hashtbl.remove declaration_cache key));
      result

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

let toml_table bytes =
  match Otoml.Parser.from_string_result bytes with
  | Error message -> Error message
  | Ok (Otoml.TomlTable fields) -> Ok fields
  | Ok ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
       | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
       | Otoml.TomlTableArray _ ) -> Error "declaration requires a TOML table"
  | exception Otoml.Duplicate_key message -> Error message

let source_authority source_text = Result.bind (toml_table source_text) authority_of_fields

let declared_carried ~directory =
  let directory = absolute directory in
  match declaration_paths directory with
  | Error message -> [], [{ source_path = directory; id = None; kind = Unreadable; message }]
  | Ok paths ->
      let named, issues = List.fold_left (fun (named, issues) source_path ->
          match read_document source_path with
          | Error message -> named, { source_path; id = None; kind = Unreadable; message } :: issues
          | Ok bytes ->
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
