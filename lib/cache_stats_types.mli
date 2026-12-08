(** Shared read-only dashboard cache statistics snapshot types.

    Populated by [Dashboard_cache.stats_snapshot] and projected by
    [Graphql_api] so [Dashboard_cache] does not depend on [Graphql_api]. *)

type cache_ready_state =
  | Cache_fresh
  | Cache_stale
  | Cache_expired

val all_of_cache_ready_state : cache_ready_state list

type cache_entry_stat =
  | Cache_ready_entry of {
      key : string;
      state : cache_ready_state;
      ttl_remaining_ms : int;
      stale_remaining_ms : int;
    }
  | Cache_computing_entry of {
      key : string;
      computing_for_ms : int;
      has_stale_fallback : bool;
    }

type cache_stats_snapshot = {
  entries : int;
  fresh : int;
  stale : int;
  expired : int;
  computing : int;
  max_entries : int;
  hits_total : int;
  misses_total : int;
  hit_ratio : float;
  timeout_circuit_open : int;
  timeout_circuit_tracked : int;
  entries_truncated_to : int;
  entry_details : cache_entry_stat list;
}
