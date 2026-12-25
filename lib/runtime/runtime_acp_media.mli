(** Images received from an ACP host. *)

type media_output =
  { mime_type : string
  ; data_bytes : string
  ; message_id : string option
  ; tool_call_id : string option
  }

val extract_acp_image_blocks :
  ?message_id:string -> ?tool_call_id:string -> Yojson.Safe.t -> media_output list

val dedupe_media_outputs : media_output list -> media_output list
(** Keep the first observation for each pair of MIME type and image bytes. *)

val host_saved_image_path : Yojson.Safe.t -> string option
(** The path in a completed image tool's [rawOutput]
    [{type: "ImageGen"; path; ...}], the form Grok Build answers with. *)

val read_host_saved_image :
  sessions_root:string -> session_id:string -> tool_call_id:string -> string ->
  (media_output, string) result
(** The picture at [path], when it is a regular file in
    [<sessions_root>/<one folder>/<session_id>/images/] after both are
    resolved, within the Keeper image byte limit, and its bytes read as an
    image. [Error] says which check refused it. *)
