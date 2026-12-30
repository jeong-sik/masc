(** Board writes have distinct receipts. In particular, a decision still
    pending at the store cannot remove the visible thread. *)
type publication =
  | Published of { id : string; unresolved : string list }
  | Committed_without_reply of string
  | Publication_unknown

type vote = Recorded | Already_voted

type deletion = Deleted | Persistence_pending | Decision_pending

val post :
  title:string -> body:string -> hearth:string option -> attachment_ids:string list ->
  Yojson.Safe.t -> (publication, string) result

val post_after_error : Yojson.Safe.t -> (publication, string) result

val comment :
  post_id:string -> content:string -> parent_id:string option ->
  Yojson.Safe.t -> (publication, string) result

val vote :
  target:[ `Post of string | `Comment of string ] -> direction:[ `Up | `Down ] ->
  Yojson.Safe.t -> (vote, string) result

val pin : post_id:string -> pinned:bool -> Yojson.Safe.t -> (unit, string) result
val delete : post_id:string -> Yojson.Safe.t -> (deletion, string) result
