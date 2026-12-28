(** Private ownership wrapper for one Agent execution journal. The provider and
    tools retain the caller's cancellation scope. Scope publication and terminal
    handling also cover cancellation before the callback starts. The writer
    remains available until its terminal event has committed and drained. *)

type runtime
type store
type locator

type terminal_outcome =
  | Terminal_succeeded
  | Terminal_failed
  | Terminal_cancelled

type operator_repair_reason = Execution_agent_scope.operator_repair_reason =
  | Effect_outcome_unknown

type recovery_action = Execution_agent_scope.recovery_action =
  | Retire
  | Operator_repair_required of operator_repair_reason

type terminal_disposition =
  { outcome : terminal_outcome
  ; recovery : recovery_action
  }

type resume =
  | Resume_writer_exit_unproven of locator
  | Resume_after_writer_exit of locator

type host_stop =
  | Continues_later
  | Called_off

val create_runtime
  :  sw:Eio.Switch.t
  -> domain_mgr:_ Eio.Domain_manager.t
  -> domain_count:int
  -> (runtime, Error.t) result

val runtime_codec : runtime -> Execution_codec_executor.t

val store
  :  runtime:runtime
  -> dir:Eio.Fs.dir_ty Eio.Path.t
  -> ?on_scope_ready:(locator -> (unit, string) result)
  -> ?on_terminal_disposition:(terminal_disposition -> (unit, string) result)
  -> ?host_stop:(exn -> host_stop option)
  -> ?first_message:int
  -> ?resume:resume
  -> unit
  -> store

val locator_to_yojson : locator -> Yojson.Safe.t
val locator_of_yojson : Yojson.Safe.t -> (locator, string) result
val locator_run_id : locator -> Execution_event.Run_id.t
val locator_scope : locator -> Execution_agent_scope.scope_locator

val with_fresh
  :  store
  -> Agent_types.t
  -> (sw:Eio.Switch.t
      -> Execution_agent_scope.t
      -> ('a, Provider_failure_attribution.detailed_error) result)
  -> ('a, Provider_failure_attribution.detailed_error) result

val with_store
  :  store
  -> Agent_types.t
  -> (sw:Eio.Switch.t
      -> Execution_agent_scope.t
      -> ('a, Provider_failure_attribution.detailed_error) result)
  -> ('a, Provider_failure_attribution.detailed_error) result

(** Whether [messages], the agent's list, still holds the input the resumed run
    started with. [None] when the store resumes no run. *)
val verify_resumed_input
  :  store
  -> messages:Types.message list
  -> supplied:Types.content_block list option
  -> (unit, Error.t) result option

(** The locator of a fresh run names the message the agent put after [prior]. *)
val bind_input : store -> prior:Types.message list -> Types.message -> store

val with_scope
  :  ?on_terminal_disposition:(terminal_disposition -> (unit, string) result)
  -> ?host_stop:(exn -> host_stop option)
  -> event_bus:Event_bus.t option
  -> Execution_agent_scope.t
  -> (unit -> ('a, Provider_failure_attribution.detailed_error) result)
  -> ('a, Provider_failure_attribution.detailed_error) result
