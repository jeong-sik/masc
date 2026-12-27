let handle ~observation_token ~config ~keeper_name =
  Keeper_registry.set_turn_phase
    ~observation_token:(Some observation_token)
    ~base_path:config.Workspace.base_path
    keeper_name
    Keeper_registry.(Packed Turn_finalizing);
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string Agent_coreExecutionErrors)
    ~labels:
      [ "keeper", keeper_name
      ; "phase", Keeper_agent_core_execution_error_phase.(to_label Turn_failed)
      ]
    ()
;;
