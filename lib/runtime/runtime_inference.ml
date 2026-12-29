(* Per-runtime sampling temperature. The step a runtime is made for may state
   one, and the catalog may recommend one for its model
   ([Runtime.temperature_of_runtime_id]). Otherwise the caller's explicitly
   configured subsystem value stands.

   A model whose endpoint fixes the value is not declared here: its AGENT_CORE
   catalog row lists [ignored_sampling_parameters] and the request leaves the
   field out, whatever this resolves to. *)
let temperature ~declared ~fallback =
  match declared with
  | Some temperature -> temperature
  | None -> fallback ()

let resolve_temperature ~runtime_id ~fallback =
  temperature ~declared:(Runtime.temperature_of_runtime_id runtime_id) ~fallback

(* masc#24067 / agent-core boundary: MASC must not synthesize a request [max_tokens]
   value. The former resolver invented one from either a model capability
   ceiling or a flat fallback. Callers now carry explicit intent as [int
   option], and AGENT_CORE alone owns model-capability validation plus
   envelope-specific clamp/fallback policy. *)

let for_runtime ~name =
  match Runtime.get_runtime_by_id name with
  | Some runtime ->
    (match Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution with
     | Runtime_execution.Official_client -> Runtime_thinking_seed.absent
     | Runtime_execution.Masc_agent_core ->
       Runtime_thinking_seed.of_model runtime.Runtime_instance.model)
  | None -> Runtime_thinking_seed.absent
;;
