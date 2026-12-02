module Http = Http_server_eio

(* Installing Music publishes a single symlink to an immutable runtime.
   Resolve it once per request so an upgrade cannot mix the executable and assets. *)
let assets = [
  "studio.mjs", "text/javascript";
  "piano-roll.mjs", "text/javascript";
  "studio.css", "text/css";
]

let studio_file dir = Filename.concat dir "studio-command.mjs"
let asset_file dir name = Filename.concat (Filename.concat dir "studio-web") name

let installation () =
  Eio_unix.run_in_systhread (fun () ->
    match Executable_path.absolute_on_path "masc-alphatex", Executable_path.absolute_on_path "node" with
    | Some viewer, Some node ->
        (try
           let dir = Filename.dirname (Unix.realpath viewer) in
           if Sys.is_regular_file (studio_file dir)
              && List.for_all (fun (name, _) -> Sys.is_regular_file (asset_file dir name)) assets
           then Some (node, dir)
           else None
         with Sys_error _ | Unix.Unix_error _ -> None)
    | _ -> None)

let headers = ["cache-control", "no-store"; "x-content-type-options", "nosniff"]

let json request reqd ?(status = `OK) value =
  Http.Response.json_value ~extra_headers:headers ~request ~status value reqd

let fail request reqd status code error =
  json request reqd ~status
    (`Assoc ["ok", `Bool false; "code", `String code; "error", `String error])

let command_input ~config body =
  Domain_pool_ref.submit_cpu_or_inline ~name:"music_studio_command_input" (fun () ->
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> Error (`Bad_request, "invalid", "Expected a JSON command")
    | input ->
        match Workspace.validate_expected_workspace ~config input with
        | Ok command -> Ok (Yojson.Safe.to_string command)
        | Error reason ->
            let status, code = match reason with
              | Workspace.Invalid_workspace_precondition -> `Bad_request, "invalid"
              | Workspace.Workspace_precondition_failed -> `Conflict, "workspace_precondition_failed" in
            Error (status, code, Workspace.expected_workspace_error_message reason))

let command state _actor request reqd =
  let config = Mcp_server.workspace_config state in
  match installation (), state.Mcp_server.proc_mgr with
  | Some (node, dir), Some mgr ->
      let root = Filename.concat
          (Filename.concat (Workspace.masc_dir config) Common.tui_music_dirname) "projects" in
      Http.Request.read_body_async reqd (fun body ->
        match command_input ~config body with
        | Error (status, code, detail) -> fail request reqd status code detail
        | Ok input ->
              let stdin = Eio.Flow.string_source input in
              let env = Env_keeper_scrub.filter_environment (Unix.environment ()) in
              match Eio.Process.parse_out mgr Eio.Buf_read.take_all ~stdin ~env
                      [node; studio_file dir; "--project-root"; root] with
              | exception (Eio.Io _ | Unix.Unix_error _) ->
                  fail request reqd `Service_unavailable "unavailable" "Music companion could not finish the request"
              | reply ->
                  (* The add-on returns its typed command result. JSON-level failures
                     retain the recovery code used by both TUI and browser editors. *)
                  Http.Response.bytes ~headers ~content_type:"application/json" reply reqd)
  | _ -> fail request reqd `Service_unavailable "unavailable" "Music add-on is unavailable"

let capabilities _state _actor request reqd =
  let fields = match installation () with
    | None -> ["installed", `Bool false]
    | Some (_, dir) ->
        ["installed", `Bool true; "revision", `String (Filename.basename dir)] in
  json request reqd (`Assoc (("protocol", `Int 1) :: fields))

let asset _state request reqd =
  let prefix = "/api/v1/music/assets/" in
  let path = Http.Request.path request in
  let tail = String.sub path (String.length prefix) (String.length path - String.length prefix) in
  let missing () = fail request reqd `Not_found "missing" "Music asset is unavailable" in
  match String.split_on_char '/' tail, installation () with
  | [revision; name], Some (_, dir) when String.equal revision (Filename.basename dir) ->
      (match List.assoc_opt name (("cubase-project.mjs", "text/javascript") :: assets) with
       | None -> missing ()
       | Some content_type ->
           match Eio_unix.run_in_systhread (fun () ->
             try Some (In_channel.with_open_bin (asset_file dir name) In_channel.input_all)
             with Sys_error _ -> None) with
           | Some bytes -> Http.Response.bytes ~headers ~content_type bytes reqd
           | None -> missing ())
  | _ -> missing ()

let add_routes router =
  let operator = Server_route.Token_permission Masc_domain.CanAdmin in
  router
  |> Server_route.get operator "/api/v1/music/capabilities" capabilities
  |> Server_route.post operator "/api/v1/music/command" command
  |> Server_route.prefix_get Server_route.Public_read_open_when_strict "/api/v1/music/assets/" asset
