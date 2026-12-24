
type found =
| Absent
| Present
| Unreadable

type 'keeper refusal =
| Not_the_operators of 'keeper list
| Nothing_to_share
| Name_taken of 'keeper list
| Shared_login_missing
| Cannot_read

type 'keeper sharing_answer =
| Share_its_own
| Join_the_shared
| Wait_for_the_renewal
| Do_not_share of 'keeper refusal

val to_share :
  'a1 list -> found -> found -> found -> 'a1 list option -> bool -> 'a1
  sharing_answer

type 'keeper login_answer =
| Store_its_own
| Start_a_shared_one
| Replace_the_shared_one
| Do_not_log_in of 'keeper refusal

val to_log_in :
  'a1 list -> found -> found -> 'a1 list option -> bool -> 'a1 login_answer

type goodbye =
| Only_here
| Ask_the_service
| Others_use_it

val to_take_off : bool -> bool -> goodbye

type standing =
| Current
| Renewed
| Replaced
| Taken_off

val standing_of : bool -> bool -> bool -> standing

val keeps_answer : bool -> bool -> bool

type renewing =
| Ask_now
| Wait_for_the_other
| Take_the_new_token
| Stop

val to_renew : standing -> bool -> renewing

val session_goes_on : standing -> bool

type 'keeper step =
| Write_login
| Write_use of 'keeper
| Clear_own of 'keeper
| Clear_use of 'keeper
| Clear_login

val join_steps : 'a1 list -> 'a1 step list

val share_steps : 'a1 -> 'a1 list -> 'a1 step list

val replace_steps : 'a1 list -> 'a1 step list

val leave_steps : 'a1 -> 'a1 step list

val delete_steps : 'a1 list -> 'a1 step list
