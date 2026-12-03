(** The local operator's sign-in to the masc on this computer, the path the
    TUI takes (lib/masc_tui/app/cmd_executor.ml try_local_login_refresh):
    the key of [<workspace>/.masc/auth/local-operator.key] goes to
    [POST api/v1/auth/local-login], and the answer is a session cookie and
    its CSRF token (RFC-native-keeper-chat-clients D3). masc takes the
    sign-in only from a loopback connection (lib/auth/login_routes.ml
    local_request). The session lives in memory only: the app neither reads
    nor writes masc's own [local-operator.session]. *)

(** Why the sign-in gave no session. *)
type failure =
  | Not_loopback
      (** The address is not this computer's. The key was neither read nor
          sent: it would sign anyone in as the local operator. *)
  | Key_missing of string  (** No key file at this path. *)
  | Key_unreadable of {
      path : string;
      why : string;
    }
      (** Not a regular file of this user with one link (a symbolic link is
          refused, as the TUI refuses it), blank, or the read failed. *)
  | Refused of {
      status : int;
      error : string option;  (** masc's sentence, when the body has one. *)
    }  (** A status other than 200. *)
  | No_session  (** A 200 without a [__Host-masc_session] cookie. *)
  | Unreadable of string  (** The 200 body is not the answer sign_in.atd names. *)
  | No_answer of Masc_desktop_chat.Chat_operation.interruption
  | Raised of string
      (** The sign-in raised inside this app, with the exception's words. *)

val key_path : workspace:string -> string
(** [<workspace>/.masc/auth/local-operator.key]. *)

val is_loopback : Uri.t -> bool
(** The host is [127.0.0.1], [localhost] or [::1], the TUI's
    [is_local_host]. *)

val sign_in :
  Eio_unix.Stdenv.base ->
  timeout_s:float ->
  Uri.t ->
  workspace:string ->
  (Http_exchange.credential, failure) result
(** Checks the address, reads the key, then posts it with masc's origin.
    The connection and the answer come within [timeout_s] together. *)
