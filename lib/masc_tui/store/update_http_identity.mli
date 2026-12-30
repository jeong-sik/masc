(** The branches of [Update_http.apply_http_reply] for a Keeper's service
    connections: OAuth and GitHub.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val oauth_providers :
  now:Clock.Mono.t ->
  (Wire_keeper_oauth.oauth_providers_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val oauth_attached_tools :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_oauth.oauth_attached_tools_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val oauth_attempt_status :
  now:Clock.Mono.t ->
  keeper:string ->
  provider:string ->
  attempt_id:string ->
  (Wire_keeper_oauth.oauth_attempt_status, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val oauth_mutation :
  now:Clock.Mono.t ->
  keeper:string ->
  label:Say.t ->
  (Wire_keeper_oauth.detach_warning list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val oauth_login :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_oauth.oauth_login_result, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val github_identity :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_oauth.github_identity_observation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val github_token_save :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_oauth.github_identity_observation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
