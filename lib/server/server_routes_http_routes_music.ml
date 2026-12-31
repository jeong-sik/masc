module Http = Http_server_eio
module Carried = Lane_addon_carried

let package_id = Carried.name Carried.Music_studio

let project_arguments masc_root =
  [ "--project-root"; Filename.concat (Filename.concat masc_root Common.tui_music_dirname) "projects" ]

(* The worker of this build, with the songs that the page changes, too. *)
let holds_these_songs ~masc_root ~package_source ~command =
  package_source = Lane_addon_config.Carried Carried.Music_studio
  && match command with
     | _ :: _ :: arguments -> arguments = project_arguments masc_root
     | [] | [_] -> false

let select_active_lane ~ready instances =
  let matching (instance : Lane_addon_inventory.inventory_instance) =
    instance.package_id = package_id && instance.run_id = package_id
    && Option.exists (fun (owner : Lane_addon_retained_binding.configuration_owner) -> owner.id = package_id)
         instance.configuration
    && (match instance.presence, instance.phase with
        | Live, (Attached | Observing) -> true
        | Live, (Failed _ | Detaching | Detached) | Retained, _ -> false) in
  match List.filter matching instances with
  | [instance] when ready instance -> Some instance
  | [] | _ :: _ -> None

let active_lane ~(config : Workspace.config) ~masc_root =
  let ready (instance : Lane_addon_inventory.inventory_instance) =
    (* The semantic revision covers the resolved manifest, argv and binding.
       An operator-marked declaration may point outside the workspace. *)
    let bound = Option.exists (fun (owner : Lane_addon_retained_binding.configuration_owner) ->
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        match Lane_addon_config.load_file ~workspace:config.Workspace.base_path
            ~packages:(Config_dir_resolver.packages_dir ~base_path:config.base_path) ~path:owner.source_path with
        | Error _ -> false
        | Ok d -> d.enabled && d.revision = owner.revision
            && holds_these_songs ~masc_root ~package_source:d.package_source
                 ~command:d.package.command)) instance.configuration in
    (* Reconfirm this exact live connection and current declaration after the
       file read. Reading the cached optional schema does no worker RPC. *)
    bound && (match Lane_addon_tool_call.operator_schema ~config ~access:Operator_configuration
      ~instance_id:instance.instance_id ~expected_incarnation:instance.incarnation with
      | Ok (Some _) -> true
      | Ok None | Error _ -> false) in
  select_active_lane ~ready (Lane_addon_inventory.live_instances ~config)

let workspace_paths (config : Workspace.config) = Systhread_host.run ~label:__FUNCTION__ (fun () ->
  Server_base_path_diagnostics.served_paths ~cwd:(Config_dir_resolver.current_working_dir ())
    ~effective_base_path:config.base_path ~effective_masc_root:(Workspace.masc_dir config))

let declaration_arguments config = project_arguments (snd (workspace_paths config))

(* What the browser loads, and what Node runs for each command.
   scripts/build-music-studio.sh makes them before the build, and the
   music-studio package carries them. A build without them has no Studio. *)
let page = [
  "studio.mjs", "text/javascript";
  "studio.css", "text/css";
]
(* The page can also prepare a song on its own when workers are unavailable. *)
let browser_files = ("playback-worker.mjs", "text/javascript") :: page
let program = "studio/studio-command.mjs"

let carried files path =
  List.find_map (fun (file : Carried.file) ->
    if String.equal file.path path then Some file.contents else None) files

let page_file files name =
  Option.bind (List.assoc_opt name browser_files) (fun content_type ->
    carried files ("studio/" ^ name) |> Option.map (fun bytes -> content_type, bytes))

type missing = Studio | Node

(* The Node program that runs the commands. *)
let studio ~files ~node =
  if Option.is_some (carried files program)
     && List.for_all (fun (name, _) -> Option.is_some (page_file files name)) page
  then Option.to_result ~none:Node node
  else Error Studio

let files () = Carried.package_files Carried.Music_studio

let installation () =
  let node = Systhread_host.run ~label:__FUNCTION__ (fun () -> Executable_path.absolute_on_path "node") in
  studio ~files:(files ()) ~node

