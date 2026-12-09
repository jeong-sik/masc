
type join_decision =
| JD_Release
| JD_Accumulate

val all_join_decisions : join_decision list

val join_decide : bool -> bool -> join_decision

type upsert_decision =
| UD_Replace
| UD_Append

val all_upsert_decisions : upsert_decision list

val upsert_decide : bool -> upsert_decision
