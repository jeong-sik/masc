(** The input limit a turn grows to, and when a turn past it closes so the next one opens. *)

val input_limit_of_provider_config :
  Llm_provider.Provider_config.t -> Llm_provider.Input_budget.t option
(** [Some limit] when {!Llm_provider.Input_budget.of_provider_config} resolves a
    positive input budget; [None] when it cannot be derived, keeping the
    window-move signal off rather than guessing a limit. Pure. *)

val input_limit_of_runtime :
  Runtime_instance.t option -> Llm_provider.Input_budget.t option
(** Derive {!Llm_provider.Input_budget.t} from an [Agent_core] runtime's
    non-secret declaration, or from an ACP runtime's declared [max-context]
    ({!Llm_provider.Input_budget.of_agent_window}); [None] when absent, for
    the other official clients, or when the budget does not resolve. Pure. *)

(** What a turn does once a request it sent passes the input limit (RFC
    turn-rolls-over-when-one-turn-overflows-the-window, D8; #58097). *)
type past_input_limit =
  | Rolls_over
      (** A lane whose next turn takes the work up: a heartbeat cycle
          ([Restart_cycle]) or a message operation whose continuation
          checkpoint is retained and requeued under the same operation
          ([Resume_operation_checkpoint]). *)
  | Runs_to_size_refusal
      (** A run with no lane continuation. The provider's size refusal moves
          its window. *)

type answer =
  | No_answer_this_invocation
  | Answered_with of int option

type opening_answer =
  | Opening_not_answered
  | Opening_answered of int option

type opening =
  | Opening_not_composed
  | Opening_composed of
      { on_ledger : bool
      ; answer : opening_answer
      }

(** What one attempt has seen for the rollover (R2, R3, R7): the provider's
    count of the request the next tool boundary follows, and how this turn's
    opening request was composed and answered. *)
type rollover_watch =
  { mutable last_answer : answer
  ; mutable opening : opening
  }

val rollover_watch : unit -> rollover_watch

val watch_invocation_started : rollover_watch -> unit
(** A new Agent Core invocation of the attempt. Until its own first answer, a
    tool boundary follows a restored response and closes nothing. *)

val watch_composed : rollover_watch -> opens_turn:bool -> on_ledger:bool -> unit
(** The attempt composed a request. The first that opens the turn says
    whether it read a ledger ([on_ledger]). *)

val watch_answered : rollover_watch -> input_tokens:int option -> unit
(** The provider answered the request last composed, with its count when it
    reported one. The first answer after the opening request is that
    request's. Said by the AfterTurn hook, before the answer's tools run. *)

val closing_at_input_limit :
  keeper_name:string ->
  runtime_id:string ->
  ?active_runtime_id:(unit -> string) ->
  request_input:Keeper_turn_continuity.request_input ->
  past_input_limit:past_input_limit ->
  continues:Keeper_turn_log_store.continuation ->
  input_limit:(unit -> Llm_provider.Input_budget.t option) ->
  watch:rollover_watch ->
  Runtime_agent.cooperative_yield_probe option ->
  Runtime_agent.cooperative_yield_probe option
(** The rollover (RFC turn-rolls-over-when-one-turn-overflows-the-window, R1-R3,
    R7, D1, D8; #58097). The returned probe asks [probe] first; any yield or
    error it gives stands. When it continues, the turn closes with
    {!Runtime_agent.Input_limit_passed} if the count [watch] holds for this
    invocation passes [input_limit ()], and logs [turn rolled over at input
    limit]. Reading [input_limit] and [active_runtime_id] (defaulting to
    [runtime_id]) at the tool boundary tracks mid-attempt provider failover so
    crossing a smaller switched binding's declared limit rolls over rather than
    comparing against the initial candidate's limit or letting the initial
    candidate's ledger suppress rollover via R7. A count equal to the limit,
    no count, or no limit continues: nothing is guessed. A turn that
    [continues] a rolled-over one on the same runtime and whose opening request
    read a ledger and passed the limit does not roll over again; it logs
    [turn did not roll over again at input limit] once. A [Sessionless] input,
    [Runs_to_size_refusal], and a run with no probe are returned unwrapped. *)
