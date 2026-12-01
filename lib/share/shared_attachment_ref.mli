(** The [attachments] list of a shared post or comment (RFC
    accounts-read-a-running-installation 3.3).

    The dashboard draws an attachment from its entry here, so an entry holds
    what that drawing reads: [id], [url], [mime_type], [kind], [bytes],
    [width], [height] and [filename]. [origin], [created_by],
    [created_at_unix] and [retention] are not columns. *)

val to_yojson :
  attachment_meta:(string -> Attachment_store.meta option) ->
  string list ->
  Yojson.Safe.t
(** The entries of the attachments that [ids] name, in their order. An id has
    an entry when [attachment_meta] gives the metadata of that id and the
    attachment is [Durable], which is what the bytes route serves
    ({!Shared_attachment}). An id without an entry stays only in
    [attachment_ids]. *)
