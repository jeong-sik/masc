(** The operator accounts group of the account overlay (RFC
    operator-quota-under-accounts §4.3): what an admin sees under their own
    provider accounts, and an operator account's detail.

    Pure projection of the model. The data comes from reads other screens
    share through the store: [Query.runtimeAccounts] for the accounts,
    the fleet roster and [runtime/resolved] lanes for the Keepers that run on
    an account, and the setup inventory for its login email and plan. *)

open Masc_tui_core
open Masc_tui_protocol

val readable : Model.t -> bool
(** The session may read the operator accounts (admin). *)

val visible_rows : Model.t -> Account_store.account_row list
(** The overlay's rows in order: the person's own provider accounts, then the
    operator accounts. *)

val detail_account : Model.t -> Wire_runtime.account_usage option
(** The operator account whose detail is open. *)

val detail_open : Model.t -> bool

val move : delta:int -> Model.t -> Account_store.t
(** Move between accounts, or scroll through the open detail. *)

val selected : Model.t -> Wire_runtime.account_usage option
(** The operator account under the cursor, on its row or in its open detail;
    [None] on an own account row. *)

type credential_actions = {
  key_provider : string option;
  login_integration : string option;
}

val credential_actions :
  inventory:Wire_runtime.setup_inventory option ->
  Wire_runtime.account_usage ->
  credential_actions option
(** [None] until the setup inventory has been read. [u] edits a writable
    provider of this account. [o] signs in to a configured integration for
    its runtimes. A file may hold either an API key or a client's session. *)

(** Which runtime.toml provider [d] removes for an operator account, through
    [/api/v1/setup/accounts/removal] and [remove]. Only an official client
    sign-in is removed there. *)
type removal_target =
  | Remove_provider of string  (** the one provider signed in at this home *)
  | Remove_by_key  (** an API key account, which that route does not remove *)
  | Remove_shared_login of string list
      (** several providers share the sign-in; one removal takes one *)
  | Remove_without_provider

val removal_target : Wire_runtime.account_usage -> removal_target

val removal_of :
  Model.t -> Wire_runtime.account_usage -> Account_store.removal_phase option
(** The removal under way in this account's detail. *)

val keepers_of :
  keepers:Wire_fleet.keeper_summary list ->
  lanes:Wire_runtime.failover_lane list ->
  Wire_runtime.account_usage ->
  string list
(** Keepers assigned to one of the account's runtimes, directly or through a
    lane that lists one, sorted and without repeats. *)

val logins_of :
  inventory:Wire_runtime.setup_inventory ->
  Wire_runtime.account_usage ->
  Wire_runtime.setup_account_state list
(** The login email and plan of each setup integration that configures one of
    the account's runtimes. *)

type tone =
  | Tone_header
  | Tone_row
  | Tone_selected_row
  | Tone_detail
  | Tone_muted
  | Tone_warning

type line = {
  text : string;
  tone : tone;
}

val section_lines : Model.t -> line list
(** The group's lines: a header, then the account rows, or the open detail.
    [[]] when the session may not read operator accounts. *)

val viewport_lines : height:int -> Model.t -> line list -> line list
(** Keep the selected row in view, or show the requested part of the detail. *)

val footer_hint : Model.t -> Say.t option
(** The keys the group adds to the overlay's footer. *)
