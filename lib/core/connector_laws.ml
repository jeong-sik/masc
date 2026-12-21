
type binding =
| Vacant
| Same_account
| Different_account

type registration =
| Bind
| Refuse

(** val register : bool -> binding -> registration **)

let register manager previous =
  if manager
  then (match previous with
        | Vacant -> Bind
        | Same_account -> Bind
        | Different_account -> Refuse)
  else Refuse

type invitation =
| No_code
| Another_owner_link
| Held
| Current

(** val guest_permitted : bool -> invitation -> bool **)

let guest_permitted owner_active grant =
  if owner_active
  then (match grant with
        | No_code -> false
        | Another_owner_link -> false
        | Held -> false
        | Current -> true)
  else false

type role =
| Owner
| Code_guest
| Outside

type surface =
| Conversation
| Observation
| Management

type route =
| Owner_turn
| Isolated_reply
| Decline

(** val route_for : role -> surface -> route **)

let route_for who where_ =
  match who with
  | Owner -> Owner_turn
  | Code_guest ->
    (match where_ with
     | Conversation -> Isolated_reply
     | Observation -> Decline
     | Management -> Decline)
  | Outside -> Decline

(** val resume_guest : role -> bool -> bool **)

let resume_guest who same_grant =
  match route_for who Conversation with
  | Owner_turn -> false
  | Isolated_reply -> same_grant
  | Decline -> false
