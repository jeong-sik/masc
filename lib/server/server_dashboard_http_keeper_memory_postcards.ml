module Http = Http_server_eio
module Current = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Store = Keeper_memory_postcard_store
module Renderer = Keeper_generate_image

type view = Gallery | Selected | Image of string
type target = { keeper : string; memory_id : string; view : view }
let keeper target = target.keeper

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None
  else
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' rest with
    | keeper :: "memory" :: id :: "postcards" :: tail ->
      let target view = Some { keeper = Uri.pct_decode keeper; memory_id = Uri.pct_decode id; view } in
      (match tail with
       | [] -> target Gallery
       | [ "selected" ] -> target Selected
       | [ version; "image" ] -> target (Image (Uri.pct_decode version))
       | _ -> None)
    | _ -> None

let headers =
  [ "cache-control", "no-store"; "referrer-policy", "no-referrer"; "x-content-type-options", "nosniff" ]

let respond reqd ~status json =
  Http.Response.bytes ~status ~headers ~content_type:"application/json; charset=utf-8"
    (Yojson.Safe.to_string json) reqd

let error reqd status code = respond reqd ~status (`Assoc [ "error", `String code ])

let store_error reqd = function
  | Store.Invalid_id -> error reqd `Bad_request "invalid_id"
  | Store.Missing_version -> error reqd `Not_found "version_not_found"
  | Store.Store_failure -> error reqd `Internal_server_error "postcard_store_unavailable"

let inventory reqd = function
  | Error reason -> store_error reqd reason
  | Ok (gallery : Store.inventory) ->
    let version id = `Assoc [ "version_id", `String id ] in
    respond reqd ~status:`OK
      (`Assoc [ "selected_version_id", Option.fold ~none:`Null ~some:(fun id -> `String id) gallery.selected_version_id
              ; "versions", `List (List.map version gallery.versions) ])

let with_current ~keepers_dir reqd target use =
  let keeper_id = target.keeper in
  let matches fact = String.equal target.memory_id (Types.memory_id fact) in
  let current =
    if Types.is_ordinary_memory_id target.memory_id then
      Current.read_for_keepers_dir ~keepers_dir ~keeper_id
      |> Result.map (fun snapshot ->
        Option.bind snapshot (fun (row : Current.t) -> List.find_opt matches row.facts))
    else
      Current.read_personal_inventory ~keepers_dir ~keeper_id
      |> Result.map (fun snapshot ->
        Option.bind snapshot (fun (row : Current.personal_inventory) ->
          List.find_opt (fun (fact, _) -> matches fact) row.personal_facts |> Option.map fst))
  in
  match current with
  | Error _ -> error reqd `Internal_server_error "memory_unavailable"
  | Ok None -> error reqd `Not_found "memory_not_found"
  | Ok (Some fact) -> use fact

let with_store (config : Workspace.config) reqd target use =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
  match Store.scope ~base_path:config.base_path ~keeper:target.keeper ~memory_id:target.memory_id with
  | Error reason -> store_error reqd reason
  | Ok store -> with_current ~keepers_dir reqd target (use store keepers_dir)

let handle_get state reqd target =
  with_store (Mcp_server.workspace_config state) reqd target (fun store _ _ ->
    match target.view with
    | Gallery -> inventory reqd (Store.list store)
    | Selected -> error reqd `Method_not_allowed "method_not_allowed"
    | Image version_id ->
      match Store.image store ~version_id with
      | Error reason -> store_error reqd reason
      | Ok (mime_type, bytes) ->
        Http.Response.bytes ~status:`OK ~headers ~content_type:mime_type bytes reqd)

type renderer =
  base_path:string -> keeper:string -> claim:string -> unit ->
  (string * string, Renderer.postcard_error) result

(* Reserve only simultaneous requests for the same edition in this process.
   Store.add keeps committed editions immutable on disk. *)
let generating = Hashtbl.create 4
let generating_lock = Mutex.create ()

let with_generation key reqd run =
  let acquired =
    Mutex.protect generating_lock (fun () ->
      if Hashtbl.mem generating key then false
      else (Hashtbl.add generating key (); true))
  in
  if not acquired then error reqd `Conflict "generation_in_progress"
  else Fun.protect run ~finally:(fun () ->
    Mutex.protect generating_lock (fun () -> Hashtbl.remove generating key))

let generate ~render ~reauthorize ~base_path ~keepers_dir reqd target store version_id (fact : Types.fact) =
  with_generation (base_path, target.keeper, target.memory_id, version_id) reqd (fun () ->
    match Store.list store with
    | Error reason -> store_error reqd reason
    | Ok gallery when List.mem version_id gallery.versions -> inventory reqd (Ok gallery)
    | Ok _ ->
      match render ~base_path ~keeper:target.keeper ~claim:fact.claim () with
      | Error Renderer.Generator_unavailable -> error reqd `Service_unavailable "generator_unavailable"
      | Error Renderer.Equipment_unavailable -> error reqd `Service_unavailable "equipment_unavailable"
      | Error Renderer.Generation_failed -> error reqd `Bad_gateway "generation_failed"
      | Error Renderer.Invalid_image -> error reqd `Bad_gateway "invalid_generated_image"
      | Ok (mime_type, bytes) ->
        reauthorize (fun () ->
          with_current ~keepers_dir reqd target (fun _ ->
            inventory reqd (Store.add store ~version_id ~mime_type ~bytes))))

let handle_post ?render ~reauthorize state reqd target body =
  let config = Mcp_server.workspace_config state in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> error reqd `Bad_request "invalid_json"
  | json ->
    match Workspace.validate_expected_workspace ~config json with
    | Error Workspace.Invalid_workspace_precondition -> error reqd `Bad_request "invalid_workspace_precondition"
    | Error Workspace.Workspace_precondition_failed -> error reqd `Conflict "workspace_precondition_failed"
    | Ok (`Assoc [ "version_id", `String version_id ]) when Store.is_version_id version_id ->
      with_store config reqd target (fun store keepers_dir fact ->
        match target.view with
        | Selected -> inventory reqd (Store.select store ~version_id)
        | Image _ -> error reqd `Method_not_allowed "method_not_allowed"
        | Gallery ->
          let configured_renderer ~base_path ~keeper ~claim () =
            Renderer.render_postcard ?net:state.Mcp_server.net ?clock:state.clock
              ~base_path ~keeper ~claim ()
          in
          let render = Option.value render ~default:configured_renderer in
          generate ~render ~reauthorize ~base_path:config.base_path ~keepers_dir
            reqd target store version_id fact)
    | Ok _ -> error reqd `Bad_request "invalid_version_id"
