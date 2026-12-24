(** See keeper_identity_probe.mli. *)

type verdict =
  | Unreachable of Mcp_client.error
  | Sign_in_needed of { resource_metadata : string option }
  | Answers_without_credential of { protocol_version : string; tools : int }
  | Unexpected of Mcp_client.error

(* [Before_tool_call] says an error came before a tools/call was sent; what
   the inner error means about the server does not change with that. *)
let rec of_error : Mcp_client.error -> verdict = function
  | (Transport _ | Unsent _ | Unsendable _) as error -> Unreachable error
  | Unauthorized { resource_metadata } -> Sign_in_needed { resource_metadata }
  | Before_tool_call inner -> of_error inner
  | ( Http _ | Rpc _ | Input_required _ | Tool_schema_changed | Tool_not_in_catalog
    | Malformed _ ) as error ->
    Unexpected error

let of_catalog = function
  | Ok (protocol_version, { Mcp_client.usable; refused = _ }) ->
    Answers_without_credential { protocol_version; tools = List.length usable }
  | Error error -> of_error error

let run ~transports ~provider =
  of_catalog (Keeper_identity_tools.anonymous_catalog ~transports ~provider)

let name = function
  | Unreachable _ -> "unreachable"
  | Sign_in_needed _ -> "sign_in_needed"
  | Answers_without_credential _ -> "answers_without_credential"
  | Unexpected _ -> "unexpected"

let lines verdict =
  let first = "verdict: " ^ name verdict in
  match verdict with
  | Unreachable error | Unexpected error -> [ first; "detail: " ^ Mcp_client.error_to_string error ]
  | Sign_in_needed { resource_metadata = Some url } -> [ first; "resource_metadata: " ^ url ]
  | Sign_in_needed { resource_metadata = None } -> [ first; "resource_metadata: not named" ]
  | Answers_without_credential { protocol_version; tools } ->
    [ first; "protocol: " ^ protocol_version; Printf.sprintf "tools: %d" tools ]
