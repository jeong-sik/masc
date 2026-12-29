(** The facts in one sandbox observation, shared by the server and the
    standalone reader. The two opaque reports keep their native JSON until
    a client explicitly selects their serialized representation. [`Null]
    means no measurement is available for this workspace. *)

type probe_phase =
  | Probe_fresh
  | Probe_warming
  | Probe_stale
  | Probe_error of string

type probe_state = { phase : probe_phase; measured_at : float }

type shim_parity =
  | Shim_matched of { build_identity : string }
  | Shim_mismatch of { shim : string; server : string option }
  | Shim_undeclared
  | Shim_unavailable of string

type guest_presence =
  | Gp_probe_pending
  | Gp_running
  | Gp_stopped
  | Gp_present
  | Gp_absent
  | Gp_unavailable

type agent_socket =
  | Sock_present of string
  | Sock_absent of string
  | Sock_non_socket of string
  | Sock_unreadable

type work_volume =
  | Vol_declared of string
  | Vol_invalid of string

type guest_size =
  { gs_cpus : int option
  ; gs_memory_mib : int option
  }

type tool_metrics_24h = Sandbox_tool_metrics.t

type ssh_binding_state = Sb_unbound | Sb_endpoint_unknown | Sb_catalog_unavailable

type ssh_endpoint_gap =
  | Endpoint_unknown
  | Catalog_unavailable

type unresolved_endpoint = { name : string; gap : ssh_endpoint_gap }

type ssh_reachability =
  | Ssh_probe_pending
  | Ssh_reachable of { rtt_ms : float; measured_at : float }
  | Ssh_unreachable of { detail : string; measured_at : float }

type boot_change =
  | Bc_unreported
  | Bc_first
  | Bc_unchanged
  | Bc_changed

type shim_probe_report =
  | Spr_not_asked
  | Spr_answered of
      { protocol_major : int
      ; release : string option
      ; capabilities : string list
      ; observed_at_unix : float
      ; boot_change : boot_change
      ; shim_parity : shim_parity
          (** Whether the shim that answered was built from this server's
              source, by the source it named. *)
      }
  | Spr_failed of
      { at_unix : float
      ; detail : string
      }

type process_status =
  | Proc_exited
  | Proc_signaled
  | Proc_stopped

type dispatch_failure =
  | Df_local_timeout
  | Df_remote_timeout
  | Df_transport_failed
  | Df_shim_refused
  | Df_trailer_disagreement

type dispatch_record =
  | Dr_payload_finished of
      { at_unix : float
      ; process_status : process_status
      ; code : int option
      }
  | Dr_dispatch_failed of
      { at_unix : float
      ; failure : dispatch_failure
      ; detail : string
      }

type ssh_account =
  { sa_unix_user : string
  ; sa_active_sessions : int option
  ; sa_max_sessions : int
  ; sa_keepers : string list
  }

type ssh_keeper_session =
  { sks_keeper : string
  ; sks_last_dispatch : dispatch_record option
  ; sks_tool_metrics_24h : tool_metrics_24h
  }

type ssh_pool =
  { sp_pool_name : string
  ; sp_channel : Exec_ssh_endpoint.channel
    (** Configured transport and creation default. Neither implies a running guest. *)
  ; sp_host : string
  ; sp_port : int
  ; sp_unix_user : string
  ; sp_remote_root : string
  ; sp_note : string option
  ; sp_private_home : bool
  ; sp_max_sessions : int
  ; sp_active_sessions : int option
  ; sp_reachability : ssh_reachability
  ; sp_shim_probe : shim_probe_report
  ; sp_accounts : ssh_account list
  ; sp_keeper_sessions : ssh_keeper_session list
  ; sp_tool_metrics_24h : tool_metrics_24h
  }

type microvm_guest =
  { mg_keeper : string
  ; mg_backend : string
  ; mg_guest_name : string
  ; mg_presence : guest_presence
  ; mg_agent_socket : agent_socket
  ; mg_shim_parity : shim_parity
  ; mg_network_mode : Keeper_types_profile_sandbox.network_mode
  ; mg_guest_size : guest_size
  ; mg_volume : work_volume
  ; mg_tool_metrics_24h : tool_metrics_24h
  }

type ssh_unbound_keeper =
  { su_keeper : string
  ; su_backend : string
  ; su_endpoint : unresolved_endpoint option
      (** [None] means the Keeper names no endpoint. A declared endpoint
          always retains both its name and the reason it could not bind. *)
  ; su_tool_metrics_24h : tool_metrics_24h
  }

type docker_keeper =
  { dk_keeper : string
  ; dk_backend : string
  ; dk_network_mode : Keeper_types_profile_sandbox.network_mode
  ; dk_tool_metrics_24h : tool_metrics_24h
  }

type unobserved_reason =
  { ur_scope : string
  ; ur_reason : string
  }

(** A machine folder that kept its old shim when this server started
    ({!Keeper_ssh_machine_shims}). *)
type ssh_shim_not_placed =
  { snp_folder : string
  ; snp_reason : string
  }

type fleet_summary =
  { sum_microvm_declared : int
  ; sum_microvm_running : int
  ; sum_microvm_sockets_present : int
  ; sum_microvm_shim_mismatch : int
  ; sum_ssh_pools : int
  ; sum_ssh_keepers : int
  ; sum_ssh_unbound_keepers : int
  ; sum_ssh_active_sessions : int option
  ; sum_ssh_max_sessions : int
  ; sum_docker_keepers : int
  }

type fleet_snapshot =
  { fs_probe_state : probe_state
  ; fs_summary : fleet_summary
  ; fs_shim_parity : shim_parity
  ; fs_microvm_guests : microvm_guest list
  ; fs_ssh_pools : ssh_pool list
  ; fs_ssh_shims_not_placed : ssh_shim_not_placed list
  ; fs_ssh_unbound_keepers : ssh_unbound_keeper list
  ; fs_docker_keepers : docker_keeper list
  ; fs_volume_gc_report_json : Yojson.Safe.t
  ; fs_host_storage_json : Yojson.Safe.t
  ; fs_tool_metrics_24h : tool_metrics_24h
  ; fs_unobserved_reasons : unobserved_reason list
  }

type ssh_bound_keeper =
  { sbk_keeper : string
  ; sbk_backend : string
  ; sbk_pool : ssh_pool
  ; sbk_session : ssh_keeper_session
  }

type keeper_sandbox_detail =
  | Ks_microvm of microvm_guest
  | Ks_ssh_bound of ssh_bound_keeper
  | Ks_ssh_unbound of ssh_unbound_keeper
  | Ks_docker of docker_keeper