(* Reading the declaration of the running Lane checked this folder. *)
let program_path (config : Workspace.config) =
  Carried.folder ~packages:(Config_dir_resolver.packages_dir ~base_path:config.base_path) Carried.Music_studio
  |> Result.map (fun folder -> Filename.concat folder program)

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
  | Ok node, Some mgr ->
      let _, masc_root = workspace_paths config in
      let arguments = project_arguments masc_root in
      Http.Request.read_body_async reqd (fun body ->
        match command_input ~config body with
        | Error (status, code, detail) -> fail request reqd status code detail
        | Ok _ when Option.is_none (active_lane ~config ~masc_root) ->
            fail request reqd `Service_unavailable "lane_inactive" "The workspace Music Studio Lane is not running"
        | Ok input ->
            match program_path config with
            | Error detail -> fail request reqd `Service_unavailable "unavailable" detail
            | Ok program ->
              let stdin = Eio.Flow.string_source input in
              match Systhread_host.run ~label:__FUNCTION__ (fun () ->
                Runtime_process_folder.environment (Env_keeper_scrub.filter_environment (Unix.environment ()))) with
              | Error detail -> fail request reqd `Service_unavailable "unavailable" detail
              | Ok env ->
                match Eio.Process.parse_out mgr Eio.Buf_read.take_all ~stdin ~env
                        (node :: program :: arguments) with
                | exception (Eio.Io _ | Unix.Unix_error _) ->
                    fail request reqd `Service_unavailable "unavailable" "Music Studio could not finish the request"
                | reply ->
                    (* The add-on returns its typed command result. JSON-level failures
                       retain the recovery code used by both TUI and browser editors. *)
                    Http.Response.bytes ~headers ~content_type:"application/json" reply reqd)
  | (Ok _ | Error _), _ -> fail request reqd `Service_unavailable "unavailable" "Music add-on is unavailable"

let capabilities state _actor request reqd =
  let config = Mcp_server.workspace_config state in
  let base_path, masc_root = workspace_paths config in
  let fields, lane = match installation () with
    | Error missing ->
        let missing = match missing with Studio -> "studio" | Node -> "node" in
        ["installed", `Bool false; "missing", `String missing], None
    | Ok (_ : string) ->
        ["installed", `Bool true; "revision", `String Music_companion_expected.revision],
        active_lane ~config ~masc_root in
  let lanes = Option.to_list lane |> List.map (fun (instance : Lane_addon_inventory.inventory_instance) ->
    `Assoc ["instance_id", `String instance.instance_id; "incarnation", `String instance.incarnation]) in
  json request reqd (`Assoc (("protocol", `Int 1) :: ("lanes", `List lanes)
    :: ("workspace", `Assoc ["base_path", `String base_path; "masc_root", `String masc_root]) :: fields))

(* "<revision>/<name>". A page of another build asks for its own revision. *)
let asked_page_file ~files tail = match String.split_on_char '/' tail with
  | [revision; name] when String.equal revision Music_companion_expected.revision -> page_file files name
  | _ -> None

let assets_prefix = "/api/v1/music/assets/"

