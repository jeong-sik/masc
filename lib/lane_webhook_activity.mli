(** What the activity list and an opened receipt say about a webhook beyond its
    payload. *)

val occurrence : Lane_webhook_ingress_store.row -> (string * Yojson.Safe.t) list
(** The name of the GitHub event, or the CloudEvents context, with everything
    a list page must not show left out. Empty for the other protocols. *)

val enrich_receipt :
  config:Workspace.config -> row:Lane_webhook_ingress_store.row -> Yojson.Safe.t -> Yojson.Safe.t
(** Recent delivery attempts on an already authorized operator HTTP read.
    Worker and source evidence retain their original immutable shape. *)
