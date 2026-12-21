let declared ~(binding : Runtime_schema.binding) ~(provider : Runtime_schema.provider)
    ~(model : Runtime_schema.model_spec) =
  Runtime_context_laws.declared binding.max_context provider.max_context model.max_context
;;

let effective selected capabilities =
  let limit = Option.bind capabilities (fun caps -> caps.Llm_provider.Capabilities.max_context_tokens) in
  Runtime_context_laws.effective selected limit
;;

let source_name : Runtime_context_laws.source -> string = function
  | Provider_override -> "provider_override"
  | Binding_override -> "binding_override"
  | Provider_override_clamped_by_capability -> "provider_override_clamped_by_capability"
  | Binding_override_clamped_by_capability -> "binding_override_clamped_by_capability"
  | Override -> "override"
  | Capability -> "capability"
  | Override_clamped_by_capability -> "override_clamped_by_capability"
;;
