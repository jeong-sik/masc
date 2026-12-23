type state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

let state_of_enabled enabled = if enabled then Enabled else Disabled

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

module Switch (Connector : sig
    val name : string
    val section : string
  end) =
struct
  type connector_state = state =
    | Enabled
    | Disabled
    | Invalid_configuration of string

  (* This config leaf cannot depend on the higher-level runtime path resolver.
     Server bootstrap installs the parsed policy after resolving its config root.
     Atomic access is safe for both Eio callers and standalone config tests. *)
  let current = Atomic.make Enabled
  let connector_state () = Atomic.get current

  let is_enabled () =
    match connector_state () with
    | Enabled -> true
    | Disabled | Invalid_configuration _ -> false
  ;;

  let configure_connector value = Atomic.set current value

  let unavailable_reason_of_state = function
    | Enabled -> None
    | Disabled ->
      Some
        (Printf.sprintf
           "%s connector disabled by [%s] enabled=false"
           Connector.name
           Connector.section)
    | Invalid_configuration detail -> Some detail
  ;;

  let unavailable_reason () = unavailable_reason_of_state (connector_state ())
end

module Token
    (Switch : SWITCH)
    (Token : sig
       val from_environment : unit -> string option
     end) =
struct
  type credential_source =
    [ `File
    | `Env
    | `None
    ]

  let file_token : string option Atomic.t = Atomic.make None
  let configure_file_token value = Atomic.set file_token (String_util.option_trim value)

  let credential_source_to_string = function
    | `File -> "file"
    | `Env -> "env"
    | `None -> "none"
  ;;

  let token_with_source () =
    match Atomic.get file_token with
    | Some token -> Some token, `File
    | None ->
      (match Token.from_environment () |> String_util.option_trim with
       | Some token -> Some token, `Env
       | None -> None, `None)
  ;;

  let credential_source () = snd (token_with_source ())
  let bot_token_opt () = if Switch.is_enabled () then fst (token_with_source ()) else None
end
