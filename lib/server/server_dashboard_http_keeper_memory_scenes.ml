module Scene = Keeper_portrait_scene
module Current = Keeper_memory_os_current
module Store = Keeper_memory_postcard_store
module Renderer = Keeper_generate_image
module Shared = Server_keeper_memory_illustration

let ( let* ) = Result.bind

type view = Scene | Image of Agent_core_sha256.t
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
       | Some scene, [rev; "image"] ->
         Agent_core_sha256.of_hex rev |> Result.to_option
         |> Option.map (fun revision -> { keeper = Uri.pct_decode name; scene; view = Image revision })
       | _ -> None)
    | _ -> None

type moment = { millis : int; local_time : string; next_quarter : int }

let quarter_minutes = 15
let quarter_ms = quarter_minutes * 60 * 1000

let millis_now now = int_of_float (Float.floor (now () *. 1000.))

let moment_of_request ~now reqd =
  let at = millis_now now in
  let uri = Uri.of_string (Http_reqd.request reqd).Httpun.Request.target in
  let pins = List.filter_map (fun (key, values) ->
    if String.equal key "moment" then Some values else None) (Uri.query uri) in
  let millis = match pins with
    | [] -> Some at
    | [[raw]] ->
      Option.bind (int_of_string_opt raw) (fun n ->
        if n >= 0 && n <= at && String.equal raw (string_of_int n) then Some n else None)
    | _ -> None in
  Option.bind millis (fun millis ->
    let sec = millis / 1000 in
    let tm = Unix.localtime (float_of_int sec) in
    let civil = (tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday),
                ((tm.tm_hour, tm.tm_min, tm.tm_sec), 0) in
    (* Reinterpret the local wall time in UTC to obtain the offset at the
       pinned instant, including historical daylight-saving transitions. *)
    Option.map (fun as_utc ->
      let tz_offset_s = int_of_float (Ptime.to_float_s as_utc) - sec in
      let day_ms = 86_400_000 in
      let instant = Ptime.v (millis / day_ms, Int64.mul (Int64.of_int (millis mod day_ms)) 1_000_000_000L) in
      let local_time = Ptime.to_rfc3339 ~frac_s:3 ~tz_offset_s instant in
      let until_quarter = ((quarter_minutes - tm.tm_min mod quarter_minutes) * 60 - tm.tm_sec) * 1000 - millis mod 1000 in
      { millis; local_time; next_quarter = millis + until_quarter }) (Ptime.of_date_time civil))

let with_moment ~now reqd run =
  match moment_of_request ~now reqd with
  | None -> Shared.error reqd `Bad_request "invalid_scene_moment"
  | Some moment -> run moment

type source =
  { revision : Agent_core_sha256.t
  ; source_revision : Agent_core_sha256.t
  ; claim : string
  ; equipment : Keeper_portrait_look.equipment
  ; generator : string list
  }

(* Memory and runtime configuration use atomic replacements; the Candle ledger
   only appends. Compare their file versions across the yielding reads so a
   later admission cannot combine a withdrawn input with a newer snapshot. *)
let guard_file ~unavailable path =
  let observe () =
    match Unix.stat path with
    | stats -> Ok (Some (File_version_cache.version_of_stats stats))
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | exception Unix.Unix_error _ -> Error unavailable in
  let* before = observe () in
  Ok (fun () ->
    let* after = observe () in
    if Option.equal File_version_cache.same_version before after then Ok ()
    else Error Shared.Scene_changed)

let prepare_person_config ~base_path ~keeper (authz : Authz_state.t) =
  match Authz_keeper_state.engine_owner authz.keepers keeper with
  | None | Some Operator -> Ok (fun () -> Error Shared.Scene_changed)
  | Some (Person _) ->
    let* unchanged = guard_file ~unavailable:Shared.Scene_changed
      (Server_runtime_setup_actions.config_path ~base_path) in
    let config = Server_runtime_setup_actions.config ~base_path |> Result.to_option in
    Ok (fun () -> let* () = unchanged () in Ok config)

let generator_identity ~person_config ~keeper (authz : Authz_state.t) =
  match Authz_keeper_state.engine_owner authz.keepers keeper with
  | None -> Error (Shared.Scene_generator_unavailable `Operator)
  | Some Operator -> Renderer.operator_image_identity ()
    |> Option.to_result ~none:(Shared.Scene_generator_unavailable `Operator)
  | Some (Person (owner, keeper_id)) ->
    let* config = person_config () in
    Option.bind config (fun config ->
      Server_setup_account_login.person_image_identity ~config ~state:authz ~owner ~keeper_id)
    |> Option.to_result ~none:(Shared.Scene_generator_unavailable `Person)

