(** Operator previews from shared native MCP images. The host's receipt
    list and the typed image data belong to the same completed invocation. *)
val retain :
  base_path:string -> keeper_name:string -> retained:Tool_output.artifact_ref list ->
  Keeper_mcp_content.shared_image list -> Tool_output.artifact_ref list
(** Select the first eight candidates, deduplicating by verified content
    digest. Reuse the exact locally retained bytes for text-only models.
    Never read an envelope or fetch an external or provider-selected address.
    A preview failure cannot turn a completed call into a retry. *)

val decode : Yojson.Safe.t -> Tool_output.artifact_ref list
(** Decode only the host's dedicated ledger field. Reject the whole optional
    list if any member is malformed, duplicated or outside the producer
    limits. This is not an extractor for remote data or general artifact roots. *)
