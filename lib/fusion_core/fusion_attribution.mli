(** Panel participation and the narrower set of sources cited by a judge.
    A checked name demonstrates provenance, never agreement or truth. *)
type scope
type checked = private
  { synthesis : Fusion_types.judge_synthesis
  ; inputs : scope
  ; cited : string list
  }

val scope :
  panel:Fusion_types.panel_outcome list -> priors:(string * checked) list -> scope
(** Directly wired answers and the checked references in successful priors.
    A prior cannot forward panel identities it did not cite. *)

val originals : scope -> string list
val inherited : scope -> string list
val check : scope -> Fusion_types.judge_synthesis -> (checked, string) result
(** Each attributed field is checked independently. The error names the
    location and the rule, without reproducing generated text. *)
