
val existsb : ('a1 -> bool) -> 'a1 list -> bool

type pad = string option

val holds : pad -> string -> bool

val held_by_another : pad -> string -> string option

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

val halted : phase -> bool

val gone : eyes -> string -> departure option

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

val seat_refusal : eyes -> string -> refusal option

val caller_refusal : eyes -> standing -> string -> refusal option

val recipient_refusal : eyes -> ask -> refusal option

type look =
| Seen of pad
| Unseen of string

type admission = { observed_holder : string option;
                   release : departure option; handoff_target : string option }

val target : ask -> string option

type host_answer =
| Refuse of refusal
| Send of admission

val check :
  eyes -> standing -> string option -> ask -> (unit -> look) -> host_answer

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

val same : string option -> string option -> bool

val recheck :
  string option -> ask -> admission option -> (unit -> look) -> worker_answer

type ending =
| Ran
| Nothing_happened

val after_call : pad -> string -> ask -> ending -> pad
