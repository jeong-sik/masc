
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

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

(** val all_source_kinds : source_kind list **)

let all_source_kinds =
  SK_Goal_specific :: (SK_Goal_all :: (SK_Board_sub :: (SK_Board_all :: (SK_Tasks :: (SK_Verifier :: (SK_Keeper :: (SK_Group :: (SK_Other :: []))))))))

type fact_class =
| FK_Task_submitted
| FK_Task_created
| FK_Verification_verdict
| FK_Turn_closed
| FK_Approval
| FK_Check_ended
| FK_Other

(** val all_fact_classes : fact_class list **)

let all_fact_classes =
  FK_Task_submitted :: (FK_Task_created :: (FK_Verification_verdict :: (FK_Turn_closed :: (FK_Approval :: (FK_Check_ended :: (FK_Other :: []))))))

type heard_shape =
| HS_Source_only
| HS_Source_and_goal_wildcard
| HS_Source_and_board_wildcard
| HS_Source_and_groups
| HS_Source_and_keeper_groups
| HS_Source_and_keeper

(** val all_heard_shapes : heard_shape list **)

let all_heard_shapes =
  HS_Source_only :: (HS_Source_and_goal_wildcard :: (HS_Source_and_board_wildcard :: (HS_Source_and_groups :: (HS_Source_and_keeper_groups :: (HS_Source_and_keeper :: [])))))

(** val heard_decide : source_kind -> fact_class -> bool -> heard_shape **)

let heard_decide source fact has_keeper =
  match source with
  | SK_Goal_specific -> HS_Source_and_goal_wildcard
  | SK_Goal_all -> HS_Source_only
  | SK_Board_sub -> HS_Source_and_board_wildcard
  | SK_Board_all -> HS_Source_only
  | SK_Tasks ->
    if has_keeper
    then (match fact with
          | FK_Task_submitted -> HS_Source_and_keeper_groups
          | FK_Task_created -> HS_Source_and_keeper_groups
          | FK_Verification_verdict -> HS_Source_only
          | FK_Turn_closed -> HS_Source_only
          | FK_Approval -> HS_Source_only
          | FK_Check_ended -> HS_Source_only
          | FK_Other -> HS_Source_only)
    else HS_Source_only
  | SK_Verifier ->
    if has_keeper
    then (match fact with
          | FK_Task_submitted -> HS_Source_only
          | FK_Task_created -> HS_Source_only
          | FK_Verification_verdict -> HS_Source_and_keeper_groups
          | FK_Turn_closed -> HS_Source_only
          | FK_Approval -> HS_Source_only
          | FK_Check_ended -> HS_Source_only
          | FK_Other -> HS_Source_only)
    else HS_Source_only
  | SK_Keeper ->
    (match fact with
     | FK_Task_submitted -> HS_Source_only
     | FK_Task_created -> HS_Source_only
     | FK_Verification_verdict -> HS_Source_only
     | FK_Turn_closed -> HS_Source_and_groups
     | FK_Approval -> HS_Source_and_groups
     | FK_Check_ended -> HS_Source_only
     | FK_Other -> HS_Source_only)
  | SK_Group ->
    if has_keeper
    then (match fact with
          | FK_Task_submitted -> HS_Source_only
          | FK_Task_created -> HS_Source_only
          | FK_Verification_verdict -> HS_Source_only
          | FK_Turn_closed -> HS_Source_only
          | FK_Approval -> HS_Source_only
          | FK_Check_ended -> HS_Source_and_keeper
          | FK_Other -> HS_Source_only)
    else HS_Source_only
  | SK_Other -> HS_Source_only

module Roster =
 struct
  (** val lookup :
      ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 -> 'a1 list -> 'a1 option **)

  let lookup group same =
    let rec lookup0 wanted = function
    | [] -> None
    | row :: rest ->
      if same wanted (group row) then Some row else lookup0 wanted rest
    in lookup0

  (** val groups :
      ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> 'a1 list ->
      'a2 list **)

  let groups group same contains =
    let rec groups0 = function
    | [] -> []
    | row :: rest ->
      let name = group row in
      let tail = filter (fun g -> negb (same g name)) (groups0 rest) in
      if contains row then name :: tail else tail
    in groups0
 end
