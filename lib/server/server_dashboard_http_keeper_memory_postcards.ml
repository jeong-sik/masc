module Http = Http_server_eio
module Current = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Store = Keeper_memory_postcard_store
module Renderer = Keeper_generate_image
module Auth = Server_auth_gate_wrappers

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

let memory_error reqd = function
  | Renderer.Memory_unavailable -> error reqd `Internal_server_error "memory_unavailable"
  | Renderer.Memory_not_found -> error reqd `Not_found "memory_not_found"

let with_current ~keepers_dir reqd target use =
  match current_fact ~keepers_dir target with
  | Error reason -> memory_error reqd reason
  | Ok fact -> use fact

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

type claim_refusal =
  | Keeper_access_refused of Auth.keeper_access_refusal
  | Current_memory_refused of Renderer.postcard_memory_error

type renderer =
  authority:Keeper_generate_image.postcard_authority -> base_path:string -> keeper:string ->
  reserve_dispatch:(unit -> (unit, Renderer.postcard_dispatch_error) result) ->
  read_claim:(unit -> (string, claim_refusal) result) -> unit ->
  (string * string, claim_refusal Renderer.postcard_error) result

(* The in-process marker distinguishes a concurrent request from a
   durable reservation left by an interrupted request. *)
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

type provider_failure =
  | Not_permitted
  | Personal_generator_unavailable
  | Provider_account_busy
  | Render_failed of claim_refusal Renderer.postcard_error

let ( let* ) = Result.bind

(* Resolve the credential only for a fresh draw, using the latest admission
   for the original request. Keep the person's account call locked while its
   credential is loaded and used, as for a direct turn of this Keeper. *)
