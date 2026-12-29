(** Evidence for one live ACP driver probe. The HTTP reply carries a fresh
    receipt only when the right tool completes in the expected turn. *)

type turn = Ping | Skill
type t
val create : skills_root:string -> skill:string -> t
val model : string option -> Runtime_acp_driver.model_selection
val skills_root : t -> string
val nonce : t -> string
val prompt : t -> server:string -> turn -> string
val with_turn : t -> turn -> (unit -> 'a) -> 'a
val call_tool :
  t -> name:string -> call_id:string -> arguments:Yojson.Safe.t ->
  Runtime_official_client_mcp_http.tool_response option
val verified :
  t -> turn -> stop_reason:Runtime_acp_protocol.stop_reason -> final_message:string -> bool
val called : t -> turn -> bool
val receipts : t -> Yojson.Safe.t
(** Diagnostic facts only. Neither the confirmation value nor the body is
    copied to the list of tool calls. *)
val same_session : opened:string -> first:string -> second:string -> bool
val truncate_preview : string -> string
