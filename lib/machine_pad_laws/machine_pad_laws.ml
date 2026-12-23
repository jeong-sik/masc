
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type pad = string option

(** val holds : pad -> string -> bool **)

let holds now name =
  match now with
  | Some holder -> (=) holder name
  | None -> false

(** val held_by_another : pad -> string -> string option **)

let held_by_another now who =
  match now with
  | Some holder -> if (=) holder who then None else Some holder
  | None -> None

type phase =
| Offline
| Running
| Draining
| Paused
| Stopped
| Crashed
| Restarting

type keeper =
| Keeper_on_file
| No_such_keeper
| Keepers_unreadable

type account =
| No_accounts
| No_such_account
| Browser_account
| Other_account
| Expired_account
| Accounts_unreadable of string

type seat =
| Connected
| Departed
| Seat_unreadable of string

type people =
| People of string list
| People_unreadable of string

type eyes = { phase_of : (string -> phase option);
              keeper_of : (string -> keeper);
              account_of : (string -> account); seat_of : (string -> seat);
              people_here : (unit -> people) }

type departure =
| Keeper_stopped
| Credential_expired
| No_credential
| Participant_departed

(** val halted : phase -> bool **)

let halted = function
| Offline -> false
| Running -> false
| Draining -> false
| Paused -> true
| Stopped -> true
| Crashed -> false
| Restarting -> false

(** val gone : eyes -> string -> departure option **)

let gone e name =
  match e.phase_of name with
  | Some p -> if halted p then Some Keeper_stopped else None
  | None ->
    (match e.keeper_of name with
     | Keeper_on_file -> Some Keeper_stopped
     | No_such_keeper ->
       (match e.account_of name with
        | No_accounts -> Some No_credential
        | No_such_account -> Some No_credential
        | Browser_account ->
          (match e.seat_of name with
           | Connected -> None
           | Departed -> Some Participant_departed
           | Seat_unreadable _ -> None)
        | Other_account -> None
        | Expired_account -> Some Credential_expired
        | Accounts_unreadable _ -> None)
     | Keepers_unreadable -> None)

type ask =
| Play
| Free_the_pad
| Hand_to of string
| Hand_misnamed of string

type refusal =
| Unnamed
| Caller_left
| Recipient_misnamed of string
| Recipient_absent of string
| Not_known of string

type standing =
| Checked_seat
| Named_only

(** val caller_seat : eyes -> standing -> string -> seat **)

let caller_seat e s who =
  match s with
  | Checked_seat -> e.seat_of who
  | Named_only ->
    (match e.account_of who with
     | No_accounts -> Connected
     | No_such_account -> Connected
     | Browser_account -> e.seat_of who
     | Other_account -> Connected
     | Expired_account -> Connected
     | Accounts_unreadable why -> Seat_unreadable why)

(** val caller_refusal : eyes -> standing -> string -> refusal option **)

let caller_refusal e s who =
  match caller_seat e s who with
  | Connected -> None
  | Departed -> Some Caller_left
  | Seat_unreadable why -> Some (Not_known why)

(** val recipient_refusal : eyes -> ask -> refusal option **)

let recipient_refusal e = function
| Play -> None
| Free_the_pad -> None
| Hand_to name ->
  (match e.people_here () with
   | People names ->
     if existsb ((=) name) names then None else Some (Recipient_absent name)
   | People_unreadable why -> Some (Not_known why))
| Hand_misnamed why -> Some (Recipient_misnamed why)

type look =
| Seen of pad
| Unseen of string

type admission = { observed_holder : string option;
                   release : departure option; handoff_target : string option }

(** val target : ask -> string option **)

let target = function
| Play -> None
| Free_the_pad -> None
| Hand_to name -> Some name
| Hand_misnamed _ -> None

type host_answer =
| Refuse of refusal
| Send of admission

(** val check :
    eyes -> standing -> string option -> ask -> (unit -> look) -> host_answer **)

