(** Wire [type] names of the dashboard snapshots the server pushes, shared by
    the producers that build them and the readers that recognise them. *)

val execution_snapshot_type : string
(** Wire type shared by full execution snapshots and their invalidations. *)

val transport_health_snapshot_type : string
(** Wire type of the transport health measurement the server's refresh loop
    pushes after it updates the cell [/api/v1/dashboard/transport-health]
    serves. *)
