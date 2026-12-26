type here =
  | Official_client of string
  | Not_an_operators_keeper

type place =
  | In_the_server of here
  | In_a_process_of_its_own

let first_official_client ~keeper_name =
  let candidates =
    match Runtime.runtime_id_for_keeper keeper_name with
    | None -> []
    | Some route ->
      (match Runtime.resolve_assignment_for_keeper ~keeper_name route with
       | `Missing -> []
       | `Lane lane ->
         Runtime.lane_walk ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) lane
         |> Runtime_lane.walk_ids)
  in
  List.find_opt
    (fun id ->
       match Runtime.get_runtime_by_id id with
       | None -> false
       | Some (runtime : Runtime_instance.t) ->
         (match Runtime_execution.checkpoint_owner runtime.execution with
          | Official_client -> true
          | Masc_agent_core -> false))
    candidates
;;

let place_of ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain ->
    In_the_server Not_an_operators_keeper
  | Registered_operator_keeper ->
    (match first_official_client ~keeper_name with
     | Some runtime_id -> In_the_server (Official_client runtime_id)
     | None -> In_a_process_of_its_own)
;;

type acceptance =
  { existing : bool
  ; queued_count : int
  }

type _ command =
  | Submit_operation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }
      -> acceptance command
  | Submit_interactive_operation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      ; intent : Keeper_turn_slot.interactive_intent
      }
      -> (acceptance * Keeper_turn_slot.interactive_receipt) command
  | Edit_queued_operation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; input : Yojson.Safe.t
      }
      -> unit command
  | Move_queued_operation_to_end : Keeper_chat_operation.Operation_id.t -> unit command
  | Cancel_queued_operation : Keeper_chat_operation.Operation_id.t -> unit command
  | Retry_direct_preparation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; expected_revision : int64
      ; execution_digest : string
      }
      -> unit command
  | Run_next_operation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; priority_predecessors : Keeper_chat_operation.Operation_id.t list
      ; interrupt_token : Keeper_interrupt_token.t option
      }
      -> Keeper_turn_slot.run_next_result command
  | Pause_observed_turn : Keeper_interrupt_token.t -> (Keeper_turn_slot.pause_result * string) command
  | Pause_running_operation :
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; expected_control_token : string option
      }
      -> (Keeper_turn_slot.pause_result * string) command
  | Interrupt_current_turn : Keeper_registry_types.exact_turn_interrupt_result command
  | Take_tool_results : (unit, string) result command
  | Wake_operation_drain : unit command
  | Apply_meta : Keeper_owner_reducer.meta_command -> [ `Kept | `Removed ] command

type refusal =
  | Rejected of Keeper_owner_error.error
  | Not_taken of string
  | Ended_without_it
      (** The process ended for good and had not done it. The Owner in the
          server is asked, once it has the Keeper back. *)

type observation =
  { phase : Keeper_state_machine.phase
  ; conditions : Keeper_state_machine.conditions
  ; turn_in_flight : Keeper_turn_slot.turn_in_flight option
  ; operations : Keeper_operation_inventory.operation_projection
  ; chat_control_token : string
  ; meta_write_unsettled : bool
  }

type ending =
  | Ended
  | Place_changed
  | Rests_until of unit Eio.Promise.t list

type t =
  { command : 'a. 'a command -> ('a, refusal) result
  ; rest :
      defer_to_chat:bool
      -> over:unit Eio.Promise.t
      -> (Keeper_turn_slot.autonomous_block, refusal) result
  ; deliver_stimulus : Keeper_stimulus_delivery.t
  ; wake : unit -> unit
  ; observation : unit -> observation option
  ; start : unit -> unit
  ; end_ : unit -> unit
  ; await : unit -> ending
  ; given_back : unit Eio.Promise.t
  ; give_back : unit Eio.Promise.u
  }

type host =
  { prepare :
      sw:Eio.Switch.t
      -> config:Workspace.config
      -> keeper_name:string
      -> observed:(observation -> unit)
      -> meta_committed:(unit -> unit)
      -> t
  ; is_running : base_path:string -> keeper_name:string -> bool
  ; end_all_but : keep:(string -> bool) -> unit
  }

type role =
  | Every_keeper
  | Server of host
  | Process_of of string

let role : role Atomic.t = Atomic.make Every_keeper
let install_host host = Atomic.set role (Server host)
let installed_host () =
  match Atomic.get role with
  | Server host -> Some host
  | Every_keeper | Process_of _ -> None
;;

let run_only keeper_name = Atomic.set role (Process_of keeper_name)

let runs_already ~base_path ~keeper_name =
  match Atomic.get role with
  | Every_keeper | Process_of _ -> false
  | Server host -> host.is_running ~base_path ~keeper_name
;;

let host_for ~keeper_name =
  match Atomic.get role with
  | Every_keeper | Process_of _ -> None
  | Server host ->
    (match place_of ~keeper_name with
     | In_a_process_of_its_own -> Some host
     | In_the_server (Official_client _ | Not_an_operators_keeper) -> None)
;;

module Names = Map.Make (String)

let running : t Names.t Atomic.t = Atomic.make Names.empty
let key ~base_path ~keeper_name = Keeper_registry_types.registry_key ~base_path keeper_name
let find ~base_path ~keeper_name = Names.find_opt (key ~base_path ~keeper_name) (Atomic.get running)

let is_here ~base_path ~keeper_name =
  match Atomic.get role with
  | Every_keeper -> true
  | Process_of own -> String.equal own keeper_name
  | Server host ->
    Option.is_none (find ~base_path ~keeper_name)
    && not (host.is_running ~base_path ~keeper_name)
;;

let find_for_base_path ~base_path ~keeper_name =
  Names.find_opt
    (Keeper_registry_types.registry_key_for_base_path ~base_path keeper_name)
    (Atomic.get running)
;;

let holds_keeper process ~base_path ~keeper_name =
  Lockfree_atomic.update running (Names.add (key ~base_path ~keeper_name) process);
  Keeper_stimulus_delivery.hold ~base_path ~keeper_name (fun admission stimulus ->
    match process.deliver_stimulus admission stimulus with
    | Some _ as answered -> answered
    | None ->
      Eio.Promise.await process.given_back;
      None)
;;

let gave_keeper_back process ~base_path ~keeper_name =
  Keeper_stimulus_delivery.release ~base_path ~keeper_name;
  Lockfree_atomic.update running (Names.remove (key ~base_path ~keeper_name));
  ignore (Eio.Promise.try_resolve process.give_back () : bool)
;;
