(** Board writes have distinct receipts. In particular, a decision still
    pending at the store cannot remove the visible thread. *)
type publication =
  | Published of { id : string; unresolved : string list }
  | Committed_without_reply of string

type post_outcome = Post_confirmed of publication | Post_unconfirmed

type vote = Recorded | Already_voted

type deletion = Deleted | Persistence_pending | Decision_pending

type pin_reply = Pin_confirmed | Pin_refused of string

type delete_reply = Delete_outcome of deletion | Delete_refused of string

val post :
  title:string -> body:string -> hearth:string option -> attachment_ids:string list ->
  Yojson.Safe.t -> (publication, string) result

(** HTTP 400 can follow a commit, or leave the write indeterminate. *)
val post_after_error : Yojson.Safe.t -> (post_outcome, string) result

val comment :
  post_id:string -> content:string -> parent_id:string option ->
  Yojson.Safe.t -> (publication, string) result

val vote :
  target:[ `Post of string | `Comment of string ] -> direction:[ `Up | `Down ] ->
  Yojson.Safe.t -> (vote, string) result

val pin :
  post_id:string ->
  node_id:string ->
  pinned:bool ->
  Yojson.Safe.t ->
  (pin_reply, string) result

val delete : node_id:string -> Yojson.Safe.t -> (delete_reply, string) result
