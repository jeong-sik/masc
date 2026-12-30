(** The server's sweep of stored tool results ({!Tool_blob_sweep}), run as if
    nothing had written or read any of them for a long time. What is left after
    it is what the records name. *)

val scan :
  base_path:string ->
  scope:Tool_blob_maintenance.scope ->
  (Tool_blob_sweep.report * Tool_blob_sweep.unused, Tool_blob_sweep.error) result

val scan_ok :
  base_path:string -> scope:Tool_blob_maintenance.scope -> Tool_blob_sweep.report
(** Counts, and deletes nothing. A scan that fails ends the test. *)

val sweep_ok :
  base_path:string ->
  scope:Tool_blob_maintenance.scope ->
  Tool_blob_sweep.report * Tool_blob_sweep.deletion
(** Scans, then deletes. A failure of either ends the test. *)
