(** Static capabilities and command-line defaults for each ACP driver. *)

val vibe_enabled_tools_env : string

val mistral_key_env : string

val antigravity_host_credential : home:string -> string

val profile_of_driver : Runtime_acp_driver.driver -> Runtime_acp_driver.driver_profile

val check_message_bytes
  :  Runtime_acp_driver.driver
  -> message_bytes:int
  -> (unit, Runtime_acp_driver.message_over_limit) result
(** [Error] when the driver's {!message_limit} is
    [Keeps_messages_through { max_bytes }] and [message_bytes > max_bytes]:
    the host would cut the message. *)

val bridge_server_name : Runtime_acp_driver.driver -> owner:string -> string
(** The name the bridge of [owner] gives its MCP server in the host's session:
    the profile's shared name, or for a [Per_owner_name] profile its stem and
    eight hex digits of the SHA-256 of [owner]. [owner] is the Keeper's name
    for a Keeper's bridge, the runtime id for runtime verification and the
    driver's name for [masc-acp-probe]. The same driver and owner give the
    same name on every call, so the history of a session resumed after the
    host restarted names the tools the new bridge serves. The digits come from
    a name that is not secret: no entry has the name by accident, but this is
    no defense against an entry written to match it. Only [A-Za-z0-9_], no
    [__] and no trailing [_]: the muse host replaces [-] and [.] in a server
    name (other characters were not tried), and the Keeper reads the server
    back from [mcp__<server>__<tool>] up to the first [__]. Read the name of a
    started bridge from the bridge
    ([Runtime_official_client_mcp_http.server_name]). *)

val mode_of_posture : Runtime_acp_driver.driver -> Runtime_native_tools.posture -> string
