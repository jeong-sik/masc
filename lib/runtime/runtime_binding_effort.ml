let declared (binding : Runtime_schema.binding) (model : Runtime_schema.model_spec) =
  match binding.effort with
  | Some _ as bound -> bound
  | None -> model.reasoning_effort
;;

let apply binding model =
  let reasoning_effort = declared binding model in
  if Option.equal Llm_provider.Reasoning_effort.equal reasoning_effort model.reasoning_effort
  then model
  else {model with reasoning_effort}
;;
