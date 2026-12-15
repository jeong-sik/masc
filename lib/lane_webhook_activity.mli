(** Authorized presentation of receipt metadata. This projection does not
    affect the activity cursor, the signed payload or Patchbay replay. *)
val enrich_page :
  config:Workspace.config -> operator:bool -> readers:External_activity.owner list ->
  Yojson.Safe.t -> Yojson.Safe.t
(** Augment only inbound receipts already present on an authorized page.
    A missing journal leaves the original page readable. *)

val enrich_receipt :
  config:Workspace.config -> row:Lane_webhook_ingress_store.row -> Yojson.Safe.t -> Yojson.Safe.t
(** Recent delivery attempts on an already authorized operator HTTP read.
    Worker and source evidence retain their original immutable shape. *)
