(** Compare proposals without modifying a saved version. *)

val prepare :
  Radio_store_database.t -> Radio_store_clock.context -> author:string ->
  words:string -> reflection:Radio_store_copy.reflection option -> Radio_store_copy.presenter ->
  (Radio_store_copy.presenter, string) result

val bind :
  Radio_store_database.t -> Radio_store_clock.context -> author:string ->
  Radio_store_copy.t -> (Radio_store_copy.t, string) result
(** Derive the previous exchange from the present programme. *)

type result_of_submission = New | Pending of Radio_store_script.kept | Awaiting_revision | Source_conflict

val find :
  Radio_store_database.t -> usable:(Radio_store_script.kept -> (bool, string) result) ->
  channel:string -> author:string -> programme:string -> except:string option ->
  Radio_store_copy.t -> (result_of_submission, string) result
(** [except] identifies the draft being revised, if any. [Pending]
    names an exact current receipt on this author's own programme.
    [Source_conflict] means the same words are pending with different
    private evidence, including a source omitted on either attempt. *)
