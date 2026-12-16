
val negb : bool -> bool



val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type source_kind =
| SK_Goal_specific
| SK_Goal_all
| SK_Board_sub
| SK_Board_all
| SK_Tasks
| SK_Verifier
| SK_Keeper
| SK_Group
| SK_Other

val all_source_kinds : source_kind list

type fact_class =
| FK_Task_submitted
| FK_Task_created
| FK_Verification_verdict
| FK_Turn_closed
| FK_Approval
| FK_Check_ended
| FK_Other

val all_fact_classes : fact_class list

type heard_shape =
| HS_Source_only
| HS_Source_and_goal_wildcard
| HS_Source_and_board_wildcard
| HS_Source_and_groups
| HS_Source_and_keeper_groups
| HS_Source_and_keeper

val all_heard_shapes : heard_shape list

val heard_decide : source_kind -> fact_class -> bool -> heard_shape

module Roster :
 sig
  val lookup :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 -> 'a1 list -> 'a1 option

  val groups :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a2
    list
 end
