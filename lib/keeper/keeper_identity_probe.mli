(** What a provider's MCP server says to a request that carries no
    credential, asked before any Keeper attaches to it.

    The question is the one a [no_credential] attach asks: [initialize], then
    [tools/list]. The verdict is read from the error's constructor alone,
    never from text the server wrote, so a server cannot steer it by what its
    error message says. *)

type verdict =
  | Unreachable of Mcp_client.error
      (** No answer came back: the request could not be sent, or was sent and
          nothing answered before the deadline. *)
  | Sign_in_needed of { resource_metadata : string option }
      (** The server answered 401. [resource_metadata] is where its Bearer
          challenge says its protected-resource metadata lives (RFC 9728
          5.1), when it names one. *)
  | Answers_without_credential of { protocol_version : string; tools : int }
      (** The handshake and the tool list both succeeded with no credential. *)
  | Unexpected of Mcp_client.error
      (** Any other answer, kept as it came. *)

val of_catalog : (string * Mcp_client.tool list, Mcp_client.error) result -> verdict

val run :
  transports:Keeper_identity_tools.transports -> provider:Keeper_oauth_provider.t -> verdict
(** Ask the provider's [mcp_url] from this host. Nothing is stored. *)

val name : verdict -> string
(** One word per case: [unreachable], [sign_in_needed],
    [answers_without_credential], [unexpected]. *)

val lines : verdict -> string list
(** The verdict as [key: value] lines for a terminal, its name first. *)
