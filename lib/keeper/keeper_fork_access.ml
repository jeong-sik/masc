module Meta = Keeper_meta_contract

type t =
  { meta : Meta.keeper_meta
  ; profile : Keeper_types_profile.keeper_profile_defaults
  ; lane : Keeper_lane.Id.t
  ; same_owner : unit -> bool
  ; trace : string
  ; route : string
  ; basis : string option
  }

let ( let* ) = Result.bind

let one_destination channels =
  let module C = Keeper_continuation_channel in
  match channels with
  | [] -> true
  | None :: rest -> List.for_all Option.is_none rest
  | Some first :: rest ->
    C.is_routable first && List.for_all (Option.exists (C.same_route first)) rest
;;

let operator keeper =
  match Runtime_account_access.engine_keeper_admission keeper with
  | Registered_operator_keeper -> true
  | Owner_disabled _ | Active_person_keeper _ | Unregistered_keeper | Authz_uncertain -> false
;;

let fork_route ~keeper =
  if operator keeper then Keeper_isolated_runtime.fork_route ~keeper_name:keeper else None
;;

let can_fork ~keeper = Option.is_some (fork_route ~keeper)

let check_entry (entry : Keeper_registry.registry_entry) =
  match entry with
  | {phase=Running; meta; fiber_stop; _}
    when not (Atomic.get fiber_stop || Keeper_registry.lane_has_exited entry) ->
    let state = Keeper_lifecycle_admission.state ~paused:meta.paused ~latched_reason:meta.latched_reason in
    (match Keeper_lifecycle_admission.admit_autonomous state with
     | Autonomous_admitted -> Ok ()
     | Autonomous_denied why -> Error (Keeper_lifecycle_admission.autonomous_denial_to_wire why))
  | {phase=(Running | Offline | Draining | Paused | Stopped | Crashed | Restarting); _} ->
    Error "Keeper owner absent, inactive or changing"
;;

let observe_owner ~base_path ~keeper =
  let* () = if operator keeper then Ok () else Error "fork requires an active operator Keeper" in
  let* entry, refresh = Keeper_registry.observe_current_owner ~base_path keeper
      |> Option.to_result ~none:"Keeper owner absent or changing" in
  let base_path = Keeper_registry.Registry_base_path.of_entry entry in
  let* () = check_entry entry in
  let same_owner () =
    Option.exists (fun live -> Result.is_ok (check_entry live)) (refresh ())
    && Result.is_ok (Keeper_lifecycle_reservation.authorize_for_base_path
         ~base_path ~keeper_name:keeper ()) in
  if same_owner () then Ok (entry, same_owner) else Error "Keeper is changing roles"
;;

let current_entry ~base_path ~keeper =
  Result.map fst (observe_owner ~base_path ~keeper)
;;

let active ~base_path ~keeper =
  let* entry = current_entry ~base_path ~keeper in
  Ok entry.meta
;;

let trace (meta : Meta.keeper_meta) = Keeper_id.Trace_id.to_string meta.runtime.trace_id

let current_trace ~base_path ~keeper =
  active ~base_path ~keeper |> Result.map trace
;;

let profile_for_entry ~base_path ~keeper =
  let* profile = Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path keeper |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string in
  let* entry,same_owner = observe_owner ~base_path ~keeper in
  let* meta = Meta.effective_meta_of_profile_defaults profile entry.meta in
  if Keeper_masc_tools.is_full (Meta.masc_tools meta) then Ok (meta, profile, Keeper_lane.id entry.lane, same_owner)
  else Error "Keeper tools disabled"
;;

let current_profile ~base_path ~keeper =
  let* meta,profile,_,_ = profile_for_entry ~base_path ~keeper in
  Ok (meta,profile)
;;

let capture_with ~base_path ~keeper ~include_basis =
  let* meta, profile, lane, same_owner = profile_for_entry ~base_path ~keeper in
  let* route = fork_route ~keeper
    |> Option.to_result ~none:"no assigned model is loaded, or the Keeper is not the operator's" in
  let basis = if include_basis then Keeper_execution_basis.capture ~base_path ~keeper_name:keeper else None in
  if same_owner () then Ok {meta;profile;lane;same_owner;trace=trace meta;route;basis}
  else Error "lifecycle changed while capturing the Keeper"
;;

let capture ~base_path ~keeper = capture_with ~base_path ~keeper ~include_basis:true

let scoped host =
  Option.is_some host.meta.keeper_id && Keeper_lifecycle_gate_env.enabled Reactive host.meta
;;

let offer_dialogue ~base_path ~keeper ~address ~source ~message =
  match Keeper_fork_installation.find ~base_path with
  | None -> Ok None
  | Some runner ->
    (* Without a branch the message stays an ordinary turn, as for an idle Keeper. *)
    match capture_with ~base_path ~keeper ~include_basis:false with
    | Ok host when scoped host ->
      Keeper_fork_admission.offer ~runner ~current:host.same_owner ~meta:host.meta
        ~route:host.route ~address ~source ~message |> Result.map Option.some
    | Error _ | Ok _ -> Ok None
;;

let recheck ~base_path (snapshot : Keeper_fork.input) =
  let keeper = snapshot.keeper in
  let include_basis = match snapshot.source with
    | Dialogue _ -> false
    | Panel _ | Panel_delivery _ | Thought _ -> true in
  let* live = capture_with ~base_path ~keeper ~include_basis in
  if not (String.equal live.trace snapshot.trace) then Error "Keeper lifetime changed"
  else if not (String.equal live.route snapshot.route) then Error "Keeper assignment changed"
  else if not (String.equal live.meta.instructions snapshot.persona) then Error "Keeper profile changed"
  else
    match snapshot.source with
    | Thought _ -> Ok live
    | Dialogue d ->
      if Option.exists (fun uid -> String.equal (Keeper_id.Uid.to_string uid) d.uid)
           live.meta.keeper_id && scoped live
      then Ok live else Error "Keeper identity or reactions changed"
    | Panel _ | Panel_delivery _ when scoped live -> Ok live
    | Panel _ | Panel_delivery _ -> Error "Keeper identity or reactions changed"
;;

let input host ~parent ~subject ~context ~source : Keeper_fork.input =
  { keeper=host.meta.name; trace=host.trace; route=host.route; persona=host.meta.instructions
  ; task=Option.map Keeper_id.Task_id.to_string host.meta.current_task_id
  ; parent; subject; context; source; basis=host.basis }
;;
