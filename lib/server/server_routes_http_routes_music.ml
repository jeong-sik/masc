module Http = Http_server_eio
module Lane = Lane_addon_runtime

let package_id = "music-studio"

let project_root masc_root = Filename.concat (Filename.concat masc_root Common.tui_music_dirname) "projects"

let matches_workspace_manifest ~masc_root ~companion ~manifest_path ~command =
  let directory = Filename.dirname manifest_path in
  Filename.basename manifest_path = "lane.toml"
  && Filename.dirname directory = Filename.concat (Filename.concat masc_root "packages") package_id
  && String_util.is_lowercase_sha256_hex (Filename.basename directory)
  && match command with
     | [python; "-B"; "server.py"; "--node"; node; "--companion"; bundle; "--project-root"; projects] ->
         not (Filename.is_relative python) && not (Filename.is_relative node)
         && bundle = companion && projects = project_root masc_root
     | _ -> false

let select_active_lane ~revision ~ready instances =
  let matching (instance : Lane.inventory_instance) =
    instance.package_id = package_id && instance.run_id = package_id
    && instance.package_revision = revision
    && Option.exists (fun (owner : Lane.configuration_owner) -> owner.id = package_id)
         instance.configuration
    && (match instance.presence, instance.phase with
        | Live, (Attached | Observing) -> true
        | Live, (Failed _ | Detaching | Detached) | Retained, _ -> false) in
  match List.filter matching instances with
  | [instance] when ready instance -> Some instance
  | [] | _ :: _ -> None

let active_lane ~(config : Workspace.config) ~masc_root ~companion =
  let revision = Filename.basename companion in
  let ready (instance : Lane.inventory_instance) =
    (* The semantic revision covers the resolved manifest, argv and binding.
       An operator-marked declaration may point outside the workspace. *)
    let bound = Option.exists (fun (owner : Lane.configuration_owner) ->
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        match Lane_addon_config.load_file ~workspace:config.Workspace.base_path
            ~packages:(Config_dir_resolver.packages_dir ~base_path:config.base_path) ~path:owner.source_path with
        | Error _ -> false
        | Ok d -> d.enabled && d.revision = owner.revision
            && (match d.package.execution with
                | Container _ -> false
                | Host_process _ -> matches_workspace_manifest ~masc_root ~companion
                    ~manifest_path:d.manifest_path ~command:d.package.command))) instance.configuration in
    (* Reconfirm this exact live connection and current declaration after the
       file read. Reading the cached optional schema does no worker RPC. *)
    bound && (match Lane.operator_schema ~config ~access:Operator_configuration
      ~instance_id:instance.instance_id ~expected_incarnation:instance.incarnation with
      | Ok (Some _) -> true
      | Ok None | Error _ -> false) in
  select_active_lane ~revision ~ready (Lane.inventory_live ~config).instances

let workspace_paths (config : Workspace.config) = Systhread_host.run ~label:__FUNCTION__ (fun () ->
  Server_base_path_diagnostics.served_paths ~cwd:(Config_dir_resolver.current_working_dir ())
    ~effective_base_path:config.base_path ~effective_masc_root:(Workspace.masc_dir config))

(* Installing Music publishes a single symlink to an immutable runtime.
   Resolve it once per request so an upgrade cannot mix the executable and assets. *)
let assets = [
  "studio.mjs", "text/javascript";
  "piano-roll.mjs", "text/javascript";
  "studio.css", "text/css";
]

let studio_file dir = Filename.concat dir "studio-command.mjs"
let asset_file dir name = Filename.concat (Filename.concat dir "studio-web") name

(* Why the revision of the installed companion cannot be read. *)
type unread =
  | Not_on_path
  | Unresolved of string
  | Not_revisioned of string

