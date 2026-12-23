(** The services an account can be connected to, as [config/model-services.toml]
    lists them: what each is called, how a person gets in, what to ask of it
    first and the table a new account is written as. The binary carries the
    file, so what it says holds in every workspace. *)

type billing =
  | Subscription
  | Per_use

(** What an account of the service gets in with. *)
type way =
  | Login  (** An official client answers on the login it keeps. *)
  | Key of
      { variable : string
        (** The environment variable the vendor's own tools read. *)
      ; page : string  (** Where a person makes a key. *)
      ; billing : billing
      }
  | Open  (** The server asks for nothing. *)

type first_step =
  { model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  }

(** A model an ACP client takes. *)
type client_model =
  { id : string
  ; max_context : int option  (** [None]: a catalog row says it. *)
  ; efforts : Llm_provider.Reasoning_effort.t list option
    (** The levels the vendor writes about. The client may take others, so
        this is for a screen to offer and not for a save to refuse by. *)
  ; quota_pool : Runtime_schema.Antigravity_pool.t option
    (** The pool of usage the model spends. Only Antigravity counts its models
        in pools. *)
  }

type t =
  { service : Runtime_service.t
  ; label : string
  ; way : way
  ; first_step : first_step option
    (** [None]: only the server knows which models it has. *)
  ; models : client_model list
  ; account : Otoml.t
    (** The [\[providers.<account>\]] table, without a login or a key. *)
  }

type file =
  { services : t list  (** In the order a screen lists them. *)
  ; own_server : Otoml.t
    (** The table of a server connected by its address, without the address. *)
  ; names : (string * string) list
    (** What a service of the catalog that is not among [services] is called. *)
  }

val shipped : unit -> file
(** Raises [Env_config_core.Config_error] when the file in this binary cannot
    be read, which the build's own test rules out. *)

val find : Runtime_service.t -> t option
(** The row of a service in {!shipped}. *)

val label : Runtime_service.t -> string
(** What a service is called. One nobody named is called by its own name. *)

val antigravity_pools : unit -> (string * Runtime_schema.Antigravity_pool.t) list
(** The pool of each Antigravity model that states one in {!shipped}, by the
    name the client takes. *)

val of_string : string -> (file, string) result
