let declared (binding : Runtime_schema.binding) (model : Runtime_schema.model_spec) =
  match binding.effort with
  | Some _ as bound -> bound
  | None -> model.reasoning_effort
;;

let for_setup binding model =
  let module Effort = Llm_provider.Reasoning_effort in
  let selected = declared binding model in
  let effective =
    Effort.under_explicit_toggle
      ~enable_thinking:(Runtime_schema.thinking_request model) selected
  in
  if Option.equal Effort.equal selected effective then selected else None
;;

let apply binding model =
  let reasoning_effort = declared binding model in
  if Option.equal Llm_provider.Reasoning_effort.equal reasoning_effort model.reasoning_effort
  then model
  else {model with reasoning_effort}
;;
