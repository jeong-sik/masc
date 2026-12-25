(** OpenTelemetry settings, read once at boot after runtime.toml is applied.

    The exporter is installed at boot and [OT.Globals.service_name] is
    assigned there, so a later change to these settings would not reach them.
    Until {!load} runs, OTel is off and no setting is read. *)

val load : unit -> unit
(** Load the collector address when export is enabled
    ({!Env_config_runtime.Otel.endpoint}), and [OTEL_SERVICE_NAME]
    (["masc"] when unset), and from then on keep one open span per fiber. The
    server calls it right after it applies runtime.toml, so the workspace's
    [otel] keys are read. Raises {!Env_config_core.Config_error} for a refused
    value. *)

val enabled : unit -> bool
(** [false] until {!load}. When off, all span operations are no-ops. *)

val endpoint : unit -> string option
(** The active collector's base address, [None] until {!load} or while
    export is disabled. *)

val service_name : unit -> string
(** [OTEL_SERVICE_NAME] as {!load} read it, or ["masc"]. *)
