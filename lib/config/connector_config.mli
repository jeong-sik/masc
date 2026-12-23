(** Whether a connector runs, and where its token comes from. One application
    of {!Switch} is one connector's switch; it lives in this process and is
    [Enabled] until {!SWITCH.configure_connector} is called. *)

type state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

val state_of_enabled : bool -> state

module type SWITCH = sig
  type connector_state = state =
    | Enabled
    | Disabled
    | Invalid_configuration of string

  val connector_state : unit -> connector_state
  val is_enabled : unit -> bool
  val configure_connector : connector_state -> unit
  val unavailable_reason_of_state : connector_state -> string option
  val unavailable_reason : unit -> string option
end

module Switch (_ : sig
    val name : string
    (** The connector's name in a sentence. *)

    val section : string
    (** Its runtime.toml section. *)
  end) : SWITCH

(** A bot token: the one of the protected credentials file when one is
    installed, or else the one of the environment. *)
module Token
    (_ : SWITCH)
    (_ : sig
       val from_environment : unit -> string option
     end) : sig
  type credential_source =
    [ `File
    | `Env
    | `None
    ]

  val configure_file_token : string option -> unit
  val credential_source : unit -> credential_source
  val credential_source_to_string : credential_source -> string

  val bot_token_opt : unit -> string option
  (** [None] while the switch is not [Enabled]. *)
end
