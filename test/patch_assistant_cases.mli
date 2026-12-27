(** Fixed Patchbay scenarios shared by scoring and the scripted tool tests. *)
type expected = Wiring of Patchbay_toml.patch_doc | Reply_only of string
type case = {
  request : string;
  catalog : Patchbay_first_class.module_addr list;
  schedule_targets : (string * string) list;
  silent_outputs : Patchbay_first_class.out_jack list;
  expected : expected;
}

(** A person supplies the review for a clarification. Model text does not. *)
type review = Unreviewed | Addresses of string | Misses
type answer = Proposed of Patchbay_toml.patch_doc | Replied of string * review | Failed

val names : unit -> string list
val read : string -> case
val correct : expected -> answer -> bool
