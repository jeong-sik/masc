let wire_name = "masc.provider_admission.waited"

let outcome_to_string : Llm_provider.Provider_admission.wait_outcome -> string = function
  | Wait_granted -> "granted"
  | Wait_expired -> "expired"
;;

let event (wait : Llm_provider.Provider_admission.wait) =
  let source =
    Memory_lane_usage.current_labels ()
    |> List.map (fun (key, value) -> key, `String value)
  in
  let fields =
    [ "provider_id", Json_encode.string_opt wait.provider_id
    ; "kind", `String wait.kind
    ; "model", `String wait.model_id
    ; "admission_class", `String (Llm_provider.Admission_class.to_string wait.admission_class)
    ; "waited_ms", Json_encode.float_opt wait.waited_ms
    ; "outcome", `String (outcome_to_string wait.outcome)
    ]
  in
  Agent_core.Event_bus.mk_event (Agent_core.Event_bus.Custom (wire_name, `Assoc (fields @ source)))
;;

let install ~sw bus =
  let remove =
    Llm_provider.Provider_admission.install_wait_observer (fun wait ->
      Runtime_event_bus.publish bus (event wait))
  in
  Eio.Switch.on_release sw remove
;;
