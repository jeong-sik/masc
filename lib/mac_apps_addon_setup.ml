open Result.Syntax

type outcome =
  | Not_on_a_mac
  | No_config_root
  | Declared of { path : string }
  | There_already
  | Unread of Lane_addon_config.issue list

let name = Lane_addon_carried.name Lane_addon_carried.Mac_apps
let file_name = name ^ ".toml"

let source_text =
  String.concat "\n"
    [ "# An install of masc on a Mac wrote this file. Only the Keepers whose settings"
    ; "# turn mac_apps on get the tools. enabled = false stops the worker. When no"
    ; "# declaration names the package, the next install writes this one again."
    ; Toml_line_editor.scalar_line ~key:"id" ~value:name
    ; "enabled = true"
    ; "# Only the operator can save the next line. It lets the worker run on this Mac."
    ; "operator_authority = true"
    ; Toml_line_editor.scalar_line ~key:"run_id" ~value:name
    ; Toml_line_editor.scalar_line ~key:"package" ~value:name
    ; ""
    ; "[binding]"
    ; "sources = []"
    ; ""
    ]

let write ~packages ~base_path ~directory =
  let refused (error : Lane_addon_declaration.error) = error.message in
  let* request =
    Lane_addon_declaration.write_request
      (`Assoc [ "mode", `String "create"; "file_name", `String file_name; "source_text", `String source_text ])
    |> Result.map_error refused
  in
  let+ (receipt : Lane_addon_declaration.receipt) =
    Lane_addon_declaration.write ~packages ~workspace:base_path ~directory request |> Result.map_error refused
  in
  Declared { path = receipt.document.source_path }

let declare ~host ~base_path =
  match host with
  | Sandbox_readiness.Linux (_ : Sandbox_readiness.architecture) | Unsupported -> Ok Not_on_a_mac
  | Macos ->
    let config = Config_dir_resolver.resolve_for_base_path ~base_path in
    (match config.Config_dir_resolver.status with
     | Config_dir_resolver.Missing_status -> Ok No_config_root
     | Ready | Warn ->
       let directory = Lane_addon_config.directory ~config_root:config.config_root.path in
       (* Two installations of the same tools take them from every Keeper. So a declaration that does not load yet
          counts, and one that cannot be read may be the one. *)
       (match Lane_addon_config.declared_carried ~directory with
        | named, _ when List.mem Lane_addon_carried.Mac_apps named -> Ok There_already
        | _ when Sys.file_exists (Filename.concat directory file_name) -> Ok There_already
        | _, (_ :: _ as unread) -> Ok (Unread unread)
        | _, [] -> write ~packages:(Config_dir_resolver.packages_dir ~base_path) ~base_path ~directory))

type note =
  | Routine of string
  | Trouble of string

let note = function
  | Ok (Not_on_a_mac | There_already) -> None
  | Ok No_config_root ->
    Some (Routine
            (name ^ ": not declared yet, because this workspace has no config folder. The next install declares it."))
  | Ok (Declared { path }) ->
    Some (Routine
            (Printf.sprintf "%s: declared in %s. A Keeper gets its tools when its settings turn mac_apps on."
               name path))
  | Ok (Unread issues) ->
    let files = List.map (fun (issue : Lane_addon_config.issue) -> issue.source_path) issues in
    Some (Trouble
            (Printf.sprintf "%s: not declared, because a declaration that cannot be read may name it: %s" name
               (String.concat ", " files)))
  | Error reason -> Some (Trouble (name ^ ": not declared: " ^ reason))
