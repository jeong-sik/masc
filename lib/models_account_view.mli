(** The accounts of each service, as the models screens show them (RFC
    models-are-accounts-and-orders): who answers for the service, in which
    order, whether each can be called, how much of its limit is used, and what
    a step may ask it for. *)

(** What a call costs the account. *)
type billing =
  | Subscription
  | Api_key
  | Local
[@@deriving enumerate]

type amount =
  | Used of float  (** A share of the limit: [1.] spends it. *)
  | Remaining of
      { balance : float
      ; currency : string
      }

(** What a limit runs over. *)
type window =
  | Five_hours
  | Seven_days
  | Minutes of int
  | Own of Runtime_provider_usage_window.own_limit
  | Unknown  (** Only the label says what it is. *)

type usage =
  { window : window
  ; label : string option
    (** The provider's own word: for a limit masc has no words for, and
        to tell apart two that bear on calls. [None] when the window alone says it. *)
  ; amount : amount
  ; resets_at : int option
  ; observed_at : float
  }

type account =
  { name : string
  ; label : string
  ; place : int option
    (** Its place among the accounts that answer for the service, from 0.
        [None] answers only the steps that name it. *)
  ; enabled : bool
  ; billing : billing
  ; login : string option
  ; login_command : string option
    (** What a person types at a terminal of this computer to sign in again,
        when masc opens no login window for the account. [None] when it opens
        one, and when signing in changes nothing: the account spends a key, or
        is a server called at its address. *)
  ; same_login_as : string list
    (** The other accounts of the file signed in as the same person: they
        spend one limit. *)
  ; scope_id : string option
    (** Which login of a client it is, as an id that tells nothing of it. A login
        is sent with it, and refused once the file has another one there. [None]
        for an account that is called at its address, and when the home of a
        client cannot be told. *)
  ; route_revision : string
    (** Identity of this configured route for a model picker. A change of
        endpoint or request path can leave the account name and offer intact.
        Excludes credentials, headers, usage and availability. *)
  ; standing : Runtime_standing.standing option
    (** [None] when no order calls it. *)
  ; account_fact_noted_at : float option
    (** When a blocked account last refused
        ({!Runtime_standing.account_fact_noted_at}). *)
  ; usage : usage list
  ; max_concurrent : int option
  ; lists_models : bool
    (** Whether it can be asked which models it has. No official client can,
        nor an HTTP service whose listing masc does not read. *)
  }

type t =
  { service : Runtime_service.t
  ; label : string
  ; start : Runtime_lane.order
  ; accounts : account list
  ; undecided : bool
    (** Several accounts are on and the file does not say which answer. *)
  ; offers : Runtime_model_offers.service
  }

val in_catalog : Runtime_service.t -> bool
(** Whether masc knows the service. A server connected by its address is a
    service only the file knows. *)

type logins = (string * (Runtime_account_email.account, Runtime_account_email.missing) result) list

val logins : Runtime_schema.provider list -> logins
(** Whom each account is signed in as, by its id. One that keeps no login
    masc can read is left out. The login files are read now. *)

val signed_in_as : logins -> Runtime_account_email.login -> string list
(** The accounts of the login: they spend one limit. *)

val load : now:float -> Runtime_schema.config -> t list
(** Every service an account answers for or a table names. The login files are
    read again on each call. *)
