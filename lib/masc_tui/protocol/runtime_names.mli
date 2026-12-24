(** The names people read for a provider, an account, and a runtime slot. *)

open Masc_tui_core

val human_provider_id_label :
  ?runtimes:Wire_runtime_resolved.runtime_option list ->
  ?display_name:string ->
  string ->
  string
(** Convert a raw provider ID (e.g. ["claude_code_a1b2c3d4"],
    ["antigravity_e5f60718"], ["kimi_coding"]) into a clean human display name
    without raw 8-char hex hashes (falling back to short ["#1c05"] when
    unbound). *)

val human_provider_label :
  ?lang:Say.lang ->
  ?runtimes:Wire_runtime_resolved.runtime_option list ->
  ?all_accounts:Wire_account_usage.account_usage list ->
  Wire_account_usage.account_usage ->
  string
(** Clean human display label for a provider usage account: resolves raw hash
    IDs via binding tags ([alice], [bob]) or short hash ([#1c05]), collapses
    unique CLI accounts ([Codex CLI (N계정)]),
    and NEVER appends [(#scope_id)] when the label is already unique. *)

val human_runtime_slot_label :
  ?runtimes:Wire_runtime_resolved.runtime_option list -> string -> string
(** Format a failover lane candidate slot ID cleanly as
    ["<Human Provider> · <model>"]. *)
