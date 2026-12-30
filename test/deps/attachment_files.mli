(** The files of an {!Attachment_store}, for tests that look at which are there
    or make one go missing. The server deletes no attachment by itself, except
    an ephemeral one its Keeper's newer ones push out. *)

val blobs : Attachment_store.t -> Agent_core_sha256.t list
(** Every attachment whose bytes are stored. *)

val pins : Attachment_store.t -> keeper:string -> Agent_core_sha256.t list
(** The ephemeral attachments [keeper] holds. *)

val remove : Attachment_store.t -> sha256:Agent_core_sha256.t -> unit
(** Removes the bytes and the metadata. Raises [Sys_error] when either is not
    there. *)
