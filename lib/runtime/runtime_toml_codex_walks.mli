(** The global names of Codex's script runner that runtime.toml records
    ([[codex_walks]] [exec_globals];
    docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4 item 7). *)

val parse_exec_globals
  :  shipped:(unit -> (Otoml.t, string) result)
  -> Otoml.t
  -> (string list, Runtime_toml_base.parse_error list) result
(** The names the workspace's file records, in its order and as written. A
    file with no [[codex_walks]] table, or with one that leaves [exec_globals]
    out, takes the list of the runtime.toml this build carries; [shipped] is
    read only then. An empty list is kept: it records that no name was read,
    and {!Runtime_codex_asks_first.admit} then refuses every candidate that
    has [exec].

    [exec_globals] is an array of nonblank strings; anything else is a load
    error that names the entry. No other key of the table is read here: the
    others are Keeper settings. *)
