(** Submits the forms of an account a person brings, and of the personal Keepers
    that run on it. *)

module Form = Update_submit_form

val start_login : Form.t -> Form.sent
val add_key : Form.t -> Form.sent
val replace_key : Form.t -> provider_account_id:string -> Form.sent
val remove_key : Form.t -> provider_account_id:string -> Form.sent

val check :
  Form.t -> provider_account_id:string -> integration_id:string -> Form.sent
(** Asks a model of the account for an answer. *)

val create_keeper : Form.t -> Form.sent
val connect_model : Form.t -> keeper_id:string -> Form.sent

val send_turn :
  Form.t ->
  keeper_id:string ->
  expected_conversation_id:string option ->
  Form.sent
(** One turn at a time runs over all personal Keepers. *)