let asset _state request reqd =
  let path = Http.Request.path request in
  let start = String.length assets_prefix in
  match asked_page_file ~files:(files ()) (String.sub path start (String.length path - start)) with
  | Some (content_type, bytes) -> Http.Response.bytes ~headers ~content_type bytes reqd
  | None -> fail request reqd `Not_found "missing" "Music asset is unavailable"

(* ---- Instruments ---- *)

let instruments_prefix = "/api/v1/music/instruments/"
let most_bank = 128
let most_program = 127

(* "<bank>/<program>", each as the page writes a number. *)
let called_instrument tail =
  let number ~most text =
    match int_of_string_opt text with
    | Some n when n >= 0 && n <= most && String.equal (string_of_int n) text -> Some n
    | Some _ | None -> None in
  match String.split_on_char '/' tail with
  | [bank; program] ->
      (match number ~most:most_bank bank, number ~most:most_program program with
       | Some bank, Some program -> Some (bank, program)
       | None, _ | _, None -> None)
  | _ -> None

let why_unread : Soundfont_reading_laws.refusal -> string = function
  | Not_a_font -> "it is not a SoundFont 2 file"
  | Compressed -> "its samples are compressed"
  | Too_large -> "it is too large"
  | Cut_short | Lacks _ | Breaks _ -> "it is damaged"

(* The program that cuts the instrument out, and the file as it is now. An
   instrument that a page holds is good until one of them changes. *)
let instrument_tag digest (stats : Unix.stats) bank program =
  Printf.sprintf "%s:%d:%d:%d:%h:%h:%d:%d" digest stats.st_dev stats.st_ino stats.st_size
    stats.st_mtime stats.st_ctime bank program
  |> Http.Response.etag_of_body

(* [executable] is the digest of this program. Where it is not known, the tag
   comes from the instrument, which is then cut out for every request. *)
let read_instrument ~executable ~holds_tag ~path ~bank ~program =
  In_channel.with_open_bin path (fun file ->
    let stats = Unix.fstat (Unix.descr_of_in_channel file) in
    let cut () =
      let slice at length =
        In_channel.seek file (Int64.of_int at);
        match In_channel.really_input_string file length with
        | Some bytes -> bytes
        | None -> raise End_of_file in
      Soundfont_instrument.cut ~slice ~size:stats.st_size ~bank ~program in
    match executable with
    | Some digest ->
        let etag = instrument_tag digest stats bank program in
        if holds_tag etag then Ok (etag, None)
        else Result.map (fun bytes -> etag, Some bytes) (cut ())
    | None -> Result.map (fun bytes -> Http.Response.etag_of_body bytes, Some bytes) (cut ()))

(* One instrument of the SoundFont that the workspace plays with. The page keeps
   it and asks again whether it is still the same. *)
let instrument state _actor request reqd =
  let path = Http.Request.path request in
  let prefix = String.length instruments_prefix in
  let config = Mcp_server.workspace_config state in
  match called_instrument (String.sub path prefix (String.length path - prefix)) with
  | None -> fail request reqd `Not_found "missing" "There is no such instrument"
  | Some (bank, program) ->
  match Keeper_music_render.configured_soundfont ~base_path:config.Workspace.base_path with
  | None -> fail request reqd `Not_found "no_soundfont" "[tui] midi_soundfont is not set"
  | Some path ->
      let unreadable why =
        fail request reqd `Service_unavailable "soundfont_unreadable"
          (Printf.sprintf "The SoundFont set as [tui] midi_soundfont cannot be used: %s" why) in
      let executable = (Build_identity.current ()).executable_sha256 in
      let caller_scope = Http.Response.caller_cache_scope () in
      let holds_tag etag = Http.Response.request_holds_tag ?caller_scope ~etag request in
      match Domain_pool_ref.submit_cpu_or_inline ~name:"music_instrument" (fun () ->
        read_instrument ~executable ~holds_tag ~path ~bank ~program) with
      | exception (Sys_error why) -> unreadable why
      | exception (Unix.Unix_error (error, _, _)) -> unreadable (Unix.error_message error)
      | exception End_of_file -> unreadable "it became shorter while it was read"
      | Error refusal -> unreadable (why_unread refusal)
      | Ok (etag, held) ->
          let cache_control = "private, no-cache" in
          match held with
          | None -> Http.Response.bytes_not_modified ~etag ~cache_control reqd
          | Some bytes -> Http.Response.bytes_cached ~etag ~cache_control ~request
              ~content_type:"audio/x-soundfont" bytes reqd

let add_routes router =
  let operator = Server_route.Token_permission Masc_domain.CanAdmin in
  router
  |> Server_route.get operator "/api/v1/music/capabilities" capabilities
  |> Server_route.post operator "/api/v1/music/command" command
  |> Server_route.prefix_get Server_route.Ready_read_anyone assets_prefix asset
  |> Server_route.prefix_get operator instruments_prefix instrument

module For_testing = struct
  let holds_these_songs = holds_these_songs
  let active_lane = select_active_lane
  let read_instrument = read_instrument
  type nonrec missing = missing = Studio | Node
  let studio = studio
  let asked_page_file = asked_page_file
  let revision = Music_companion_expected.revision
end
