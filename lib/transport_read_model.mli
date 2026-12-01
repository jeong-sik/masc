(** HTTP endpoints advertised in server health and the agent card. *)

val normalize_advertised_host : string -> string

val transport_status_json : base_url:string -> Yojson.Safe.t
(** Build the MCP and observer URLs from the admitted request authority. *)

val agent_card_transports_json : host:string -> port:int -> Yojson.Safe.t
