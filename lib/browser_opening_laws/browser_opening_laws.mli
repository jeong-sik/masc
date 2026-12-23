
val negb : bool -> bool



val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type ('connection, 'reason) standing =
| Serving of 'connection
| Coming_up
| Recovering of 'reason
| Ended of 'reason
| Leaving
| Removed

type ('id, 'connection, 'reason, 'name, 'profile) installation = { itself : 
                                                                   'id;
                                                                   opened_by_a_caller : 
                                                                   bool;
                                                                   can_be_read : 
                                                                   bool;
                                                                   serves_nobody : 
                                                                   bool;
                                                                   stands : 
                                                                   ('connection,
                                                                   'reason)
                                                                   standing;
                                                                   space : 
                                                                   ('name * 'profile)
                                                                   option }

type ('id, 'reason, 'profile) refusal =
| Of_another_caller of 'id
| In_another_profile of 'id * 'profile
| Operators_serves_nobody of 'id
| Operators_has_ended of 'id * 'reason
| Operators_is_leaving of 'id
| One_has_failed of 'id * 'reason
| No_package
| No_profile_is_known
| Several_profiles of 'profile list

type ('id, 'reason, 'profile) decision =
| Wait_for of 'id
| Wait_until_gone of 'id
| Stop_first of 'id * bool
| Start_with of 'id * 'profile
| Refuse of ('id, 'reason, 'profile) refusal

val is_here : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool

val is_running : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool

val end_of : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> 'a3 option

val bears :
  ('a4 -> 'a4 -> bool) -> 'a4 -> ('a1, 'a2, 'a3, 'a4, 'a5) installation ->
  bool

val is_left_over : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool

val is_the_operators : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool

val may_lend : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool

val failed_one :
  ('a1, 'a2, 'a3, 'a4, 'a5) installation list -> ('a1 * 'a3) option

val profiles_of :
  ('a5 -> 'a5 -> bool) -> ('a1, 'a2, 'a3, 'a4, 'a5) installation list -> 'a5
  list

val start :
  ('a5 -> 'a5 -> bool) -> 'a5 option -> ('a1, 'a2, 'a3, 'a4, 'a5)
  installation list -> ('a1, 'a3, 'a5) decision

val another_profile :
  ('a5 -> 'a5 -> bool) -> 'a5 option -> ('a1, 'a2, 'a3, 'a4, 'a5)
  installation -> 'a5 option

val decide :
  ('a4 -> 'a4 -> bool) -> ('a5 -> 'a5 -> bool) -> 'a4 -> 'a5 option -> ('a1,
  'a2, 'a3, 'a4, 'a5) installation list -> ('a1, 'a3, 'a5) decision

type 'connection listing =
| One_connection of 'connection
| No_connection
| Several_connections
| List_not_read

type so_far =
| Started_it
| Found_it
| Asked_its_worker

type 'connection reply =
| Give of 'connection
| Ask_its_worker of 'connection
| Have_it_replaced
| Nothing_to_give
| Several_to_choose_from

val to_answer : so_far -> bool -> 'a1 listing -> 'a1 reply

type 'worker asked_back =
| Ask of 'worker
| Nobody_reports
| Several_report

val to_ask_back : ('a1 -> bool) -> 'a1 list -> 'a1 asked_back
