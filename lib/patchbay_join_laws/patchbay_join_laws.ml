
type join_decision =
| JD_Release
| JD_Accumulate

(** val all_join_decisions : join_decision list **)

let all_join_decisions =
  JD_Release :: (JD_Accumulate :: [])

(** val join_decide : bool -> bool -> join_decision **)

let join_decide required_nonempty all_present =
  if (&&) required_nonempty all_present then JD_Release else JD_Accumulate

type upsert_decision =
| UD_Replace
| UD_Append

(** val all_upsert_decisions : upsert_decision list **)

let all_upsert_decisions =
  UD_Replace :: (UD_Append :: [])

(** val upsert_decide : bool -> upsert_decision **)

let upsert_decide = function
| true -> UD_Replace
| false -> UD_Append
