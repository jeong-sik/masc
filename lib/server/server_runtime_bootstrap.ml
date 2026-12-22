
open Server_auth
open Server_routes_http

module Mcp_server = Mcp_server
module Mcp_eio = Mcp_server_eio
module Config_root_bootstrap = Server_runtime_config_root_bootstrap

let bootstrap_base_path_config_root = Config_root_bootstrap.bootstrap_base_path_config_root
let startup_config_resolution = Config_root_bootstrap.startup_config_resolution

let existing_file path =
  let path = String.trim path in
  if String.equal path "" then
    None
  else if Fs_compat.is_file path then
    Some path
  else
    None

let warn_ignored_config_root_full_catalogs
      ~config_root
      ()
  =
  [ "models.toml"; "agent-core-models.toml" ]
  |> List.iter (fun filename ->
    let path = Filename.concat config_root filename in
    if Option.is_some (existing_file path)
    then
      Log.Misc.warn
        "model_catalog: ignoring retired config-root full catalog %s; the AGENT_CORE embedded catalog is the only place a provider or model fact is written"
        path)

(* A config-load failure (runtime.toml) must not be reported
   as a model connection problem: the model was never reached. The diagnostic
   names the class, carries the underlying file-path-bearing detail verbatim,
   and states the next action. *)
let config_load_failure_diagnostic ~detail =
  Printf.sprintf
    "Model configuration could not be loaded (this is not a model connection problem):\n\
     %s\n\
     Fix the configuration above or move the file aside. Run masc runtime-verify <RUNTIME_ID> to re-check a model connection afterwards."
    detail

let load_exact_output_lane_declarations ?config_path ?config_root () =
  let runtime_config_path =
    match config_path, config_root with
    | Some path, _ -> Some path
    | None, Some config_root ->
      let path =
        Filename.concat config_root Config_dir_resolver.runtime_toml_filename
      in
      if Sys.file_exists path then Some path else None
    | None, None -> Runtime.config_path ()
  in
  match runtime_config_path with
  | None ->
    raise
      (Env_config_core.Config_error
         "exact-output registry: runtime.toml path is unavailable")
  | Some config_path ->
    (match Runtime_toml.parse_file config_path with
     | Error errors ->
       raise
         (Env_config_core.Config_error
            (Printf.sprintf
               "exact-output registry: runtime config parse failed (%s): %d error(s)"
               config_path
               (List.length errors)))
     | Ok (config : Runtime_schema.config) ->
       ( config_path
       , config.exact_output_lane_decls ))
;;

type mandatory_exact_output_lane_violation =
  | Mandatory_lane_missing of { lane_id : string }
  | Mandatory_lane_without_slots of { lane_id : string }

let mandatory_exact_output_lane_violations lanes =
  List.filter_map
    (fun lane_id ->
       match
         List.find_opt
           (fun (lane : Runtime_schema.exact_output_lane_decl) ->
              String.equal (Runtime_schema.exact_lane_key lane.owner) lane_id)
           lanes
       with
       | None -> Some (Mandatory_lane_missing { lane_id })
       | Some { slot_ids = []; _ } -> Some (Mandatory_lane_without_slots { lane_id })
       | Some { slot_ids = _ :: _; _ } -> None)
    Standalone_lane.required_ids
;;

