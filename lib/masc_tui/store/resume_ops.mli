(** The operation id a resumed Keeper turn is sent with, kept until the answer arrives. *)

val resume_op_id_for : keeper:string -> Model.t -> string option
(** Return the currently pinned resume [operator_operation_id] for [keeper],
    if any. *)

val get_or_create_resume_op_id : keeper:string -> Model.t -> string * Model.t
(** Return the pending [operator_operation_id] for [keeper] if one exists
    (for idempotent retry), or mint and record a fresh unique ID tagged with
    its monotonic [minted_seq]. *)

val clear_resume_op_id :
  keeper:string -> operator_operation_id:string -> Model.t -> Model.t
(** Remove [keeper]'s pending [operator_operation_id] when it matches the
    committed/completed [operator_operation_id]. *)

val clear_resume_op_ids_for_keeper :
  keeper:string -> before_seq:int -> Model.t -> Model.t
(** Remove pending [operator_operation_id] entries for [keeper] whose
    [minted_seq < before_seq], so an out-of-order delayed [ok = true] reply
    from an earlier lifecycle POST can never erase a later resume's id. *)
