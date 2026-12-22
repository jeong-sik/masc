val resolve_reasoning_effort :
  runtime_id:string -> Llm_provider.Reasoning_effort.t option
(** The per-model [reasoning-effort] declared for [runtime_id], or [None]
    when the model leaves it unset. Official-client runtimes have no other
    declared reasoning control. *)

val temperature : declared:float option -> fallback:(unit -> float) -> float
(** Sample using a previously resolved binding without re-reading the live
    runtime selection. A declared zero is a value. *)

val resolve_temperature :
  runtime_id:string -> fallback:(unit -> float) -> float
(** What the file states for the runtime, else what the catalog recommends for
    its model. [fallback] is evaluated only when neither says. *)

val for_runtime : name:string -> Runtime_thinking_seed.t
(** The thinking seed of runtime [name]: {!Runtime_thinking_seed.of_model} for a
    [Masc_agent_core] execution, and {!Runtime_thinking_seed.absent} for an
    [Official_client] execution, whose client owns the reasoning control, or an
    id that names no loaded runtime. *)
