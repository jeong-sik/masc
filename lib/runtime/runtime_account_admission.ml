open Runtime_schema

type fault = Runtime_account_fault.t

type at_fault =
  { provider : provider
  ; fault : fault
  ; called : bool
  }

let by_provider_id { provider; fault; called = _ } = provider.id, fault

(* The registry of the jobs reads the address of a runtime it can bind and of no
   other, so an account that could do no job is not at fault for its address. *)
let fault_of (runtime : Runtime_instance.t) : fault option =
  match Runtime_instance.unread runtime, runtime.execution with
  | Some unread, _ -> Some (Unread unread)
  | None, Runtime_execution.Agent_core sealed ->
    (match Runtime_step_fitness.answer_form_unknown runtime with
     | Some (_ : Runtime_config_error.unfit) -> None
     | None ->
       Agent_core.Exact_output.binding_address_error
         (Runtime_account_access.api_declaration sealed)
       |> Option.map (fun error : fault -> Address error))
  | None, (Claude_code _ | Codex_app_server _ | Acp _) -> None
;;

let same_account (left : provider) (right : provider) = String.equal left.id right.id

(* An order is called whether or not a Keeper is on it. A route that names an
   order names no runtime, also when a runtime has the same id. *)
let called_ids ~fusion_seats (config : config) =
  let is_order id =
    List.exists (fun (lane : lane_decl) -> String.equal lane.id id) config.lane_decls
  in
  let routes =
    List.map snd config.keeper_assignments
    @ Option.to_list config.default_runtime_id
    @ Option.to_list config.spare_lane_id
    @ List.map (fun (_, _, route) -> String.trim route) fusion_seats
  in
  List.concat_map lane_runtime_ids config.lane_decls
  @ List.filter (fun route -> not (is_order route)) routes
  @ List.filter_map (runtime_of_seat config.media) all_of_media_seat
  @ List.concat_map
      (fun (job : exact_output_lane_decl) -> if job.enabled then job.slot_ids else [])
      config.exact_output_lane_decls
;;

let first_faults runtimes =
  List.fold_left
    (fun found (runtime : Runtime_instance.t) ->
       if List.exists (fun (known, (_ : fault)) -> same_account known runtime.provider) found
       then found
       else (
         match fault_of runtime with
         | None -> found
         | Some fault -> (runtime.provider, fault) :: found))
    []
    runtimes
  |> List.rev
;;

let faults ~fusion_seats config runtimes =
  match first_faults runtimes with
  | [] -> []
  | _ :: _ as found ->
    let called_ids = called_ids ~fusion_seats:(fusion_seats ()) config in
    let is_called provider =
      List.exists
        (fun (runtime : Runtime_instance.t) ->
           same_account provider runtime.provider && List.mem runtime.id called_ids)
        runtimes
    in
    List.map (fun (provider, fault) -> { provider; fault; called = is_called provider }) found
;;

let left_out faults (runtime : Runtime_instance.t) : Runtime_config_error.drop_reason option =
  match Runtime_instance.unread runtime with
  | None -> None
  | Some why ->
    let is_called =
      List.exists
        (fun { provider; called; fault = _ } -> called && same_account provider runtime.provider)
        faults
    in
    if is_called && Option.is_some (Runtime_instance.resolve_max_context_of_runtime runtime)
    then None
    else Some (Account_unread why)
;;

(* Whether the words the fault comes from are the same in both. *)
let written_alike before after =
  let before_provider = before.provider
  and after_provider = after.provider in
  match before.fault, after.fault with
  | Unread (Key_file _), Unread (Key_file _) ->
    Option.equal equal_credential before_provider.credentials after_provider.credentials
  | Unread (Home_config _), Unread (Home_config _) ->
    Option.equal String.equal before_provider.account_home after_provider.account_home
  | Address _, Address _ ->
    equal_transport before_provider.transport after_provider.transport
    && Option.equal String.equal before_provider.request_path after_provider.request_path
  | Unread (Key_file _), (Unread (Home_config _) | Address _)
  | Unread (Home_config _), (Unread (Key_file _) | Address _)
  | Address _, Unread (Key_file _ | Home_config _) -> false
;;

let added ~on_disk faults =
  match List.filter (fun { called; provider = _; fault = _ } -> called) faults with
  | [] -> []
  | _ :: _ as called ->
    let on_disk = on_disk () in
    let is_there after =
      List.exists
        (fun before ->
           before.called
           && same_account before.provider after.provider
           && written_alike before after)
        on_disk
    in
    List.filter (fun after -> not (is_there after)) called
;;
