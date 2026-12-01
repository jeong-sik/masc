(** Pure OCaml line-level 3-way merge (diff3) and block merge rules
    (RFC workspace-documents-are-written-together §4.2). *)

type 'a generic_hunk =
  | G_same of 'a list
  | G_changed of { base : 'a list; ours : 'a list; theirs : 'a list }

type 'a diff3_result =
  | Clean of 'a list
  | Conflict of 'a generic_hunk list

val merge_lines :
  equal:('a -> 'a -> bool) ->
  base:'a list ->
  ours:'a list ->
  theirs:'a list ->
  'a diff3_result
(** Pure line-level diff3 aligned via LCS matching of [base] against [ours] and
    [theirs]. Identical changes on both sides converge cleanly; overlapping
    divergent edits return [Conflict] with alternating [G_same] and [G_changed]
    hunks. *)

type hunk =
  | Same of string list
  | Changed of { base : string list; ours : string list; theirs : string list }

val equal_hunk : hunk -> hunk -> bool
val hunk_to_json : hunk -> Yojson.Safe.t
val hunk_of_json : Yojson.Safe.t -> (hunk, string) result

type block_merge_result =
  | Merged of Draft_block.body
  | Overlap of hunk list
  | Kind_changed

val merge_body :
  base:Draft_block.body ->
  ours:Draft_block.body ->
  theirs:Draft_block.body ->
  block_merge_result
(** Merge [ours] (incoming caller update) with [theirs] (current server body)
    against common ancestor [base].

    - If [ours] equals [base], returns [Merged theirs]; if [theirs] equals
      [base], returns [Merged ours]; if [ours] equals [theirs], returns
      [Merged ours].
    - If block kinds diverge and neither side matches [base], returns
      [Kind_changed].
    - Otherwise applies the RFC §4.2 per-kind line rules on typed values and
      re-validates the merged result through the smart constructor; an empty
      list or ragged table becomes [Overlap]. *)
