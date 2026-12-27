(** How fresh the view in front is, and what keeps it so. *)

type mode =
  | Live_sse of {
      freshness : Masc_tui_core.Health.source_freshness;
          (** the worst of the streams that feed the view *)
      live_count : int;
      planned_count : int;  (** the streams {!Subscriptions.plan} asks for *)
    }  (** a stream carries the view's changes *)
  | Synced_snapshot of {
      observer : Masc_tui_core.Health.source_freshness;
      observed_at : Masc_tui_core.Clock.Mono.t option;
    }  (** read again when the observer says that something changed *)
  | Snapshot_only of { observed_at : Masc_tui_core.Clock.Mono.t option }
      (** read when a person asks for it *)

val mode : Model.t -> mode
(** Of the inspector when one is open, and otherwise of the tab in front.
    [observed_at] is the latest read that the view shows. A signed-in
    session that may not open the stream a view lives on has the snapshot. *)
