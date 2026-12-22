open Runtime_schema
module Exact_output = Agent_core.Exact_output
module Refusal = Runtime_config_error

let cannot_judge (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core sealed ->
    let capabilities =
      Agent_core.Provider_runtime_binding.capabilities_for_provider_config
        (Runtime_account_access.api_declaration sealed)
    in
    if not capabilities.supports_tools
    then Some "completion verifier requires a binding that takes inline tools"
    else if not capabilities.supports_system_prompt
    then Some "completion verifier requires a model that takes a system prompt"
    else None
  | Claude_code _ | Acp _ ->
    if runtime.model.tools_support
    then None
    else Some "completion verifier requires model tools-support"
  | Codex_app_server _ ->
    Some
      "completion verifier requires native-tool suppression, which this client does not support"
;;

(* As the registry binds a target: by the row the catalog has for the model at
   the provider, or else by what the file states of the model. An official
   client is not bound to a row. *)
let answer_form_unknown (runtime : Runtime_instance.t) : Refusal.unfit option =
  match runtime.execution with
  | Claude_code _ | Acp _ | Codex_app_server _ -> None
  | Agent_core sealed ->
    let config = Runtime_account_access.api_declaration sealed in
    let missing =
      match config.provider_id, Llm_provider.Catalog_snapshot.(models (current ())) with
      | Some provider_ref, Some catalog ->
        Exact_output.missing_catalog_row catalog ~provider_ref ~model_id:config.model_id
      | Some _, None | None, (Some _ | None) -> Some Exact_output.Target_provider
    in
    (match missing, Runtime_exact_reads.parse runtime with
     | None, (Ok _ | Error _) | Some Target_model, Ok _ -> None
     | Some Target_provider, (Ok _ | Error _) -> Some Refusal.Service_does_no_jobs
     | Some Target_model, Error (first, rest) ->
       Some (Refusal.Answer_form_unstated (List.map Runtime_exact_reads.key (first :: rest))))
;;

let unfit place runtime : Refusal.unfit option =
  let media = lazy (Runtime_instance.effective_media_capabilities runtime) in
  match place with
  | Order (_ : string) -> None
  | Job (Builtin Verifier) ->
    (match answer_form_unknown runtime with
     | Some _ as unknown -> unknown
     | None -> Option.map (fun reason -> Refusal.Cannot_judge reason) (cannot_judge runtime))
  | Job
      ( Builtin
          ( Librarian | Hitl_auto_judge | Board_attention | Candle_appraiser | Librarian_memory
          | Workspace_memory_curator )
      | Addon (_ : addon_lane) ) -> answer_form_unknown runtime
  | Seat Reads_images ->
    if Llm_provider.Capabilities.supports_image_input_of_media (Lazy.force media)
    then None
    else Some Refusal.Reads_no_images
  | Seat Makes_images ->
    if Llm_provider.Capabilities.supports_image_output_of_media (Lazy.force media)
    then None
    else Some Refusal.Makes_no_images
;;
