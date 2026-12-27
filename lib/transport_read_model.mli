(** HTTP endpoints advertised in server health. *)

val transport_status_json : base_url:string -> Yojson.Safe.t
(** The MCP and observer URLs under [base_url], which is a URL a client can
    dial, without a trailing slash. *)
