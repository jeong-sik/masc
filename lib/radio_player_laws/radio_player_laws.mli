
val negb : bool -> bool



type part =
| Pairing
| Executable
| Data
| Cache

type entry =
| Absent
| Directory of bool * bool * bool
| Regular of bool * bool * bool
| Other
| Unreadable

val allowed : part -> entry -> bool

type 'child observed = { process : 'child; segment : string;
                         recording : string; attempt : string; exited : 
                         bool }

type 'child action =
| Unsupported
| Start
| Keep of string
| Replace of 'child

val play :
  'a1 observed option -> string -> string option -> bool -> 'a1 action

val ended : 'a1 observed option -> string option
