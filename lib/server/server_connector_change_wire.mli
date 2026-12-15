(** The private dashboard contract for a single live MCP subscription. *)

type request = private {
  keeper : string;
  provider : string;
  account : Keeper_oauth_account.t;
  revision : string;
  discovered_at : float;
  resources : string list;
}

val parse : (string * Yojson.Safe.t) list -> (request, string) result
(** No implicit account, relative URIs or duplicates. The caller must also
    apply the Keeper's redaction policy before passing identifiers on. *)

val limits : Yojson.Safe.t
val setup_failure : Keeper_identity_tools.catalog_watch_error -> string
val ending : Keeper_catalog_watch.ending -> string

val project : request -> now:(unit -> float) -> Mcp_client_listen.event -> (string * Yojson.Safe.t) option
(** One projector per stream. Resource identifiers never leave the
    subscription. A slot is the zero-based position in the original request.
    [None] means a resource outside that request. *)
