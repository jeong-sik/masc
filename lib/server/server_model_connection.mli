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

type request =
  { expected_revision : string
  ; target : target
  ; call : Runtime_models_edit.call option
  }

val request_of_body : string -> (request, string) result

val kept_login_of_body : string -> (Runtime_account_home_layout.client * string, string) result
(** A login made through masc: the client that signed in and the account id its
    folder has. masc keeps the logins of Claude Code and Codex; any other
    service is an error. *)

val name_of_target : target -> string
(** The service, or what the person calls their server. *)

type refusal =
  | Login_not_finished
  | Not_on_this_computer of string
    (** What is not there: a client, a variable or a login folder. *)
  | Not_a_key
  | Key_refused  (** The address answered that it wants a key, or another. *)
  | Not_a_model_server of string  (** What the address answered. *)
  | Unfit of string  (** The service has no such way in. *)
  | Unavailable of string  (** Something of this server failed. *)

type failure =
  | Refused of refusal
  | Not_saved of Runtime.models_edit_error

val connect :
  base_path:string ->
  actor:string ->
  request ->
  (Runtime.models_edit * Runtime_schema.provider, failure) result
(** Nothing is left behind when it answers with a failure: a pasted key is kept
    in a private file of the operator only once an account names it. A request
    cut off while it saves may have landed, so its key file stays. No model is
    called; an address is asked which models it has. *)

val listed :
  base_path:string -> string -> (Runtime_model_discovery.model list, refusal) result
(** The models the server of an account says it has. An official client has no
    such list. *)
