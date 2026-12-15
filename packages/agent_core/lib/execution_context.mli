(** Private fiber-local authority for recursive Agent runs inside Tool effects. *)

val with_child_scope_factory
  :  (agent_name:string -> (Execution_agent_scope.t, Execution_agent_scope.error) result)
  -> (unit -> 'a)
  -> 'a

val child_scope_factory
  :  unit
  -> (agent_name:string -> (Execution_agent_scope.t, Execution_agent_scope.error) result)
       option

val with_agent_scope : Execution_agent_scope.t -> (unit -> 'a) -> 'a
val agent_scope : unit -> Execution_agent_scope.t option
val with_provider_attempt : Execution_agent_scope.provider_attempt -> (unit -> 'a) -> 'a
val provider_attempt : unit -> Execution_agent_scope.provider_attempt option
val with_resume_once : (unit -> 'a) -> 'a
val take_resume_once : unit -> bool

type bus_observer =
  { owns_journal : Execution_agent_scope.t -> bool
  ; register : run_id:Execution_event.Run_id.t -> event_bus:Event_bus.t option -> unit
  ; settled_observers : Tool_contract.Occurrence.t -> unit
  ; flush : unit -> unit
  }
val with_bus_observer : bus_observer -> (unit -> 'a) -> 'a
val bus_observer : unit -> bus_observer option
val flush_bus_observations : unit -> unit
val settle_tool_observers : Tool_contract.Invocation.t -> unit

(** Hide a caller's turn, provider and resume flag on entry to a nested
    agent. Only an explicit child factory can attach the new run to the
    caller's execution tree. *)
val without_parent_run : (unit -> 'a) -> 'a
