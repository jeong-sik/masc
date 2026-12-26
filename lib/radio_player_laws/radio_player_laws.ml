
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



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

(** val allowed : part -> entry -> bool **)

let allowed which seen =
  match which with
  | Pairing ->
    (match seen with
     | Absent -> false
     | Directory (owner, private0, writable) ->
       (&&) ((&&) owner private0) (negb writable)
     | Regular (_, _, _) -> false
     | Other -> false
     | Unreadable -> false)
  | Executable ->
    (match seen with
     | Absent -> false
     | Directory (_, _, _) -> false
     | Regular (owner, runnable, writable) ->
       (&&) ((&&) owner runnable) (negb writable)
     | Other -> false
     | Unreadable -> false)
  | Data ->
    (match seen with
     | Absent -> false
     | Directory (owner, _, writable) -> (&&) owner (negb writable)
     | Regular (_, _, _) -> false
     | Other -> false
     | Unreadable -> false)
  | Cache ->
    (match seen with
     | Absent -> true
     | Directory (owner, _, writable) -> (&&) owner (negb writable)
     | Regular (_, _, _) -> false
     | Other -> false
     | Unreadable -> false)

type 'child observed = { process : 'child; segment : string;
                         recording : string; attempt : string; exited : 
                         bool }

type 'child action =
| Unsupported
| Start
| Keep of string
| Replace of 'child

(** val play :
    'a1 observed option -> string -> string option -> bool -> 'a1 action **)

let play last key spotify_id again =
  match spotify_id with
  | Some song ->
    (match last with
     | Some old ->
       if old.exited
       then Start
       else if (&&) ((&&) (negb again) ((=) key old.segment))
                 ((=) song old.recording)
            then Keep old.attempt
            else Replace old.process
     | None -> Start)
  | None -> Unsupported

(** val ended : 'a1 observed option -> string option **)

let ended = function
| Some old -> if old.exited then Some old.attempt else None
| None -> None
