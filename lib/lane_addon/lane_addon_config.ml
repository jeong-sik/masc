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
  source_revision : Agent_core_sha256.t;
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

(* The first declaration of a server is read before its directory is made. The
   system cannot follow [..] out of a directory that is not there; the save
   makes a plain one, whose [..] is its parent. *)
let absolute_from ~directory path =
  let rec below directory segments =
    match segments with
    | ".." :: rest when not (Sys.file_exists directory) -> below (Filename.dirname directory) rest
    | ("." | "") :: rest when not (Sys.file_exists directory) -> below directory rest
    | segments -> Filename.concat directory (String.concat "/" segments)
  in
  if Filename.is_relative path then below directory (String.split_on_char '/' path) else path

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

let strings_of_toml key value =
  match Otoml.get_array Otoml.get_string value with
  | strings -> Ok strings
  | exception Otoml.Type_error _ -> Error (key ^ " requires an array of strings")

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
let package_choice ~directory fields =
  match List.assoc_opt "package" fields, List.assoc_opt "manifest_path" fields with
  | Some _, Some _ -> Error "declaration names both package and manifest_path"
  | None, None -> Error "declaration requires package or manifest_path"
  | Some (Otoml.TomlString value), None ->
      (match Lane_addon_carried.of_name value with
       | Some carried -> Ok (`Carried carried)
       | None ->
           Error (Printf.sprintf "package %S is not one this server carries: %s" value
             (String.concat ", " (List.map Lane_addon_carried.name Lane_addon_carried.all))))
  | Some ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
         | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ), None ->
      Error "package requires the name of a package this server carries"
  | None, Some _ ->
      let+ path = text fields "manifest_path" in
      `Manifest (absolute_from ~directory path)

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
  files : Files.t list;
  declaration : declaration;
}

let resolve_manifest ~packages = function
  | Installed carried -> Lane_addon_carried.observe_manifest ~packages carried
  | Operator_path path -> Lane_addon_manifest.observe_with ~inputs:[] ~path
  | Confined {workspace; path} ->
      let* approved, inputs =
        match Lane_addon_manifest.observe_in_workspace ~workspace path with
        | Some approved, inputs -> Ok (approved, inputs)
        | None, inputs -> Error {Lane_addon_manifest.error = Invalid_manifest
              Lane_addon_manifest.outside_workspace; inputs}
        | exception Unix.Unix_error _ ->
            Error {Lane_addon_manifest.error = Io_failure Lane_addon_manifest.outside_workspace;
                   inputs = []} in
      let inputs = if String.equal path approved then inputs
        else Files.alias ~path ~resolved:approved :: inputs in
      let* observed = Lane_addon_manifest.observe_with ~inputs ~path:approved in
      if String.equal observed.manifest_path approved then Ok observed
      else Error {Lane_addon_manifest.error = Io_failure "manifest path changed while reading";
                  inputs = observed.files}

type specification = {
  reference : reference;
  enabled : bool;
  max_exact_in_flight : exact_in_flight;
  authority : authority;
  run_id : string;
  package_source : package_source;
}

let enabled_of_fields fields =
  match List.assoc_opt "enabled" fields with
    | None -> Ok true (* Accepting deployment stage; existing declarations still run. *)
    | Some (Otoml.TomlBoolean enabled) -> Ok enabled
    | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
    | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
    | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
    | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error "enabled requires a boolean"

let specification ~manifest_scope ~source_path fields =
  let allowed = ["id"; "enabled"; "run_id"; "package"; "manifest_path"; "arguments"; "binding"; "tool_hooks"; "exact_outputs";
    "max_exact_in_flight"; "operator_authority"; "webhooks"] in
  let* () = match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
    | None -> Ok () | Some (key, _) -> Error ("unknown declaration field: " ^ key) in
  let* enabled = enabled_of_fields fields in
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
  let* choice = package_choice ~directory fields in
  let package_source, reference = match choice with
    | `Carried carried -> Carried carried, Installed carried
    | `Manifest path ->
        Manifest_path,
        (* RFC lane-declaration-operator-authority 6.3. The caller may
           restrict even an operator-authored declaration to its workspace. *)
        match manifest_scope, authority with
        | Declared_authority _, Operator_marked -> Operator_path path
        | Declared_authority workspace, Unmarked
        | Within_workspace workspace, (Operator_marked | Unmarked) ->
            Confined {workspace; path}
  in
  Ok {reference; enabled; max_exact_in_flight; authority; run_id; package_source}

(* A copy stays at the build that wrote it, so a declaration of a package this
   server carries follows the server only by naming the package (add-on OCaml
   RFC #60623 §3.1). *)
let refuse_a_copy package_source package =
  match package_source, Lane_addon_carried.same_package package with
  | Carried _, (None | Some _) | Manifest_path, None -> Ok ()
  | Manifest_path, Some carried ->
      let name = Lane_addon_carried.name carried in
      Error (Printf.sprintf
        "manifest_path names a copy of the %s package, which this server carries. Write package = %S and operator_authority = true in its place, and what this computer needs in arguments"
        name name)

let bind_package ~source_path ~source_revision ~id fields
    {reference = _; enabled; max_exact_in_flight; authority; run_id; package_source}
    (observed : Lane_addon_manifest.observation) =
  let directory = Filename.dirname source_path in
  let manifest_path = observed.manifest_path and files = observed.files in
  let package = observed.package in
  let* () = refuse_a_copy package_source package in
  (* The worker of a carried package is the one this server's install
     provides: it starts only from the file beside the MASC executable (RFC
     server-carries-its-machine-addon-packages 3.4). *)
  let* package = match package_source, package.execution with
    | Manifest_path, (Lane_addon_types.Container _ | Lane_addon_types.Host_process _) -> Ok package
    | Carried carried, Lane_addon_types.Container _ ->
        Error (Printf.sprintf "the carried package %s does not run on the host" (Lane_addon_carried.name carried))
    | Carried _, Lane_addon_types.Host_process host ->
        Ok { package with execution =
               Lane_addon_types.Host_process { host with command_lookup = Lane_addon_types.Beside_masc } } in
  let* package = match List.assoc_opt "arguments" fields with
    | None -> Ok package
    | Some value ->
        let* arguments = strings_of_toml "arguments" value in
        Lane_addon_manifest.with_arguments package arguments
        |> Result.map_error (fun message -> "arguments: " ^ message) in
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
  Ok {files; declaration}

let toml_table bytes =
  match Otoml.Parser.from_string_result bytes with
  | Error message -> Error message
  | Ok (Otoml.TomlTable fields) -> Ok fields
  | Ok ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
       | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
       | Otoml.TomlTableArray _ ) -> Error "declaration requires a TOML table"
  | exception Otoml.Duplicate_key message -> Error message

(* Workspace confinement is itself an observed input. The workspace
   binding and the approved path are checked together with the bytes. *)
(* Rejection is an input to reconciliation too. Keep every dependency even
   if the failure occurs inside a schema, or while binding a declaration to
   an otherwise valid package. Only a validated deployment enters the cache. *)
let parse_declaration ?source ~packages ~manifest_scope ~source_path bytes =
  let issue ?id ?(inputs=[]) kind message = {source_path; id; kind; message}, inputs in
  let invalid detail = issue Invalid_declaration detail in
  let* fields = toml_table bytes |> Result.map_error invalid in
  let* id = text fields "id" |> Result.map_error invalid in
  let* spec = specification ~manifest_scope ~source_path fields
    |> Result.map_error (issue ~id Invalid_declaration) in
  try
    let* observed = resolve_manifest ~packages spec.reference
      |> Result.map_error (fun ({error; inputs} : Lane_addon_manifest.refusal) ->
        match error with
        | Invalid_manifest detail -> issue ~id ~inputs Invalid_declaration detail
        | Io_failure detail -> issue ~id ~inputs Unreadable detail) in
    let source_revision = Agent_core_sha256.digest_string bytes in
    let* entry = bind_package ~source_path ~source_revision ~id fields spec observed
      |> Result.map_error (issue ~id ~inputs:observed.files Invalid_declaration) in
    let entry = match source with
      | None -> entry
      | Some file -> {entry with files = file :: entry.files} in
    if Files.current entry.files then Ok entry
    else Error (issue ~id ~inputs:observed.files Unreadable "declaration or package changed while reading")
  with (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn ->
    Error (issue ~id Unreadable (io_message exn))

let declarations = Files.Cache.create ()
let snapshots = Files.Cache.create ()

let load_source ~packages ~manifest_scope ~source_path ~source_text =
  parse_declaration ~packages ~manifest_scope ~source_path:(absolute source_path) source_text
  |> Result.map (fun entry -> entry.declaration)
  |> Result.map_error (fun (issue, _) -> issue.message)

type 'a reading = {
  inputs : Files.t list;
  result : ('a, issue) result;
}

let issue source_path kind message = {source_path; id = None; kind; message}

let read_input path parse =
  match read_document path with
  | Error detail -> {inputs = []; result = Error (issue path Unreadable detail)}
  | Ok (source, bytes) ->
      match parse source bytes with
      | Error (detail, inputs) -> {inputs = source :: inputs; result = Error detail}
      | Ok (inputs, value) -> {inputs; result = Ok value}

let declaration_scope ~packages ~workspace = [packages; workspace]

let read_uncached ~packages ~workspace source_path =
  read_input source_path (fun source bytes ->
    let+ entry =
      parse_declaration ~source ~packages ~manifest_scope:(Declared_authority workspace)
        ~source_path bytes in
    let scope = declaration_scope ~packages ~workspace in
    Files.Cache.remember declarations source_path ~scope ~inputs:entry.files entry.declaration;
    entry.files, entry.declaration)

let read_declaration ~packages ~workspace source_path =
  let scope = declaration_scope ~packages ~workspace in
  match Files.Cache.find declarations source_path ~scope () with
  | Some (inputs, declaration) -> {inputs; result = Ok declaration}
  | None -> read_uncached ~packages ~workspace source_path

let load_file ~packages ~workspace ~path =
  let source_path = absolute path in
  let scope = declaration_scope ~packages ~workspace in
  match Files.Cache.find_value declarations source_path ~scope () with
  | Some declaration -> Ok declaration
  | None ->
      (read_uncached ~packages ~workspace source_path).result
      |> Result.map_error (fun issue -> issue.message)

let declaration_suffix = ".toml"

(* A listing can drive detachment of a worker. Retain the evidence even for
   an invalid declaration, since an invalid duplicate also prevents a valid
   declaration from taking ownership of that id. *)
let inventory directory read =
  let directory = absolute directory in
  let unavailable = issue directory Unreadable in
  let* listing = Files.list_directory ~suffix:declaration_suffix directory |> Result.map_error unavailable in
  match listing with
  | None -> Ok ([], [], [])
  | Some (folder_inputs, names) ->
      let paths = List.map (Filename.concat directory) names in
      let inputs, results = List.fold_left (fun (inputs, results) path ->
        let item = read path in
        List.rev_append item.inputs inputs, (path, item.result) :: results)
        (folder_inputs, []) paths in
      if Files.current inputs then Ok (paths, List.rev results, inputs)
      else Error (unavailable "configuration changed while reading")

let load_inventory ~packages ~workspace ~directory ~scope =
  match inventory directory (read_declaration ~packages ~workspace) with
  | Error problem -> {declarations = []; issues = [problem]; paths = []; complete = false}
  | Ok (paths, results, inputs) ->
      let id_of_result = function
        | Ok (declaration : declaration) -> Some declaration.id
        | Error issue -> issue.id in
      let repeated = Hashtbl.create (List.length paths) in
      List.iter (fun (_, result) ->
        Option.iter (fun id -> Hashtbl.replace repeated id (Hashtbl.mem repeated id))
          (id_of_result result)) results;
      let declarations, issues, complete = List.fold_left
        (fun (declarations, issues, complete) (source_path, result) ->
           let id = id_of_result result in
           let duplicate = Option.exists (Hashtbl.find repeated) id in
           let issues = if duplicate then
               {source_path; id; kind = Duplicate_id; message = "duplicate declaration id"} :: issues else issues in
           match result with
           | Ok declaration when not duplicate -> declaration :: declarations, issues, complete
           | Ok _ -> declarations, issues, complete
           | Error issue -> declarations, issue :: issues, complete && issue.kind <> Unreadable)
        ([], [], true) results in
      let snapshot = {declarations = List.rev declarations; issues = List.rev issues; paths; complete} in
      (* Only positive complete observations can be reused. A missing
         directory, invalid file or temporary refusal must get a fresh read. *)
      if complete && issues = [] && inputs <> [] then
        Files.Cache.remember snapshots workspace ~scope ~inputs snapshot;
      snapshot

let load ~packages ~workspace ~directory =
  let directory = absolute directory in
  let scope = [packages; directory] in
  match Files.Cache.find_value snapshots workspace ~scope () with
  | Some snapshot -> snapshot
  | None -> load_inventory ~packages ~workspace ~directory ~scope

let source_authority source_text = Result.bind (toml_table source_text) authority_of_fields
let source_manifest ~directory source_text =
  let+ choice = Result.bind (toml_table source_text) (package_choice ~directory) in
  match choice with
  | `Manifest path -> Some path
  | `Carried (_ : Lane_addon_carried.id) -> None

type package_references = {
  carried : Lane_addon_carried.id list;
  manifests : string list;
  unread : issue list;
  current : unit -> bool;
}

let package_references ~directory =
  let directory = absolute directory in
  let read path = read_input path (fun file bytes ->
    let+ choice =
      Result.bind (toml_table bytes) (package_choice ~directory)
      |> Result.map_error (fun detail -> issue path Invalid_declaration detail, []) in
    [file], choice) in
  match inventory directory read with
  | Error problem ->
      {carried = []; manifests = []; unread = [problem]; current = (fun () -> false)}
  | Ok (paths, results, inputs) ->
      let named, manifests, problems =
        List.fold_left (fun (named, manifests, issues) (_, result) ->
          match result with
          | Ok (`Carried carried) -> carried :: named, manifests, issues
          | Ok (`Manifest path) -> named, path :: manifests, issues
          | Error problem -> named, manifests, problem :: issues)
          ([], [], []) results in
      let current () =
        problems = [] &&
        match inputs with
        | [] -> Files.list_directory ~suffix:declaration_suffix directory = Ok None
        | _ ->
            try
              (Unix.lstat directory).st_kind = Unix.S_DIR
              && List.for_all (fun path -> (Unix.lstat path).st_kind = Unix.S_REG) paths
              && Files.current inputs
            with Unix.Unix_error _ -> false
      in
      { carried = List.filter (fun id -> List.mem id named) Lane_addon_carried.all;
        manifests = List.rev manifests; unread = List.rev problems; current }

let declared_carried ~directory =
  let references = package_references ~directory in
  references.carried, references.unread

let browser_source (d : declaration) = match d.package.worker_service with
  | Lane_addon_types.Browser_service served -> Some served
  | Lane_addon_types.Mcp_tools -> None

let directory ~config_root = Filename.concat config_root "lane-addons"