(* Names the key to set and the type it expects, never a value: the seed
   config/runtime.toml describes a different deployment, so a target ref
   copied from it can be unknown here and fail publication on the next
   boot (#25685). *)
let mandatory_exact_output_lane_violation_to_string = function
  | Mandatory_lane_missing { lane_id } ->
    Printf.sprintf
      "lane %S is missing: add [runtime.exact_output_lanes.%s] with a \
       non-empty slots array (runtime ids)"
      lane_id
      lane_id
  | Mandatory_lane_without_slots { lane_id } ->
    Printf.sprintf
      "lane %S has no slots: set runtime.exact_output_lanes.%s.slots \
       (runtime ids) to a non-empty array"
      lane_id
      lane_id
;;

(* Every violation goes into one error, so the first failed boot names every
   key the operator has to set. *)
let require_explicit_mandatory_exact_output_lanes ~config_path lanes =
  match mandatory_exact_output_lane_violations lanes with
  | [] -> ()
  | violations ->
    raise
      (Env_config_core.Config_error
         (Printf.sprintf
            "exact-output registry: %d mandatory lane(s) unusable in %s: %s; \
             choose target refs or runtime ids this deployment defines; \
             existing runtime configs are never migrated automatically"
            (List.length violations)
            config_path
            (violations
             |> List.map mandatory_exact_output_lane_violation_to_string
             |> String.concat "; ")))
;;

(* The lanes runtime.toml declares, refused when a mandatory one is unusable,
   and the catalog the loaded runtimes give them. Boot publishes from these;
   the deployment preflight only asks whether it could. *)
let exact_output_catalog_for_lanes ~config_path lanes =
  require_explicit_mandatory_exact_output_lanes ~config_path lanes;
  let runtimes = Runtime.get_runtimes () in
  match
    Runtime.exact_output_resolver_catalog
      ~turned_off_ids:(Runtime.turned_off_ids ())
      ~exact_output_lane_decls:lanes
      runtimes
  with
  | Ok catalog -> lanes, catalog, runtimes
  | Error refusal ->
    raise
      (Env_config_core.Config_error
         ("exact-output slots of the runtime table: "
          ^ Runtime_account_access.refusal_to_string refusal))
;;

let exact_output_lanes_and_catalog ?config_path ?config_root () =
  let config_path, lanes = load_exact_output_lane_declarations ?config_path ?config_root () in
  exact_output_catalog_for_lanes ~config_path lanes
;;

let exact_output_resolver_snapshot (catalog : Runtime.exact_output_catalog) =
  match Runtime.load_exact_output_resolver_snapshot catalog.Runtime.catalog_input with
  | Error error ->
    raise
      (Env_config_core.Config_error
         ("exact-output resolver snapshot: "
          ^ Runtime_exact_output_registry.resolver_snapshot_error_to_string error))
  | Ok resolver_snapshot -> resolver_snapshot
;;

(* A mandatory lane left empty -- every slot a gap or turned off -- is
   excused at a publication, so it alone is unavailable and every other lane
   still publishes. A config commit excuses the same lanes from the same
   derivation ([Runtime.exact_output_resolver_catalog]). A mandatory lane empty
   for any other reason is still required and still stops publication. *)
let exact_output_excused_lane_ids (catalog : Runtime.exact_output_catalog) =
  catalog.Runtime.catalog_exact_slots.Runtime_config_error.emptied_lane_ids
;;

let exact_output_registry_refused detail =
  Env_config_core.Config_error ("exact-output resolver-and-lane registry: " ^ detail)
;;

let publish_exact_output_catalog (lanes, catalog, runtimes) =
  (* Logged before the registry is published, so it is said even when
     publication fails. *)
  Runtime.warn_exact_slot_degradation catalog.Runtime.catalog_exact_slots;
  let resolver_snapshot = exact_output_resolver_snapshot catalog in
  match
    Runtime.publish_exact_output_registry
      ~runtime_observations:(Runtime.exact_output_runtime_observations runtimes)
      ~required_lane_ids:Standalone_lane.required_ids
      ~excused_lane_ids:(exact_output_excused_lane_ids catalog)
      ~cli_runtime_ids:(Runtime.exact_output_cli_runtime_ids runtimes)
      ~lanes
      resolver_snapshot
  with
  | Error detail -> raise (exact_output_registry_refused detail)
  | Ok registry ->
    Runtime.report_exact_output_registry
      ~runtimes
      ~turned_off_ids:catalog.Runtime.catalog_turned_off_ids
      ~gaps:catalog.Runtime.catalog_exact_slots.Runtime_config_error.gaps
      registry;
    Log.Misc.info
      "exact_output: immutable resolver-and-lane registry published%s"
      catalog.Runtime.catalog_description
;;

let configure_exact_output_registry ?config_path ?config_root () =
  publish_exact_output_catalog (exact_output_lanes_and_catalog ?config_path ?config_root ())
;;

let publish_exact_output_registry_from_observation (observation : Runtime.config_observation) =
  let lanes = match Runtime_toml.parse_string observation.source_text with
    | Ok (config : Runtime_schema.config) -> config.exact_output_lane_decls
    | Error errors -> raise (Env_config_core.Config_error
        (Printf.sprintf "exact-output registry: runtime config observation parse failed (%s): %d error(s)"
          observation.path (List.length errors))) in
  publish_exact_output_catalog (exact_output_catalog_for_lanes ~config_path:observation.path lanes)
;;

let check_exact_output_registry ?config_root () =
  let lanes, catalog, runtimes = exact_output_lanes_and_catalog ?config_root () in
  let resolver_snapshot = exact_output_resolver_snapshot catalog in
  match
    Runtime_exact_output_registry.check_publication
      ~required_lane_ids:Standalone_lane.required_ids
      ~excused_lane_ids:(exact_output_excused_lane_ids catalog)
      ~cli_runtime_ids:(Runtime.exact_output_cli_runtime_ids runtimes)
      ~lanes
      resolver_snapshot
  with
  | Error error ->
    raise
      (exact_output_registry_refused
         (Runtime_exact_output_registry.publication_error_to_string error))
  | Ok rejected ->
    (* Boot publishes without these slots and keeps serving, so a running
       server is not stopped by one line of config. An install is refused
       instead: the lane would be shorter than runtime.toml says. A slot the
       file turns off is shorter on purpose and has no refusal. *)
    (match
       Runtime.rejected_exact_slot_refusals
         ~runtimes
         ~turned_off_ids:catalog.Runtime.catalog_turned_off_ids
         ~gaps:catalog.Runtime.catalog_exact_slots.Runtime_config_error.gaps
         resolver_snapshot
         rejected
     with
     | [] -> ()
     | refusals -> raise (exact_output_registry_refused (String.concat "; " refusals)))
;;

let install_domain_pool_references ?read domain_pool =
  Domain_pool_ref.set domain_pool;
  Executor_pool_ref.set (Domain_pool.executor_pool domain_pool);
  Option.iter
    (fun read ->
      Domain_pool_ref.set_read read;
      Executor_pool_ref.set_read (Domain_pool.executor_pool read))
    read
;;

(* The minor heap of every domain the server starts for its own work: the
   pools, the snapshot codec, the systhread host and the serving domain.
   [main_eio.ml] gives the main domain the same. Agent Core's codec pool
   starts from the plain manager and keeps the runtime's size. *)
let minor_heap = Minor_heap.Tuned

(* Both pools start through one manager that names the heap, so neither
   pool can be created from the plain one. *)
let create_domain_pools ~sw ~domain_mgr ~shared ~read =
  let domain_mgr = Minor_heap.domain_mgr minor_heap domain_mgr in
  ( Domain_pool.create ~sw ~domain_count:shared domain_mgr
  , Domain_pool.create ~sw ~domain_count:read domain_mgr )
;;

let publish_exact_output_registry_from_file ~config_path =
  configure_exact_output_registry ~config_path ()
;;

module For_testing = struct
  let configure_exact_output_registry ?config_root () =
    configure_exact_output_registry ?config_root ()
  let mandatory_exact_output_lane_violations = mandatory_exact_output_lane_violations

  let require_explicit_mandatory_exact_output_lanes =
    require_explicit_mandatory_exact_output_lanes
  let install_domain_pool_references = install_domain_pool_references
  let create_domain_pools = create_domain_pools
end

(* Server GC parameters. They apply only when OCAMLRUNPARAM is unset, so an
   operator can override them at launch without code changes.

   minor_heap_size is per domain in OCaml 5, so it is not set here but on
   each domain as it starts ([minor_heap] above). *)
let apply_gc_space_overhead () =
  if Option.is_none (Sys.getenv_opt "OCAMLRUNPARAM") then begin
    let open Gc in
    (* A negative MASC_GC_SPACE_OVERHEAD is refused. A malformed one
       is handled like every integer knob ([Env_config_core.get_int]). *)
    let gc_space_overhead = Env_config.Server_gc.space_overhead () in
    let ctrl = get () in
    (* Default 100, below the runtime's 120: the major GC works harder and
       keeps less free memory. Much lower values stalled the server: at 40,
       major GC slices touched pages macOS had MADV_FREE'd, and the page
       faults blocked the Eio loop (2026-04 analysis). *)
    set { ctrl with space_overhead = gc_space_overhead }
  end

let () =
  ignore (Dashboard.force_link, Operator_tool.force_link);
  apply_gc_space_overhead ()


let init_runtime_context env =
  let clock = Eio.Stdenv.clock env in
  let mono_clock = Eio.Stdenv.mono_clock env in
  (* A provider that is thinking and one behind a path that is gone both send
     nothing. The time a stream may stay silent is how long the second one is
     worth waiting for, before its first token too. *)
  let net =
    Tcp_keepalive_net.wrap
      ~unreachable_within_s:Keeper_runtime_resolved.stream_idle_timeout_sec
      (Eio.Stdenv.net env)
  in
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  (* Children start with posix_spawn(2), not eio_posix's fork(): on macOS the
     parent side of a fork locks every malloc zone and held the main domain
     about 141 ms per spawn with this process's heap (RFC
     main-domain-scheduler-latency §8.8). *)
  let proc_mgr = Posix_spawn_process_mgr.mgr in
  let fs = Eio.Stdenv.fs env in
  (clock, mono_clock, net, domain_mgr, proc_mgr, fs)

let metric_keeper_runtime_config_load_failures =
  "masc_keeper_runtime_config_load_failures_total"

let () =
  Otel_metric_store.register_counter
    ~name:metric_keeper_runtime_config_load_failures
    ~help:
      "Total Keeper_runtime_config.load_and_apply failures. Bootstrap logs WARN; \
       this counter exposes the same event to monitoring aggregation. Labels: \
       reason in {read_error | parse_error | validate_error}, derived from \
       Keeper_runtime_config.load_failure_kind."
    ()

let record_runtime_toml_load_failure (failure : Keeper_runtime_config.load_failure) =
  Otel_metric_store.inc_counter
    metric_keeper_runtime_config_load_failures
    ~labels:
      [ "reason", Keeper_runtime_config.load_failure_kind_label failure.kind ]
    ()

(* Apply the keeper runtime overrides from the resolved config root's
   runtime.toml. Must run before any module that reads
   [Env_config_keeper.KeeperKeepalive] settings, and in every process that
   resolves them: the server at boot, and a CLI that makes a provider call
   under the keeper's settings (the capability probe), which otherwise reads
   the process env alone and runs its call with none of what the operator
   declared in the file. A setting the registry marks [Toml_only] ignores the
   process env once the file is applied; a [Toml_and_env] setting keeps the env
   ahead of the file, which only fills its unset slot. A file that does not
   load is a configuration error and stops the process. *)
let apply_runtime_toml ~base_path =
  match Keeper_runtime_config.load_and_apply ~base_path with
  | Ok 0 -> ()
  | Ok n -> Log.Server.info "runtime.toml: applied %d override(s)" n
  | Error failure ->
    record_runtime_toml_load_failure failure;
    let msg = Keeper_runtime_config.load_failure_to_string failure in
    Log.Server.error "runtime.toml load failed: %s" msg;
    raise (Env_config_core.Config_error msg)

(* RFC the-registry-knows-who-reads-each-field §3.1: [graphql_hive] is read
   once, after runtime.toml is applied, and a change takes a restart. A
   refused target or key turns Hive or that feature off; the server goes on
   and the log names the key. *)
let load_graphql_hive_settings ~base_path =
  let path = Keeper_runtime_config.toml_path ~base_path in
  let settings =
    if not (Sys.file_exists path)
    then Graphql_hive_settings.Absent
    else (
      match Fs_compat.load_file path with
      | text -> Graphql_hive_settings.of_text text
      | exception Sys_error reason -> Graphql_hive_settings.(Refused (Unreadable reason)))
  in
  Graphql_hive_settings.install settings;
  List.iter
    (fun problem -> Log.Server.warn "graphql_hive: %s" problem)
    (Graphql_hive_settings.problems settings)
;;

(* The [hive_registry] record a publish used: a file's snapshot or a
   1Password reference. Another record means the operator changed it. *)
let same_install_record a b =
  match a, b with
  | Install_secret_store.Local a, Install_secret_store.Local b ->
    Fs_compat.equal_owned_regular_file_snapshot a b
  | Install_secret_store.One_password a, Install_secret_store.One_password b ->
    Keeper_secret_ref.One_password_ref.equal a b
  | Install_secret_store.Local _, Install_secret_store.One_password _
  | Install_secret_store.One_password _, Install_secret_store.Local _ -> false
;;

let read_hive_token ~base_path record () =
  match Install_secret_store.read ~base_path record with
  | Install_secret_store.Value { value; source } ->
    Graphql_hive_publisher.Token { value; stamp = source }
  | Install_secret_store.Not_configured { record; place } ->
    Graphql_hive_publisher.No_token
      (Printf.sprintf
         "%s is not configured in %s"
         (Install_secret_store.record_name record)
         place)
  | Install_secret_store.Read_failed { reason; _ } ->
    Graphql_hive_publisher.No_token
      (Printf.sprintf "%s does not read: %s" (Install_secret_store.record_name record) reason)
;;

let log_hive_publish_status status =
  let line = "graphql_hive: schema " ^ Graphql_hive_publisher.status_to_string status in
  match status with
  | Graphql_hive_publisher.Stopped _ | Graphql_hive_publisher.Waiting_for_token _ ->
    Log.Server.warn "%s" line
  | Graphql_hive_publisher.Skipped _
  | Graphql_hive_publisher.Published _
  | Graphql_hive_publisher.Retrying _ -> Log.Server.info "%s" line
;;

let log_hive_deployment_status status =
  let line = "graphql_hive: app deployment " ^ Graphql_hive_app_deployer.status_to_string status in
  match status with
  | Graphql_hive_app_deployer.No_documents _
  | Graphql_hive_app_deployer.Waiting_for_token _
  | Graphql_hive_app_deployer.Retired _
  | Graphql_hive_app_deployer.Stopped _ -> Log.Server.warn "%s" line
  | Graphql_hive_app_deployer.Skipped _
  | Graphql_hive_app_deployer.Deployed _
  | Graphql_hive_app_deployer.Retrying _ -> Log.Server.info "%s" line
;;

(* The Dashboard bundle's documents as layer 4 uploads them (§3.5 「올리기」):
   the version is the bundle hash the Dashboard puts in its document ids. *)
let hive_app_bundle () =
  match Dashboard_graphql_documents.current () with
  | Error unavailable -> Error (Dashboard_graphql_documents.unavailable_to_string unavailable)
  | Ok documents ->
    Ok
      { Graphql_hive_app_deployer.app_version =
          Graphql_persisted_documents.bundle_hash documents
      ; documents =
          List.map
            (fun (hash, body) -> { Graphql_hive_app_deployment.hash; body })
            (Graphql_persisted_documents.entries documents)
      }
;;

(* RFC the-registry-knows-who-reads-each-field §3.2: once the engine is
   ready, one daemon fiber publishes this process's SDL to the Hive target
   and then uploads the Dashboard's documents (§3.5); a stopped step keeps
   reading the record. The commit Hive
   records is the one stamped into the binary. An unstamped binary does not
   publish: its schema would carry no source identity. *)
let start_graphql_hive_publish ~sw ~clock ~base_path =
  match Graphql_hive_settings.current () with
  | None
  | Some Graphql_hive_settings.Absent
  | Some (Graphql_hive_settings.Refused _)
  | Some (Graphql_hive_settings.Configured { publish = Graphql_hive_settings.Off _; _ }) -> ()
  | Some
      (Graphql_hive_settings.Configured
        { target
        ; publish = Graphql_hive_settings.On { registry_url; retry_seconds; timeout_seconds }
        ; _
        }) ->
    (match Build_identity.embedded_commit with
     | None ->
       Graphql_hive_publisher.install_running Graphql_hive_publisher.No_stamped_commit;
       Log.Server.warn "graphql_hive: schema publish off: the server binary has no stamped commit"
     | Some commit ->
       let post ~headers ~body =
         Masc_http_client.request
           ~clock
           ~timeout_sec:(float_of_int timeout_seconds)
           ~max_body_bytes:Graphql_hive_schema_publish.max_answer_bytes
           ~method_:`POST
           ~url:(Graphql_hive_settings.Http_url.to_string registry_url)
           ~headers
           ~body
           ()
       in
       let hive_file name =
         Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path)
              Graphql_hive_publisher.dirname)
           name
       in
       let read_token = read_hive_token ~base_path Install_secret_store.Hive_registry in
       let now () = Eio.Time.now clock in
       let publisher =
         Graphql_hive_publisher.create
           ~pair_path:(hive_file Graphql_hive_publisher.pair_file_name)
           ~target
           ~retry_seconds
           ~sdl:(Graphql_api.sdl ())
           ~commit
           ~author:("masc " ^ Build_version.current)
           ~read_token
           ~same_stamp:same_install_record
           ~post
           ~now
       in
       Graphql_hive_publisher.install_running
         (Graphql_hive_publisher.Started (fun () -> Graphql_hive_publisher.status publisher));
       Eio.Fiber.fork_daemon ~sw (fun () ->
         Graphql_hive_fiber.run
           ~now:(fun () -> Eio.Time.now clock)
           ~on_end:(fun ended ->
             Graphql_hive_publisher.install_running (Graphql_hive_publisher.Ended ended);
             Log.Server.error "graphql_hive: schema publish fiber failed: %s"
               ended.Graphql_hive_fiber.error)
           (fun () ->
             Graphql_hive_publisher.run
               ~sleep:(Eio.Time.sleep clock)
               ~on_status:log_hive_publish_status
               publisher;
             let deployer =
               Graphql_hive_app_deployer.create
                 ~pair_path:(hive_file Graphql_hive_app_deployer.pair_file_name)
                 ~target
                 ~app_name:Graphql_persisted_documents.app_name
                 ~retry_seconds
                 ~bundle:(hive_app_bundle ())
                 ~read_token
                 ~same_stamp:same_install_record
                 ~post
                 ~now
             in
             Graphql_hive_app_deployer.install (fun () ->
               Graphql_hive_app_deployer.status deployer);
             Graphql_hive_app_deployer.run
               ~sleep:(Eio.Time.sleep clock)
               ~on_status:log_hive_deployment_status
               deployer);
         `Stop_daemon))
;;

(* Hive asks for a UUIDv4 X-Request-Id to find a failed report. *)
let hive_request_id_bytes = 16

let hive_request_id () =
  Uuidm.to_string (Uuidm.v4 (Bytes.of_string (Crypto_rng.generate hive_request_id_bytes)))
;;

let log_hive_usage_mode mode =
  let line = "graphql_hive: usage " ^ Graphql_hive_usage_reporter.mode_to_string mode in
  match mode with
  | Graphql_hive_usage_reporter.Sending -> Log.Server.info "%s" line
  | Graphql_hive_usage_reporter.Retrying _
  | Graphql_hive_usage_reporter.Rate_limited
  | Graphql_hive_usage_reporter.Waiting_for_token _
  | Graphql_hive_usage_reporter.Stopped_until_new_record _
  | Graphql_hive_usage_reporter.Stopped_until_restart _ -> Log.Server.warn "%s" line
;;

(* RFC the-registry-knows-who-reads-each-field §3.4: with every layer 3 key
   and a readable hive_usage record, requests queue usage observations in a
   bounded buffer and one daemon fiber turns them into records and sends a
   batch every interval. Otherwise no buffer exists. The shutdown's cleanup
   phase has the fiber send once more, unless stopped or after a 429. However
   the fiber ends, the sink goes with it and one line logs how many records
   were not sent; if an exception ends it, the status read shows that end. *)
let start_graphql_hive_usage ~sw ~clock ~base_path =
  match Graphql_hive_usage_reporter.enabled (Graphql_hive_settings.current ()) with
  | None -> ()
  | Some { endpoint; usage } ->
    let timeout = float_of_int usage.send_timeout_seconds in
    let post ~headers ~body =
      Masc_http_client.request
        ~clock
        ~timeout_sec:timeout
        ~max_body_bytes:Graphql_hive_usage_reporter.max_answer_bytes
        ~method_:`POST
        ~url:endpoint
        ~headers
        ~body
        ()
    in
    let entries = Graphql_api.usage_entries () in
    (match
       Graphql_hive_usage_reporter.create
         ~capacity:usage.buffer_records
         ~max_bytes:usage.buffer_bytes
         ~prepare:(Graphql_api.usage_record entries)
         ~yield:Eio.Fiber.yield
         ~read_token:(read_hive_token ~base_path Install_secret_store.Hive_usage)
         ~same_stamp:same_install_record
         ~post
         ~request_id:hive_request_id
         ~now:(fun () -> Eio.Time.now clock)
     with
     | Error reason ->
       Graphql_hive_usage_reporter.install_running (Graphql_hive_usage_reporter.Token_unread reason);
       Log.Server.warn "graphql_hive: usage reporting off: %s" reason
     | Ok reporter ->
       Graphql_hive_usage_reporter.install_running
         (Graphql_hive_usage_reporter.Started (fun () -> Graphql_hive_usage_reporter.status reporter));
       Graphql_api.install_usage_sink ~client_max_bytes:usage.client_max_bytes (fun observation ->
         Graphql_hive_usage_reporter.add
           reporter
           ~bytes:(Graphql_api.usage_weight observation)
           observation);
       Log.Server.info
         "graphql_hive: usage reporting on: %s every %d s, buffer %d records or %d bytes"
         endpoint
         usage.interval_seconds
         usage.buffer_records
         usage.buffer_bytes;
       let fiber =
         Graphql_hive_usage_fiber.start
           ~sw
           ~clock
           ~interval_seconds:(float_of_int usage.interval_seconds)
           ~on_mode:log_hive_usage_mode
           ~on_end:(fun ended ~not_sent ->
             Graphql_api.remove_usage_sink ();
             match ended with
             | Graphql_hive_usage_fiber.Shut_down ->
               Log.Server.info
                 "graphql_hive: usage: %d records not sent at shutdown (last known state: %s)"
                 not_sent
                 (Graphql_hive_usage_reporter.mode_to_string
                    (Graphql_hive_usage_reporter.mode reporter))
             | Graphql_hive_usage_fiber.Died died ->
               Graphql_hive_usage_reporter.install_running (Graphql_hive_usage_reporter.Ended died);
               Log.Server.error
                 "graphql_hive: usage reporting ended, requests no longer queue usage, %d \
                  records not sent: %s"
                 not_sent
                 died.Graphql_hive_fiber.error)
           reporter
       in
       Shutdown_hooks.register_hive_usage_send (fun () ->
         Graphql_hive_usage_fiber.send_last fiber))
;;

let create_server_state ~sw ~base_path ?input_base_path ~clock ~mono_clock ~net
    ~proc_mgr ~fs ?env ()
    : Mcp_server.server_state =
  let input_base_path =
    (* DET-OK: absent transport input selects the explicit owner BasePath;
       normalization below remains the sole interpretation boundary. *)
    match String.trim (Option.value input_base_path ~default:base_path) with
    | "" -> None
    | raw -> Some raw
  in
  let base_path = Env_config_core.normalize_masc_base_path_input base_path in
  Runtime_params.initialize ~base_path;
  Runtime_params.install_change_observer Connector_trigger_params.announce_param_change;
  Fs_compat.set_fs fs;
  Mcp_eio.set_net net;
  Mcp_eio.set_clock clock;
  Eio_context.set_switch sw;
  Eio_context.set_net net;
  Eio_context.set_clock clock;
  Eio_context.set_mono_clock mono_clock;
  Masc_eio_env.init ~sw ~net ~clock ();
  (* Own detached per-keeper memory-lane fibers on the server root
     switch. After [set_switch] so the lane and provider calls it forks share
     the same long-lived switch (cancelled together at shutdown). *)
  Keeper_memory_lane.init ~sw;
  Keeper_working_context_pass.install ();
  (* Record the full Eio.Stdenv for the piaf-backed Pool in
     Masc_http_client.  Optional: tests / pre-bootstrap callers may
     omit [env], in which case a Masc_http_client request returns
     [Error Pool_unavailable]. *)
  Option.iter Eio_context.set_env env;
  Process_eio.init ~cwd_default:Eio.Path.(fs / base_path) ~proc_mgr ~clock;
  Exec_tap.install_from_env ();
  Adopted_workspace.adopt base_path;
  bootstrap_base_path_config_root ~base_path;
  let config_root = (startup_config_resolution ~base_path).config_root.path in
  Server_slack_connector_config.configure ~config_root;
  Server_connector_credentials.configure_all ~base_path ~config_root;
  warn_ignored_config_root_full_catalogs ~config_root ();
  (match Runtime_model_catalog_boot.select_standalone () with
   | Ok (_ : Llm_provider.Catalog_snapshot.t) -> ()
   | Error detail -> raise (Env_config_core.Config_error detail));
  apply_runtime_toml ~base_path;
  apply_gc_space_overhead ();
  Keeper_runtime_resolved.init ();
  (* Boot-time observability: emit the resolved runtime knobs once, right after
     they freeze. Without this line a knob that is CONFIGURED in runtime.toml but
     did not reach Keeper_runtime_resolved is indistinguishable at runtime from an
     unset one — the exact ambiguity that blocked diagnosing #25128 (idle timeout
     configured yet never observed to fire). The body-timeout override is None
     when unset; stream_idle_timeout_sec resolves to the fail-safe
     floor when unset (stated on the dedicated line below). No existing surface
     exposes the resolved value. *)
  Log.Runtime.info
    ~category:Log.Boundary
    "resolved runtime config: %s"
    (Yojson.Safe.to_string
       (Keeper_runtime_resolved.to_yojson (Keeper_runtime_resolved.current ())));
  (* State the effective streaming idle timeout and whether it
     came from an operator value (runtime.toml) or the fail-safe floor, so operators
     can see the floor is active and raise it if their provider legitimately
     idles longer. *)
  Keeper_runtime_resolved.(
    let idle = (current ()).stream_idle_timeout_sec in
    Log.Runtime.info
      ~category:Log.Boundary
      "keeper stream idle timeout resolved: %.1fs (source: %s)"
      idle.value
      (source_to_string idle.source));
  (* RFC-AC-037: same boot observability for the first-event (TTFT/prefill)
     budget — configured-vs-effective must stay distinguishable at runtime,
     the exact ambiguity #25128 hit for the idle knob. *)
  Keeper_runtime_resolved.(
    let first_event = (current ()).first_event_timeout_sec in
    Log.Runtime.info
      ~category:Log.Boundary
      "keeper first-event (TTFT/prefill) timeout resolved: %.1fs (source: %s)"
      first_event.value
      (source_to_string first_event.source));
  (* The provider-call no-progress threshold: the attempt watchdog's bound and
     the only bound on a tool's provider sub-call. Stated with its source for
     the same reason as the two lines above. *)
  Keeper_runtime_resolved.(
    let threshold = (current ()).provider_call_deadline_sec in
    Log.Runtime.info
      ~category:Log.Boundary
      "keeper provider-call no-progress threshold resolved: %.1fs (source: %s)"
      threshold.value
      (source_to_string threshold.source));
  Keeper_task_owner_backend.install_hooks ();
  Server_dashboard_http_execution_surfaces.install_task_mutation_cache_invalidation
    ~invalidate_full_health_snapshot:
      Server_routes_http_runtime.invalidate_full_health_snapshot
    ();
  Server_dashboard_http.install_goal_projection_observer ();
  Server_gate_connector_broadcast.install ~sw;
  External_activity_capture.install ~sw;
  Keeper_lifecycle_reservation.install_reopen_observer Keeper_fork_workspace.owner_changed;
  Keeper_registry.install_state_change_observer (fun ~base_path change ->
    (match change with
     | Membership_changed | Lifecycle_phase_changed -> Keeper_fork_workspace.owner_changed ~base_path
     | Failure_reason_changed -> ());
    Server_routes_http_runtime.invalidate_full_health_snapshot_for_registry_change ~base_path change);
  Keeper_registry_broadcast.install_before_composite_changed
    Server_dashboard_http_keeper_api_types.invalidate_keeper_composite_cache;
  Keeper_gate_broadcast.install_before_gate_changed
    Server_dashboard_http.invalidate_gate_snapshots;
  Keeper_waiting_inventory_broadcast.install_health_change_observer
    Server_routes_http_runtime.invalidate_full_health_snapshot_for_workspace;
  Server_schedule_invalidation.start ~sw ~mono_clock;
  Server_runtime_assignment_broadcast.install ~sw;
  Server_runtime_config_broadcast.install ~sw;
  Server_candle_broadcast.install ();
  Operator_pending_confirm.install_change_observer
    Server_routes_http_runtime.invalidate_full_health_snapshot_for_workspace;
  Keeper_owner.install_state_change_observer
    Server_routes_http_runtime.invalidate_full_health_snapshot;
  Server_keeper_event_queue_broadcast.install ~sw;
  Skill_catalog_snapshot_service.install_publication_observer
    (Server_skill_catalog_broadcast.publication_observer
       ~invalidate_full_health:Server_routes_http_runtime.invalidate_full_health_snapshot);
  let state =
    Mcp_eio.create_state_eio ~sw ~proc_mgr ~fs ~clock
      ~mono_clock ~net
      ~base_path
  in
  let config_resolution =
    startup_config_resolution ~base_path |> Config_dir_resolver.to_json
  in
  let config = Mcp_server.workspace_config state in
  Server_dashboard_observation_broadcast.install ~state ~sw ~mono_clock;
  Server_provider_rest_broadcast.install ~sw ~clock ~config
    ~tell_operator:Server_runtime_alerts.tell_operator;
  Server_keeper_cost_broadcast.install ~sw ~clock ~config;
  Runtime_metrics_history.install ~sw ~clock ~config;
  Server_turn_preview_broadcast.install ~sw ~clock;
  Workspace_dataset_event.install_store_observers
    ~before_backlog_announce:(fun ~base_path:_ ~committed_tasks_dir:_ ->
      Server_dashboard_http_core_cache.invalidate_planning_projections ()) ();
  Lane_inventory.install ();
  Server_memory_health_broadcast.install ~sw ~mono_clock ~config;
  Server_dashboard_http_keeper_memory_health.install ~sw ();
  let report_source_health _ =
    Server_routes_http_runtime.invalidate_full_health_snapshot ();
    Dashboard_observation_commit.process_written `Health
  in
  Server_rocq_source_events.start ~sw ~mono_clock ~report:report_source_health;
  Eval_calibration.install_written_observer (fun ~base_path ->
    Graphql_api.invalidate_harness_health_cache ~base_path ();
    Workspace_dataset_event.announce Workspace_dataset_event.Harness_verdicts);
  Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper ->
    Workspace_dataset_event.announce (Workspace_dataset_event.Keeper_oauth_attempts { keeper }));
  (* The Clients roster draws what an agent record says (listed, type,
     status, current Task, Keeper) and what the workspace state lists as
     active. A heartbeat that moves only last_seen changes neither. *)
  Workspace_agent_record.install_rows_changed_observer (fun _ ->
    Workspace_dataset_event.announce Workspace_dataset_event.Clients);
  let path_diagnostics =
    Server_base_path_diagnostics.detect
      ?input_base_path
      ~effective_base_path:config.base_path
      ~effective_masc_root:(Workspace.masc_dir config)
      ()
    |> Server_base_path_diagnostics.to_yojson
  in
  Server_startup_state.note_input_base_path input_base_path;
  Server_startup_state.note_runtime_resolution ~path_diagnostics
    ~config_resolution;
  (* Wire the piaf connection pool's Otel_metric_store exporter.
     Metric registration itself runs at [Otel_metric_store] module load; this
     call is the explicit dependency-order anchor and warms the snapshot
     accessor so a misconfigured pool surfaces here rather than at first
     telemetry export. *)
  Pool_metrics.register ();
  state