let check e s caller a look_at_the_pad =
  match caller with
  | Some who ->
    (match caller_refusal e s who with
     | Some why -> Refuse why
     | None ->
       (match recipient_refusal e a with
        | Some why -> Refuse why
        | None ->
          (match look_at_the_pad () with
           | Seen now ->
             Send { observed_holder = now; release =
               (match held_by_another now who with
                | Some holder -> gone e holder
                | None -> None);
               handoff_target = (target a) }
           | Unseen why -> Refuse (Not_known why))))
  | None -> Refuse Unnamed

type objection =
| Nobody_named
| No_word
| Pad_unread of string
| Pad_moved
| Recipient_unread of string
| Recipient_differs
| Word_contradicts_itself

type worker_answer =
| Stop of objection
| Go
| Free_first of string

(** val same : string option -> string option -> bool **)

let same a b =
  match a with
  | Some x -> holds b x
  | None -> (match b with
             | Some _ -> false
             | None -> true)

(** val recheck :
    string option -> ask -> admission option -> (unit -> look) ->
    worker_answer **)

let recheck caller a word look_at_the_pad =
  match caller with
  | Some who ->
    (match word with
     | Some w ->
       (match look_at_the_pad () with
        | Seen now ->
          if same now w.observed_holder
          then let released =
                 match w.release with
                 | Some _ ->
                   (match held_by_another now who with
                    | Some holder -> Free_first holder
                    | None -> Stop Word_contradicts_itself)
                 | None -> Go
               in
               (match a with
                | Play -> released
                | Free_the_pad ->
                  if same None w.handoff_target
                  then released
                  else Stop Recipient_differs
                | Hand_to name ->
                  if same (Some name) w.handoff_target
                  then released
                  else Stop Recipient_differs
                | Hand_misnamed why -> Stop (Recipient_unread why))
          else Stop Pad_moved
        | Unseen why -> Stop (Pad_unread why))
     | None -> Stop No_word)
  | None -> Stop Nobody_named

type call_effect =
| Reads_only
| Changes_state

type reach =
| Not_begun
| Broke_off
| Answered

type ending =
| Ran
| Nothing_happened

(** val ending_of : call_effect -> reach -> ending **)

let ending_of can got =
  match can with
  | Reads_only -> Nothing_happened
  | Changes_state ->
    (match got with
     | Not_begun -> Nothing_happened
     | Broke_off -> Ran
     | Answered -> Ran)

(** val after_call : pad -> string -> ask -> ending -> pad **)

let after_call before who a = function
| Ran ->
  (match a with
   | Play -> Some who
   | Free_the_pad -> None
   | Hand_to name -> Some name
   | Hand_misnamed _ -> before)
| Nothing_happened -> before

type whose =
| Nobodys
| Yours
| Left_behind
| Anothers

type screen = { here : bool; turn_now : whose option; can_move : bool }

type screen_answer =
| Shown of screen
| Not_shown of string

(** val turn_for : eyes -> pad -> string -> whose **)

let turn_for e now who =
  match now with
  | Some holder ->
    if (=) holder who
    then Yours
    else (match gone e holder with
          | Some _ -> Left_behind
          | None -> Anothers)
  | None -> Nobodys

(** val open_to_you : whose -> bool **)

let open_to_you = function
| Nobodys -> true
| Yours -> true
| Left_behind -> true
| Anothers -> false

(** val screen_for :
    eyes -> standing -> string -> pad option -> screen_answer **)

let screen_for e s who game =
  let turn =
    match game with
    | Some now -> Some (turn_for e now who)
    | None -> None
  in
  (match caller_seat e s who with
   | Connected ->
     Shown { here = true; turn_now = turn; can_move =
       (match turn with
        | Some t -> open_to_you t
        | None -> false) }
   | Departed -> Shown { here = false; turn_now = turn; can_move = false }
   | Seat_unreadable why -> Not_shown why)
