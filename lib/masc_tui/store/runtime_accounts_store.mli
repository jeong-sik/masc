(** Accounts: the sign-in in progress, what each account can still pay for, and its credit. *)

open Masc_tui_core
open Masc_tui_protocol

type api_unreported_kind =
  | Api_local_runtime
  | Api_no_credential_required
  | Api_configured_unreported
  | Api_client_managed_unreported
  | Api_person_scoped
  | Api_key_missing
      (** The credential state says no key, while the server's standing holds
          nothing back. The server blocks an account with no key (D4), so
          this means two server reads disagree. *)
  | Api_credential_unreported  (** No read says how the account signs in. *)
  | Api_spend_only

type account_usability =
  | Usable_credit
  | Usable_overage of { in_use : bool }
  | Usable_subscription
  | Usable_api_unreported of api_unreported_kind
  | Held_back of Wire_runtime_standing.t
      (** The server's standing holds the account's calls back: blocked,
          blocked as an account, or deferred (D4). *)
  | No_runtime  (** No runtime uses the account, so it has no standing. *)

type usability_partition = {
  usable_credits : Wire_account_usage.account_usage list;
  usable_subscriptions : Wire_account_usage.account_usage list;
  usable_api_ready : Wire_account_usage.account_usage list;
  unusable : (Wire_account_usage.account_usage * Wire_runtime_standing.t option) list;
      (** Each with its held-back standing, or [None] when no runtime uses
          it. *)
}

val apply_usage_windows :
  observed_at:Clock.Mono.t -> Wire_account_usage.provider_usage_windows -> Runtime_state.t -> Runtime_state.t

val apply_setup_inventory :
  observed_at:Clock.Mono.t -> Wire_setup_inventory.setup_inventory -> Runtime_state.t -> Runtime_state.t

val is_setup_login : login_id:string -> Runtime_state.t -> bool
(** Whether the latest receipt is of the login [login_id]. *)

val apply_setup_login_receipt : Wire_setup_login.setup_login_receipt -> Runtime_state.t -> Runtime_state.t

val apply_setup_login_output :
  text:string ->
  auth_url:External_url.t option ->
  device_code:string option ->
  Runtime_state.t ->
  Runtime_state.t

val setup_login_page : Runtime_state.t -> External_url.t option
(** Offered for an explicit open only while the login is active and connected. *)

val may_send_setup_login_input : login_id:string -> Runtime_state.t -> bool

val mark_setup_login_input_ready : bool -> Runtime_state.t -> Runtime_state.t

val begin_setup_login : Runtime_state.t -> int * Runtime_state.t
(** Number the next login start: its [Cmd.Post_setup_login_start] carries the
    number and every message of its stream carries it back. *)

val is_current_setup_login_attempt : attempt:int -> Runtime_state.t -> bool
(** Whether [attempt] numbers the latest login start. *)

val active_setup_login_id : Runtime_state.t -> string option
(** The [login_id] of the latest receipt while that login still runs. *)

val detach_setup_login : Runtime_state.t -> Runtime_state.t
(** Mark an active Host CLI login's stream as lost when its epoch ends and
    clear in-flight input/cancel flags so the operator can poll or cancel in
    the new epoch. *)

val forget_setup_login : Runtime_state.t -> Runtime_state.t
(** Drop the Host CLI login with its address, code and output. The number of
    the last start stays, so a reply to it is still told from the next one's. *)

val account_usability : Runtime_state.t -> Wire_account_usage.account_usage -> account_usability
(** Whether the server's standing holds the account back; for one it does
    not, the account's kind from its reported windows and how it signs in.
    A spent window does not make an account held back here: only the
    standing does (D4). *)

val partition_accounts_by_usability : ?now_unix:float -> Runtime_state.t -> usability_partition
(** Usability-first partition for Pulse:
    1. [usable_credits] (positive credit balances and active overage),
    2. [usable_subscriptions] (active plan windows sorted by headroom asc),
    3. [usable_api_ready] (configured API keys & local runtimes without a
       reported balance),
    4. [unusable] (held back by the server's standing, or used by no
       runtime; held-back ones whose rest ends sooner first). *)

val account_credit_balances_summary :
  ?now_unix:float -> Wire_account_usage.account_usage -> string list
(** Same-currency sums of positive usable credit balances for a single account
    (USD first, respecting tighter explicit USD key caps). *)

val summarize_credit_balances_of_partition :
  ?now_unix:float -> usability_partition -> string list
(** Same-currency sums of positive credit balances across [p.usable_credits]
    (USD first, respecting tighter explicit USD key caps, never summing across
    different currencies). *)

val account_display_name :
  ?lang:Say.lang -> Runtime_state.t -> Wire_account_usage.account_usage -> string
(** Resolve clean human provider alias using loaded [runtime_resolved.runtimes]
    and full account list for collision-only disambiguation. *)

val runtime_options : Runtime_state.t -> Wire_runtime_resolved.runtime_option list

val runtime_account_email : Runtime_state.t -> string -> string option
(** The email of the login the runtime's provider runs on, from the setup
    inventory: the integration whose [configured_runtime_ids] holds the
    runtime, then that integration's row in [account_emails]. [None] while
    the inventory is unread, for a runtime no integration lists, and for a
    provider whose login was not read. *)
