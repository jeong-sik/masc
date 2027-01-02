(** OTel Spans — OpenTelemetry span lifecycle for masc.

    While {!Otel_config.enabled}, creates spans and exports them over OTLP.
    Otherwise every operation only runs its body.

    @since 2.103.0 *)

module OT = Opentelemetry

let initialized = Atomic.make false
let exporter_active = Atomic.make false
let enabled_override : bool option Atomic.t = Atomic.make None

let _last_successful_export = Atomic.make None
let _consecutive_failures = Atomic.make 0

let event_emitter_override
      : (name:string -> attrs:OT.key_value list -> unit) option Atomic.t
  =
  Atomic.make None
;;

let attrs_emitter_override : (attrs:OT.key_value list -> unit) option Atomic.t =
  Atomic.make None
;;

let status_emitter_override : (OT.Span_status.t -> unit) option Atomic.t = Atomic.make None

let enabled () =
  match Atomic.get enabled_override with
  | Some value -> value
  | None -> Otel_config.enabled ()
;;

let init () =
  if Otel_config.enabled () && not (Atomic.get initialized) then begin
    Atomic.set initialized true;
    OT.Globals.service_name := Otel_config.service_name ();
    (* Disable the opentelemetry library's internal self-instrumentation
       ("encode-proto" spans emitted by Self_trace.with_ in client/signal.ml).
       When the exporter encodes a batch while running on a keeper fiber, the
       self-span nests into that fiber's active ambient scope and attaches to
       the live invoke_agent (keeper-turn) trace. Measured on a post-deploy
       production trace (commit c36e0d1, masc service): 2260 of 2283 spans
       (99%) were encode-proto noise. These carry no application signal. *)
    Opentelemetry_client.Self_trace.set_enabled false
  end

(** Setup OTLP exporter — registers the cohttp-eio backend that ships spans,
    metrics, and logs to the configured OTLP collector via HTTP/protobuf.
    Internally forks a 500ms tick fiber under [sw] for periodic batch flush.
    No-op when OTel is explicitly disabled. *)
let is_exporter_degraded () = Opentelemetry_client_cohttp_eio.tick_degraded ()
let last_degradation_error () = Opentelemetry_client_cohttp_eio.last_tick_poisoned_error ()

let is_exporter_active () =
  Atomic.get exporter_active && not (is_exporter_degraded ())
;;

let last_successful_export () = Atomic.get _last_successful_export
let consecutive_failures () = Atomic.get _consecutive_failures

let setup_exporter_with ?(enabled = Otel_config.enabled ()) ~endpoint ~setup () =
  if enabled then begin
    Opentelemetry_client_cohttp_eio.reset_tick_health ();
    try
      init ();
      setup ();
      Atomic.set exporter_active true;
      Atomic.set _last_successful_export (Some (Unix.gettimeofday ()));
      Atomic.set _consecutive_failures 0;
      Log.Otel.info "OTLP exporter started -> %s" endpoint
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
        Atomic.set exporter_active false;
        Log.Otel.warn "OTLP exporter unavailable, continuing without export (%s): %s"
          endpoint (Printexc.to_string exn)
  end

(* The exporter's HTTP client, cohttp-eio, connects to the port the URI
   names and otherwise to the service its scheme names, which getaddrinfo
   maps to 80 or 443. The probe asks for the same service, so it reaches the
   address the exporter sends to. *)
let service_of_uri uri =
  match Uri.port uri with
  | Some port -> string_of_int port
  | None -> Option.value (Uri.scheme uri) ~default:"http"

type probe_failure =
  | No_address
  | Probe_raised of exn

let probe_failure_to_string = function
  | No_address -> "host resolved to no address"
  | Probe_raised exn -> Printexc.to_string exn

(** Probe OTLP collector endpoint via TCP connect with DNS resolution.
    Lightweight: resolves host, opens connection, and immediately closes.
    Returns [Ok ()] if the collector is reachable, otherwise the reason the
    probe could not reach it. *)