let current ?(read_equipment = Candle_equipment.read_persisted ~now:Time_compat.now)
    ?(read_memories = Current.read_for_keepers_dir) ~config ~binding ~reauthorize ~moment target =
  let base_path = config.Workspace.base_path in
  let admit () = Result.map_error (fun e -> Shared.Keeper_access_refused e) (reauthorize ()) in
  let* _ = admit () in
  let same_table () =
    if Keeper_memory_writers.current ~base_path binding then Ok () else Error Shared.Scene_changed
  in
  let* () = same_table () in
  let keepers_dir = binding.keepers_dir in
  let unavailable = Shared.Current_memory_refused Renderer.Memory_unavailable in
  let* memory_unchanged = guard_file ~unavailable
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:target.keeper) in
  let with_memories use =
    let* () = same_table () in
    let snapshot = read_memories ~keepers_dir ~keeper_id:target.keeper in
    let* _, authz = admit () in
    let* () = memory_unchanged () in
    let* () = same_table () in
    let* snapshot = Result.map_error (fun _ -> unavailable) snapshot in
    match snapshot with
    | None | Some { Current.facts = []; _ } -> Ok None
    | Some snapshot -> use authz snapshot
  in
  with_memories @@ fun authz _ ->
    let* person_config = prepare_person_config ~base_path ~keeper:target.keeper authz in
    let* _, authz = admit () in
    let* _ = generator_identity ~person_config ~keeper:target.keeper authz in
    let* equipment_unchanged = guard_file ~unavailable:Shared.Scene_equipment_unavailable
      (Candle_ledger.path ~base_path) in
    let* equipment = read_equipment ~base_path ~keeper:target.keeper
      |> Result.map_error (fun _ -> Shared.Scene_equipment_unavailable) in
    let* _ = admit () in
    with_memories @@ fun authz snapshot ->
      let* () = equipment_unchanged () in
      let* generator = generator_identity ~person_config ~keeper:target.keeper authz in
      let claims = List.map (fun (fact : Keeper_memory_os_types.fact) -> fact.claim) snapshot.facts
        |> List.sort_uniq String.compare in
      let strings xs = `List (List.map (fun s -> `String s) xs) in
      let scene_claims = strings claims in
      let canonical = `List [`String "keeper-memory-scenes/v1"; `String target.keeper;
        `String (Scene.to_string target.scene); scene_claims; Keeper_portrait_equipment.to_json equipment;
        strings generator] in
      let digest json = Agent_core_sha256.digest_string (Yojson.Safe.to_string json) in
      let source_revision = digest canonical in
      let revision = digest (`List [`String "keeper-memory-moment/v1";
                                    `String (Agent_core_sha256.to_hex source_revision);
                                    `String moment.local_time]) in
      let claim = Yojson.Safe.to_string
        (`Assoc ["local_time", `String moment.local_time; "memories", scene_claims]) in
      let* () = same_table () in
      Ok (Some { revision; source_revision; claim; equipment; generator })

let descriptor ~now ~moment reqd state source =
  let remaining_ms = Int.max 0 (Int.min quarter_ms (moment.next_quarter - millis_now now)) in
  Shared.respond reqd ~status:`OK
    (`Assoc ["state", `String state; "revision", `String (Agent_core_sha256.to_hex source.revision);
             "source_revision", `String (Agent_core_sha256.to_hex source.source_revision);
             "moment", `Int moment.millis;
             "refresh_after_ms", `Int remaining_ms])

let with_source reqd read use =
  match read () with Ok value -> use value | Error e -> Shared.source_error reqd e

let require_current read revision () =
  let* source = read () in
  match source with
  | Some source when Agent_core_sha256.equal source.revision revision -> Ok source
  | Some _ | None -> Error Shared.Scene_changed

let with_store reqd ~base_path target revision use =
  match Store.scene_scope ~base_path ~keeper:target.keeper ~revision with
  | Error e -> Shared.store_error reqd e
  | Ok (store, version_id) -> use store version_id

let handle_get ?(now = Time_compat.now) ?read_memories ?read_equipment ~reauthorize state reqd target =
  with_moment ~now reqd @@ fun moment ->
  let config = Mcp_server.workspace_config state in
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  let read () = current ?read_equipment ?read_memories ~config ~binding ~reauthorize ~moment target in
  with_source reqd read (fun source ->
    match target.view, source with
    | Scene, None -> Shared.respond reqd ~status:`OK (`Assoc ["state", `String "empty"])
    | Image _, None -> Shared.source_error reqd Shared.Scene_changed
    | Image requested, Some { revision; _ } when not (Agent_core_sha256.equal requested revision) ->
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
                    Shared.in_progress
                      (config.base_path, target.keeper, Agent_core_sha256.to_hex revision, version_id) -> "in_progress"
                | Store.Available () -> "missing"
                | Store.Outcome_unknown -> "outcome_unknown" in
              descriptor ~now ~moment reqd state source)
        | Image _ ->
          match Store.image store ~version_id with
          | Error e -> with_current (fun () -> Shared.store_error reqd e)
          | Ok (mime_type, bytes) -> Keeper_scene_image_response.send ~with_current reqd ~mime_type ~bytes))

let requested_revision = function
  | `Assoc ["revision", `String revision] -> Result.to_option (Agent_core_sha256.of_hex revision)
  | _ -> None

let handle_post ?(now = Time_compat.now) ?render ~reauthorize state reqd target body =
  with_moment ~now reqd @@ fun moment ->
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
      | Ok request ->
      match requested_revision request with
      | None -> Shared.error reqd `Bad_request "invalid_revision"
      | Some revision ->
        let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
        let read () = current ~config ~binding ~reauthorize ~moment target in
        let read_source = require_current read revision in
        with_source reqd read_source (fun source ->
          with_store reqd ~base_path:config.base_path target revision (fun store version_id ->
            let configured ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () =
              let check_inputs id equipment =
                if source.generator = id && equipment = source.equipment then Ok ()
                else Error Shared.Scene_changed in
              Renderer.render_postcard ~scene:target.scene ~check_inputs ?net:state.Mcp_server.net
                ?clock:state.clock ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () in
            let current () = Result.map (fun s -> s.claim) (read_source ()) in
            let completed = function
              | Ok _ -> descriptor ~now ~moment reqd "ready" source
              | Error e -> Shared.store_error reqd e in
            Shared.generate ~kind:`Scene ~render:(Option.value render ~default:configured) ~reauthorize
              ~base_path:config.base_path ~keeper:target.keeper ~binding
              ~source_id:(Agent_core_sha256.to_hex revision) ~current ~completed reqd store version_id))