let restore_persisted_sessions (state : Mcp_server.server_state) =
  Session.restore_from_disk state.session_registry
    ~agents_path:(Workspace.agents_dir (Mcp_server.workspace_config state))

(* Startup maintenance extracted to
   [Server_runtime_startup_maintenance] (godfile decomp). *)
include Server_runtime_startup_maintenance

let bootstrap_server_state_blocking (state : Mcp_server.server_state) =
  (* [create_server_state] normally resets this after config bootstrap, but
     direct state constructors used by tests and execute contexts can leave a
     stale process-global config resolution in place. *)
  Config_dir_resolver.reset ();
  let (_init_msg : string) = Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
  Mcp_server.set_sse_callback state Sse.broadcast


type lazy_startup_task = Restore_sessions

type lazy_startup_group = {
  group_name : string;
  tasks : lazy_startup_task list;
}

let lazy_startup_plan () =
  [ { group_name = "initialize"; tasks = [ Restore_sessions ] } ]

let lazy_startup_task_name = function
  | Restore_sessions -> "restore_sessions"

let names_of_lazy_plan plan =
  List.concat_map (fun group -> List.map lazy_startup_task_name group.tasks) plan

let lazy_startup_task_names () = names_of_lazy_plan (lazy_startup_plan ())

type startup_failure_disposition =
  | Fatal_pre_ready
  | Degraded_after_ready

let startup_failure_disposition ~state_ready =
  if state_ready then Degraded_after_ready else Fatal_pre_ready

type owner_initialization_error =
  | Runtime_config_read_failed of string
  | Native_execution_runtime_failed of Runtime_agent_execution_runtime.initialization_error
  | Native_execution_runtime_unavailable
  | Domain_budget_exceeded of Domain_budget.error
  | Keeper_config_recovery_failed of Keeper_config_journal.report
  | Run_registry_already_installed of
      [ `Exact_lane | `Fusion | `Goal_verification | `Verification ]
  | Account_access_already_published
  | Keeper_persistence_preparation_failed of
      Server_bootstrap_loops.keeper_persistence_prepare_error
  | Keeper_persistence_claim_failed of
      Server_bootstrap_loops.keeper_persistence_claim_error
  | Keeper_persistence_start_failed of
      Server_bootstrap_loops.keeper_persistence_start_error
  | Startup_path_guard_rejected of Server_base_path_diagnostics.t
  | Lazy_startup_barrier_failed of Server_startup_state.lazy_prepare_error
  | Readiness_transition_failed of Server_startup_state.state_ready_error
  | Readiness_publication_failed of
      { observed_phase : Server_startup_state.phase
      }

exception Owner_initialization_failed of owner_initialization_error

type initialized_owner_state =
  { state : Mcp_server.server_state
  ; path_diagnostics : Server_base_path_diagnostics.t
  ; prepared_keeper_persistence : Server_bootstrap_loops.prepared_keeper_persistence
  ; domain_pool : Domain_pool.t
  ; access : Runtime_account_access.published
    (* The access the state was initialized on. Activation reads it here, so
       its lanes start on that access and on no other. *)
  }

type activated_owner_state =
  { state : Mcp_server.server_state
  ; path_diagnostics : Server_base_path_diagnostics.t
  ; domain_pool : Domain_pool.t
  }

let owner_initialization_error_to_string = function
  | Runtime_config_read_failed detail ->
    "runtime config observation failed: " ^ detail
  | Native_execution_runtime_failed error ->
    "native execution runtime initialization failed: "
    ^ Runtime_agent_execution_runtime.initialization_error_to_string error
  | Native_execution_runtime_unavailable ->
    "initialized native execution runtime is unavailable"
  | Domain_budget_exceeded error ->
    "executor domain budget refused: " ^ Domain_budget.error_to_string error
  | Keeper_config_recovery_failed report ->
    let detail = match report.Keeper_config_journal.outcome with
      | Journal_corrupt detail -> detail
      | Recovery_failed { detail; notes } -> String.concat "; " (detail :: notes)
      | No_journal | Recovered_rolled_back _ -> "recovery completion was not accepted"
    in
    "keeper configuration recovery failed: " ^ detail
  | Run_registry_already_installed `Fusion ->
    "Fusion run registry already has a process owner"
  | Run_registry_already_installed `Verification ->
    "Verification run registry already has a process owner"
  | Run_registry_already_installed `Goal_verification ->
    "Goal verification run registry already has a process owner"
  | Run_registry_already_installed `Exact_lane ->
    "Exact lane run registry already has a process owner"
  | Account_access_already_published ->
    Runtime_account_access.publish_error_to_string Runtime_account_access.Already_published
  | Keeper_persistence_preparation_failed error ->
    "Keeper persistence preparation failed: "
    ^ Server_bootstrap_loops.keeper_persistence_prepare_error_to_string error
  | Keeper_persistence_claim_failed error ->
    "Keeper persistence claim failed: "
    ^ Server_bootstrap_loops.keeper_persistence_claim_error_to_string error
  | Keeper_persistence_start_failed error ->
    "Keeper persistence Keeper-loop start failed: "
    ^ Server_bootstrap_loops.keeper_persistence_start_error_to_string error
  | Startup_path_guard_rejected diagnostics ->
    Option.value
      diagnostics.Server_base_path_diagnostics.warning
      ~default:"startup path guard rejected malformed runtime state"
  | Lazy_startup_barrier_failed error ->
    Server_startup_state.lazy_prepare_error_to_string error
  | Readiness_transition_failed error ->
    Server_startup_state.state_ready_error_to_string error
  | Readiness_publication_failed { observed_phase } ->
    Printf.sprintf
      "owner readiness publication failed (observed_phase=%s)"
      (Server_startup_state.phase_to_string observed_phase)

