
module Nat =
 struct
 end

type profiled = { name : string; profile_id : string }

type admission =
| Agent_space of int
| Claim_operator_space of int
| Profiled_space of profiled

type space_owner =
| Agent_owner
| Handed_to_operator
| Operator_owner

(** val an_agents : space_owner -> bool **)

let an_agents = function
| Agent_owner -> true
| Handed_to_operator -> true
| Operator_owner -> false

type seen =
| Operators_own of int
| An_agents_own
| Not_readable

type 'why look =
| None_listed
| Only_an_agents
| User_owned_matches of int list
| Listing_unavailable of 'why

(** val operators_among : seen list -> int list **)

let rec operators_among = function
| [] -> []
| s :: rest ->
  (match s with
   | Operators_own id -> id :: (operators_among rest)
   | An_agents_own -> operators_among rest
   | Not_readable -> operators_among rest)

(** val any_not_readable : seen list -> bool **)

let rec any_not_readable = function
| [] -> false
| s :: rest ->
  (match s with
   | Operators_own _ -> any_not_readable rest
   | An_agents_own -> any_not_readable rest
   | Not_readable -> true)

(** val looked : 'a1 -> seen list -> 'a1 look **)

let looked not_readable rows =
  match operators_among rows with
  | [] ->
    if any_not_readable rows
    then Listing_unavailable not_readable
    else (match rows with
          | [] -> None_listed
          | _ :: _ -> Only_an_agents)
  | first :: rest -> User_owned_matches (first :: rest)

type 'why beginning =
| Go_on
| Wait_for_a_claim of int list
| The_operators
| Owner_not_known of 'why

(** val before_opening : admission -> 'a1 look -> 'a1 beginning **)

let before_opening declared = function
| None_listed -> Go_on
| Only_an_agents -> Go_on
| User_owned_matches ids ->
  (match declared with
   | Agent_space _ -> The_operators
   | Claim_operator_space _ -> Wait_for_a_claim ids
   | Profiled_space _ -> The_operators)
| Listing_unavailable reason ->
  (match declared with
   | Agent_space _ -> Owner_not_known reason
   | Claim_operator_space _ -> Owner_not_known reason
   | Profiled_space _ -> Go_on)

type opening =
| Open_number of int
| Make of profiled

type first_move =
| Read_the_name of profiled
| Open_at_once of opening

(** val to_open : admission -> first_move **)

let to_open = function
| Agent_space id -> Open_at_once (Open_number id)
| Claim_operator_space id -> Open_at_once (Open_number id)
| Profiled_space which -> Read_the_name which

type listed = { listed_id : int; listed_profile : string;
                listed_owner : space_owner }

type by_the_name =
| Open_it of opening
| Belongs_to_the_operator
| Lives_in_profile of string
| More_than_one

(** val by_name : profiled -> listed list -> by_the_name **)

let by_name which = function
| [] -> Open_it (Make which)
| only :: l ->
  (match l with
   | [] ->
     if an_agents only.listed_owner
     then if (=) only.listed_profile which.profile_id
          then Open_it (Open_number only.listed_id)
          else Lives_in_profile only.listed_profile
     else Belongs_to_the_operator
   | _ :: _ -> More_than_one)

type mismatch =
| Another_number
| Another_name

(** val other_than_asked :
    admission -> opening -> int -> string -> mismatch option **)

let other_than_asked declared asked id called =
  let number =
    match asked with
    | Open_number wanted -> (=) wanted id
    | Make _ -> true
  in
  if number
  then (match declared with
        | Agent_space _ -> None
        | Claim_operator_space _ -> None
        | Profiled_space which ->
          if (=) which.name called then None else Some Another_name)
  else Some Another_number

type home =
| At_home
| In_profile of string
| Not_listed
| Listed_more_than_once

(** val where_it_lives : profiled -> string list -> home **)

let where_it_lives which = function
| [] -> Not_listed
| actual :: l ->
  (match l with
   | [] -> if (=) actual which.profile_id then At_home else In_profile actual
   | _ :: _ -> Listed_more_than_once)

type claiming =
| Claim of int
| Not_declared
| No_number
| Several

(** val to_claim : admission -> int list -> claiming **)

let to_claim declared = function
| [] -> No_number
| id :: l ->
  (match l with
   | [] ->
     (match declared with
      | Agent_space _ -> Not_declared
      | Claim_operator_space named ->
        if (=) named id then Claim id else Not_declared
      | Profiled_space _ -> Not_declared)
   | _ :: _ -> Several)

(** val is_claimed : int -> int -> space_owner option -> bool **)

let is_claimed wanted id whose =
  (&&) ((=) wanted id)
    (match whose with
     | Some s ->
       (match s with
        | Agent_owner -> true
        | Handed_to_operator -> false
        | Operator_owner -> false)
     | None -> false)

type 'why taking_back =
| The_operator_has_it of claiming
| Open_it_again
| Its_number_is_gone of int
| Not_looked_up of 'why

(** val to_take_back : admission -> 'a1 look -> 'a1 taking_back **)

let to_take_back declared = function
| None_listed ->
  (match declared with
   | Agent_space id -> Its_number_is_gone id
   | Claim_operator_space id -> Its_number_is_gone id
   | Profiled_space _ -> Open_it_again)
| Only_an_agents -> Open_it_again
| User_owned_matches ids -> The_operator_has_it (to_claim declared ids)
| Listing_unavailable reason -> Not_looked_up reason
