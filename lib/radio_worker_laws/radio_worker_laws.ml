
type caller =
| Operator
| Keeper
| Unverified

type desk =
| Settings
| Voices
| Configure
| Listeners
| Shifts
| Request_reply
| Newsroom

type admission =
| Invalid_caller
| Busy
| Unknown_tool
| Operator_only
| Unexpected_delivery
| Receive of desk

(** val private_desk : desk -> bool **)

let private_desk = function
| Settings -> true
| Voices -> true
| Configure -> true
| Listeners -> false
| Shifts -> false
| Request_reply -> false
| Newsroom -> false

(** val offered : bool -> bool -> bool -> desk option -> admission **)

let offered keeper pending delivery which =
  if pending
  then Busy
  else (match which with
        | Some d ->
          if (&&) keeper (private_desk d)
          then Operator_only
          else if delivery then Unexpected_delivery else Receive d
        | None -> Unknown_tool)

(** val ask : caller -> bool -> bool -> desk option -> admission **)

let ask who pending delivery which =
  match who with
  | Operator -> offered false pending delivery which
  | Keeper -> offered true pending delivery which
  | Unverified -> Invalid_caller

type edit =
| No_edit
| Preview
| Save

type observation =
| Reads_only
| Observe
| Reload

(** val after_edit : edit -> observation **)

let after_edit = function
| No_edit -> Reads_only
| Preview -> Observe
| Save -> Reload

(** val after_call : desk -> edit -> observation **)

let after_call d what =
  match d with
  | Settings -> after_edit what
  | Voices -> after_edit what
  | Configure ->
    (match what with
     | No_edit -> Observe
     | Preview -> Observe
     | Save -> Reload)
  | Listeners -> Reads_only
  | Shifts -> Observe
  | Request_reply -> Observe
  | Newsroom -> Reads_only

(** val refresh : observation -> bool -> bool **)

let refresh observe attempted =
  match observe with
  | Reads_only -> false
  | Observe -> false
  | Reload -> attempted

type settings_problem =
| File_problem
| Lineup_problem
| Records_problem

(** val for_status : settings_problem -> 'a1 option -> 'a1 option **)

let for_status issue active =
  match issue with
  | File_problem -> active
  | Lineup_problem -> active
  | Records_problem -> None

type service_report =
| Report_available of bool
| Warn_unavailable
| Refuse_reload

(** val service_setting : bool -> bool option -> service_report **)

let service_setting reload = function
| Some present -> Report_available present
| None -> if reload then Refuse_reload else Warn_unavailable
