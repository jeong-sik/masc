
type answer = { is_im : bool option; is_mpim : bool option;
                is_private : bool option; is_ext_shared : bool option;
                is_pending_ext_shared : bool option }

type kind =
| Direct_message
| Group_message
| Private_channel
| Public_channel

(** val said_yes : bool option -> bool **)

let said_yes = function
| Some said -> said
| None -> false

(** val kind_of : answer -> kind option **)

let kind_of a =
  if said_yes a.is_im
  then Some Direct_message
  else if said_yes a.is_mpim
       then Some Group_message
       else (match a.is_private with
             | Some b ->
               if b then Some Private_channel else Some Public_channel
             | None -> None)

(** val other_organizations : answer -> bool option **)

let other_organizations a =
  match a.is_ext_shared with
  | Some b ->
    if b
    then (match a.is_pending_ext_shared with
          | Some _ -> Some true
          | None -> Some true)
    else (match a.is_pending_ext_shared with
          | Some b0 -> if b0 then Some true else Some false
          | None -> None)
  | None ->
    (match a.is_pending_ext_shared with
     | Some b -> if b then Some true else None
     | None -> None)

(** val with_owner :
    ('a1 -> 'a1 -> bool) -> answer -> 'a1 option -> 'a1 option -> bool option **)

let with_owner same a other_side owner =
  match other_side with
  | Some person ->
    (match owner with
     | Some registered ->
       if same person registered
       then if said_yes (other_organizations a) then None else Some true
       else Some false
     | None -> None)
  | None -> (match owner with
             | Some _ -> None
             | None -> None)
