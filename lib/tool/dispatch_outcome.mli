(** Typed tool dispatch outcome.

    Observers, metrics, and audit emitters can pattern-match exhaustively on
    the dispatch result.

    The sum has exactly the two arms the dispatch paths produce. Capability
    rejection, pre-hook [Reject], and handler exceptions all resolve to
    [Some error] and are classified [Handled]. *)

(** Typed sum of dispatch outcomes. *)
type t =
  | Handled
      (** Handler returned a [Tool_result.result] (success or error) and
          produced a result.  The result rides in the separate
          [Tool_result.result option] argument observers receive. *)
  | No_handler
      (** The tag implementation declined the tool, so no result exists. The
          string outcome ["no_handler"] maps to this arm. *)
[@@deriving show, eq]

val of_law : Tool_dispatch_laws.dispatch_outcome -> t
(** Convert the result already computed by the extracted dispatcher. *)

(** [to_string t] returns the label used by Otel_metric_store counters /
    [Tool_telemetry.with_span] outcome strings ("handled" / "no_handler"). *)
val to_string : t -> string
