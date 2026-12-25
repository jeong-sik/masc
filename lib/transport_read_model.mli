(** HTTP endpoints advertised in server health. *)

val normalize_advertised_host : string -> string

val transport_status_json : base_url:string -> Yojson.Safe.t
(** Build the MCP and observer URLs from the admitted request authority. *)
