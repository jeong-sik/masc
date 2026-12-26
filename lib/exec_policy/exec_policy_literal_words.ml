(** Neutral literal-word projections from typed Shell IR. *)

open Masc_exec

(* Audit projection of a word: literals survive as themselves and a
   substitution collapses to a placeholder. This keeps the parent binary —
   the effect the stage performs — first in the sanitized words instead of
   vanishing behind its children: sanitizing [rm $(echo target)] must name
   [rm], not only [echo target]. *)
let rec audit_word_of_arg = function
  | Shell_ir.Lit (value, _) -> value
  | Shell_ir.Var _ -> "$…"
  | Shell_ir.Subst _ -> "$(...)"
  | Shell_ir.Concat parts -> String.concat "" (List.map audit_word_of_arg parts)
;;

let flat_stage_words (ir : Shell_ir.t) : string list =
  let rec collect acc = function
    | Shell_ir.Simple simple ->
      let acc =
        (Exec_program.to_string simple.bin
         :: List.map audit_word_of_arg simple.Shell_ir.args)
        :: acc
      in
      (* A substitution's children run real commands; log sanitizing must
         see their words too, even though the stage holding them is not
         literal. *)
      List.fold_left
        collect
        acc
        (List.concat_map
           Shell_ir.subst_children_of_arg
           (simple.Shell_ir.args @ List.map snd simple.Shell_ir.env))
    | Shell_ir.Pipeline stages -> List.fold_left collect acc stages
    | Shell_ir.Sequence { head; tail } ->
      List.fold_left
        (fun acc (_connector, part) -> collect acc part)
        (collect acc head)
        tail
  in
  List.rev (collect [] ir) |> List.concat
;;
