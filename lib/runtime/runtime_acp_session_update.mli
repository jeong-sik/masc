(** Reads what a host reports: session updates, prompt usage, capabilities, modes, models and options. *)

type host_saved_key =
  | By_tool_call of string
  | By_path of string

val parse_session_update_with : driver:Runtime_acp_protocol.driver -> ?managed_schema_root:string * String.t -> ?mcp_server_name:string -> ?merged_wire:Runtime_acp_tool_call.tool_call_wire -> Yojson.Safe.t -> Runtime_acp_protocol.stream_event option

val parse_session_update : driver:Runtime_acp_protocol.driver -> Yojson.Safe.t -> Runtime_acp_protocol.stream_event option

val parse_prompt_usage_for : channel:Runtime_acp_protocol.usage_channel -> span:Runtime_acp_driver.usage_count_span -> [> `Assoc of (string * Yojson.Safe.t) list ] -> Runtime_acp_protocol.usage

val parse_prompt_usage_of_profile : Runtime_acp_protocol.driver_profile -> [> `Assoc of (string * Yojson.Safe.t) list ] -> Runtime_acp_protocol.usage

val parse_capabilities : [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `Bool of bool ]) list ]) list | `Bool of bool | `String of string ]) list | `Bool of bool ]) list ]) list ] -> Runtime_acp_protocol.agent_capabilities

val parse_initialize_result : [> `Assoc of (String.t * [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `Bool of bool ]) list ]) list | `Bool of bool | `String of string ]) list | `Bool of bool ]) list | `Int of int ]) list ] -> (Runtime_acp_protocol.agent_capabilities, string) result

val session_fields : session_id:string -> [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `String of string ]) list | `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list | `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list ] list | `String of string ]) list ] list ]) list ] -> Runtime_acp_protocol.session_info

val parse_session_info : [> `Assoc of (string * [> `Assoc of (string * [> `Assoc of (string * [> `String of string ]) list | `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list | `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list ] list | `String of string ]) list ] list | `String of string ]) list ] -> (Runtime_acp_protocol.session_info, string) result
