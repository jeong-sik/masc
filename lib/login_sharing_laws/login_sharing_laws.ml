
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

(** val to_share :
    'a1 list -> found -> found -> found -> 'a1 list option -> bool -> 'a1
    sharing_answer **)

let to_share refused record its_own shared users renewing0 =
  match refused with
  | [] ->
    (match record with
     | Absent ->
       (match its_own with
        | Absent -> Do_not_share Nothing_to_share
        | Present ->
          (match users with
           | Some these ->
             (match shared with
              | Absent ->
                (match these with
                 | [] ->
                   if renewing0 then Wait_for_the_renewal else Share_its_own
                 | _ :: _ -> Do_not_share (Name_taken these))
              | Present -> Do_not_share (Name_taken these)
              | Unreadable -> Do_not_share Cannot_read)
           | None -> Do_not_share Cannot_read)
        | Unreadable -> Do_not_share Cannot_read)
     | Present ->
       (match shared with
        | Absent -> Do_not_share Shared_login_missing
        | Present -> Join_the_shared
        | Unreadable -> Do_not_share Cannot_read)
     | Unreadable -> Do_not_share Cannot_read)
  | _ :: _ -> Do_not_share (Not_the_operators refused)

type 'keeper login_answer =
| Store_its_own
| Start_a_shared_one
| Replace_the_shared_one
| Do_not_log_in of 'keeper refusal

(** val to_log_in :
    'a1 list -> found -> found -> 'a1 list option -> bool -> 'a1 login_answer **)

let to_log_in refused record shared users with_others =
  match refused with
  | [] ->
    (match record with
     | Absent ->
       if with_others
       then (match users with
             | Some these ->
               (match shared with
                | Absent ->
                  (match these with
                   | [] -> Start_a_shared_one
                   | _ :: _ -> Do_not_log_in (Name_taken these))
                | Present -> Do_not_log_in (Name_taken these)
                | Unreadable -> Do_not_log_in Cannot_read)
             | None -> Do_not_log_in Cannot_read)
       else Store_its_own
     | Present -> Replace_the_shared_one
     | Unreadable -> Do_not_log_in Cannot_read)
  | _ :: _ -> Do_not_log_in (Not_the_operators refused)

type goodbye =
| Only_here
| Ask_the_service
| Others_use_it

(** val to_take_off : bool -> bool -> goodbye **)

let to_take_off asked shared =
  if asked
  then if shared then Others_use_it else Ask_the_service
  else Only_here

type standing =
| Current
| Renewed
| Replaced
| Taken_off

(** val standing_of : bool -> bool -> bool -> standing **)

let standing_of same_link same_login same_token =
  if same_link
  then if same_login
       then if same_token then Current else Renewed
       else Replaced
  else Taken_off

(** val keeps_answer : bool -> bool -> bool **)

let keeps_answer =
  (&&)

type renewing =
| Ask_now
| Wait_for_the_other
| Take_the_new_token
| Stop

(** val to_renew : standing -> bool -> renewing **)

let to_renew now on_its_way =
  match now with
  | Current -> if on_its_way then Wait_for_the_other else Ask_now
  | Renewed -> Take_the_new_token
  | Replaced -> Stop
  | Taken_off -> Stop

(** val session_goes_on : standing -> bool **)

let session_goes_on = function
| Current -> true
| Renewed -> true
| Replaced -> false
| Taken_off -> false

type 'keeper step =
| Write_login
| Write_use of 'keeper
| Clear_own of 'keeper
| Clear_use of 'keeper
| Clear_login

(** val join_steps : 'a1 list -> 'a1 step list **)

let rec join_steps = function
| [] -> []
| who :: rest -> (Write_use who) :: ((Clear_own who) :: (join_steps rest))

(** val share_steps : 'a1 -> 'a1 list -> 'a1 step list **)

let share_steps source others =
  Write_login :: (join_steps (source :: others))

(** val replace_steps : 'a1 list -> 'a1 step list **)

let replace_steps others =
  Write_login :: (join_steps others)

(** val leave_steps : 'a1 -> 'a1 step list **)

let leave_steps who =
  (Clear_own who) :: ((Clear_use who) :: [])

(** val delete_steps : 'a1 list -> 'a1 step list **)

let rec delete_steps = function
| [] -> Clear_login :: []
| who :: rest -> (Clear_own who) :: ((Clear_use who) :: (delete_steps rest))
