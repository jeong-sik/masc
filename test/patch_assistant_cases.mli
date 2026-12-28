(** Fixed inputs for the scripted client and offline scoring. The original
    requests and edits of a populated draft are reported separately. *)
type suite = Single | Edits
type expected = Wiring of Patchbay_toml.patch_doc | Reply_only of string
type turn = { request : string; expected : expected }
type case = {
  suite : suite;
  initial : Patchbay_toml.patch_doc;
  catalog : Patchbay_first_class.module_addr list;
  schedule_targets : (string * string) list;
  silent_outputs : Patchbay_first_class.out_jack list;
  turns : turn list;
}

val names : suite -> string list
val read : ?owner:Patchbay_toml.Owner.t -> suite -> string -> case
(** [owner] sets up a person's fixture using the server's write policy.
    It comes from the evaluator, independently of the recording. *)

(** A person supplies the review for a clarification. Model text does not. *)
type review = Unreviewed | Addresses of string | Misses
type answer = Proposed of Patchbay_toml.patch_doc | Replied of string * review | Failed
type problem = Wrong_answer | Needs_review of string | Failed_turn | Missing_turn | Extra_turn

val correct : expected -> answer -> bool
val problems :
  ?review:(index:int -> request:string -> reply:string -> criterion:string -> review) ->
  case -> answer list -> (int * problem) list
(** One-based turn numbers. Only an empty list counts as a pass. Without
    [review], recorded replies that need a person remain unreviewed. *)

val inputs : case -> Yojson.Safe.t
(** Operator setup and requests, without reference edits or grading criteria. *)

val recording :
  case -> Yojson.Safe.t -> (answer list, string) result
(** Decode requests paired with patch-plans responses. A recording cannot
    award itself a human review. *)
