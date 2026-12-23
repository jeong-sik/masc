(** HTTP routes for prompt presets (#32777): list, save, create, restore, delete under
    [/api/v1/presets]. Writes require [Masc_domain.CanAdmin]. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

val not_restored : Prompt_preset.restore_error -> Server_refusal.t
(** The answer to a restore that did not go through: a 5xx when runtime.toml was
    replaced before the failure, and a 4xx when the settings are as they were. *)

type save_request =
  { name : string
  ; description : string
  }