(* The installed companion against the one this build was made from
   (#57537). Studio runs either way: the state reports which music code it
   runs, and blocks nothing. *)
type companion_revision =
  | Matches of string
  | Differs of { expected : string; actual : string }
  | Unknown of { expected : string; reason : unread }

(* The bundle the masc-alphatex on PATH links into. scripts/install-alphatex.sh
   names each bundle by its revision. *)
let bundle_of_viewer = function
  | None -> Error Not_on_path
  | Some viewer ->
      match Unix.realpath viewer with
      | exception Unix.Unix_error (error, _, _) -> Error (Unresolved (Unix.error_message error))
      | path ->
          let dir = Filename.dirname path in
          if String_util.is_lowercase_sha256_hex (Filename.basename dir) then Ok dir
          else Error (Not_revisioned dir)

let companion_revision ~expected = function
  | Error reason -> Unknown { expected; reason }
  | Ok dir ->
      let actual = Filename.basename dir in
      if String.equal actual expected then Matches actual else Differs { expected; actual }

let companion_revision_json = function
  | Matches revision -> `Assoc ["state", `String "matches"; "revision", `String revision]
  | Differs { expected; actual } ->
      `Assoc ["state", `String "differs"; "expected", `String expected; "actual", `String actual]
  | Unknown { expected; reason } ->
      let reason = match reason with
        | Not_on_path -> ["reason", `String "not_on_path"]
        | Unresolved error -> ["reason", `String "unresolved"; "detail", `String error]
        | Not_revisioned dir -> ["reason", `String "not_revisioned"; "detail", `String dir] in
      `Assoc (("state", `String "unknown") :: ("expected", `String expected) :: reason)

let serves_studio dir =
  try Sys.is_regular_file (studio_file dir)
      && List.for_all (fun (name, _) -> Sys.is_regular_file (asset_file dir name)) assets
  with Sys_error _ -> false

(* The served files and the revision reported come from one resolution. *)
let resolve () =
  Systhread_host.run ~label:__FUNCTION__ (fun () ->
    let bundle = bundle_of_viewer (Executable_path.absolute_on_path "masc-alphatex") in
    let installation = match bundle, Executable_path.absolute_on_path "node" with
      | Ok dir, Some node when serves_studio dir -> Some (node, dir)
      | Ok _, _ | Error _, _ -> None in
    installation, bundle)

let installation () = fst (resolve ())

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
      let _, masc_root = workspace_paths config in
      let root = project_root masc_root in
      Http.Request.read_body_async reqd (fun body ->
        match command_input ~config body with
        | Error (status, code, detail) -> fail request reqd status code detail
        | Ok _ when Option.is_none (active_lane ~config ~masc_root ~companion:dir) ->
            fail request reqd `Service_unavailable "lane_inactive" "The workspace Music Studio Lane is not running"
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

let capabilities state _actor request reqd =
  let config = Mcp_server.workspace_config state in
  let base_path, masc_root = workspace_paths config in
  let installation, bundle = resolve () in
  let fields, lane = match installation with
    | None -> ["installed", `Bool false], None
    | Some (_, dir) ->
        let revision = Filename.basename dir in
        ["installed", `Bool true; "revision", `String revision], active_lane ~config ~masc_root ~companion:dir in
  let lanes = Option.to_list lane |> List.map (fun (instance : Lane.inventory_instance) ->
    `Assoc ["instance_id", `String instance.instance_id; "incarnation", `String instance.incarnation]) in
  let companion = companion_revision ~expected:Music_companion_expected.revision bundle in
  json request reqd (`Assoc (("protocol", `Int 1) :: ("lanes", `List lanes)
    :: ("workspace", `Assoc ["base_path", `String base_path; "masc_root", `String masc_root])
    :: ("companion_revision", companion_revision_json companion) :: fields))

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
           match Systhread_host.run ~label:__FUNCTION__ (fun () ->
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
  |> Server_route.prefix_get Server_route.Ready_read_anyone "/api/v1/music/assets/" asset

module For_testing = struct
  let matches_workspace_manifest = matches_workspace_manifest
  let active_lane = select_active_lane
  let expected_companion_revision = Music_companion_expected.revision
end
