
type 'g edit =
| Keep
| Store of 'g
| Clear

val keeper_up_edit : bool -> bool -> 'a1 option -> 'a1 option -> 'a1 edit

val declaration_edit : 'a1 option -> 'a1 edit

val group_to_check : 'a1 edit -> 'a1 option

val result : 'a1 edit -> 'a1 option -> 'a1 option
