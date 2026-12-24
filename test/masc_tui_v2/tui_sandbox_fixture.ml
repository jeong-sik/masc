open Masc_tui_core
open Masc_tui_protocol

let idle =
  Wire_infra.Tools_measured
    { coverage = All_recorded; calls = 0; failures = 0; deferred = 0;
      p50_ms = Observed.absent; p95_ms = Observed.absent; max_ms = Observed.absent;
      failure_classes =
        { dependency_unavailable = 0; runtime_failure = 0; policy_rejection = 0;
          workflow_rejection = 0; operator_cancelled = 0; unclassified = 0 } }

let no_cleanup : Sandboxes_graphql_t.keeper_cleanup =
  { cleanup_pass = Some { cleanup_still_running = []; cleanup_unreadable = [] };
    cleanup_results = [] }

let fleet names : Wire_infra.sandboxes_snapshot =
  let metrics_24h = idle in
  let docker_keepers =
    List.map (fun keeper ->
      { Wire_infra.keeper; backend = "docker"; network_mode = Wire_infra.Net_none; metrics_24h })
      names
  in
  { probe_state = Wire_infra.Probe_fresh 1.;
    microvm_declared = 0; microvm_running = 0; microvm_sockets_present = 0;
    microvm_shim_mismatch = 0; microvm_guests = [];
    ssh_pools_count = 0; ssh_keepers_count = 0; ssh_unbound_keepers_count = 0;
    ssh_active_sessions = Observed.unreported; ssh_max_sessions = 0;
    ssh_pools = []; ssh_unbound_keepers = [];
    docker_keepers_count = List.length names; docker_keepers;
    fleet_metrics_24h = metrics_24h; volume_gc_report = None; cleanup = no_cleanup;
    host_storage = None; unobserved_reasons = [] }
