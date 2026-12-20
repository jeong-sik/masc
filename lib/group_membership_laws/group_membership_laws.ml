
type 'g edit =
| Keep
| Store of 'g
| Clear

(** val keeper_up_edit :
    bool -> bool -> 'a1 option -> 'a1 option -> 'a1 edit **)

let keeper_up_edit named created requested profile =
  if named
  then (match requested with
        | Some g -> Store g
        | None -> Clear)
  else if created
       then (match profile with
             | Some g -> Store g
             | None -> Clear)
       else Keep

(** val declaration_edit : 'a1 option -> 'a1 edit **)

let declaration_edit = function
| Some g -> Store g
| None -> Clear

(** val group_to_check : 'a1 edit -> 'a1 option **)

let group_to_check = function
| Keep -> None
| Store g -> Some g
| Clear -> None

(** val result : 'a1 edit -> 'a1 option -> 'a1 option **)

let result e old =
  match e with
  | Keep -> old
  | Store g -> Some g
  | Clear -> None
