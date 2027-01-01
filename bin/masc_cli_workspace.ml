(* See the interface. *)

open Cmdliner

let port_argument =
  Arg.(value & opt (some int) None & info ["p"; "port"] ~docv:"PORT"
    ~doc:"HTTP port resolution order (explicit flag, MASC_HTTP_PORT, saved workspace port, then the default port).")

let host_argument =
  let doc =
    "Host/IP to bind. Without it: MASC_HOST, then [transport] host of the workspace's runtime.toml, then the runtime.toml this masc build carries."
  in
  Arg.(value & opt (some string) None & info ["host"] ~docv:"HOST" ~doc)

let requested_base_path =
  Arg.(value & opt (some string) None & info ["base-path"] ~docv:"PATH"
    ~doc:"Workspace root; runtime state lives under its .masc directory.")

(* voice-verify can run without a workspace. When one is available, its
   runtime.toml must come from the same workspace as voice-local-setup. *)
let requested_workspace_published =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace -> Workspace_root.adopt workspace; `Ok (Workspace_root.choice_of workspace)
    | Error (Workspace_root.No_workspace _) -> `Ok Workspace_root.Current_directory_only
    | Error (Workspace_root.Unanchored _ | Workspace_root.Not_created _ as error) ->
      `Error (false, Workspace_root.error_message error)) $ requested_base_path))

(* Every command that takes a workspace resolves it here, in Workspace_root's
   order, so `masc stop` run inside a workspace finds it the way `masc start` does.
   The folder is there: a mistyped name ends the command. *)
let base_path =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace ->
      Workspace_root.adopt workspace;
      `Ok workspace.Workspace_root.root
    | Error error -> `Error (false, Workspace_root.error_message error)) $ requested_base_path))

(* A refused workspace is not adopted, so no in-process reader finds it. *)
let chosen_base_path =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace ->
      (match Workspace_root.choice_of workspace with
       | Workspace_root.Named_by_operator ->
         Workspace_root.adopt workspace;
         `Ok (Ok workspace.Workspace_root.root)
       | Workspace_root.Current_directory_only ->
         `Ok (Error (Workspace_root.unchosen_message workspace)))
    | Error error -> `Error (false, Workspace_root.error_message error)) $ requested_base_path))

(* For a command that makes the folder, or that setup asks before it is made. *)
let base_path_or_new =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace | Error (Workspace_root.Not_created workspace) ->
      Workspace_root.adopt workspace;
      `Ok workspace.Workspace_root.root
    | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _ as error) ->
      `Error (false, Workspace_root.error_message error)) $ requested_base_path))

let apply_settings requested =
  let observation = Workspace_root.observe ~flag:requested () in
  match Workspace_root.resolve observation with
  | Ok workspace when observation.Workspace_root.is_workspace workspace.Workspace_root.root ->
    Workspace_root.adopt workspace;
    (match Keeper_runtime_config.load_and_apply ~base_path:workspace.Workspace_root.root with
     | Ok (_ : int) -> Ok ()
     | Error failure -> Error (Keeper_runtime_config.load_failure_to_string failure))
  | Ok workspace ->
    Error
      (Printf.sprintf
         "%s is not a workspace: it holds no .masc/config. Check the path, or leave out \
          --base-path to use the workspace of the current folder or the recorded one."
         workspace.Workspace_root.root)
  | Error (Workspace_root.No_workspace _) -> Ok ()
  | Error (Workspace_root.Not_created _ | Workspace_root.Unanchored _ as error) ->
    Error (Workspace_root.error_message error)

let selected_base_path requested =
  match Workspace_root.resolve_current ~flag:requested with
  | Ok workspace | Error (Workspace_root.Not_created workspace) ->
    Some workspace.Workspace_root.root
  | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _) -> None

let resolve_connection_port requested cli =
  Workspace_connection.resolve ~base_path:(selected_base_path requested) ~cli
    ~environment:(Env_config_core.raw_value_opt Env_config_core.http_port_env_key)

(* A port flag resolved in [Workspace_connection.resolve]'s order, so every
   command that names a port finds the same server. *)
let resolved_port argument = Term.(ret (const (fun requested cli -> match resolve_connection_port requested cli with
  | Ok value -> `Ok (Workspace_connection.to_int value)
  | Error error -> `Error (false, Workspace_connection.error_message error)) $ requested_base_path $ argument))

let port = resolved_port port_argument

(* A host flag resolved in the order the server binds, so every command that
   names a host finds the address the server took. *)
let resolved_host argument = Term.(ret (const (fun requested flag ->
  match Server_bootstrap_http.resolve_host ~flag ~base_path:(selected_base_path requested) with
  | Ok host -> `Ok host
  | Error message -> `Error (false, message)) $ requested_base_path $ argument))

let host = resolved_host host_argument

let stdio_is_a_terminal () =
  match Unix.isatty Unix.stdin && Unix.isatty Unix.stdout with
  | answer -> answer
  | exception Unix.Unix_error _ -> false

let connection_cmd =
  let save = Arg.(value & flag & info ["save"] ~doc:"Save the explicitly selected desired port; this is not a readiness check.") in
  let run requested cli save =
    match resolve_connection_port requested cli with
    | Error error -> prerr_endline (Workspace_connection.error_message error); 1
    | Ok selected ->
      let base = selected_base_path requested in
      (* Saving makes [.masc/config], so a folder made here would be a workspace. *)
      let saved = if not save then Ok () else match Workspace_root.resolve_current ~flag:requested,cli with
        | Error error,(Some _ | None) -> Error (Workspace_root.error_message error)
        | Ok _,None -> Error (Workspace_connection.error_message Workspace_connection.Invalid_port)
        | Ok workspace,Some _ ->
          Workspace_connection.save ~base_path:workspace.Workspace_root.root ~port:selected
          |> Result.map_error Workspace_connection.error_message in
      match saved with
      | Error message -> prerr_endline message; 1
      | Ok () -> print_endline (Yojson.Safe.to_string (`Assoc [
          "schema",`String "masc.workspace_connection.v1";
          "base_path",(match base with None -> `Null | Some path -> `String path);
          "port",`Int (Workspace_connection.to_int selected);"readiness",`String "not_checked"])); 0 in
  Cmd.v (Cmd.info "workspace-connection" ~doc:"Resolve or save this workspace's desired HTTP port.")
    Term.(const run $ requested_base_path $ port_argument $ save)
