
module Nat :
 sig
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

val an_agents : space_owner -> bool

type seen =
| Operators_own of int
| An_agents_own
| Not_readable

type 'why look =
| None_listed
| Only_an_agents
| User_owned_matches of int list
| Listing_unavailable of 'why

val operators_among : seen list -> int list

val any_not_readable : seen list -> bool

val looked : 'a1 -> seen list -> 'a1 look

type 'why beginning =
| Go_on
| Wait_for_a_claim of int list
| The_operators
| Owner_not_known of 'why

val before_opening : admission -> 'a1 look -> 'a1 beginning

type opening =
| Open_number of int
| Make of profiled

type first_move =
| Read_the_name of profiled
| Open_at_once of opening

val to_open : admission -> first_move

type listed = { listed_id : int; listed_profile : string;
                listed_owner : space_owner }

type by_the_name =
| Open_it of opening
| Belongs_to_the_operator
| Lives_in_profile of string
| More_than_one

val by_name : profiled -> listed list -> by_the_name

type mismatch =
| Another_number
| Another_name

val other_than_asked :
  admission -> opening -> int -> string -> mismatch option

type home =
| At_home
| In_profile of string
| Not_listed
| Listed_more_than_once

val where_it_lives : profiled -> string list -> home

type claiming =
| Claim of int
| Not_declared
| No_number
| Several

val to_claim : admission -> int list -> claiming

val is_claimed : int -> int -> space_owner option -> bool

type 'why taking_back =
| The_operator_has_it of claiming
| Open_it_again
| Its_number_is_gone of int
| Not_looked_up of 'why

val to_take_back : admission -> 'a1 look -> 'a1 taking_back
