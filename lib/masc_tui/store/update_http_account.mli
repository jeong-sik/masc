(** The branches of [Update_http.apply_http_reply] for the sign-in, the provider
    accounts and their keys, and the logins of official clients.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val auth_whoami :
  now:Clock.Mono.t ->
  (Wire_common.auth_whoami, Msg.startup_probe_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_provider_accounts :
  now:Clock.Mono.t ->
  (int * (Wire_account.provider_accounts_snapshot, Msg.http_error) result) ->
  Model.t ->
  Model.t * Cmd.t list

val auth_integrations :
  now:Clock.Mono.t ->
  (int * (Wire_account.person_integrations_snapshot, Msg.http_error) result) ->
  Model.t ->
  Model.t * Cmd.t list

val setup_account_verify :
  now:Clock.Mono.t ->
  request:Account_store.verification_request ->
  (Wire_account.account_verify_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val ma_setup_account_key_register :
  now:Clock.Mono.t ->
  integration_id:string ->
  (Wire_account.key_register_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val ma_setup_account_key_replace :
  now:Clock.Mono.t ->
  provider_account_id:string ->
  (Wire_account.key_replace_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val ma_setup_account_key_remove :
  now:Clock.Mono.t ->
  provider_account_id:string ->
  (Wire_account.key_remove_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val setup_login_input :
  now:Clock.Mono.t ->
  login_id:string ->
  modal_submission_id:int ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val input_delivered : login_id:string -> Model.t -> Model.t

val setup_login_cancel :
  now:Clock.Mono.t ->
  login_id:string ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val setup_inventory :
  now:Clock.Mono.t ->
  (Wire_setup_inventory.setup_inventory, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val setup_login_receipt :
  now:Clock.Mono.t ->
  origin:Msg.setup_login_origin ->
  (Wire_setup_login.setup_login_receipt, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val setup_login_interrupted :
  now:Clock.Mono.t ->
  attempt:int ->
  login_id:string ->
  error:Msg.http_error ->
  Model.t ->
  Model.t * Cmd.t list
