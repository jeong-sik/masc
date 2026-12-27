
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

val private_desk : desk -> bool

val offered : bool -> bool -> bool -> desk option -> admission

val ask : caller -> bool -> bool -> desk option -> admission

type edit =
| No_edit
| Preview
| Save

type observation =
| Reads_only
| Observe
| Reload

val after_edit : edit -> observation

val after_call : desk -> edit -> observation

val refresh : observation -> bool -> bool

type settings_problem =
| File_problem
| Lineup_problem
| Records_problem

val for_status : settings_problem -> 'a1 option -> 'a1 option

type service_report =
| Report_available of bool
| Warn_unavailable
| Refuse_reload

val service_setting : bool -> bool option -> service_report
