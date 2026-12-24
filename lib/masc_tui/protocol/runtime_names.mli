(** The names people read for a provider, an account, and a runtime slot. *)

open Masc_tui_core

val human_provider_id_label :
  ?runtimes:Wire_runtime_resolved.runtime_option list ->
  ?display_name:string ->
  string ->
  string
(** The name the operator gave the account. The server sends the provider ID as
    [display_name] when there is none, and the ID is then put in words: without
    its 8-char hex hash, which a binding tag ([alice]) or the short ["#1c05"]
    stands for. *)

val human_provider_label :
  ?lang:Say.lang ->
  ?runtimes:Wire_runtime_resolved.runtime_option list ->
  ?all_accounts:Wire_account_usage.account_usage list ->
  Wire_account_usage.account_usage ->
  string
(** {!human_provider_id_label} of the first provider that uses the account. When
    another account reads the same, where the credential lives comes behind it.
    The label is the same in every [lang]. *)

val human_runtime_slot_label :
  ?runtimes:Wire_runtime_resolved.runtime_option list -> string -> string
(** Format a failover lane candidate slot ID cleanly as
    ["<Human Provider> · <model>"]. *)
