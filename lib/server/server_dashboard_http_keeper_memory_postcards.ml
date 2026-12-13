module Http = Http_server_eio
module Current = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Store = Keeper_memory_postcard_store
module Renderer = Keeper_generate_image
module Shared = Server_keeper_memory_illustration
open Shared
type claim_refusal = Shared.claim_refusal =
  | Keeper_access_refused of Server_auth_gate_wrappers.keeper_access_refusal
  | Current_memory_refused of Keeper_generate_image.postcard_memory_error
  | Scene_changed
  | Scene_equipment_unavailable
  | Scene_generator_unavailable of [ `Operator | `Person ]
type renderer = Shared.renderer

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

let inventory reqd = function
  | Error reason -> store_error reqd reason
  | Ok (gallery : Store.inventory) ->
    let version id = `Assoc [ "version_id", `String id ] in
    respond reqd ~status:`OK
      (`Assoc [ "selected_version_id", Option.fold ~none:`Null ~some:(fun id -> `String id) gallery.selected_version_id
              ; "versions", `List (List.map version gallery.versions) ])

let current_fact ~keepers_dir target =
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
  | Error _ -> Error Renderer.Memory_unavailable
  | Ok None -> Error Renderer.Memory_not_found
  | Ok (Some fact) -> Ok fact

let with_store (config : Workspace.config) reqd target use =
  let base_path = config.base_path in
  let binding = Keeper_memory_writers.binding ~base_path in
  let current () =
    if not (Keeper_memory_writers.current ~base_path binding) then Error Renderer.Memory_unavailable
    else
      let read = current_fact ~keepers_dir:binding.keepers_dir target in
      if Keeper_memory_writers.current ~base_path binding then read else Error Renderer.Memory_unavailable
  in
  match Store.scope ~base_path ~keeper:target.keeper ~memory_id:target.memory_id with
  | Error reason -> store_error reqd reason
  | Ok store ->
    (match current () with
     | Error reason -> memory_error reqd reason
     | Ok _ -> use store binding current)

let handle_get state reqd target =
  with_store (Mcp_server.workspace_config state) reqd target (fun store _ read_current ->
    let deliver send =
      match read_current () with
      | Error reason -> memory_error reqd reason
      | Ok _ -> send ()
    in
    match target.view with
    | Gallery ->
      let gallery = Store.list store in
      deliver (fun () -> inventory reqd gallery)
    | Selected -> error reqd `Method_not_allowed "method_not_allowed"
    | Image version_id ->
      match Store.image store ~version_id with
      | Error reason -> store_error reqd reason
      | Ok (mime_type, bytes) ->
        deliver (fun () -> Http.Response.bytes ~status:`OK ~headers ~content_type:mime_type bytes reqd))

let handle_post ?render ~reauthorize state reqd target body =
  let config = Mcp_server.workspace_config state in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> error reqd `Bad_request "invalid_json"
  | json ->
    match Workspace.validate_expected_workspace ~config json with
    | Error Workspace.Invalid_workspace_precondition -> error reqd `Bad_request "invalid_workspace_precondition"
    | Error Workspace.Workspace_precondition_failed -> error reqd `Conflict "workspace_precondition_failed"
    | Ok (`Assoc [ "version_id", `String version_id ]) when Store.is_version_id version_id ->
      (* Header admission can precede delivery of the complete request body. *)
      with_authorized reqd reauthorize (fun _caller _state ->
       with_store config reqd target (fun store binding read_current ->
        match target.view with
        | Selected -> inventory reqd (Store.select store ~version_id)
        | Image _ -> error reqd `Method_not_allowed "method_not_allowed"
        | Gallery ->
          let configured_renderer ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () =
            Renderer.render_postcard ?net:state.Mcp_server.net ?clock:state.clock
              ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim ()
          in
          let render = Option.value render ~default:configured_renderer in
          let current () =
            read_current ()
            |> Result.map (fun (fact : Types.fact) -> fact.claim)
            |> Result.map_error (fun reason -> Current_memory_refused reason) in
          generate ~kind:`Postcard ~render ~reauthorize ~base_path:config.base_path ~keeper:target.keeper
            ~binding ~source_id:target.memory_id ~current ~completed:(inventory reqd) reqd store version_id))
    | Ok _ -> error reqd `Bad_request "invalid_version_id"
