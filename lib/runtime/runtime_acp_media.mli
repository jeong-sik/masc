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

val read_host_saved_image :
  sessions_root:string -> session_id:string -> tool_call_id:string -> string ->
  (media_output, string) result
