
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type run_end =
| Never_started
| Refused_before
| Space_not_opened
| Process_left
| Cut_off
| Not_readable
| Threw

(** val nothing_ran : run_end -> bool **)

let nothing_ran = function
| Never_started -> true
| Refused_before -> true
| Space_not_opened -> true
| Process_left -> false
| Cut_off -> false
| Not_readable -> false
| Threw -> false

type told =
| Nothing_done
| Not_known

(** val without_a_result : run_end -> told **)

let without_a_result how =
  if nothing_ran how then Nothing_done else Not_known

type word =
| It_went_through
| It_threw
| No_word

type moved =
| Done
| Done_in_part
| Move_not_known

(** val after_a_move : word -> bool -> bool -> moved **)

let after_a_move said listed = function
| true ->
  (match said with
   | It_went_through -> if listed then Done else Move_not_known
   | It_threw -> if listed then Done_in_part else Move_not_known
   | No_word -> Move_not_known)
| false -> Move_not_known

(** val after_a_new_tab : word -> bool -> bool -> moved **)

let after_a_new_tab said listed = function
| true ->
  (match said with
   | It_went_through -> if listed then Done else Done_in_part
   | It_threw -> Done_in_part
   | No_word -> Move_not_known)
| false -> Done_in_part

type tabs_read =
| Tabs of string list
| Tabs_unread

(** val after_a_new_tab_threw : tabs_read -> tabs_read -> told **)

let after_a_new_tab_threw before after =
  match before with
  | Tabs were ->
    (match after with
     | Tabs are ->
       if forallb (fun id -> existsb ((=) id) were) are
       then Nothing_done
       else Not_known
     | Tabs_unread -> Not_known)
  | Tabs_unread ->
    (match after with
     | Tabs _ -> Not_known
     | Tabs_unread -> Not_known)

(** val after_a_page_refusal : bool option -> told **)

let after_a_page_refusal = function
| Some b -> if b then Not_known else Nothing_done
| None -> Not_known

type stopped =
| After_an_effect
| In_an_effect
| Before_any_effect

(** val after_a_stop : bool -> bool -> stopped **)

let after_a_stop finished_one started_one =
  if finished_one
  then After_an_effect
  else if started_one then In_an_effect else Before_any_effect

type 'receipt finishing =
| Working
| End_not_known
| Ended of bool * 'receipt

(** val when_the_end_is_sent : 'a1 finishing **)

let when_the_end_is_sent =
  End_not_known

(** val after_the_end_failed : run_end -> 'a1 finishing **)

let after_the_end_failed how =
  if nothing_ran how then Working else End_not_known

type need =
| Only_facts
| The_page

(** val still_admitted : 'a1 finishing -> need -> bool **)

let still_admitted now wants =
  match now with
  | Working -> true
  | End_not_known -> (match wants with
                      | Only_facts -> true
                      | The_page -> false)
  | Ended (_, _) -> (match wants with
                     | Only_facts -> true
                     | The_page -> false)

(** val may_send_the_end : 'a1 finishing -> bool **)

let may_send_the_end = function
| Working -> true
| End_not_known -> false
| Ended (_, _) -> false

type 'space claim_run =
| Ego_answered of bool * 'space
| No_answer of run_end

type 'space claimed =
| Claimed of 'space
| Not_confirmed of told

(** val after_a_claim : 'a1 claim_run -> 'a1 claimed **)

let after_a_claim = function
| Ego_answered (as_asked, its) ->
  if as_asked then Claimed its else Not_confirmed Not_known
| No_answer how -> Not_confirmed (without_a_result how)

(** val is_looked_up_again : told -> bool **)

let is_looked_up_again = function
| Nothing_done -> false
| Not_known -> true

type sighting =
| Listed_as_the_agents
| Listed_as_the_operators
| No_longer_listed
| Not_learned

(** val is_followed_by_a_look : run_end -> bool **)

let is_followed_by_a_look = function
| Never_started -> false
| Refused_before -> false
| Space_not_opened -> true
| Process_left -> true
| Cut_off -> false
| Not_readable -> false
| Threw -> false

type fate =
| Goes_on
| Its_space_is_gone
| Its_space_is_the_operators
| Its_end_is_not_known

(** val after_a_command : 'a1 finishing -> sighting -> fate **)

let after_a_command now seen =
  match now with
  | Working ->
    (match seen with
     | Listed_as_the_agents -> Goes_on
     | Listed_as_the_operators -> Its_space_is_the_operators
     | No_longer_listed -> Its_space_is_gone
     | Not_learned -> Goes_on)
  | End_not_known ->
    (match seen with
     | Listed_as_the_agents -> Its_end_is_not_known
     | Listed_as_the_operators -> Its_space_is_the_operators
     | No_longer_listed -> Its_space_is_gone
     | Not_learned -> Its_end_is_not_known)
  | Ended (closed, _) ->
    if closed then Its_space_is_gone else Its_space_is_the_operators
