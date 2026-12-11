(** The provider accounts of a person and the Runtimes on them, as typed
    values: what [GET /api/v1/auth/provider-accounts] answers without its
    JSON. The REST answer ({!Auth_preview.provider_accounts}) is written from
    {!load}, so the states it names are these constructors and nothing else. *)

(** What a use of a key account finds at its key file. *)
type key_state =
  | Key_readable
  | Key_missing
  | Key_unreadable
  | Key_not_looked_at
      (** The place of the file was not looked at; the reason is in the log,
          where the paths of the server may be named. *)

type kind =
  | Login
  | Key of key_state

(** What stopped on an account and blocks it: a removal at the stage it
    stayed, or the start of a replacement of its key. An account with both
    shows the removal only. *)
type blocked =
  | Removal_start_given_up
  | Removal_key_not_removed
  | Removal_home_not_removed
  | Replacement_start_given_up

type account =
  { provider_account_id : string
  ; integration_id : string
  ; kind : kind
  ; blocked : blocked option
  }

(** Why the model of a Runtime is not known. *)
type unread =
  | Unread_configuration_unavailable
  | Unread_template_not_declared
  | Unread_model_not_bound
  | Unread_runtime_not_bound
  | Unread_not_materialized
  | Unread_key_missing
  | Unread_key_unreadable

type model =
  | Model of string
  | Unread of unread

type runtime =
  { runtime_id : string
  ; provider_account_id : string
  ; model : model
  }

type t =
  { accounts : account list
  ; runtimes : runtime list
  }

(** The accounts of [user_id] that a list shows, in the order of their ids,
    and the Runtimes they own on the accounts a turn would be let onto.
    [runtime_root] is the person's runtime root, where key files are looked
    at. [config] is the runtime.toml of the workspace, [None] when it could
    not be read. *)
val load
  :  runtime_root:string
  -> config:Runtime_schema.config option
  -> Authz_state.t
  -> Authz_types.User_id.t
  -> t
