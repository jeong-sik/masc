(** A Keeper that runs in a process of its own, as the rest of the server
    addresses it.

    Which Keepers do is the closed answer of {!place_of}. While such a process
    runs, it holds the Keeper: its Owner, its event queue and its turns. The
    server holds the Keeper before the process starts and after it ends, and the
    handover is {!Keeper_owner_registry.hand_over}. *)

type here =
  | Official_client of string
      (** The Runtime, among those the Keeper's turn may call, whose own client
          runs the turn. *)
  | Not_an_operators_keeper

type place =
  | In_the_server of here
  | In_a_process_of_its_own

val place_of : keeper_name:string -> place

type acceptance =
  { existing : bool
  ; queued_count : int
  }

(** What the Owner in the process is asked. An operation it changed is read
    from the Keeper's operation store. *)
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
      (** Queue what its outbox of Tool results holds for a new turn. *)
  | Wake_operation_drain : unit command
  | Apply_meta : Keeper_owner_reducer.meta_command -> [ `Kept | `Removed ] command

type refusal =
  | Rejected of Keeper_owner_error.error
  | Not_taken of string  (** Why no Owner had the command. *)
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
  | Ended  (** Nothing holds the Keeper any more. *)
  | Place_changed  (** Its process ended, and the Keeper runs in the server now. *)
  | Rests_until of unit Eio.Promise.t list
      (** Its process ended for work that the server does on an idle Keeper, and
          the next one starts when each of these is resolved. *)

type t =
  { command : 'a. 'a command -> ('a, refusal) result
      (** Waits for a process that starts. *)
  ; rest :
      defer_to_chat:bool
      -> over:unit Eio.Promise.t
      -> (Keeper_turn_slot.autonomous_block, refusal) result
      (** Ask an idle Keeper's process to end, and to start again when [over]
          is resolved. Answers what keeps it, or [Ended_without_it] when the
          process is ending. *)
  ; deliver_stimulus : Keeper_stimulus_delivery.t
  ; wake : unit -> unit
  ; observation : unit -> observation option
      (** What the process last said. [None] while none has said anything. *)
  ; start : unit -> unit
      (** Take over the process that runs, or start one, and start another when
          it ends by itself. *)
  ; end_ : unit -> unit
      (** Ask the process to end as a server that stops ends a Keeper. *)
  ; await : unit -> ending
  ; given_back : unit Eio.Promise.t
  ; give_back : unit Eio.Promise.u  (** {!gave_keeper_back} resolves it. *)
  }

type host =
  { prepare :
      sw:Eio.Switch.t
      -> config:Workspace.config
      -> keeper_name:string
      -> observed:(observation -> unit)
      -> meta_committed:(unit -> unit)
      -> t
      (** Starts nothing, and waits for a process that {!end_all_but} ends. [sw]
          is the server's: it is on as long as the server speaks to the process. *)
  ; is_running : base_path:string -> keeper_name:string -> bool
  ; end_all_but : keep:(string -> bool) -> unit
      (** Returns at once. The server takes each Keeper back when its process
          has ended. *)
  }

val install_host : host -> unit
(** The server installs it before any Keeper starts. A process that has none
    runs its Keepers itself. *)

val installed_host : unit -> host option

val run_only : string -> unit
(** This process is the one of that Keeper. *)

val is_here : base_path:string -> keeper_name:string -> bool
(** Whether this process is the one that holds the Keeper, and so the one that
    looks after what its turns left open. *)

val runs_already : base_path:string -> keeper_name:string -> bool
(** Whether a process holds the Keeper's lease, one that a server before this
    one started included. *)

val host_for : keeper_name:string -> host option
(** The host, when there is one and the Keeper's place is a process. *)

val find : base_path:string -> keeper_name:string -> t option
(** The process that holds the Keeper now. *)

val find_for_base_path :
  base_path:Keeper_registry_types.Registry_base_path.t -> keeper_name:string -> t option

(** {1 For the handover} *)

val holds_keeper : t -> base_path:string -> keeper_name:string -> unit
val gave_keeper_back : t -> base_path:string -> keeper_name:string -> unit
