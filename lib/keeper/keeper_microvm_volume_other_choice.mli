(** Changing the answer about an Apple work volume later: the question that shows
    the volume a Keeper uses and the others that are still there, and what an
    answer to it means.

    §3.2 of docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type t =
  | Stay  (** On the volume in use. *)
  | Copy_it  (** Work on a copy of the volume in use. *)
  | Switch_to of string  (** To another volume that is still there. *)
  | Start_empty

type inventory =
  | Listed of string list
  | Unconfirmed  (** The last recorded volume has not been confirmed on disk. *)

val offered :
  base_path:string ->
  keeper_name:string ->
  current:string ->
  inventory:inventory ->
  Keeper_microvm_volume_record.t option ->
  (t list, string) result
(** What can be chosen while the Keeper uses [current]. A volume whose name holds
    another folder's path is not among them: a workspace that stands there now may
    use it. A copy is offered of the volume of the older name only, the one that
    other workspaces may use too. *)

val question :
  current:string -> inventory:inventory -> copying:string -> t list -> (Keeper_ask.question, string) result
(** [copying] says what a copy takes. *)

type answer =
  | Chosen of t
  | Not_offered_now  (** What was chosen cannot be done any more. *)
  | Nothing_chosen  (** The question was skipped. *)

val chosen : offered:t list -> Keeper_ask.answer list -> answer
