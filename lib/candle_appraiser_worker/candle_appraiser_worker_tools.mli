(** The tools that the worker advertises to the host. *)

val observe : string
val appraise : string
(** The one tool that others see. The host calls it through its caller envelope. *)

val host_requests : string
val host_result : string
val all : Mcp_protocol.Mcp_types.tool list
