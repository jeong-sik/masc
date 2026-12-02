(* An attachment as the shared routes serve it. See shared_attachment.mli. *)

type record =
  | Post of Shared_post.t
  | Comment of Shared_comment.t
  | Wiki_page of Shared_page.t

type t = Attachment_store.meta

let points_at record ~sha256 =
  match Attachment_store.id_of_sha256 sha256, record with
  | Error _, _ -> false
  | Ok id, Post post -> List.mem id (Shared_post.attachment_ids post)
  | Ok id, Comment comment -> List.mem id (Shared_comment.attachment_ids comment)
  | Ok _, Wiki_page page -> List.mem sha256 (Shared_page.media_refs page)
;;

let of_meta record (meta : Attachment_store.meta) =
  match meta.retention with
  | Attachment_store.Ephemeral _ -> None
  | Attachment_store.Durable ->
    if points_at record ~sha256:meta.sha256 then Some meta else None
;;

let meta t = t
