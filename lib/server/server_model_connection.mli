(** Connecting an account to a model service (RFC
    models-are-accounts-and-orders, D3 and D10): what the request says it gets
    in with, and the account made of it. *)

(** One way into a service masc knows. *)
type way_in =
  | Own_login  (** The login the client keeps for whoever runs the server. *)
  | Kept_login of string
    (** A login made through masc that no account uses, by its account id. *)
  | Finished_login of string  (** By the id its login ran under. *)
  | Variable of string  (** An environment variable of the server. *)
  | Pasted_key of string
  | Unasked  (** The server asks for nothing. *)

type target =
  | Service of
      { row : Runtime_model_services.t
      ; way_in : way_in
      ; label : string option
      }
  | Own_server of
      { address : string
      ; key : string option
      ; label : string
      }

type account =
  { target : target
  ; call : Runtime_models_edit.call option
  }

type wanted =
  | One of account
  | Several of
      { accounts : account list
      ; changes : Runtime_models_edit.change list
        (** Made after the accounts are connected, in the same save. *)
      }

type request =
  { expected_revision : Runtime_config_projection.config_source_revision
  ; connection_id : string option
  ; wanted : wanted
  }

val expected_revision :
  Yojson.Safe.t -> (Runtime_config_projection.config_source_revision, string) result
(** The revision of runtime.toml that the request says it was made on. *)

val request_of_body : string -> (request, string) result
(** The keys of one account beside the revision, or [accounts] and [changes].
    [connection_id] is an optional canonical UUIDv7 for pairing a save with
    its answer. Reusing one does not deduplicate a write. *)

type kept_login =
  { client : Runtime_account_home_layout.client
  ; service : Runtime_service.t
  ; account_id : string
  }

val kept_login_of_body : string -> (kept_login, string) result
(** A login made through masc: the client that signed in and the account id its
    folder has. masc keeps the logins of Claude Code and Codex; any other
    service is an error. *)

val name_of_target : target -> string
(** The service, or the one name of every server connected by its address. What
    the person calls theirs can be an address with a password in it, pasted into
    the wrong field. *)

val accounts_and_changes : wanted -> account list * Runtime_models_edit.change list

type refusal =
  | Login_not_finished
  | Not_on_this_computer of string
    (** What is not there: a client or a login folder. *)
  | Variable_unset of string  (** In the environment masc runs in. *)
  | Not_a_key
  | Key_refused  (** The address answered that it wants a key, or another. *)
  | Not_a_model_server of string  (** What the address answered. *)
  | Unfit of string  (** The service has no such way in. *)
  | Unavailable of string  (** Something of this server failed. *)

type failure =
  | Refused of refusal
  | Not_saved of Runtime_models_commit.models_edit_error

type connected =
  { account : Runtime_schema.provider
  ; models : Runtime_model_discovery.model list option
    (** What a server connected by its address said it has. *)
  }

val connect :
  base_path:string ->
  actor:string option ->
  request ->
  (Runtime_models_commit.models_edit * connected list, failure) result
(** Everything the request wants in one save, or nothing: a pasted key is kept
    in a private file of the operator only once an account names it. A request
    cut off while it saves may have landed, so its key files stay. [actor] is
    the agent whose finished logins it can name; a login runs in a server, so
    there is none without one. No model is called; an address is asked which
    models it has. *)

val account_of_body : string -> (string, string) result
(** The [account] whose models are asked for. *)

val listed :
  base_path:string ->
  string ->
  ((Runtime_model_discovery.model * Runtime_model_thinking.t) list, refusal) result
(** The models the server of an account says it has, each with what a step that
    names the account may say of its thinking. An official client has no such
    list. *)
