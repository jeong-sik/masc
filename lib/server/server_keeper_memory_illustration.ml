module Http = Http_server_eio
module Renderer = Keeper_generate_image
module Auth = Server_auth_gate_wrappers
module Store = Keeper_memory_postcard_store

let headers =
  [ "cache-control", "no-store"; "referrer-policy", "no-referrer"; "x-content-type-options", "nosniff" ]

let respond reqd ~status json =
  Http.Response.bytes ~status ~headers ~content_type:"application/json; charset=utf-8"
    (Yojson.Safe.to_string json) reqd

let error reqd status code = respond reqd ~status (`Assoc [ "error", `String code ])

let store_error reqd = function
  | Store.Invalid_id -> error reqd `Bad_request "invalid_id"
  | Store.Missing_version -> error reqd `Not_found "version_not_found"
  | Store.Scene_retired -> error reqd `Gone "scene_moment_retired"
  | Store.Store_failure -> error reqd `Internal_server_error "postcard_store_unavailable"

let memory_error reqd = function
  | Renderer.Memory_unavailable -> error reqd `Internal_server_error "memory_unavailable"
  | Renderer.Memory_not_found -> error reqd `Not_found "memory_not_found"

type claim_refusal =
  | Keeper_access_refused of Auth.keeper_access_refusal
  | Current_memory_refused of Renderer.postcard_memory_error
  | Scene_changed
  | Scene_equipment_unavailable
  | Scene_generator_unavailable of [ `Operator | `Person ]

type reauthorize = unit ->
  (Auth_gate.authenticated * Authz_state.t, Auth.keeper_access_refusal) result

type renderer =
  authority:Keeper_generate_image.postcard_authority -> base_path:string -> keeper:string ->
  reserve_dispatch:(unit -> (unit, Renderer.postcard_dispatch_error) result) ->
  read_claim:(unit -> (string, claim_refusal) result) -> unit ->
  (string * string, claim_refusal Renderer.postcard_error) result

(* The in-process marker distinguishes a concurrent request from a
   durable reservation left by an interrupted request. *)
let generating = Hashtbl.create 4
let generating_lock = Mutex.create ()

let in_progress key = Mutex.protect generating_lock (fun () -> Hashtbl.mem generating key)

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
          (Server_setup_account_login.Recorded runtime_id)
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

let generator_unavailable reqd = function
  | `Operator -> error reqd `Service_unavailable "generator_unavailable"
  | `Person -> error reqd `Service_unavailable "personal_generator_unavailable"

let source_error reqd = function
  | Keeper_access_refused reason -> Auth.respond_keeper_access_refusal reqd reason
  | Current_memory_refused reason -> memory_error reqd reason
  | Scene_generator_unavailable owner -> generator_unavailable reqd owner
  | Scene_changed -> error reqd `Conflict "scene_changed"
  | Scene_equipment_unavailable -> error reqd `Service_unavailable "equipment_unavailable"

let with_source reqd current use =
  match current () with
  | Error reason -> source_error reqd reason
  | Ok value -> use value

let generate ~kind ~render ~reauthorize ~base_path ~keeper ~binding ~source_id ~current ~completed reqd store version_id =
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
    let read = current () in
    let* () = authorize_claim () in
    if Keeper_memory_writers.current ~base_path binding then read
    else
      match kind with
      | `Scene -> Error Scene_changed
      | `Postcard -> Error (Current_memory_refused Renderer.Memory_unavailable)
  in
  let read_claim = checked_fact in
  let with_checked_fact use = with_source reqd checked_fact (fun _ -> use ()) in
  let unavailable_before_dispatch owner =
    match kind with
    | `Postcard -> release_then (fun () -> generator_unavailable reqd owner)
    | `Scene ->
      let released = release_before_dispatch () in
      with_checked_fact (fun () ->
        match released with
        | Error reason -> store_error reqd reason
        | Ok () -> error reqd `Service_unavailable "generator_temporarily_unavailable")
  in
  let draw caller authz =
    match
      render_for_owner ~render ~base_path ~keeper ~reserve_dispatch ~read_claim
        caller authz
    with
    | Error Not_permitted -> error reqd `Forbidden "generation_not_permitted"
    | Error Personal_generator_unavailable -> unavailable_before_dispatch `Person
    | Error Provider_account_busy -> error reqd `Conflict "provider_account_busy"
    | Error (Render_failed (Renderer.Generator_unavailable | Renderer.Provider_not_dispatched)) ->
      unavailable_before_dispatch `Operator
    | Error (Render_failed Renderer.Equipment_unavailable) -> error reqd `Service_unavailable "equipment_unavailable"
    | Error (Render_failed Renderer.Generation_failed) -> outcome_unknown reqd
    | Error (Render_failed Renderer.Invalid_image) -> error reqd `Bad_gateway "invalid_generated_image"
    | Error (Render_failed (Renderer.Memory_read_refused (Keeper_access_refused _ as reason))) ->
      ignore (release_before_dispatch () : (unit, Store.error) result);
      source_error reqd reason
    | Error (Render_failed (Renderer.Memory_read_refused
                       ((Current_memory_refused _ | Scene_changed | Scene_equipment_unavailable | Scene_generator_unavailable _) as reason))) ->
      release_then (fun () -> source_error reqd reason)
    | Error (Render_failed (Renderer.Dispatch_refused Renderer.Edition_already_completed)) ->
      let gallery = Store.list store in
      with_checked_fact (fun () -> completed gallery)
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
          with_checked_fact (fun () -> completed gallery))
  in
  with_generation (base_path, keeper, source_id, version_id) reqd (fun () ->
    with_source reqd current (fun _ ->
      with_authorized reqd reauthorize (fun caller authz ->
        match Store.generation_status store ~version_id with
        | Error reason -> store_error reqd reason
        | Ok (Store.Completed gallery) ->
          with_checked_fact (fun () -> completed (Ok gallery))
        | Ok Store.Outcome_unknown -> with_checked_fact (fun () -> outcome_unknown reqd)
        | Ok (Store.Available ()) -> draw caller authz)))
