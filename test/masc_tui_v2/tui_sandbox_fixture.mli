(** Server measurements for store and HTTP tests, independent of roster declarations. *)
val fleet : string list -> Masc_tui_protocol.Wire_infra.sandboxes_snapshot

val no_cleanup : Masc_tui_protocol.Sandboxes_graphql_t.keeper_cleanup
(** The storage cleanup before its first pass. *)

val idle : Masc_tui_protocol.Wire_infra.tool_metrics_24h
