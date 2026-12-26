
type 'p writer =
| Allowed of 'p
| Guest
| Refused
| Zone_unreadable
| Links_off
| No_environment
| Not_slack

type reason =
| Invocation_not_allowed
| Authorization_uncertain

type 'r verdict =
| Run of 'r
| Run_guest_turn
| Refuse of reason

(** val judge_person : 'a1 writer -> 'a1 verdict **)

let judge_person = function
| Allowed p -> Run p
| Guest -> Run_guest_turn
| Refused -> Refuse Invocation_not_allowed
| Zone_unreadable -> Refuse Authorization_uncertain
| Links_off -> Refuse Invocation_not_allowed
| No_environment -> Refuse Authorization_uncertain
| Not_slack -> Refuse Invocation_not_allowed

(** val judge_operator : 'a1 writer -> unit verdict **)

let judge_operator = function
| Allowed _ -> Run ()
| Guest -> Run_guest_turn
| Refused -> Refuse Invocation_not_allowed
| Zone_unreadable -> Refuse Authorization_uncertain
| Links_off -> Run ()
| No_environment -> Refuse Authorization_uncertain
| Not_slack -> Run ()

type ('k, 's, 'c) sender =
| Sent_by_keeper of 'k
| Sent_by_session of 's
| Sent_by_route of 'c * bool

type ('k, 's, 'c) spoken_by =
| By_keeper of 'k
| By_session of 's
| By_guest of 'c
| By_owner_account of 'c
| By_account of 'c
| By_owner

(** val spoken_by_of :
    ('a2, 'a3, 'a4) sender -> 'a1 writer -> ('a2, 'a3, 'a4) spoken_by **)

let spoken_by_of from w =
  match from with
  | Sent_by_keeper k -> By_keeper k
  | Sent_by_session s -> By_session s
  | Sent_by_route (account, named) ->
    (match w with
     | Allowed _ -> By_owner_account account
     | Guest -> By_guest account
     | Refused -> if named then By_account account else By_owner
     | Zone_unreadable -> if named then By_account account else By_owner
     | Links_off -> if named then By_account account else By_owner
     | No_environment -> if named then By_account account else By_owner
     | Not_slack -> if named then By_account account else By_owner)

(** val person_of : 'a1 writer -> 'a1 option **)

let person_of = function
| Allowed p -> Some p
| Guest -> None
| Refused -> None
| Zone_unreadable -> None
| Links_off -> None
| No_environment -> None
| Not_slack -> None
