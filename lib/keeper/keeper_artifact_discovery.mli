(** Search the workspace's published reports from an admitted Keeper turn.
    A search returns candidates, never an identity decision or permission to
    replace a document. Pagination is bound to the observed catalog and query. *)
type query

val query_of_json : Yojson.Safe.t -> (query, string) result
val published_id_of_json : Yojson.Safe.t -> (string, string) result

val latest_read_field : id:string -> string * Yojson.Safe.t
(** The [read_latest] field holds the complete arguments for a
    [keeper_artifact_draft] read. The revision is selected at read time. *)

val find : base_path:string -> public_base:string option -> query -> Keeper_tool_execution.t
(** Each candidate carries [public_url] when [public_base] is the address
    people open; see {!Published_artifact.public_link_fields}. *)

val published :
  base_path:string -> public_base:string option -> id:string -> Keeper_tool_execution.t
(** [publish_fields] pairs the document id with the revision read here.
    A subsequent standalone publication using these fields must still pass
    the store's revision check. Also reports [public_url] when available
    and either [shared] with [share_url] while shared, or [share_unreadable]. *)
