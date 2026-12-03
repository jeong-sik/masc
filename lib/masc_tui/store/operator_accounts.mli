(** The operator accounts group of the account overlay (RFC
    operator-quota-under-accounts §4.3): what an admin sees under their own
    provider accounts, and an operator account's detail.

    Pure projection of the model. The data comes from reads other screens
    share through the store: [/api/v1/runtime/accounts] for the accounts,
    the fleet roster and [runtime/resolved] lanes for the Keepers that run on
    an account, and the setup inventory for its login email and plan. *)

open Masc_tui_core
open Masc_tui_protocol

val readable : Model.t -> bool
(** The session may read the operator accounts (admin). *)

val accounts : Model.t -> Wire_runtime.account_usage list
(** The operator accounts this session may read, in server order; [[]] when
    it may not or they are not loaded. *)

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

(** Where [u] puts an operator account's API key. [/api/v1/setup/credential]
    writes one provider's key, so the target is a provider. *)
type key_target =
  | Key_for_provider of string
      (** the first provider on the account; the form lets the admin change it *)
  | Key_by_login
      (** the account signs in through an official client and has no key *)
  | Key_without_provider  (** the account names no provider *)

val key_target : Wire_runtime.account_usage -> key_target

(** What [o] signs in for an operator account, through the admin host login
    route. *)
type login_target =
  | Login_integration of string
      (** the first setup integration that configures one of its runtimes *)
  | Login_by_key  (** the account holds an API key, which [u] changes *)
  | Login_inventory_not_loaded  (** the setup inventory is not read yet *)
  | Login_without_integration
      (** no setup integration configures its runtimes *)

val login_target :
  inventory:Wire_runtime.setup_inventory option ->
  Wire_runtime.account_usage ->
  login_target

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