let probe_endpoint ~(env : Eio_unix.Stdenv.base) endpoint =
  try
    let uri = Uri.of_string endpoint in
    let host = Option.value (Uri.host uri) ~default:"localhost" in
    let net = env#net in
    let addrs = Eio.Net.getaddrinfo_stream net host ~service:(service_of_uri uri) in
    match addrs with
    | [] -> Error No_address
    | addr :: _ ->
      Eio.Switch.run (fun sw ->
        let conn = Eio.Net.connect ~sw net addr in
        Eio.Flow.close conn);
      Ok ()
  with
  (* The body is all Eio cancellation points; folding Cancelled into
     [Error] would let a cancelled health fiber report "collector down". *)
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> Error (Probe_raised exn)

(* Stop flag of the currently installed export backend. The backend fiber
   polls this flag; setting it true ends the fiber's export attempts. Each
   exporter (re)start creates a fresh flag so a retired fiber can never
   resume alongside its replacement. *)
let current_export_stop : bool Atomic.t Atomic.t = Atomic.make (Atomic.make false)

let stop_current_export_backend () =
  Atomic.set (Atomic.get current_export_stop) true
;;

(** Persistently override the enabled resolution (config env AND override).
    [false] also retires the exporter's probe/restart supervisor on its next
    tick, so runtime telemetry disable fully stops OTel fibers. *)
let set_runtime_enabled (v : bool) =
  Atomic.set enabled_override (Some v)
;;

