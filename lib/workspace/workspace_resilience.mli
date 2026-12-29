(** Workspace_resilience — workspace time parsing and observation thresholds.

    {!Time} owns monotonic-clock access and ISO 8601 parsing.

    Renamed from [Resilience] (cycle 100 / fix #11709) to stop shadowing
    the then-existing [masc.resilience] sub-library. That library has since
    been removed; the name stays because callers use it.

    @since Single source of truth — failure handling consolidation *)

(** {1 Time helpers} *)

module Time : sig

  val parse_iso8601_opt : string -> float option
  (** [parse_iso8601_opt s] parses an ISO 8601 UTC timestamp.
      Delegates to {!Types_core.parse_iso8601_opt}.  On parse
      failure logs at {!Log.Misc.error} and returns [None] —
      operator runbooks grep on "parse_iso8601_opt failed for:"
      to detect malformed [last_seen] timestamps in agent state. *)

end
