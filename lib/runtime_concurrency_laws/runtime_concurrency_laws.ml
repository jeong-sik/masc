
type switch_resolution =
| Sr_turn_switch
| Sr_root_switch
| Sr_no_switch

(** val all_switch_resolutions : switch_resolution list **)

let all_switch_resolutions =
  Sr_turn_switch :: (Sr_root_switch :: (Sr_no_switch :: []))

(** val resolve_switch_source : bool -> bool -> switch_resolution **)

let resolve_switch_source has_turn_binding has_live_root =
  if has_turn_binding
  then Sr_turn_switch
  else if has_live_root then Sr_root_switch else Sr_no_switch

(** val resolve_switch_lazy :
    'a1 option -> (unit -> 'a1 option) -> 'a1 option **)

let resolve_switch_lazy from_fiber read_root =
  match from_fiber with
  | Some sw -> Some sw
  | None -> read_root ()

(** val fork_switch :
    ('a1 -> bool) -> 'a1 option -> (unit -> (bool * 'a1) option) -> 'a1 option **)

let fork_switch live turn root =
  let local = fun _ ->
    match root () with
    | Some p -> let (b, sw) = p in if b then Some sw else None
    | None -> None
  in
  (match resolve_switch_lazy turn local with
   | Some sw -> if live sw then Some sw else None
   | None -> None)

(** val publish_while_current : bool -> 'a1 -> 'a1 option **)

let publish_while_current current value =
  if current then Some value else None
