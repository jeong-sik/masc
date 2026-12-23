(** The [masc_sandbox_volume_gc] answer: the {!Keeper_volume_gc.report} as
    the tool writes it.

    Each keeper carries a closed [outcome_kind] next to the sentence
    {!Keeper_volume_gc.keeper_outcome_to_string} writes for the operator. A
    reader decides from the kind and only shows the sentence, so no reader
    matches on the words of a sentence. *)

type outcome_kind =
  | Kept
  | Reclaim_candidate
  | Reclaimed
  | Reclaim_failed

type verdict =
  { keeper_name : string
  ; work_volume : string option
  ; build_volume : string option
  ; kind : outcome_kind
  ; outcome : string  (** The operator's sentence for the outcome. *)
  }

type t =
  { executed : bool
        (** The call asked to reclaim the keepers it named ([execute]). *)
  ; image_given : bool
        (** A claims image was given. Without one no marker is read, and an
            unowned keeper is kept as unverified. *)
  ; foreign_volumes : string list
  ; keepers : verdict list
  ; unlisted_keepers : string list
        (** Named keepers the volume listing did not show; nothing was
            deleted for them. Empty when [executed] is false. *)
  }

val of_report : executed:bool -> image_given:bool -> Keeper_volume_gc.report -> t

(** The names of the keepers judged reclaim candidates, in answer order. *)
val reclaim_candidates : t -> string list

(** The object the tool answers with. Its [summary] counts the keepers of
    each kind. *)
val to_json : t -> Yojson.Safe.t