let setup_exporter_at ~endpoint ~probe_interval ~sw (env : Eio_unix.Stdenv.base) =
  let clock = Eio.Stdenv.clock env in
  Opentelemetry_client_cohttp_eio.reset_tick_health ();
  (* Install an export backend against a probed-reachable collector. No fiber
     is forked here; the supervisor loop below owns probing and restarts. *)
  let start_exporter () =
    (* Initialize the OTel library only when we have a reachable collector.
       Calling [init] before probe would start the internal tick loop even
       when no collector exists, producing WARN spam on every export cycle. *)
    init ();
    let stop = Atomic.make false in
    let config =
      (* Upstream prefers its raw base environment value to [~url].
         Pass the resolved base as signal fallbacks, while preserving
         explicit per-signal environment overrides. *)
      let base = Host_address.trim_trailing_slashes endpoint in
      Opentelemetry_client_cohttp_eio.Config.make
        ~url_traces:(base ^ "/v1/traces")
        ~url_metrics:(base ^ "/v1/metrics")
        ~url_logs:(base ^ "/v1/logs")
        ()
    in
    Opentelemetry_client_cohttp_eio.setup ~sw ~stop ~config env;
    Atomic.set current_export_stop stop;
    Atomic.set exporter_active true;
    Atomic.set _last_successful_export (Some (Unix.gettimeofday ()));
    Atomic.set _consecutive_failures 0;
    Log.Otel.info "OTLP exporter started -> %s" endpoint
  in
  (* One supervisor per [setup_exporter] call. It watches the collector and
     drives the backend's lifecycle:
     - 3 consecutive probe failures while active -> mark inactive and stop
       the backend's send loop (with the collector down every attempt fails
       and logs a full transport backtrace; the probe is the only collector
       check while inactive);
     - probe success while inactive -> install a fresh backend;
     - runtime telemetry disable -> retire (this is the loop's only exit).
     Startup's [recovery_loop] hands over to the supervisor's restart branch
     the same way once the collector first appears. *)
  let rec supervisor_loop () =
    Eio.Time.sleep clock probe_interval;
    if not (enabled ()) then ()
    else match probe_endpoint ~env endpoint with
    | Ok () -> begin
      if not (Atomic.get exporter_active) then begin
        Log.Otel.info "OTLP collector reachable again, restarting exporter -> %s"
          endpoint;
        (try start_exporter () with
         | Eio.Cancel.Cancelled _ as e -> raise e
         | exn ->
           Atomic.set exporter_active false;
           Log.Otel.warn
             "OTLP exporter restart failed (%s): %s; retrying on next probe"
             endpoint (Printexc.to_string exn))
      end
      else Atomic.set _consecutive_failures 0;
      supervisor_loop ()
    end
    | Error failure -> begin
      let failures = Atomic.get _consecutive_failures + 1 in
      Atomic.set _consecutive_failures failures;
      (* Losing a live exporter is news; a collector that is still absent is
         not. The recovery path below already says so in its own comment ("No
         WARN spam"), and the count stays readable either way -- it is served
         as [consecutive_failures] on the runtime route. Reporting the steady
         state every 30s is what buried the rest: 1,133 of 1,686 WARN/ERROR
         lines in one 19h window were this line, at 909 consecutive. *)
      if Atomic.get exporter_active
      then begin
        Log.Otel.warn "OTLP health check failed (%d consecutive) -> %s: %s"
          failures endpoint (probe_failure_to_string failure);
        if failures >= 3 then begin
          Log.Otel.error "OTLP exporter marked inactive after %d consecutive failures -> %s"
            failures endpoint;
          Atomic.set exporter_active false;
          stop_current_export_backend ()
        end
      end
      else
        Log.Otel.debug "OTLP health check failed (%d consecutive) -> %s: %s"
          failures endpoint (probe_failure_to_string failure);
      supervisor_loop ()
    end
  in
  let rec try_setup attempt =
    if not (enabled ()) then ()
    else match probe_endpoint ~env endpoint with
    | Error failure ->
      if attempt < 5 then begin
        let delay = Float.of_int (1 lsl attempt) in
        Log.Otel.warn "OTLP collector unreachable (%s): %s, retry %d/5 in %.1fs"
          endpoint (probe_failure_to_string failure) (attempt + 1) delay;
        Eio.Time.sleep clock delay;
        try_setup (attempt + 1)
      end else begin
        Log.Otel.warn
          "OTLP collector unreachable after 5 retries (%s): %s, recovery probe every 30s"
          endpoint (probe_failure_to_string failure);
        Atomic.set exporter_active false;
        (* Recovery fiber: masc typically starts before Docker containers.
           Probe every 30s and call [start_exporter] when collector becomes
           available.  No WARN spam — [init] is deferred until success. *)
        let rec recovery_loop () =
          Eio.Time.sleep clock 30.0;
          if not (enabled ()) then ()
          else match probe_endpoint ~env endpoint with
            | Ok () ->
              (try start_exporter () with
               | Eio.Cancel.Cancelled _ as e -> raise e
               | exn ->
                 Atomic.set exporter_active false;
                 Log.Otel.warn "OTLP recovery setup failed (%s): %s, retrying in 30s"
                   endpoint (Printexc.to_string exn);
                 recovery_loop ())
            | Error _ -> recovery_loop ()
        in
        Eio.Fiber.fork ~sw recovery_loop
      end
    | Ok () ->
      (try start_exporter () with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn when attempt < 5 ->
         let delay = Float.of_int (1 lsl attempt) in
         Log.Otel.warn "OTLP exporter attempt %d/6 failed, retry in %.1fs: %s"
           (attempt + 1) delay (Printexc.to_string exn);
         Eio.Time.sleep clock delay;
         try_setup (attempt + 1)
       | exn ->
         Atomic.set exporter_active false;
         Log.Otel.warn "OTLP exporter unavailable after 6 attempts (%s): %s"
           endpoint (Printexc.to_string exn))
  in
  try_setup 0;
  (* Exactly one supervisor per [setup_exporter]: it owns mid-run outage
     handling and restarts regardless of which startup path ran above. *)
  Eio.Fiber.fork ~sw supervisor_loop

let setup_exporter ?endpoint ?(probe_interval = 30.0) ~sw env =
  let endpoint =
    match endpoint with
    | Some (_ : string) -> endpoint
    | None -> Otel_config.endpoint ()
  in
  match endpoint with
  | Some endpoint -> setup_exporter_at ~endpoint ~probe_interval ~sw env
  (* No active collector when OTel is off or before [Otel_config.load]. *)
  | None ->
    let endpoint_env = Env_config_runtime.Otel.endpoint_env in
    (match Sys.getenv_opt endpoint_env with
     | Some address when String.trim address <> "" ->
       Log.Otel.warn
         "%s is set, but OpenTelemetry export is off, so nothing is sent. Set [otel] enabled = true \
          in runtime.toml or %s=true to turn it on"
         endpoint_env
         Env_config_runtime.Otel.enabled_env
     | Some _ | None -> ())
;;

(** Flush pending spans and remove the OTLP backend.
    Safe to call when disabled (no-op). *)
let shutdown ?(enabled = Otel_config.enabled ()) () =
  if enabled && Atomic.get exporter_active then begin
    Opentelemetry_client_cohttp_eio.remove_backend ();
    Log.Otel.info "OTLP exporter stopped"
  end;
  Opentelemetry_client_cohttp_eio.reset_tick_health ();
  Atomic.set exporter_active false;
  Atomic.set initialized false;
  Atomic.set _last_successful_export None;
  Atomic.set _consecutive_failures 0

(** Wrap a function in an OTel span. No-op when disabled.
    Returns the result of [f].
    When [force_new_trace_id] is true, starts a fresh trace root instead
    of nesting under the ambient parent span. Use at operation boundaries
    (e.g. each tool dispatch) to keep traces small and readable. *)
let with_span ~name ?kind ?(attrs = []) ?(force_new_trace_id = false) f =
  if not (enabled ()) then f (fun () -> None)
  else
    OT.Trace.with_ ~force_new_trace_id ?kind name ~attrs (fun scope ->
      f (fun () ->
        let ctx = OT.Scope.to_span_ctx scope in
        let trace_id = OT.Trace_id.to_hex (OT.Span_ctx.trace_id ctx) in
        let span_id = OT.Span_id.to_hex (OT.Span_ctx.parent_id ctx) in
        Some (trace_id, span_id)))

let without_span f = Ambient_context.with_key_unbound OT.Scope.ambient_scope_key f

(** Add an event to the active OTel span. No-op when disabled or when no
    ambient span exists. *)
let add_event ~name ?(attrs = []) () =
  if enabled ()
  then
    match Atomic.get event_emitter_override with
    | Some emit -> emit ~name ~attrs
    | None ->
      (match OT.Scope.get_ambient_scope () with
       | Some scope ->
         OT.Scope.add_event scope (fun () -> OT.Event.make ~attrs name)
       | None -> ())
;;

let add_attrs ?(attrs = []) () =
  if enabled ()
  then
    match Atomic.get attrs_emitter_override with
    | Some emit -> emit ~attrs
    | None ->
      (match OT.Scope.get_ambient_scope () with
       | Some scope -> OT.Scope.add_attrs scope (fun () -> attrs)
       | None -> ())
;;

let set_status status =
  if enabled ()
  then
    match Atomic.get status_emitter_override with
    | Some emit -> emit status
    | None ->
      (match OT.Scope.get_ambient_scope () with
       | Some scope -> OT.Scope.set_status scope status
       | None -> ())
;;

let mark_error ~error_type =
  if enabled () then (
    set_status (OT.Span_status.make ~message:error_type ~code:OT.Span_status.Status_code_error);
    add_attrs ~attrs:[ "error.type", `String error_type ] ())
;;

let with_test_event_emitter
      ~enabled:enabled_value
      ~emit_event
      ?emit_attrs
      ?set_status:set_status_hook
      f
  =
  let prev_enabled = Atomic.get enabled_override in
  let prev_emitter = Atomic.get event_emitter_override in
  let prev_attrs_emitter = Atomic.get attrs_emitter_override in
  let prev_status_emitter = Atomic.get status_emitter_override in
  Atomic.set enabled_override (Some enabled_value);
  Atomic.set event_emitter_override (Some emit_event);
  Atomic.set attrs_emitter_override emit_attrs;
  Atomic.set status_emitter_override set_status_hook;
  Eio_guard.protect
    ~finally:(fun () ->
      Atomic.set enabled_override prev_enabled;
      Atomic.set event_emitter_override prev_emitter;
      Atomic.set attrs_emitter_override prev_attrs_emitter;
      Atomic.set status_emitter_override prev_status_emitter)
    f
;;

(** Get the current OTel trace ID as a hex string, or None if disabled / no active span. *)
let current_trace_id () =
  if not (enabled ()) then None
  else
    match OT.Scope.get_ambient_scope () with
    | Some scope ->
      let ctx = OT.Scope.to_span_ctx scope in
      Some (OT.Trace_id.to_hex (OT.Span_ctx.trace_id ctx))
    | None -> None

module For_testing = struct
  let preserve_runtime_enabled f =
    let prev = Atomic.get enabled_override in
    Eio_guard.protect ~finally:(fun () -> Atomic.set enabled_override prev) f
  ;;
end
