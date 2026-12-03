(** OpenTelemetry settings, read once at boot after runtime.toml is applied.

    The exporter is installed at boot and [OT.Globals.service_name] is
    assigned there, so a later change to these settings would not reach them.
    Until {!load} runs, OTel is off and no setting is read. *)

val load : unit -> unit
(** Read the switch ({!Env_config_runtime.Otel.enabled}), the collector
    address ({!Env_config_runtime.Otel.endpoint}) and [OTEL_SERVICE_NAME]
    (["masc"] when unset). The server calls it right after it applies
    runtime.toml, so the workspace's [otel] keys are read. Raises
    {!Env_config_core.Config_error} for a refused value. *)

val enabled : unit -> bool
(** [false] until {!load}. When off, all span operations are no-ops. *)

val endpoint : unit -> string option
(** The collector's base address, [None] until {!load}. *)

val service_name : unit -> string
(** [OTEL_SERVICE_NAME] as {!load} read it, or ["masc"]. *)
