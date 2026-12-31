(** Signing in to a client on the computer the server runs on, through the login
    the server opens of it: [/api/v1/setup/host-accounts/login]. *)

type into =
  | New_account of string
      (** Of this service. It is connected once somebody signed in. *)
  | Account of { account : string; scope_id : string option; revision : string }
      (** One on the selected file, with its {!Wire_models.account.scope_id}. *)

type start = { into : into; rows : int; columns : int }
(** The client writes for a screen of this size. *)

val start_path : string
val start_body : start -> Yojson.Safe.t

type told =
  | Begun of Wire_setup_login.setup_login_receipt
  | Wrote of { is_screen : bool; text : string }
      (** [is_screen] when it is everything the client shows now, and not only
          what it wrote last. *)
  | Page of { address : Masc_tui_core.External_url.t option; code : string option }
      (** Where to sign in, when a browser can go there, and what the page there asks
          for. *)
  | Input_taken
  | Signed_in of { login : string }
  | Not_signed_in of string  (** Why, in the words of the server. *)
(** What the server says while the login runs, one event at a time. *)

val integration_id : start -> string
val of_event : Wire_setup_login.event -> told

type state =
  | Still_runs
  | Somebody_got_in
  | Nobody_got_in
  | Nobody_knows
      (** It was stopped, or the server itself was. The client can have kept a login
          before that. *)
(** What the server knows of a login whose end was not told. *)

val state_path : login:string -> string
val decode_state : started:Wire_setup_login.setup_login_receipt -> Yojson.Safe.t -> (state, string) result

type request =
  | Write of { sequence : int; input : Wire_setup_login.setup_login_input }
  | Stop
(** To a login that has begun. *)

val path : login:string -> request -> string
val body : request -> Yojson.Safe.t
