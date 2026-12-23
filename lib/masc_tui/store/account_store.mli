(** Pure immutable TEA sub-store for the Account/Session overlay, runtime
    Bearer/PAT token entry/rotation/clear, and Multi-Account own-provider
    inspection & management.

    Security invariant: the runtime token draft is never rendered in plaintext,
    never logged, never toasted, and is wiped immediately on submit, cancel,
    overlay close, or auth-session transition. *)

open Masc_tui_core
open Masc_tui_protocol

type token_source =
  | Token_startup_default
  | Token_runtime_set
  | Token_runtime_cleared

type token_editor = {
  active : bool;
  draft : string;
  error : string option;
}

(** A row of the overlay's account list: the person's own provider account by
    [provider_account_id], or an operator account by its usage [scope_id]
    (RFC operator-quota-under-accounts §4.3). *)
type account_row =
  | Own_account of string
  | Operator_account of string

val equal_account_row : account_row -> account_row -> bool

(** Where the overlay's cursor is: on a list row, or in an operator account's
    detail, which the account's row opens with Enter. *)
type cursor =
  | On_row of account_row
  | Operator_detail of string

(** Removing an operator account from its detail (RFC
    operator-quota-under-accounts §4.3): [d] reads what the removal changes,
    and [d] again removes it at the revision that preview was read at. *)
type removal_phase =
  | Removal_reading  (** the preview is asked for *)
  | Removal_read of Wire_runtime.account_removal_preview
  | Removal_removing of Wire_runtime.account_removal_preview
      (** the removal of this preview is sent *)

type operator_removal = { removal_scope_id : string; removal_phase : removal_phase }

type verification_request = private {
  subject : Wire_account.provider_account;
  model : string;
  effort : string option;
  thinking : bool option;
  request_id : int;
}

type verification

type t = {
  token_source : token_source;
  token_editor : token_editor;
  clear_token_armed : bool;
  provider_accounts_generation : int;
  provider_accounts : Wire_account.provider_accounts_snapshot Observed.t;
  integrations_generation : int;
  integrations : Wire_account.person_integrations_snapshot Observed.t;
  own_provider_forbidden : string option;
  verification : verification;
  cursor : cursor option;
      (** [None] is the first visible row. A row that is gone from the list
          also reads as the first visible row. *)
  scroll_offset : int;
  operator_removal_sequence : int;
      (** Latest local preview occurrence in this session. The confirmation reuses it. *)
  operator_removal : operator_removal option;
      (** Opening or closing a detail clears previews. An already-sent removal
          remains pending until its reply or a session reset. *)
}

val empty : t

(** {1 Masked Token Editor Helpers} *)

val masked_draft_display : token_editor -> string
(** Return strictly masked bullets plus character count (never a single
    character from [draft]). *)

val open_token_editor : t -> t
val close_token_editor : t -> t
val wipe_token_draft : t -> t
val append_token_text : string -> t -> t
val backspace_token_text : t -> t
val set_token_editor_error : string -> t -> t
val mark_token_runtime_set : t -> t
val mark_token_runtime_cleared : t -> t
val mark_token_startup_default : t -> t
val arm_clear_token : t -> t
val disarm_clear_token : t -> t

(** {1 Multi-Account Own-Provider State} *)

val apply_provider_accounts :
  observed_at:Clock.Mono.t -> Wire_account.provider_accounts_snapshot -> t -> t

val apply_integrations :
  observed_at:Clock.Mono.t -> Wire_account.person_integrations_snapshot -> t -> t

val mark_own_provider_forbidden : at:Clock.Mono.t -> reason:string -> t -> t

val begin_verification :
  provider_account_id:string -> integration_id:string -> model:string ->
  effort:string option -> thinking:bool option ->
  t -> (verification_request * t) option
(** Start only for the account on which the form opened. The request
    generation stays local and travels back with the HTTP reply. *)

type verification_effect = Present | Refresh | Ignore

val finish_verification :
  verification_request -> Wire_account.account_verify_response option ->
  t -> t * verification_effect
(** Consume an outstanding check once. Only the most recent may change
    the notice. An older check that made a Runtime still needs a read. *)

val dismiss_verification : provider_account_id:string -> t -> t
(** A key change has started. Hide the result but remember pending checks
    until the server decides which call took the lock. *)

val invalidate_verification : provider_account_id:string -> t -> t
val last_verification :
  t -> (string * Wire_account.account_verify_response) option

val purge_own_provider_data : t -> t
(** Drop cached MA own-provider snapshots, verification receipts, and forbidden
    notices while preserving [token_source]. *)

val mark_stale : t -> t

val accounts_list : t -> Wire_account.provider_account list
val integrations_list : t -> Wire_account.person_integration list
val selected_row : rows:account_row list -> t -> account_row option
(** The cursor's row among [rows], the overlay's visible rows in order. When a
    refresh dropped that row, the first row of [rows]. *)

val selected_provider_account :
  rows:account_row list -> t -> Wire_account.provider_account option
(** The person's own account on {!selected_row}; [None] while that row is an
    operator account. *)

val runtimes_for_account :
  provider_account_id:string -> t -> Wire_account.provider_runtime list

val all_runtimes : t -> Wire_account.provider_runtime list

val runtime_name : Wire_account.provider_runtime -> Say.t
(** The model, with the effort or the switch the person chose. *)

val unread_reason : Wire_account.runtime_unread_reason -> Say.t

(** What the server offers a person of one service. *)
type offer =
  | Offer_unread  (** The list of services is not read. *)
  | Offer_no_service
      (** The list is read and the service is not in it: it was taken out of the
          settings after the account was connected. *)
  | Offer of Wire_account.person_model list

val offer_of : integration_id:string -> t -> offer

val move_selection : rows:account_row list -> delta:int -> t -> t
(** Move the cursor [delta] rows within [rows], clamped to the ends. *)

val open_operator_detail : rows:account_row list -> t -> t option
(** Open the detail of the operator account under the cursor; [None] when the
    cursor is not on an operator account. *)

val close_operator_detail : rows:account_row list -> t -> t option
(** Return from an operator account's detail to its row; [None] when no detail
    of a row in [rows] is open. *)

val operator_detail : rows:account_row list -> t -> string option
(** The [scope_id] whose detail is open, while [rows] still has its row. *)
