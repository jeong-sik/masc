(** The chart and its caption must account for the same facts. *)

val keeper : Masc_tui_protocol.Wire_keeper_memory_health.keeper_memory_health_row -> Keeper_memory_age_bins.t option

val fleet :
  Masc_tui_protocol.Wire_keeper_memory_health.keeper_memory_health_row list ->
  (Keeper_memory_age_bins.t * (int * int)) option
(** Returns the complete histogram and observed/derived counts. A missing
    histogram for a nonempty snapshot makes the fleet distribution unknown. *)
