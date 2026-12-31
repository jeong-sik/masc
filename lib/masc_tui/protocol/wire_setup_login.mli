(** Account sign-in wire codecs: starting a login, its input, its status, and what its terminal shows. *)

(** A person's login, which makes their own provider account
    ([/api/v1/setup/accounts/login]). *)
val setup_login_start_path : string

val setup_login_status_path : login_id:string -> string

val setup_login_input_path : login_id:string -> string

val setup_login_cancel_path : login_id:string -> string

val hint_address :
  previous:Masc_tui_core.External_url.t option -> address:Masc_tui_core.External_url.t option ->
  code:string option -> Masc_tui_core.External_url.t option
(** The address a person can choose to open. A device hint with its own
    verification page supersedes an earlier link printed by the client. *)

type control = Input | Cancel

(** Admission to the named login only. A line reaches the client on
    [input_ready]. A cancellation ends with the login's final status. *)
val decode_control :
  login_id:string -> control -> status:int -> Yojson.Safe.t -> (unit, string) result

type setup_login_status =
  | Setup_login_complete
  | Setup_login_failed
  | Setup_login_cancelled
  | Setup_login_pending
  | Setup_login_other of string

val classify_setup_login_status : string -> setup_login_status

val is_terminal_setup_login_status : setup_login_status -> bool

type setup_login_receipt = {
  login_id : string;
  integration_id : string;
  status : string;
  account : string option;
  account_ref : string option;
  authentication : string option;
}

type scope = Personal | Host

type event =
  | Started of setup_login_receipt
  | Completed of setup_login_receipt
  | Login_error of setup_login_receipt * string
  | Output of { is_screen : bool; text : string }
  | Hint of { address : Masc_tui_core.External_url.t option; code : string option }
  | Input_ready of string

val decode_setup_login_receipt :
  scope:scope -> Yojson.Safe.t -> (setup_login_receipt, string) result
(** Read the login record, including the distinction between a linked personal
    account, a published host account and a host keyring. *)

val decode_event :
  scope:scope -> integration_id:string -> started:setup_login_receipt option ->
  event:string -> Yojson.Safe.t -> (event, string) result
(** Only the server's typed hints may supply an address or a device code. *)

val same_login : scope:scope -> setup_login_receipt -> setup_login_receipt -> bool
(** Personal login creates a link on completion. A host login must retain the
    same account reference or host keyring throughout. *)

type setup_login_key =
  | Login_key_enter
  | Login_key_up
  | Login_key_down
  | Login_key_tab
  | Login_key_eof

type setup_login_input =
  | Setup_login_text of string
  | Setup_login_key of setup_login_key

val encode_setup_login_input : setup_login_input -> Yojson.Safe.t
(** Exact 2-field payload for [POST /api/v1/setup/accounts/login/:id/input]
    matching [Runtime_setup_login_session.input_of_json]. *)

val clamp_setup_login_terminal_size :
  rows:int -> columns:int -> (int * int) option
(** Clamp [(rows, columns)] to the server's PTY/VTE contract
    ([1 <= rows, columns <= 65535] and [rows * columns <= 65536]), scaling
    proportionally when a large terminal exceeds 65,536 cells. Returns [None]
    when either dimension is non-positive so the caller omits [terminal_size]. *)

val encode_setup_account_login_start :
  integration_id:string -> ?terminal_size:(int * int) -> unit -> Yojson.Safe.t
