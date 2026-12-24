
type switch_resolution =
| Sr_turn_switch
| Sr_root_switch
| Sr_no_switch

val all_switch_resolutions : switch_resolution list

val resolve_switch_source : bool -> bool -> switch_resolution

val resolve_switch_lazy : 'a1 option -> (unit -> 'a1 option) -> 'a1 option

val fork_switch :
  ('a1 -> bool) -> 'a1 option -> (unit -> (bool * 'a1) option) -> 'a1 option

val publish_while_current : bool -> 'a1 -> 'a1 option
