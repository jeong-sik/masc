module Scene = Keeper_portrait_scene
module Current = Keeper_memory_os_current
module Store = Keeper_memory_postcard_store
module Renderer = Keeper_generate_image
module Shared = Server_keeper_memory_illustration

let ( let* ) = Result.bind

type view = Scene | Image of string
type target = { keeper : string; scene : Scene.t; view : view }
let keeper t = t.keeper

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None else
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' rest with
    | name :: "memory-scenes" :: kind :: tail ->
      (match Scene.of_string kind, tail with
       | Some scene, [] -> Some { keeper = Uri.pct_decode name; scene; view = Scene }
       | Some scene, [rev; "image"] -> Some { keeper = Uri.pct_decode name; scene; view = Image rev }
       | _ -> None)
    | _ -> None

type source =
  { revision : string
  ; claim : string
  ; equipment : Keeper_portrait_look.equipment
  ; generator : string list option
  }

let generator_identity ~base_path ~keeper (authz : Authz_state.t) =
  match Authz_keeper_state.engine_owner authz.keepers keeper with
  | None -> None
  | Some Operator -> Renderer.operator_image_identity ()
  | Some (Person (owner, keeper_id)) ->
    Server_setup_account_login.person_image_identity ~base_path ~state:authz ~owner ~keeper_id

let current ~config ~reauthorize target =
  let base_path = config.Workspace.base_path in
  let admit () = Result.map_error (fun e -> Shared.Keeper_access_refused e) (reauthorize ()) in
  let* _ = admit () in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let snapshot = Current.read_for_keepers_dir ~keepers_dir ~keeper_id:target.keeper in
  let* _, authz = admit () in
  let* snapshot = Result.map_error (fun _ -> Shared.Current_memory_refused Renderer.Memory_unavailable) snapshot in
  match snapshot with
  | None | Some { facts = []; _ } -> Ok None
  | Some snapshot ->
    let claims = List.map (fun (fact : Keeper_memory_os_types.fact) -> fact.claim) snapshot.facts
      |> List.sort_uniq String.compare in
    let* equipment = Candle_equipment.read_persisted ~now:Time_compat.now ~base_path ~keeper:target.keeper
      |> Result.map_error (fun _ -> Shared.Scene_equipment_unavailable) in
    let generator = generator_identity ~base_path ~keeper:target.keeper authz in
    let strings xs = `List (List.map (fun s -> `String s) xs) in
    let scene_claims = strings claims in
    let canonical = `List [`String "keeper-memory-scenes/v1"; `String target.keeper;
      `String (Scene.to_string target.scene); scene_claims; Keeper_portrait_equipment.to_json equipment;
      Option.fold ~none:`Null ~some:strings generator] in
    let revision = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string canonical))) in
    let* _ = admit () in
    Ok (Some { revision; claim = Yojson.Safe.to_string scene_claims; equipment; generator })

let descriptor reqd state revision =
  let fields = match revision with None -> [] | Some r -> ["revision", `String r] in
  Shared.respond reqd ~status:`OK (`Assoc (("state", `String state) :: fields))

let with_source reqd read use =
  match read () with Ok value -> use value | Error e -> Shared.source_error reqd e

let require_current read revision () =
  let* source = read () in
  match source with
  | Some source when String.equal source.revision revision -> Ok source
  | Some _ | None -> Error Shared.Scene_changed

let with_store reqd ~base_path target revision use =
  match Store.scene_scope ~base_path ~keeper:target.keeper ~revision with
  | Error e -> Shared.store_error reqd e
  | Ok (store, version_id) -> use store version_id

let handle_get ~reauthorize state reqd target =
  let config = Mcp_server.workspace_config state in
  let read () = current ~config ~reauthorize target in
  with_source reqd read (fun source ->
    match target.view, source with
    | Scene, None -> descriptor reqd "empty" None
    | Image _, None -> Shared.source_error reqd Shared.Scene_changed
    | Image requested, Some { revision; _ } when not (String.equal requested revision) ->
      Shared.source_error reqd Shared.Scene_changed
    | (Scene | Image _), Some source ->
      let revision = source.revision in
      let with_current run = with_source reqd (require_current read revision) (fun _ -> run ()) in
      with_store reqd ~base_path:config.base_path target revision (fun store version_id ->
        match target.view with
        | Scene ->
          let state = Store.generation_status store ~version_id in
          with_current (fun () ->
            match state with
            | Error e -> Shared.store_error reqd e
            | Ok status ->
              let state = match status with
                | Store.Completed _ -> "ready"
                | Store.Available () | Store.Outcome_unknown when
                    Shared.in_progress (config.base_path, target.keeper, revision, version_id) -> "in_progress"
                | Store.Available () -> "missing"
                | Store.Outcome_unknown -> "outcome_unknown" in
              descriptor reqd state (Some revision))
        | Image _ ->
          match Store.image store ~version_id with
          | Error e -> with_current (fun () -> Shared.store_error reqd e)
          | Ok (mime_type, bytes) -> Keeper_scene_image_response.send ~with_current reqd ~mime_type ~bytes))

let handle_post ?render ~reauthorize state reqd target body =
  let config = Mcp_server.workspace_config state in
  match target.view with
  | Image _ -> Shared.error reqd `Method_not_allowed "method_not_allowed"
  | Scene ->
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> Shared.error reqd `Bad_request "invalid_json"
    | json ->
      match Workspace.validate_expected_workspace ~config json with
      | Error Workspace.Invalid_workspace_precondition -> Shared.error reqd `Bad_request "invalid_workspace_precondition"
      | Error Workspace.Workspace_precondition_failed -> Shared.error reqd `Conflict "workspace_precondition_failed"
      | Ok (`Assoc ["revision", `String revision]) when Store.is_scene_revision revision ->
        let read () = current ~config ~reauthorize target in
        let read_source = require_current read revision in
        with_source reqd read_source (fun source ->
          with_store reqd ~base_path:config.base_path target revision (fun store version_id ->
            let configured ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () =
              let check_inputs id equipment =
                if source.generator = Some id && equipment = source.equipment then Ok ()
                else Error Shared.Scene_changed in
              Renderer.render_postcard ~scene:target.scene ~check_inputs ?net:state.Mcp_server.net
                ?clock:state.clock ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () in
            let current () = Result.map (fun s -> s.claim) (read_source ()) in
            let completed = function
              | Ok _ -> descriptor reqd "ready" (Some revision)
              | Error e -> Shared.store_error reqd e in
            Shared.generate ~render:(Option.value render ~default:configured) ~reauthorize
              ~base_path:config.base_path ~keeper:target.keeper ~source_id:revision
              ~current ~completed reqd store version_id))
      | Ok _ -> Shared.error reqd `Bad_request "invalid_revision"