let render_for_owner ~render ~base_path ~keeper ~reserve_dispatch ~read_claim
    (caller : Auth_gate.authenticated) state =
  let render authority =
    render ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim ()
    |> Result.map_error (fun e -> Render_failed e)
  in
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper, caller.principal with
  | Some Authz_keeper_state.Operator, _ ->
    if Server_auth_context.is_admin_session caller then render Renderer.Operator
    else Error Not_permitted
  | Some (Authz_keeper_state.Person (owner, keeper_id)), Authz_types.Principal.Human user_id
    when Authz_types.User_id.equal user_id owner ->
    let* person =
      match Runtime_account_access.current_multi_account_zone (),
            Authz_principal_state.find_membership state.principals user_id with
      | Some (zone, _), Some membership ->
        Ok Server_setup_account_login.{ zone; user_id; namespace = membership.account_home_namespace }
      | _ -> Error Not_permitted
    in
    let* runtime_id, account =
      Server_preview_keeper_turn.assigned person keeper_id
      |> Result.map_error (fun _ -> Personal_generator_unavailable)
    in
    let id = Authz_types.Runtime_id.to_string runtime_id in
    let request = Runtime_account_access.Keeper_turn
      { owner; keeper_id; channel = Authz_types.Channel.Direct
      ; stored_scope = Authz_types.Authorization_scope.all; pat = caller.pat_binding; runtime_id = id } in
    let* () = Runtime_account_access.admit request |> Result.map_error (fun _ -> Not_permitted) in
    Runtime_account_call.one_call_of account ~busy:Provider_account_busy (fun in_call ->
      let* prepared =
        Server_setup_account_login.person_runtime in_call person ~base_path
          ~binding:(Runtime_account_runtime.Runtime id)
        |> Result.map_error (fun _ -> Personal_generator_unavailable)
      in
      match render (Renderer.Personal (request, prepared.runtime)) with
      | Error (Render_failed Renderer.Generator_unavailable) -> Error Personal_generator_unavailable
      | Error
          ( Render_failed
              ( Renderer.Generation_failed | Renderer.Invalid_image
              | Renderer.Equipment_unavailable | Renderer.Memory_read_refused _
              | Renderer.Dispatch_refused _ | Renderer.Provider_not_dispatched )
          | Not_permitted | Personal_generator_unavailable | Provider_account_busy )
      | Ok _ as result -> result)
  | Some (Authz_keeper_state.Person _),
    (Authz_types.Principal.Human _ | Authz_types.Principal.Service _)
  | None, (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ->
    Error Not_permitted

let outcome_unknown reqd = error reqd `Conflict "generation_outcome_unknown"

let with_authorized reqd reauthorize use =
  match reauthorize () with
  | Error reason -> Auth.respond_keeper_access_refusal reqd reason
  | Ok (caller, state) -> use caller state

let generate ~render ~reauthorize ~base_path ~keepers_dir reqd target store version_id =
  let reservation = ref None in
  let reserve_dispatch () =
    match Store.reserve store ~version_id with
    | Ok (Store.Available owned) ->
      reservation := Some owned;
      Ok ()
    | Ok (Store.Completed _) -> Error Renderer.Edition_already_completed
    | Ok Store.Outcome_unknown -> Error Renderer.Outcome_unknown
    | Error _ -> Error Renderer.Reservation_unavailable
  in
  let release_before_dispatch () =
    match !reservation with
    | None -> Ok ()
    | Some owned -> Store.release_before_dispatch owned
  in
  let release_then respond =
    match release_before_dispatch () with
    | Ok () -> respond ()
    | Error reason -> store_error reqd reason
  in
  let authorize_claim () =
    reauthorize ()
    |> Result.map (fun _ -> ())
    |> Result.map_error (fun reason -> Keeper_access_refused reason)
  in
  let checked_fact () =
    let* () = authorize_claim () in
    let current = current_fact ~keepers_dir target in
    (* Reading the memory can yield. Check the published authorization a
       second time before disclosing either the claim or its absence. *)
    let* () = authorize_claim () in
    Result.map_error (fun reason -> Current_memory_refused reason) current
  in
  let read_claim () =
    Result.map (fun (fact : Types.fact) -> fact.claim) (checked_fact ())
  in
  let with_checked_fact use =
    match checked_fact () with
    | Ok _ -> use ()
    | Error (Keeper_access_refused reason) -> Auth.respond_keeper_access_refusal reqd reason
    | Error (Current_memory_refused reason) -> memory_error reqd reason
  in
  let draw caller authz =
    match
      render_for_owner ~render ~base_path ~keeper:target.keeper ~reserve_dispatch ~read_claim
        caller authz
    with
    | Error Not_permitted -> error reqd `Forbidden "generation_not_permitted"
    | Error Personal_generator_unavailable ->
      release_then (fun () -> error reqd `Service_unavailable "personal_generator_unavailable")
    | Error Provider_account_busy -> error reqd `Conflict "provider_account_busy"
    | Error (Render_failed Renderer.Generator_unavailable) ->
      release_then (fun () -> error reqd `Service_unavailable "generator_unavailable")
    | Error (Render_failed Renderer.Provider_not_dispatched) ->
      release_then (fun () -> error reqd `Service_unavailable "generator_unavailable")
    | Error (Render_failed Renderer.Equipment_unavailable) -> error reqd `Service_unavailable "equipment_unavailable"
    | Error (Render_failed Renderer.Generation_failed) -> outcome_unknown reqd
    | Error (Render_failed Renderer.Invalid_image) -> error reqd `Bad_gateway "invalid_generated_image"
    | Error (Render_failed (Renderer.Memory_read_refused (Current_memory_refused reason))) ->
      release_then (fun () -> memory_error reqd reason)
    | Error (Render_failed (Renderer.Memory_read_refused (Keeper_access_refused reason))) ->
      (* A failed release leaves the reservation on disk. Preserve the
         authorization refusal for a caller who can no longer read it. *)
      ignore (release_before_dispatch () : (unit, Store.error) result);
      Auth.respond_keeper_access_refusal reqd reason
    | Error (Render_failed (Renderer.Dispatch_refused Renderer.Edition_already_completed)) ->
      let gallery = Store.list store in
      with_checked_fact (fun () -> inventory reqd gallery)
    | Error (Render_failed (Renderer.Dispatch_refused Renderer.Outcome_unknown)) ->
      with_checked_fact (fun () -> outcome_unknown reqd)
    | Error (Render_failed (Renderer.Dispatch_refused Renderer.Reservation_unavailable)) ->
      store_error reqd Store.Store_failure
    | Ok (mime_type, bytes) ->
      with_checked_fact (fun () ->
        match !reservation with
        | None -> store_error reqd Store.Store_failure
        | Some owned ->
          let gallery = Store.complete owned ~mime_type ~bytes in
          with_checked_fact (fun () -> inventory reqd gallery))
  in
  with_generation (base_path, target.keeper, target.memory_id, version_id) reqd (fun () ->
    with_current ~keepers_dir reqd target (fun _ ->
      with_authorized reqd reauthorize (fun caller authz ->
        match Store.generation_status store ~version_id with
        | Error reason -> store_error reqd reason
        | Ok (Store.Completed gallery) ->
          with_checked_fact (fun () -> inventory reqd (Ok gallery))
        | Ok Store.Outcome_unknown -> with_checked_fact (fun () -> outcome_unknown reqd)
        | Ok (Store.Available ()) -> draw caller authz)))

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
       with_store config reqd target (fun store keepers_dir _ ->
        match target.view with
        | Selected -> inventory reqd (Store.select store ~version_id)
        | Image _ -> error reqd `Method_not_allowed "method_not_allowed"
        | Gallery ->
          let configured_renderer ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim () =
            Renderer.render_postcard ?net:state.Mcp_server.net ?clock:state.clock
              ~authority ~base_path ~keeper ~reserve_dispatch ~read_claim ()
          in
          let render = Option.value render ~default:configured_renderer in
          generate ~render ~reauthorize ~base_path:config.base_path ~keepers_dir
            reqd target store version_id))
    | Ok _ -> error reqd `Bad_request "invalid_version_id"