(* Shorter than the first provider to close an idle connection in RFC-0492
   §1.2, where api.z.ai closed 25 s after the response was read. The cache
   counts idle time on the monotonic clock from when it parks a connection,
   which comes after that read, and a request takes none idle for longer than
   this. A request still meets a connection api.z.ai has closed when the
   read-to-park delay plus the time the next request takes to reach api.z.ai
   exceed the 5 s between the two, or when api.z.ai closes sooner than §1.2
   measured. *)
let provider_connection_idle_ttl_s = 20.0

let install_run_change_broadcasts () =
  let broadcast registry () =
    Sse.broadcast ~about:Sse_about.Workspace (Sse_event.Internal_agent_runs.to_json registry)
  in
  Atomic.set
    Verification_run_registry.change_observer_fn
    (broadcast Sse_event.Internal_agent_runs.Verification);
  Atomic.set
    Goal_verification_run_registry.change_observer_fn
    (broadcast Sse_event.Internal_agent_runs.Goal_verification);
  Atomic.set
    Exact_lane_run_registry.change_observer_fn
    (broadcast Sse_event.Internal_agent_runs.Exact_lane)
;;

let initialize_owner_state_blocking
      ~sw
      ~runtime_sw
      ~env
      ~access
      ?input_base_path
      ~accept_store_quarantine
      ~clock
      ~mono_clock
      ~net
      ~domain_mgr
      ~proc_mgr
      ~fs
      ()
  =
  let base_path = Runtime_account_access.published_base_path access in
  (* The turns that [Runtime_account_access.authorize_native] refuses for what
     persons left under the workspace of a single user are named once here,
     before a Keeper meets the refusal (issue #51414). A multi-account process
     refuses the native read and full tools whatever is under the workspace,
     so it names nothing. *)
  (match
     Runtime_account_access.person_homes_notice
       (Runtime_account_home_layout.persons_remain ~base_path)
   with
   | None -> ()
   | Some notice -> Log.Server.warn "%s" notice);
  (* DET-OK: the optional transport spelling and the required owner BasePath
     denote the same requested path when the former is absent. *)
  let requested_base_path = Option.value input_base_path ~default:base_path in
  let base_path =
    match Systhread_host.run ~label:"bootstrap-realpath-base-path" (fun () -> Unix.realpath base_path) with
    | canonical -> canonical
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception ((Unix.Unix_error _ | Sys_error _) as exception_) ->
      let backtrace = Printexc.get_raw_backtrace () in
      let failure : Server_bootstrap_loops.keeper_persistence_failure =
        { phase = Server_bootstrap_loops.Resolving_base_path
        ; base_path
        ; cause =
            Server_bootstrap_loops.Base_path_identity_unavailable_cause
              { exception_; backtrace }
        }
      in
      raise
        (Owner_initialization_failed
           (Keeper_persistence_preparation_failed
              (Server_bootstrap_loops.Preparation_base_path_identity_unavailable
                 failure)))
  in
  let path_diagnostics =
    Server_base_path_diagnostics.detect
      ~input_base_path:requested_base_path
      ~effective_base_path:base_path
      ~effective_masc_root:(Common.masc_dir_from_base_path ~base_path)
      ()
  in
  Server_base_path_diagnostics.log_startup_warning path_diagnostics;
  if Server_base_path_diagnostics.startup_should_abort path_diagnostics
  then
    raise
      (Owner_initialization_failed
         (Startup_path_guard_rejected path_diagnostics));
  Fs_compat.set_fs fs;
  Startup_progress.enter Startup_progress.Restoring_records;
  (* Restore durable configuration before constructing any state from it.
     A failed read/restore is an initialization error, as for the other
     authoritative stores; it cannot publish a ready owner. *)
  let recovery =
    Server_bootstrap_maintenance.recover_keeper_config_journal_on_startup ~base_path
  in
  (match recovery.Keeper_config_journal.outcome with
   | No_journal | Recovered_rolled_back _ -> ()
   | Journal_corrupt _ | Recovery_failed _ ->
     raise (Owner_initialization_failed (Keeper_config_recovery_failed recovery)));
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let fusion_registry =
    Filename.concat masc_dir Fusion_run_registry.storage_filename
    |> Fusion_run_registry.replay
  in
  (match Fusion_run_registry.install_global fusion_registry with
   | Ok () -> ()
   | Error Fusion_run_registry.Already_installed ->
     raise
       (Owner_initialization_failed
          (Run_registry_already_installed `Fusion)));
  let verification_registry =
    Filename.concat masc_dir Verification_run_registry.storage_filename
    |> Verification_run_registry.replay
  in
  (match Verification_run_registry.install_global verification_registry with
   | Ok () -> ()
   | Error Verification_run_registry.Already_installed ->
     raise
       (Owner_initialization_failed
          (Run_registry_already_installed `Verification)));
  let goal_verification_registry =
    Filename.concat masc_dir Goal_verification_run_registry.storage_filename
    |> Goal_verification_run_registry.replay
  in
  (match
     Goal_verification_run_registry.install_global goal_verification_registry
   with
   | Ok () -> ()
   | Error Goal_verification_run_registry.Already_installed ->
     raise
       (Owner_initialization_failed
          (Run_registry_already_installed `Goal_verification)));
  let exact_lane_registry =
    Filename.concat masc_dir Exact_lane_run_registry.storage_filename
    |> Exact_lane_run_registry.replay
  in
  (match Exact_lane_run_registry.install_global exact_lane_registry with
   | Ok () -> ()
   | Error Exact_lane_run_registry.Already_installed ->
     raise
       (Owner_initialization_failed
          (Run_registry_already_installed `Exact_lane)));
  install_run_change_broadcasts ();
  (* [main_eio] adopts the normalized operator input before entering Eio.
     Replace that preflight value with the canonical owner identity before
     [Workspace.default_config_uncached] constructs its backend, otherwise the
     config record says canonical while its backend still follows an alias. *)
  Adopted_workspace.adopt base_path;
  Discovery_cache.set_env ~sw ~clock ~net;
  Gc_sampler.run ~sw ~clock ~interval:30.0;
  (* The activity-events parse cache alongside the heap gauges: it is retained
     for the life of each day file, so its size is a steady state rather than
     churn, and 30s is often enough to see it move when retention sweeps.
     Sampled here rather than inside [Gc_sampler] so neither that module nor
     [Activity_graph] gains a dependency on the other. *)
  (* The maintenance loops open their named switch once per iteration, not
     once per fiber: the runtime-events ring keeps a name only until it is
     overwritten, so a tracer attached later sees the per-iteration names. *)
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Switch.run ~name:"activity-cache-gauges" (fun _ ->
      (try
         let stats = Activity_graph.cache_stats () in
         Otel_metric_store.set_gauge
           Otel_metric_store.metric_activity_cache_files
           (float_of_int stats.Activity_graph.past_day_files);
         Otel_metric_store.set_gauge
           Otel_metric_store.metric_activity_cache_records
           (float_of_int stats.Activity_graph.past_day_records)
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Server.warn "activity cache gauge sample failed: %s" (Printexc.to_string exn)));
      Eio.Time.sleep clock 30.0;
      loop ()
    in
    loop ());
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Time.sleep clock 5.0;
      Eio.Switch.run ~name:"tool-usage-flush" (fun _ ->
      (try Keeper_registry_tool_usage_persistence.flush_all_dirty () with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn
           "tool_usage flush_all_dirty failed: %s"
           (Printexc.to_string exn)));
      loop ()
    in
    loop ());
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Time.sleep clock 2.0;
      Eio.Switch.run ~name:"trajectory-flush" (fun _ ->
      (try Trajectory.flush_all_pending () with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn
           "trajectory flush_all_pending failed: %s"
           (Printexc.to_string exn)));
      loop ()
    in
    loop ());
  (* Initial owner preparation can checkpoint durable queue state, before
     the shared runtime pool or Keeper lanes are activated. *)
  Keeper_event_queue_snapshot_codec.install ~sw (Minor_heap.domain_mgr minor_heap domain_mgr);
  let t0 = Eio.Time.now clock in
  Llm_metric_bridge.install ();
  Log.Server.info
    "Llm_metric_bridge installed (masc_llm_provider_http_status_total, inference-events JSONL)";
  Backend.FileSystem.set_mutex_observers
    ~acquire:(fun ~op ~seconds ->
      Otel_metric_store.observe_histogram
        Otel_metric_store.metric_backend_mutex_acquire_sec
        ~labels:[ "op", op ]
        seconds)
    ~held:(fun ~op ~seconds ->
      Otel_metric_store.observe_histogram
        Otel_metric_store.metric_backend_mutex_held_sec
        ~labels:[ "op", op ]
        seconds);
  Log.Server.info "Backend_mutex_metrics installed (masc_backend_mutex_* metrics)";
  Fd_accountant.install_observers
    ~nofile_soft_limit:Keeper_fd_pressure.process_nofile_soft_limit
    ~on_resource_error:(fun ~kind error exn ->
      let kind_name = Fd_accountant.kind_to_string kind in
      let error_name = Fd_accountant.resource_error_to_string error in
      let site = "fd_accountant." ^ kind_name in
      Log.Server.error
        "Fd_accountant observed OS resource error kind=%s error=%s exception=%s"
        kind_name
        error_name
        (Printexc.to_string exn);
      match error with
      | Fd_accountant.Process_fd_exhausted
      | Fd_accountant.System_fd_exhausted ->
        Keeper_fd_pressure.note_exception ~site exn
      | Fd_accountant.Storage_space_exhausted ->
        Keeper_disk_pressure.note_exception ~site exn);
  Log.Server.info "Fd_accountant OS resource observers installed";
  Provider_connection_cache_ref.install ~sw ~mono_clock
    ~idle_ttl_seconds:provider_connection_idle_ttl_s;
  Log.Server.info "Provider connection cache installed idle_ttl_s=%.0f"
    provider_connection_idle_ttl_s;
  Runtime_log_sink.install ();
  Log.Server.info
    "Runtime_log_sink installed (agent core -> MASC structured log)";
  (* A multi-account installation runs the Keepers its authorization log
     names, so its boot makes no Keeper definition (RFC
     a-persons-keeper-runs-on-the-engine, S1). *)
  let fresh_root = Server_bootstrap_maintenance.Refilled in
  Startup_progress.enter Startup_progress.Creating_server_state;
  let state, t1, prepared_keeper_persistence =
    match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root
      (fun ~runtime_config_path:locked_runtime_config_path ->
  (* Keep constructor configuration reads, runtime publication and owner
     inventory preparation in one journal-free observation interval. No
     manifest lock is acquired here; composite writers keep their established
     manifest-before-runtime lock order. *)
  let state =
    create_server_state
      ~sw
      ~base_path
      ~input_base_path:requested_base_path
      ~clock
      ~mono_clock
      ~net
      ~proc_mgr
      ~fs
      ~env
      ()
  in
  let runtime_config_path = match Runtime.config_path () with
    | Some path when not (String.equal path locked_runtime_config_path) ->
      raise (Owner_initialization_failed
        (Runtime_config_read_failed "runtime configuration path changed during initial configuration admission"))
    | path -> path in
  let runtime_config_observation =
    match runtime_config_path with
    | None -> Error Runtime_startup_state.Config_missing
    | Some runtime_config_path ->
      Runtime.load_config_observation ~runtime_config_path ()
      |> Result.map_error (fun detail -> Runtime_startup_state.Config_unreadable { detail })
  in
  let runtime_initialization = match runtime_config_observation with
    | Error reason -> Error reason
    | Ok observation ->
      Runtime.init_default_degraded_observation observation
      |> Result.map_error (fun error ->
        Runtime_startup_state.Config_invalid
          { detail = Runtime.strict_init_error_to_string error })
  in
  (match runtime_initialization with
   | Ok Runtime.Initialized ->
     Log.Server.info "Runtime default initialized: %s" (Runtime.get_default_runtime_id ())
   | Ok (Runtime.Initialized_degraded degradation) ->
     Log.Server.warn "Runtime initialized in degraded catalog mode: %s"
       (Runtime.startup_degradation_to_string degradation)
   | Error reason ->
     Runtime.enter_setup_required ~reason ();
     Log.Server.warn "%s Owner-authenticated settings remain available."
       (Runtime_startup_state.message reason));
  (match runtime_config_observation with
   | Error _ -> ()
   | Ok runtime_config_observation ->
  (match
     Server_skill_snapshot_runtime.refresh_from_observation
       ~base_path
       runtime_config_observation
   with
   | Error error ->
     Log.Server.error
       "Skill snapshot workspace rejected at boot: %s"
       (Server_skill_snapshot_runtime.error_to_string error)
   | Ok Workspace_retired ->
     Log.Server.warn "Skill snapshot workspace retired during boot publication"
   | Ok (Published _ | Unchanged _) ->
     (* The publication logged the config state it published, naming the reason
        and the runtime.toml path when the [skills] table was rejected. *)
     Option.iter
       (Log.Server.warn "%s")
       (Server_skill_snapshot_runtime.boot_notice
          ~runtime_config_path:runtime_config_observation.Runtime.path
          ~source_text:runtime_config_observation.Runtime.source_text)));
  (match runtime_initialization, runtime_config_path with
   | Ok _, Some path ->
     (try configure_exact_output_registry ~config_root:(Filename.dirname path) () with
      | Env_config_core.Config_error reason ->
        Log.Server.warn
          "Exact-output authority unavailable: %s. Conversational runtime remains available. Configure internal lanes to enable affected features."
          reason)
   | Error _, _ | Ok _, None -> ());
  let t1 = Eio.Time.now clock in
  Log.Server.info "State created (runtime state) in %.1fs" (t1 -. t0);
  bootstrap_server_state_blocking state;
  (* A restored operation may reach a healthy Keeper before the Slack
     gateway has loaded its app files. Wait only on the Slack reply path. *)
  Slack_apps.begin_keeper_app_load ();
  Startup_progress.enter Startup_progress.Installing_keeper_owners;
  (* Shutdown admission restore below is mailbox-linearized by the Keeper
     Owner. Install the inventory before persistence preparation so a durable
     shutdown fence can be restored on a real process restart. The operation
     runner remains dormant until the corresponding Keeper registry entry is
     healthy, so queued chat work cannot run across this pre-ready boundary. *)
  let keeper_owner_count =
    match
      Keeper_owner_registry.install_from_store
        ~sw
        ~operation_runner:
          (Some
             (Server_routes_http_keeper_stream.operation_runner ~state ~clock
                ~turn_reactions:(Server_slack_turn_reactions.start ~sw ~clock)))
        (Mcp_server.workspace_config state)
    with
    | Ok count -> count
    | Error error -> raise (Keeper_owner_registry.Install_failed error)
  in
  Log.Keeper.info
    "keeper_owner: installed %d single-owner actor(s) before persistence recovery"
    keeper_owner_count;
  let prepared_keeper_persistence =
    match
      Server_bootstrap_loops.prepare_keeper_persistence
        ~requested_base_path
        ~accept_store_quarantine
        ~config:(Mcp_server.workspace_config state)
        ()
    with
    | Ok prepared -> prepared
    | Error error ->
      raise
        (Owner_initialization_failed
           (Keeper_persistence_preparation_failed error))
  in
  (state, t1, prepared_keeper_persistence)) with
    | Ok initialized -> initialized
    | Error detail ->
      raise (Owner_initialization_failed (Runtime_config_read_failed detail))
  in
  Runtime_settings.ensure_init ();
  Runtime_params.restore ~base_path;
  Log.Server.info "Runtime_params restored from %s" base_path;
  Keeper_crash_persistence.start_drain_fiber ~sw ~clock;
  (* Started here, after both boot paths have applied the workspace
     runtime.toml (the stdio one applies it in [create_server_state]) and the
     Keeper owners are installed, under the base path they were installed
     for. The heap the boot reached before this point still shows in the
     first line as top_heap_mib (#30673). *)
  if Env_config.Process_memory_log.enabled ()
  then
    Server_memory_log.run
      ~sw
      ~clock
      ~base_path:(Mcp_server.workspace_config state).base_path
      ~interval_sec:(Env_config.Process_memory_log.interval_sec ());
  Log.Server.info "Bootstrap completed in %.1fs" (Eio.Time.now clock -. t1);
  let stale_threshold_hours = 12 in
  let build = Build_identity.current () in
  (match build.binary_commit, build.binary_commit_age_seconds with
   | Some binary_commit, Some age
     when age > stale_threshold_hours * Masc_time_constants.hour_int ->
     let hours = age / Masc_time_constants.hour_int in
     Log.Server.warn
       "Server binary commit %s is %d hours old (>%dh threshold). Rebuild + restart recommended to pick up newer fixes; see /health build.binary_commit_age_seconds."
       binary_commit
       hours
       stale_threshold_hours
   | _ -> ());
  Startup_progress.enter Startup_progress.Starting_executors;
  (* One budget for every domain of the process. The calling
     domain counts as one; the systhread host, the snapshot codec and the
     optional serving domain each report their own. *)
  let main_domain = 1 in
  let fixed_domains =
    main_domain + Systhread_host.domain_count
    + Keeper_event_queue_snapshot_codec.domain_count
    + (if Env_config.Transport.serving_domain_enabled () then 1 else 0)
  in
  let budget =
    match
      Domain_budget.plan ~recommended:(Domain.recommended_domain_count ())
        ~fixed:fixed_domains ~override:(Env_config.Executor.domain_count_override ())
    with
    | Ok budget -> budget
    | Error error -> raise (Owner_initialization_failed (Domain_budget_exceeded error))
  in
  (* The pools belong to the outer runtime switch, like the codec runtime
     below. Graceful shutdown fails the session switch [sw]. A cancelled
     service may still submit pool work from a [Cancel.protect] cleanup (a
     cancelled completion review rereads its verifier records through
     [Lane_addon_tool_request_owner.load_chain]). Workers on [sw] would be
     cancelled with it, and [Eio.Executor_pool.submit] waits for a worker to
     take the job, so the session switch would never finish and the process
     deadline would end the shutdown. *)
  let domain_pool, read_pool =
    create_domain_pools ~sw:runtime_sw ~domain_mgr ~shared:budget.Domain_budget.shared_pool
      ~read:budget.Domain_budget.read_pool
  in
  install_domain_pool_references ~read:read_pool domain_pool;
  Server_pending_confirm_expiry.start ~sw ~clock ~mono_clock ~state;
  Systhread_host.start ~minor_heap ();
  (match Runtime_agent_execution_runtime.initialize ~sw:runtime_sw ~domain_mgr
      ~domain_count:budget.Domain_budget.execution_codec with
   | Ok () -> ()
   | Error error ->
     raise (Owner_initialization_failed (Native_execution_runtime_failed error)));
  (* Owners are registered and shutdown fences restored, but no Keeper loop
     has been claimed or started. Canonical journal projection now has its
     application-owned runtime; its Eio reads run outside registry locks and
     operation Store transactions. *)
  let runtime = match Runtime_agent_execution_runtime.get () with
    | Some runtime -> runtime
    | None -> raise (Owner_initialization_failed Native_execution_runtime_unavailable) in
  Startup_progress.enter Startup_progress.Settling_restarts;
  (match Keeper_direct_native_continuation.complete_restart_settlements ~runtime ~base_path with
   | Ok count -> Log.Keeper.info "keeper_owner: completed startup journal settlement for %d owner(s)" count
   | Error error -> raise (Keeper_owner_registry.Install_failed error));
  let log = if Domain_budget.within_limit budget then Log.Server.info else Log.Server.warn in
  log
    "Executor domains: %d shared pool + %d read pool + %d execution codec + %d fixed = %d (limit %d = recommended %d - 1)"
    budget.Domain_budget.shared_pool budget.Domain_budget.read_pool
    budget.Domain_budget.execution_codec
    budget.Domain_budget.fixed (Domain_budget.total budget) budget.Domain_budget.limit
    (Domain.recommended_domain_count ());
  { state; path_diagnostics; prepared_keeper_persistence; domain_pool; access }

(* Copies and deletions are two events, so they get two lines with two
   sample budgets. One line held both and cut the shared sample at ten: a
   version bump copies enough to fill it, and the deleted paths never
   reached the line. A deletion is a distribution asset retiring, and its
   name is the whole message. *)
let sync_managed_assets_from_binary_result ~label ~domain ~edit_layer ~dest_dir () =
  let sync =
    Managed_asset_sync.sync
      ~domain
      ~edit_layer
      ~read:Embedded_config.read
      ~files:Embedded_config.file_list
      ~dest_dir
      ()
  in
  Option.iter
    (fun line -> Log.Misc.info "%s" line)
    (Managed_asset_sync.distribution_line ~label sync);
  Option.iter
    (fun line -> Log.Misc.warn "%s" line)
    (Managed_asset_sync.removed_line ~label sync);
  List.iter
    (fun line -> Log.Misc.warn "%s" line)
    (Managed_asset_sync.operator_edit_lines ~label sync);
  List.iter
    (fun (rel, msg) -> Log.Misc.warn "%s asset sync failed: %s: %s" label rel msg)
    sync.Managed_asset_sync.failed;
  sync

let sync_managed_assets_from_binary ~label ~domain ~edit_layer ~dest_dir () =
  ignore (sync_managed_assets_from_binary_result ~label ~domain ~edit_layer ~dest_dir ())

(* Validate the MCP surface TOMLs (config/mcp/*.toml): they are the
   resources/templates/prompts catalogue prose and the server description,
   read once at boot. *)
let validate_embedded_mcp_surface () =
  match
    Mcp_surface_toml.validate_embedded
      ~read:Embedded_config.read
      ~files:Embedded_config.file_list
  with
  | Ok () -> ()
  | Error message -> failwith (Printf.sprintf "embedded mcp surface: %s" message)

(* Prompt files are written with an fsync each; tool and MCP files are not
   (Managed_asset_sync.asset_write, #37503). A crash can leave a prompt
   torn with its frontmatter whole, and the edit layer below,
   Prompt_registry.promote_file_edit, would read that as an operator edit
   and keep it as an override (#38741). Tools and MCP have no edit layer,
   so the next boot rewrites a torn file from the binary. *)
let bootstrap_prompt_assets ~base_path =
  sync_managed_assets_from_binary
    ~label:"prompt"
    ~domain:Managed_asset_sync.Prompts
    ~edit_layer:
      (Managed_asset_sync.Prompt_overrides (Prompt_registry.promote_file_edit ~base_path))
    ~dest_dir:(Config_dir_resolver.prompts_dir ())
    ()

(* Converge shipped Keeper OAuth provider declarations and setup guides onto
   the binary's embedded copies (hard-cutting stale pre-manifest files on
   upgrade, retiring removed shipped declarations, and promoting intentional
   operator edits into [<config-root>/identity-overrides/]), then point
   [Keeper_oauth_declarations] at the synced runtime directories. *)
let bootstrap_identity_assets () =
  let client_setup_dir_path = Config_dir_resolver.identity_client_setup_dir () in
  let identity_dir_path = Config_dir_resolver.identity_dir () in
  let overrides_dir = Config_dir_resolver.identity_overrides_dir () in
  let setup_sync =
    sync_managed_assets_from_binary_result
      ~label:"identity-client-setup"
      ~domain:Managed_asset_sync.Identity_client_setup
      ~edit_layer:Managed_asset_sync.No_edit_layer
      ~dest_dir:client_setup_dir_path
      ()
  in
  let client_setup_dir =
    if setup_sync.Managed_asset_sync.failed = [] then Some client_setup_dir_path else None
  in
  let promote ~file ~embedded ~edited =
    match
      Keeper_oauth_declarations.promote_file_edit
        ~overrides_dir
        ~client_setup_dir
        ~file
        ~embedded
        ~edited
    with
    | Keeper_oauth_declarations.Promoted { key } ->
      Managed_asset_sync.Override_promoted { key }
    | Keeper_oauth_declarations.Override_exists { key } ->
      Managed_asset_sync.Override_already_exists { key }
    | Keeper_oauth_declarations.Not_promotable { reason } ->
      Managed_asset_sync.Override_not_promotable { reason }
  in
  let identity_sync =
    sync_managed_assets_from_binary_result
      ~label:"identity"
      ~domain:Managed_asset_sync.Identity
      ~edit_layer:(Managed_asset_sync.File_overrides promote)
      ~dest_dir:identity_dir_path
      ()
  in
  let identity_dir =
    if identity_sync.Managed_asset_sync.failed = [] then Some identity_dir_path else None
  in
  Keeper_oauth_declarations.set_runtime_dirs
    { Keeper_oauth_declarations.identity_dir; overrides_dir; client_setup_dir }

(* Converge shipped TUI theme palettes onto the binary's embedded copies so
   stale pre-manifest base16 files cannot linger after upgrades. Post-sync edits
   are preserved beside the file instead of discarded. *)
let bootstrap_theme_assets () =
  let preserve ~file:_ ~embedded:_ ~edited:_ =
    Managed_asset_sync.Override_not_promotable
      { reason = "themes have no separate override store; pass --themes-dir to customize" }
  in
  sync_managed_assets_from_binary
    ~label:"theme"
    ~domain:Managed_asset_sync.Themes
    ~edit_layer:(Managed_asset_sync.File_overrides preserve)
    ~dest_dir:(Config_dir_resolver.themes_dir ())
    ()

(* A probe reads the prompts; it does not own the runtime directory. The
   server's sync is the only writer there, so the manifest's digests only
   ever describe what this server wrote. The probe unpacks its own
   binary's prompts into a directory of its own, removed at exit, and
   reads the workspace's saved overrides on top. *)
let bootstrap_prompt_registry_from_binary ~base_path =
  let dir = Filename.temp_dir "masc-probe-prompts" "" in
  at_exit (fun () ->
    try Fs_compat.remove_tree dir with
    | Sys_error msg | Invalid_argument msg ->
      Log.Misc.warn "probe prompt directory %s was not removed: %s" dir msg
    | Unix.Unix_error (error, operation, argument) ->
      Log.Misc.warn
        "probe prompt directory %s was not removed: %s(%s): %s"
        dir
        operation
        argument
        (Unix.error_message error));
  let sync =
    Managed_asset_sync.sync
      ~domain:Managed_asset_sync.Prompts
      ~edit_layer:Managed_asset_sync.No_edit_layer
      ~read:Embedded_config.read
      ~files:Embedded_config.file_list
      ~dest_dir:dir
      ()
  in
  List.iter
    (fun (rel, msg) -> Log.Misc.warn "probe prompt unpack failed: %s: %s" rel msg)
    sync.Managed_asset_sync.failed;
  Prompt_defaults.bootstrap_markdown_dir ~workspace_path:base_path ~prompt_markdown_dir:dir

let bootstrap_prompt_state ~boot_stage (state : Mcp_server.server_state) =
  let config = Mcp_server.workspace_config state in
  Config_dir_resolver.log_warnings ~context:"ServerBootstrap" ();
  Config_dir_resolver.log_resolution ~context:"ServerBootstrap" ();
  boot_stage "resolved";
  (* Converge the runtime prompt markdown and tool definition dirs onto the
     binary-embedded assets before anything scans them (#20929: merged
     prompt edits never reached the runtime dir otherwise). *)
  boot_stage "prompt_assets.begin";
  bootstrap_prompt_assets ~base_path:config.base_path;
  boot_stage "prompt_assets.end";
  boot_stage "tool_assets.begin";
  sync_managed_assets_from_binary
    ~label:"tool"
    ~domain:Managed_asset_sync.Tools
    ~edit_layer:Managed_asset_sync.No_edit_layer
    ~dest_dir:(Config_dir_resolver.tools_dir ())
    ();
  boot_stage "tool_assets.end";
  boot_stage "mcp_assets.begin";
  sync_managed_assets_from_binary
    ~label:"mcp"
    ~domain:Managed_asset_sync.Mcp
    ~edit_layer:Managed_asset_sync.No_edit_layer
    ~dest_dir:(Config_dir_resolver.mcp_dir ())
    ();
  boot_stage "mcp_assets.end";
  boot_stage "identity_assets.begin";
  bootstrap_identity_assets ();
  boot_stage "identity_assets.end";
  boot_stage "theme_assets.begin";
  bootstrap_theme_assets ();
  boot_stage "theme_assets.end";
  boot_stage "embedded_validation.begin";
  (* Tool_definition_embedded has already validated the complete tool
     tree at module initialization, before any schemas could be used. *)
  validate_embedded_mcp_surface ();
  boot_stage "embedded_validation.end";
  (* Load the registry and replay operator overrides. The resolved directory is
     not inspected afterwards: three checks used to stand here and none of them
     gated. One compared a value against the call that produced it. One
     re-asserted a post-condition of the directory scan itself, and could not
     see the failure it read as protecting against, because a file the loader
     never read is never registered. One logged templates using undeclared
     variables. All three continued on failure, so a boot serving silently
     shorter prompts looked healthy.

     The prompts ship embedded in this binary, and
     [test_prompt_templates_render] requires every file under config/prompts to
     register as a key, resolve from a real source, render with the variables
     its own frontmatter declares, and use each one. Repeating that at start
     decides nothing the build did not already decide. *)
  boot_stage "prompt_registry.begin";
  let prompt_markdown_dir =
    Prompt_defaults.bootstrap_runtime
      ~workspace_path:config.workspace_path
      ~base_path:config.base_path
  in
  boot_stage "prompt_registry.end";
  (* The working-context pass is installed earlier, with the memory lane, so
     signals sent before this point are held and released here once (#54296). *)
  Keeper_working_context_pass.prompts_ready ~prompt_markdown_dir

let start_owner_lazy_tasks ~sw state =
  let plan = lazy_startup_plan () in
  let task_names = names_of_lazy_plan plan in
  let batch =
    match Server_startup_state.prepare_lazy_tasks ~tasks:task_names with
    | Ok batch -> batch
    | Error error ->
      raise (Owner_initialization_failed (Lazy_startup_barrier_failed error)) in
  let run_lazy_task (task_name, task_fn) =
    Log.Server.info "lazy_task: starting %s" task_name;
    try
      task_fn ();
      Log.Server.info "lazy_task: finished %s" task_name;
      Server_startup_state.finish_lazy_task ~batch ~task:task_name
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      let error = Printexc.to_string exn in
      Log.Server.error "lazy startup task %s failed: %s" task_name error;
      Server_startup_state.fail_lazy_task ~batch ~task:task_name ~error
  in
  let task_fn = function
    | Restore_sessions -> fun () -> restore_persisted_sessions state
  in
  let task_groups =
    plan
    |> List.map (fun group ->
      group, List.map (fun task -> lazy_startup_task_name task, task_fn task) group.tasks)
  in
  let run_lazy_task_group (group, tasks) =
    Log.Server.info
      "lazy_task_group: starting %s (%d tasks)"
      group.group_name
      (List.length tasks);
    Eio.Fiber.all (List.map (fun task () -> run_lazy_task task) tasks);
    Log.Server.info "lazy_task_group: finished %s" group.group_name
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Switch.run ~name:"lazy-startup-tasks" @@ fun _ ->
    List.iter run_lazy_task_group task_groups)

let runs_memory_lanes access =
  match Runtime_account_access.published_access access with
  | Runtime_account_access.Multi_account _ -> true
  | Runtime_account_access.Host_tool _ -> false
;;

let claim_and_start_keeper_persistence
      ~prepared_persistence
      ~access
      ~sw
      ~clock
      ~mono_clock
      ~net
      ~proc_mgr
      state
  =
  let claimed_persistence =
    match
      Server_bootstrap_loops.claim_prepared_keeper_persistence
        ~config:(Mcp_server.workspace_config state)
        prepared_persistence
    with
    | Ok claimed -> claimed
    | Error error ->
      raise
        (Owner_initialization_failed
           (Keeper_persistence_claim_failed error))
  in
  (* The Memory writers of this workspace, on the server's switch: after the
     persisted Keeper stores were reconciled, and before a Keeper's turn can
     write. A writer's ask calls the Librarian lane with the server's network
     and clock. A process that does not run the memory lanes starts no table:
     [Keeper_memory_writers.find] answers [None] there, and the health section
     reads [none_in_process]. *)
  let start_memory_writers () =
    let workspace_config = Mcp_server.workspace_config state in
    let world_curator =
      World_memory.start_workspace_curator
        ~sw
        ~base_path:workspace_config.base_path
        ~now:Time_compat.now
        ~on_updated:Mcp_server_eio_resource.notify_world_memory_updated
    in
    World_memory.Curator.enqueue_index_sync world_curator;
    let ask_env : Librarian_ask.env = { net; clock; base_dir = workspace_config.base_path } in
    let memory_writers =
      Keeper_memory_writers.start
        ~sw
        ~ask:(Librarian_ask.run ask_env)
        ~ask_room:(Librarian_ask.run_room ask_env)
        ~start_turn_log:(Keeper_turn_log_store_start.run workspace_config)
        ~config:workspace_config
    in
    (* The writers ask only once they hold a lane value, and the value carries
       the question's prompt. The prompt is read here once: an edit to the file
       is seen at the next start (§9.5). Without it no value is sent, the
       writers stay Idle, and the reason is logged. *)
    match Prompt_registry.render_prompt_template Prompt_names.librarian_ask [] with
    | Ok prompt ->
      Keeper_memory_writers.follow_declaration
        ~sw
        ~prompt
        ~answer_schemas:Librarian_answer.schemas
        memory_writers
    | Error reason ->
      Log.Server.warn
        "Librarian ask prompt %s unavailable: %s. Memory writers hold no lane value and do not ask."
        Prompt_names.librarian_ask
        reason
  in
  if runs_memory_lanes access then start_memory_writers ();
  try
    Server_bootstrap_loops.start_keeper_loops
      ~claimed_persistence
      ~invalidate_full_health_snapshot:
        Server_routes_http_runtime.invalidate_full_health_snapshot
      ~sw
      ~clock
      ~mono_clock
      ~net
      ~proc_mgr
      state
  with
  | Server_bootstrap_loops.Keeper_persistence_start_failed error ->
    raise
      (Owner_initialization_failed
         (Keeper_persistence_start_failed error))
;;

let mark_owner_state_ready () =
  match Server_startup_state.mark_state_ready () with
  | Error error -> Error (Readiness_transition_failed error)
  | Ok () ->
    let observed = Server_startup_state.snapshot () in
    if observed.state_ready then Ok ()
    else
      Error
        (Readiness_publication_failed { observed_phase = observed.phase })

let completion_authority_config_observer_installed = Atomic.make false

let start_completion_authority ~sw ~clock (state : Mcp_server.server_state) =
  if Atomic.compare_and_set completion_authority_config_observer_installed false true
  then
    Runtime.add_config_commit_observer (fun ~runtime_config_path:_ ->
      Completion_authority_agent.clear_verifier_lane_blocked ();
      ignore (Completion_authority_agent.request_active_sweep ()));
  Completion_authority_agent.start
    ~sw
    ~clock
    ~config:(Mcp_server.workspace_config state)

(* The goal-side verifier caller. It must start in the
   same post-readiness lane as the task completion authority — without it
   nothing judges a goal that enters [Verifying], and every such goal
   wedges. *)
let start_goal_verifier ~sw ~clock (state : Mcp_server.server_state) =
  Goal_criterion_agent.start ~sw ~clock ~config:(Mcp_server.workspace_config state);
  Goal_verification_agent.start ~sw ~clock ~config:(Mcp_server.workspace_config state)

let resume_model_configuration () =
  match Runtime.config_path () with
  | None ->
    Error
      (Server_model_setup_resume.Configuration_unavailable
         { detail = "this workspace has no runtime.toml path" })
  | Some path ->
    let resumed = Runtime.with_config_lock ~runtime_config_path:path (fun () ->
      let initialized =
        Runtime.init_default_degraded_report ~config_path:path
        |> Result.map_error Runtime.strict_init_error_to_string
      in
      match initialized with
      | Error detail ->
        (* A running runtime stays as it is. While setup is still required,
           the cause an operator reads becomes this attempt's cause, so a
           fixed boot error is not reported after a different one replaced it. *)
        if Runtime_startup_state.requires_setup () then
          Runtime_startup_state.set
            (Runtime_startup_state.Setup_required
               (Runtime_startup_state.Config_invalid { detail }));
        Error detail
      | Ok _ ->
        let registry_published =
          try configure_exact_output_registry ~config_root:(Filename.dirname path) (); true
          with Env_config_core.Config_error _ -> false
        in
        let withdrawn =
          if registry_published then Ok ()
          else Runtime.unpublish_exact_output_registry ()
        in
        match withdrawn with
        | Error _ -> Error "authority publication busy"
        | Ok () ->
          Runtime_startup_state.set Available;
          Server_routes_http_runtime.invalidate_full_health_snapshot ();
          let authority_available =
            registry_published
            && (match Runtime.verifier_exact_lane_readiness () with
                | Ok [] -> true
                | Ok (_ :: _ as rejections) ->
                  (* The authority starts, but on fewer slots than runtime.toml
                     declares. Say so where the decision is made, not only in
                     the publication report. *)
                  Log.Server.warn
                    "exact_output: completion authority starts on a short lane %S: %s"
                    (Standalone_lane.to_id Standalone_lane.Verifier)
                    (String.concat
                       "; "
                       (List.map
                          Runtime.verifier_slot_rejection_to_string
                          rejections));
                  true
                | Error detail ->
                  Log.Server.warn
                    "exact_output: completion authority stays off because lane %S \
                     has no dispatchable slot: %s"
                    (Standalone_lane.to_id Standalone_lane.Verifier)
                    detail;
                  false)
          in
          Ok authority_available)
    in
    Result.map_error
      (fun detail -> Server_model_setup_resume.Configuration_unavailable { detail })
      resumed

let start_post_ready_owner_lanes
      ~sw
      ~clock
      ~net
      ~env
      ~access
      (state : Mcp_server.server_state)
  =
  (* Keep the transport-neutral post-readiness order in one place. Both HTTP
     and stdio must install the system-LLM authority before maintenance can
     observe or resume AwaitingVerification work. *)
  Server_model_setup_resume.install ~sw
    ~base_path:(Mcp_server.workspace_config state).base_path
    ~resume:resume_model_configuration;
  Candle_status.install_appraiser_check (Server_candle_appraiser.available ~config:(Mcp_server.workspace_config state));
  Candle_status.report_at_start ~base_path:(Mcp_server.workspace_config state).base_path;
  Server_candle_broadcast.start_shop_receipts ~sw
    ~base_path:(Mcp_server.workspace_config state).base_path;
  let start_authority () =
    start_completion_authority ~sw ~clock state;
    start_goal_verifier ~sw ~clock state;
    Candle_payout_worker.start ~sw ~config:(Mcp_server.workspace_config state)
      ~appraiser_declaration_changed:(Server_candle_appraiser.declaration_change_probe ~config:(Mcp_server.workspace_config state) ())
      ~appraise:(Server_candle_appraiser.run ~config:(Mcp_server.workspace_config state)) ();
    if runs_memory_lanes access then
      Server_workspace_memory_curator.start ~sw
        ~config:(Mcp_server.workspace_config state)
  in
  if Runtime_startup_state.requires_setup () then
    Eio.Fiber.fork ~sw (fun () ->
      Runtime_startup_state.await_available ();
      start_authority ())
  else start_authority ();

  let startup_sweep_document_renderer (state : Mcp_server.server_state) =
    let base_path = (Mcp_server.workspace_config state).base_path in
    let runner = Document_renderer.default_docker_runner () in
    (match Document_renderer.sweep_orphan_containers ~runner ~base_path () with
     | Ok 0 -> ()
     | Ok removed ->
       Log.Server.info
         "startup document renderer sweep: removed %d orphan container(s)"
         removed
     | Error detail ->
       Log.Server.debug
         "startup document renderer orphan sweep skipped: %s"
         detail);
    match runner.Document_renderer.resolve_renderer () with
    | Error _ -> ()
    | Ok renderer ->
      let current_renderer_key = Document_renderer.renderer_key renderer in
      let store = Attachment_store.create ~base_path in
      (match
         Systhread_host.run ~label:"document-rendition-prune" (fun () ->
           Attachment_store.prune_stale_renditions store ~current_renderer_key)
       with
       | Ok 0 -> ()
       | Ok pruned ->
         Log.Server.info
           "startup document renderer prune: removed %d stale rendition dir(s)"
           pruned
       | Error detail ->
         Log.Server.warn
           "startup document renderer stale prune skipped: %s"
           detail)
  in
  start_maintenance ~sw ~task:Jsonl_retention
    ~run:(fun () -> startup_prune_jsonl state);
  start_maintenance ~sw ~task:Microvm_guest_sweep
    ~run:(fun () -> startup_sweep_microvm_guests state);
  start_maintenance ~sw ~task:Superseded_lane_census
    ~run:(fun () -> startup_count_superseded_lanes state);
  start_maintenance ~sw ~task:Orphan_hygiene_sweep
    ~run:(fun () ->
      Server_runtime_startup_maintenance.startup_sweep_orphan_hygiene state;
      startup_sweep_document_renderer state);
  start_maintenance ~sw ~task:Evicted_marker_prune
    ~run:(fun () ->
      let base_path = (Mcp_server.workspace_config state).base_path in
      let store = Attachment_store.create ~base_path in
      match
        Systhread_host.run ~label:"evicted-marker-prune" (fun () ->
          Attachment_store.prune_evicted_markers store ~now:(Unix.gettimeofday ()))
      with
      | Ok 0 -> ()
      | Ok pruned ->
        Log.Server.info
          "startup evicted marker prune: removed %d stale eviction marker(s)"
          pruned
      | Error detail ->
        Log.Server.warn "startup evicted marker prune skipped: %s" detail);
  Server_runtime_startup_maintenance.report_unknown_typesafeai_exclusions
    ~base_path:(Mcp_server.workspace_config state).base_path;
  Server_runtime_startup_maintenance.report_unarmed_typesafeai_destinations ();
  Server_bootstrap_loops.start_background_maintenance ~sw ~clock ~net ~env state

let install_keeper_gate_persistence state =
  let base_path = (Mcp_server.workspace_config state).base_path in
  match Keeper_approval_queue.install_persistence ~base_path with
  | Error error ->
    (* Gate persistence is lane-local. Keep unrelated server subsystems
       available, but surface the unavailable Gate explicitly instead of
       treating a malformed durable queue as empty. *)
    Log.Server.error
      "keeper_gate: durable queue install failed base_path=%s error=%s"
      base_path
      (Keeper_approval_queue_result.install_error_to_string error)
  | Ok report ->
    Log.Server.info
      "keeper_gate: installed durable queue base_path=%s pending=%d replayed=%d replay_failed=%d retired=%d"
      base_path
      report.loaded_pending
      report.replayed_deliveries
      (List.length report.delivery_replay_failures)
      report.retired_deliveries;
    (match report.delivery_retirement_error with
     | None -> ()
     | Some error ->
       Log.Server.warn
         "keeper_gate: spent deliveries kept after a failed store write base_path=%s error=%s"
         base_path
         (Keeper_approval_queue_result.storage_error_to_string error));
    (match report.replay_projection_error with
     | None -> ()
     | Some error ->
       Log.Server.error
         "keeper_gate: derived replay projection unavailable; authorization queue remains ready base_path=%s error=%s"
         base_path
         (Keeper_approval_queue_result.storage_error_to_string error));
    List.iter
      (fun (failure : Keeper_approval_queue_result.delivery_replay_failure) ->
         Log.Server.error
           "keeper_gate: durable delivery replay failed approval=%s error=%s"
           failure.approval_id
           failure.reason)
      report.delivery_replay_failures;
    List.iter
      (fun (failure : Keeper_approval_queue_result.delivery_replay_failure) ->
         Log.Server.error
           "keeper_gate: resolution not confirmed on the audit ledger; delivery kept approval=%s error=%s"
           failure.approval_id
           failure.reason)
      report.ledger_retry_failures;
    let resume_report = Keeper_gate.resume_persisted_auto_judges ~base_path in
    (match resume_report.queue_error with
     | Some error ->
       Log.Server.error
         "keeper_gate: Auto Judge recovery queue unavailable error=%s"
         (Keeper_approval_queue_result.storage_error_to_string error)
     | None -> ());
    Log.Server.info
      "keeper_gate: recovered Auto Judge work requested=%d started=%d finalized=%d skipped=%d failed=%d"
      resume_report.requested
      (List.length resume_report.started_ids)
      (List.length resume_report.finalized_ids)
      (List.length resume_report.skipped_ids)
      (List.length resume_report.failures);
    List.iter
      (fun approval_id ->
         Log.Server.warn
           "keeper_gate: recovered Auto Judge no longer startable approval=%s"
           approval_id)
      resume_report.skipped_ids;
    List.iter
      (fun (failure : Keeper_gate.auto_judge_resume_failure) ->
         Log.Server.error
           "keeper_gate: recovered Auto Judge failed approval=%s code=%s detail=%s"
           failure.approval_id
           (Keeper_gate.auto_judge_resume_failure_code_to_string failure.code)
           failure.operator_detail)
      resume_report.failures
;;

let activate_owner_state
      ?(boot_stage = fun _ -> ())
      ~sw
      ~clock
      ~mono_clock
      ~net
      ~proc_mgr
      (initialized : initialized_owner_state)
  =
  let state = initialized.state in
  Startup_progress.enter Startup_progress.Activating_owner_state;
  (* Establish the complete barrier before the irreversible ownership commit.
     Gate restore, claim, and start stay ordered inside one transport-neutral
     function. Each composition root publishes readiness only after its own
     required transport surfaces are installed. *)
  (* Auto Judge recovery renders prompts immediately. Prompt state is therefore
     a recovery prerequisite, not an eventually-consistent lazy task. *)
  bootstrap_prompt_state ~boot_stage state;
  boot_stage "gate_persistence.begin";
  install_keeper_gate_persistence state;
  boot_stage "gate_persistence.end";
  (let config = Mcp_server.workspace_config state in
   let web_push =
     Server_web_push.teller
       ~dir:(Filename.concat (Workspace.masc_dir config) Web_push_file.dir_name)
       ~post:(Server_web_push.http_post ~net ~clock) ~admin_of:Server_web_push.zone_admin_of
       ~now:Time_compat.now
   in
   Server_operator_waiting.install ~sw ~config
     ~tellers:[ Server_operator_waiting.tell_operator; web_push ]);
  boot_stage "mcp_sessions.begin";
  Server_mcp_transport_http_session.load_sessions_from_file
    ~base_path:(Mcp_server.workspace_config state).base_path ();
  boot_stage "mcp_sessions.end";
  boot_stage "lazy_tasks.begin";
  start_owner_lazy_tasks ~sw state;
  boot_stage "lazy_tasks.end";
  boot_stage "keeper_secret_refs.begin";
  (let base_path = (Mcp_server.workspace_config state).base_path in
   (* One read may wait [one_password.read_timeout_sec]; a beat after each
      keeps the startup watchdog from taking a slow 1Password for a hang. *)
   let summary, scope_errors =
     Keeper_secret_projection.read_refs_at_start ~base_path ~on_read:Startup_progress.beat
   in
   List.iter
     (fun { Keeper_secret_projection.scope_root; reason } ->
        Log.Server.warn "keeper secret refs in %s not read: %s" scope_root reason)
     scope_errors;
   if summary.Keeper_secret_ref.read + summary.failed > 0
   then
     Log.Server.info
       "keeper secret refs: %d read, %d failed"
       summary.Keeper_secret_ref.read
       summary.failed);
  boot_stage "keeper_secret_refs.end";
  boot_stage "install_secret_refs.begin";
  (let base_path = (Mcp_server.workspace_config state).base_path in
   match Install_secret_store.read_refs_at_start ~base_path ~on_read:Startup_progress.beat with
   | Error reason -> Log.Server.warn "install store refs not read: %s" reason
   | Ok summary ->
     if summary.Keeper_secret_ref.read + summary.failed > 0
     then
       Log.Server.info
         "install store refs: %d read, %d failed"
         summary.Keeper_secret_ref.read
         summary.failed);
  boot_stage "install_secret_refs.end";
  Startup_progress.enter Startup_progress.Starting_keeper_loops;
  boot_stage "keeper_persistence.begin";
  claim_and_start_keeper_persistence
    ~prepared_persistence:initialized.prepared_keeper_persistence
    ~access:initialized.access
    ~sw
    ~clock
    ~mono_clock
    ~net
    ~proc_mgr
    state;
  boot_stage "keeper_persistence.end";
  { state
  ; path_diagnostics = initialized.path_diagnostics
  ; domain_pool = initialized.domain_pool
  }
;;

(* What a failure of the owner initialization does. Before readiness it ends
   the process, so no partial owner is left on the base path. After readiness
   the owner goes on serving, marked degraded. *)
let handle_initialization_failure error =
  match
    startup_failure_disposition
      ~state_ready:(Server_startup_state.snapshot ()).state_ready
  with
  | Fatal_pre_ready ->
    Log.Server.error
      "[FATAL] Critical startup failed before readiness; refusing partial BasePath ownership: %s"
      error;
    exit 1
  | Degraded_after_ready ->
    Server_startup_state.mark_degraded ~error;
    Log.Server.error
      "Auxiliary initialization failed after readiness (HTTP remains available in degraded state): %s"
      error
;;

(* Runs the initialization of an owner in the fiber forked for it. A failure of
   [initialize] ends at [handle_initialization_failure]. A cancellation is
   raised on, and so is what the handling itself raises. *)
let owner_initialization initialize =
  try initialize () with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | Owner_initialization_failed error ->
    handle_initialization_failure (owner_initialization_error_to_string error)
  | exn -> handle_initialization_failure (Printexc.to_string exn)
;;

(* The startup watchdog: if init reports no progress ([Startup_progress]) for
   the stall limit before state_ready, log and exit so external process
   managers can restart the server. An init that is slow but keeps reporting
   goes on: the time since the start does not end it, only a silence of the
   stall limit does. Prevents zombie-listener state where the socket is open
   but HTTP requests hang because init is stuck. *)
(* A daemon: the watchdog only sleeps and then reads a flag, so nothing
   waits for it and the switch must not either. As an ordinary fiber it
   kept a normally returning [Switch.run] parked for the rest of the
   timeout. Cancelling it loses nothing -- a closing switch means the
   process is already ending, which is what the watchdog would force. *)
let start_startup_watchdog ~sw ~clock =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:"startup-watchdog" (fun _ ->
      try
        let stall_seconds = Server_startup_state.stall_timeout_sec () in
        let rec watch () =
          let current = Server_startup_state.snapshot () in
          match
            Startup_progress.verdict
              ~stall_seconds
              ~ready:current.state_ready
              ~idle_seconds:(Startup_progress.idle_seconds ())
          with
          | Startup_progress.Settled -> ()
          | Startup_progress.Wait remaining ->
            Eio.Time.sleep clock remaining;
            watch ()
          | Startup_progress.Stalled idle ->
            Log.Server.error
              "[watchdog] Server init made no progress for %.0fs (step=%s, elapsed=%.1fs, phase=%s). Exiting."
              idle
              (Startup_progress.step_to_string (Startup_progress.current_step ()))
              (Server_startup_state.elapsed_since_start ())
              (Server_startup_state.phase_to_string current.phase);
            exit 1
        in
        watch ()
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
        Log.Server.error "startup watchdog fiber failed: %s"
          (Printexc.to_string exn));
    `Stop_daemon)
;;

(* Each later mark names the time since the previous mark and since the first
   mark; a stage that stalls leaves its .begin line as the last boot timing
   record. Every mark also counts as boot progress for the startup watchdog.
   Uses [Atomic.t] because the serving-domain arm and owner
   initialization fiber can record stages from different domains. *)
let boot_stage_recorder () =
  let times = Atomic.make None in
  fun stage ->
    Startup_progress.beat ();
    let now = Mtime_clock.now () in
    let rec record () =
      let current = Atomic.get times in
      let next, elapsed_ms, total_ms =
        match current with
        | None -> Some (now, now), 0.0, 0.0
        | Some (started, previous) ->
          let elapsed_ms =
            Mtime.Span.to_float_ns (Mtime.span previous now) /. 1_000_000.0
          in
          let total_ms =
            Mtime.Span.to_float_ns (Mtime.span started now) /. 1_000_000.0
          in
          Some (started, now), elapsed_ms, total_ms
      in
      if Atomic.compare_and_set times current next
      then
        Log.Server.info
          "boot stage=%s elapsed_ms=%.1f total_ms=%.1f"
          stage elapsed_ms total_ms
      else record ()
    in
    record ()
;;

let run_auxiliary_startup ~sw ~clock ~mono_clock ~net ~env ~access ~boot_stage
    ~ready_notification ~startup_banner ~background_request_authority state =
  let failures =
    Server_auxiliary_startup.run_all Server_auxiliary_startup.global
      { Server_auxiliary_startup.ready_notification
      ; scheduler_probe = (fun () ->
          (match Eio_context.get_mono_clock_opt () with
           | Some mono_clock ->
             Scheduler_lag.start ~sw ~mono_clock Scheduler_lag.global;
             Log.Server.info
               "scheduler lag probe started on the main domain: interval=%.0fms window=%.0fs"
               (Scheduler_lag.default_interval_s *. 1000.0)
               (Scheduler_lag.default_interval_s
                *. Float.of_int Scheduler_lag.default_window)
           | None ->
             Log.Server.warn
               "scheduler lag probe not started: Eio_context has no monotonic clock"))
      ; full_health_refresh = (fun () ->
          Option.iter
            (fun request_authority ->
              Server_routes_http_runtime.start_full_health_snapshot_refresh_loop
                ~sw
                ~clock
                ~request_authority)
            background_request_authority)
      ; heap_roots = (fun () ->
          List.iter
            (fun (name, value) ->
               match Heap_roots.register ~name value with
               | Ok () -> ()
               | Error `Duplicate ->
                 Log.Server.warn
                   "heap root %S was already registered; the first registration stands"
                   name)
            [ ("exact_lane_runs", fun walk -> walk (Some (Obj.repr (Exact_lane_run_registry.global ()))))
            ; ("verification_runs", fun walk -> walk (Some (Obj.repr (Verification_run_registry.global ()))))
            ; ( "goal_verification_runs"
              , fun walk -> walk (Some (Obj.repr (Goal_verification_run_registry.global ()))) )
            ; ("fusion_runs", fun walk -> walk (Some (Obj.repr (Fusion_run_registry.global ()))))
            ; ("sse_clients", fun walk -> walk (Some (Obj.repr (Atomic.get Sse.clients))))
            ; ("dashboard_snapshot", fun walk -> walk (Option.map Obj.repr (Dashboard_snapshot.current ())))
            ; ( "keeper_registry"
              , fun walk -> Keeper_registry.heap_root (fun value -> walk (Some value)) )
            ; ( "keeper_owner_pools"
              , fun walk -> Keeper_owner_registry.heap_root (fun value -> walk (Some value)) )
            ; ( "board_attention_partition_caches"
              , fun walk -> Keeper_board_attention_partition.heap_root (fun value -> walk (Some value)) )
            ; ( "activity_graph_caches"
              , fun walk -> Activity_graph.heap_root (fun value -> walk (Some value)) )
            ; ( "telemetry_trajectory_summaries"
              , fun walk -> Telemetry_unified.heap_root (fun value -> walk (Some value)) )
            ])
      ; owner_lanes = (fun () ->
          boot_stage "post_ready_lanes.begin";
          ignore (start_post_ready_owner_lanes ~sw ~clock ~net ~env ~access state : string * string);
          boot_stage "post_ready_lanes.end")
      ; discord_gateway = (fun () ->
          boot_stage "discord_gateway.begin";
          Server_discord_in_process_gateway.start ~sw ~env ~clock ~state;
          boot_stage "discord_gateway.end")
      ; slack_guest_runner = (fun () ->
          (* A stage of its own before the gateway: its first guest message
             wakes the runner (RFC a-keeper-answers-its-slack-guests §3.2),
             and a runner that fails to start does not keep the gateway
             from starting. *)
          boot_stage "slack_guest_runner.begin";
          Server_slack_guest_runner.start ~sw ~env ~state;
          boot_stage "slack_guest_runner.end")
      ; slack_gateway = (fun () ->
          boot_stage "slack_gateway.begin";
          Server_slack_in_process_gateway.start ~sw ~env ~state;
          boot_stage "slack_gateway.end")
      ; imessage_gateway = (fun () ->
          boot_stage "imessage_gateway.begin";
          Server_imessage_in_process_gateway.start ~sw ~env ~state;
          boot_stage "imessage_gateway.end")
      ; telegram_gateway = (fun () ->
          boot_stage "telegram_gateway.begin";
          Server_telegram_in_process_gateway.start ~sw ~env ~state;
          boot_stage "telegram_gateway.end")
      ; startup_banner
      ; execution_refresh = (fun () ->
          Server_dashboard_http.start_execution_refresh_loop ~state ~sw ~clock ~net ~mono_clock)
      ; transport_health_refresh = (fun () ->
          Server_dashboard_http.start_transport_health_refresh_loop ~state ~sw ~clock)
      ; execution_trust_refresh = (fun () ->
          Server_dashboard_http.start_execution_trust_refresh_loop ~state ~sw ~clock)
      ; operator_snapshot_refresh = (fun () ->
          Server_dashboard_http.start_operator_snapshot_refresh_loop ~state ~sw ~clock ~mono_clock)
      ; operator_digest_refresh = (fun () ->
          Server_dashboard_http.start_operator_digest_refresh_loop ~state ~sw ~clock ~mono_clock)
      ; shell_prewarm = (fun () ->
          Atomic.set Server_dashboard_http.shell_warming true;
          Eio.Fiber.fork ~sw (fun () ->
            Eio.Switch.run ~name:"dashboard-shell-prewarm" @@ fun _ ->
            let outer_timeout_sec =
              Env_config_runtime.Dashboard.shell_prewarm_outer_timeout_sec ()
            in
            try
               match
                 Watched_work.run
                   ~watcher:(fun () ->
                     Eio.Time.sleep clock outer_timeout_sec;
                     Error `Timeout)
                   (fun () ->
                      Server_dashboard_http.warm_dashboard_surfaces state;
                      Ok ())
               with
               | Ok () -> ()
               | Error `Timeout ->
                 Log.Dashboard.warn "dashboard surfaces pre-warm timed out (%.1fs)"
                   outer_timeout_sec
             with
             | Eio.Cancel.Cancelled _ as e -> raise e
             | exn ->
                 Log.Dashboard.warn "dashboard surfaces pre-warm failed: %s"
                 (Printexc.to_string exn)))
      }
  in
  match failures with
  | [] -> ()
  | _ :: _ ->
      let names =
        List.map
          (fun (component, _) -> Server_auxiliary_startup.component_name component)
          failures
      in
      Server_startup_state.mark_degraded
        ~error:("Auxiliary starts failed: " ^ String.concat ", " names);
      Server_routes_http_runtime.invalidate_full_health_snapshot ();
      List.iter
        (fun (component, failure) ->
          Log.Server.error "Auxiliary startup failed component=%s: %s"
            (Server_auxiliary_startup.component_name component)
            (Printexc.to_string failure.Server_auxiliary_startup.cause))
        failures
;;

(* The unified multi-account engine on an access its caller published: runs
   owner initialization, activation, state publication, readiness transition,
   and all auxiliary services (gateways, refresh loops, full-health refresh,
   heap roots, scheduler probe, owner lanes). [request_authority] is the
   listener the full-health refresh dials; without one that refresh does not
   run. *)
let start_engine ~sw ~runtime_sw ~env ?input_base_path ?request_authority
    ~accept_store_quarantine access =
  let clock, mono_clock, net, domain_mgr, proc_mgr, fs = init_runtime_context env in
  let engine, set_engine = Eio.Promise.create () in
  clear_server_state ();
  Keeper_oauth_declarations.clear_runtime_dirs ();
  Server_startup_state.reset ();
  let boot_stage = boot_stage_recorder () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Switch.run ~name:"engine-initialization" @@ fun _ ->
    owner_initialization @@ fun () ->
      Server_startup_state.mark_blocking ();
      let initialized =
        initialize_owner_state_blocking ~sw ~runtime_sw ~env ~access ?input_base_path
          ~accept_store_quarantine ~clock ~mono_clock ~net ~domain_mgr ~proc_mgr ~fs ()
      in
      let activated =
        activate_owner_state ~boot_stage ~sw ~clock ~mono_clock ~net ~proc_mgr initialized
      in
      boot_stage "owner_publication.begin";
      publish_server_state activated.state;
      (match mark_owner_state_ready () with
       | Ok () -> ()
       | Error error -> raise (Owner_initialization_failed error));
      (* Until now [POST /mcp] was answered by the person endpoint, whose
         tools are not the engine's ([Server_person_mcp]). A client that
         connected meanwhile and keeps a listen stream lists them again. *)
      Mcp_server_eio_protocol.broadcast_tools_list_changed ();
      boot_stage "owner_publication.end";
      (* Resolved at readiness, before auxiliaries start: a failing auxiliary
         marks the engine degraded while keeping the ready owner serving. *)
      Eio.Promise.resolve set_engine activated.state;
      run_auxiliary_startup
        ~sw
        ~clock
        ~mono_clock
        ~net
        ~env
        ~access
        ~boot_stage
        ~ready_notification:(fun () -> ())
        ~startup_banner:(fun () -> ())
        ~background_request_authority:request_authority
        activated.state);
  start_startup_watchdog ~sw ~clock;
  engine
;;

let report_port_announcement_refusal rejection =
  let message =
    Printf.sprintf
      "[FATAL] the HTTP port of this server is not announced to the host: %s"
      (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
  in
  Log.Server.error "%s" message;
  (* [Console_sink.start] has already switched the console mirror to an
     asynchronous writer thread before [run] executes, and [Console_sink] has
     no [at_exit] drain. Write directly to stderr with flush (matching the
     [Out_of_memory]/[Stack_overflow] convention in [bin/main_eio.ml]) so an
     immediate [exit 1] cannot terminate before the mirror thread writes. *)
  (try Printf.eprintf "%s\n%!" message with
   | Sys_error _ -> ())
;;

let report_account_server_refusal = function
  | Server_accounts.Port_not_announced rejection ->
    report_port_announcement_refusal rejection
  | refusal ->
    let message =
      "the account server does not start: " ^ Server_accounts.refusal_to_string refusal
    in
    Log.Server.error "[FATAL] %s" message;
    (try Printf.eprintf "[FATAL] %s\n%!" message with
     | Sys_error _ -> ())
  [@@warning "-4"]
;;

(* The account mode is decided here, once per boot, after the BasePath lease
   and before anything else runs. On a fresh workspace ([Needs_auto_bootstrap]),
   existing Keeper TOMLs are preflighted and enrolled as [Operator] Keepers via
   [Authz_activation.auto_bootstrap], writing [0600] [local-operator.{key,session}]
   before re-reading [Authz_boot_mode_read.boot] to confirm [Multi_account]. *)
type judged =
  { booted : Authz_boot_mode_read.multi_account
  ; lease : Server_startup_takeover.base_path_lease
  }

type judge_refusal =
  | Auth_config_refused of Server_auth_config.resolve_error
  | Account_mode_refused of string * string list

let judge_refusal_to_string = function
  | Auth_config_refused error -> Server_auth_config.resolve_error_to_string error
  | Account_mode_refused (first, rest) ->
    "the account mode refuses this boot: " ^ String.concat "; " (first :: rest)
;;

let judge ~lease ~base_path =
  match Server_auth_config.resolve (Server_auth_config.read_env ()) with
  | Error error -> Error (Auth_config_refused error)
  | Ok (_ : Server_auth_config.t) ->
    let config_dir = Env_config_core.masc_config_dir_opt () in
    let now_ms () = int_of_float (Unix.gettimeofday () *. 1000.0) in
    (match Authz_boot_mode_read.boot ~base_path ~config_dir with
     | Error (first, rest) -> Error (Account_mode_refused (first, rest))
     | Ok (Authz_boot_mode_read.Multi_account multi_account) ->
       (match Authz_activation.resume_initial_operator ~booted:multi_account ~now_ms with
        | Ok () -> Ok { booted = multi_account; lease }
        | Error detail -> Error (Account_mode_refused (detail, [])))
     | Ok (Authz_boot_mode_read.Needs_auto_bootstrap { base_path = bp; login_clients = _ }) ->
       (match Server_accounts.preflight_operator_keepers ~base_path:bp with
        | Error refusal ->
          Error
            (Account_mode_refused (Server_accounts.keeper_migration_refusal_to_string refusal, []))
        | Ok operator_keepers ->
          (match
             Authz_activation.auto_bootstrap
               ~base_path:bp
               ~config_dir
               ~external_store:None
               ~operator_keepers
               ~now_ms
           with
           | Error error ->
             Error
               (Account_mode_refused (Authz_activation.auto_bootstrap_error_to_string error, []))
           | Ok bootstrapped ->
             Log.Server.info
               "auto-bootstrapped local operator workspace=%s enrolled_operator_keepers=%d"
               (Authz_types.Workspace_id.to_string bootstrapped.workspace_id)
               (List.length bootstrapped.operator_keepers);
             (match Authz_boot_mode_read.boot ~base_path:bp ~config_dir with
              | Ok (Authz_boot_mode_read.Multi_account multi_account) ->
                Ok { booted = multi_account; lease }
              | Ok (Authz_boot_mode_read.Needs_auto_bootstrap _) ->
                Error
                  (Account_mode_refused
                     ( "auto-bootstrap completed but workspace still reads as unbootstrapped"
                     , [] ))
              | Error (first, rest) -> Error (Account_mode_refused (first, rest))))))
;;

let run ~sw ~runtime_sw ~env ~address ~port ~judged ?input_base_path ?on_ready
    ~accept_store_quarantine () =
  Provider_diag_log_sink.install ();
  let multi_account = judged.booted in
  let runtime_base_path =
    Env_config_core.normalize_masc_base_path_input
      (Authz_boot_mode_read.multi_account_base_path multi_account)
  in
  apply_runtime_toml ~base_path:runtime_base_path;
  (* Both read here, after runtime.toml is applied: the judgment runs before
     it, and the workspace's [transport] dev_mutation_origins and [otel] keys
     are in that file. The judgment's own reading only refused auth settings
     that do not parse; this one is the policy the server serves with. *)
  let auth_config =
    match Server_auth_config.resolve (Server_auth_config.read_env ()) with
    | Ok auth_config -> auth_config
    | Error error ->
      raise
        (Env_config_core.Config_error
           (Server_auth_config.resolve_error_to_string error))
  in
  (match Server_auth.configure auth_config with
   | Ok () -> ()
   | Error error ->
     raise
       (Env_config_core.Config_error
          (Server_auth.configure_error_to_string error)));
  Otel_config.load ();
  load_graphql_hive_settings ~base_path:runtime_base_path;
  Web_dashboard.log_bundle_freshness_warning ();
  Dashboard_graphql_documents.log_startup ();
  let engine_state : Mcp_server.server_state option Atomic.t = Atomic.make None in
  let request_authority =
    let bind_host = Ipaddr.to_string address in
    match
      Server_request_authority.make_trust_policy
        ~bind_host
        ~bind_port:port
        ~https_port:None
        ~explicit_base_url:(Env_config_core.masc_http_base_url_opt ())
    with
    | Ok policy -> Some (Server_request_authority.projection_context policy)
    | Error _ ->
      (* The full-health refresh still dials the listener this server binds,
         on loopback. *)
      Result.to_option (Server_request_authority.of_host_port ~host:"127.0.0.1" ~port)
  in
  (* The listening banner names the listeners the account server bound, on
     the base path of the installation. Release smoke and operator log
     readers wait for its first line. *)
  let print_listening_banner ~config ~https =
    let resolved_base =
      Env_config_core.normalize_masc_base_path_input
        (Authz_boot_mode_read.multi_account_base_path multi_account)
    in
    let masc_dir = Common.masc_dir_from_base_path ~base_path:resolved_base in
    let path_diagnostics =
      Server_base_path_diagnostics.detect
        ?input_base_path
        ~effective_base_path:resolved_base
        ~effective_masc_root:masc_dir
        ()
    in
    Server_bootstrap_http.print_startup_banner ~config ~https ~resolved_base
      ~base_path:(Option.value input_base_path ~default:resolved_base)
      ~masc_dir ~path_diagnostics
  in
  match
    Server_accounts.run ~sw ~env ~address ~port ~lease:judged.lease ?on_ready
      ~on_listening:print_listening_banner
      ~dashboard_state:(fun () -> Atomic.get engine_state)
      ~start_engine:(fun access ->
        let state_promise =
          start_engine ~sw ~runtime_sw ~env ?input_base_path ?request_authority
            ~accept_store_quarantine access
        in
        let ready_promise, resolve_ready = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          let state = Eio.Promise.await state_promise in
          Atomic.set engine_state (Some state);
          Eio.Promise.resolve resolve_ready state;
          start_graphql_hive_publish
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~base_path:runtime_base_path;
          start_graphql_hive_usage
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~base_path:runtime_base_path);
        ready_promise)
      multi_account
  with
  | Ok () -> ()
  | Error refusal ->
    report_account_server_refusal refusal;
    let message =
      "the account server does not start: " ^ Server_accounts.refusal_to_string refusal
    in
    raise (Env_config_core.Config_error message)
;;
