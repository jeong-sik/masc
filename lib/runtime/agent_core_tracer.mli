(** agent_core's spans in MASC's OpenTelemetry export.

    A span agent_core marks is a child of the MASC span it runs inside, such
    as the Keeper turn. It follows the same [\[otel\]] settings and goes to the
    same collector. While export is off, [with_span] only runs its body and
    there are no trace headers. *)

val tracer : Agent_core.Tracing.t
