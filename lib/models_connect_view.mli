(** What the window for connecting an account shows (RFC
    models-are-accounts-and-orders, D10): the logins, keys and servers this
    computer already has, and every service an account can be connected to. *)

type source =
  | Own_login of string option
    (** The login the client keeps for whoever runs the server, or the variable
        of its environment whose credential it uses before that login. *)
  | Kept_login of string
    (** One made through masc that no account uses, by its account id. *)
  | Environment of string  (** The variable the key is in. *)
  | Local_server of
      { address : string
      ; models : Runtime_model_discovery.model list  (** Those it says it has. *)
      }

type found =
  { service : Runtime_model_services.t
  ; source : source
  ; account : string option
    (** The account of the file that gets in this way. Without one, one press
        connects it. *)
  ; login : Runtime_account_email.t option
    (** A client that runs on a key says nobody's name. *)
  ; same_login_as : string list
    (** The other accounts of the file that spend the same limit: signed in as
        the same person, or a client that runs on the same variable. *)
  }

(** How a person gets in to a service. *)
type by =
  | Login  (** masc runs the client's sign-in. *)
  | Terminal of string  (** The command a person signs in with. *)
  | Key
  | Address
  | Nothing  (** The server asks for nothing. *)

type connectable =
  { service : Runtime_service.t option  (** [None]: a server of their own. *)
  ; label : string
  ; billing : Models_account_view.billing
  ; by : by
  ; installed : bool option
    (** Whether what this row offers can be started here. A new account is
        called by the name of the client, so where one can be connected
        ([takes_another]) the name has to find it. Where none can, the command of
        the account the file has finds it too. [None] for a service without a
        client. *)
  ; misdirected_accounts : string list
    (** The accounts of it that are switched on and whose own command finds no
        program. *)
  ; signed_in : bool option
    (** Whether the client is signed in here. [None] for a client whose login
        masc cannot read, and for a service without one. *)
  ; page : string option  (** Where to install the client or make a key. *)
  ; connected : int  (** The accounts the file has of it. *)
  ; takes_another : bool
    (** Whether one more account can be connected. An ACP client keeps one login
        on a computer, and a server without a key is there once. *)
  ; suggested : Runtime_model_services.first_step option
  ; offers : Runtime_model_offers.service
  }

type t =
  { found : found list
  ; services : connectable list
  }

val load : base_path:string -> Runtime_schema.config -> t
(** Looks now. No model is called and no client is started: a login file, a
    variable or the answer of a server on this computer says what is there. *)
