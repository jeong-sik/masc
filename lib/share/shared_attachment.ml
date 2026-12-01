(* An attachment as the shared routes serve it. See shared_attachment.mli. *)

type record =
  | Post of Shared_post.t
  | Comment of Shared_comment.t
  | Wiki_page of Shared_page.t

type t = Attachment_store.meta

let points_at record (meta : Attachment_store.meta) =
  match record with
  | Post post -> List.mem meta.id (Shared_post.attachment_ids post)
  | Comment comment -> List.mem meta.id (Shared_comment.attachment_ids comment)
  | Wiki_page page -> List.mem meta.sha256 (Shared_page.media_refs page)
;;

let of_meta record (meta : Attachment_store.meta) =
  match meta.retention with
  | Attachment_store.Ephemeral _ -> None
  | Attachment_store.Durable -> if points_at record meta then Some meta else None
;;

let meta t = t
