
module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val seq : int -> int -> int list **)

let rec seq start len =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> [])
    (fun len0 -> start :: (seq (Stdlib.Int.succ start) len0))
    len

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

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type 'a show = { sh_start : int; sh_end : int; sh_reads : bool;
                 sh_host : string option; sh_panel : string list;
                 sh_about : 'a }

(** val covers : int -> 'a1 show -> bool **)

let covers h s =
  (&&) ((<=) s.sh_start h) ((<) h s.sh_end)

(** val show_at : int -> 'a1 show list -> 'a1 show option **)

let show_at h shows =
  find (covers h) shows

(** val within_day : 'a1 show -> bool **)

let within_day s =
  (&&) ((<) s.sh_start s.sh_end)
    ((<=) s.sh_end (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))))))))))))))))

(** val apart : 'a1 show -> 'a1 show -> bool **)

let apart a b =
  (||) ((<=) a.sh_end b.sh_start) ((<=) b.sh_end a.sh_start)

(** val schedule_ok : 'a1 show list -> bool **)

let schedule_ok shows =
  let rec schedule_ok0 = function
  | [] -> true
  | s :: rest ->
    (&&) ((&&) (within_day s) (forallb (apart s) rest)) (schedule_ok0 rest)
  in schedule_ok0 shows

type 'a channel = { ch_enabled : bool; ch_default : string option;
                    ch_shows : 'a show list }

(** val host_during : 'a1 channel -> 'a1 show option -> string option **)

let host_during c on =
  if c.ch_enabled
  then (match on with
        | Some s ->
          if s.sh_reads
          then None
          else (match s.sh_host with
                | Some p -> Some p
                | None -> c.ch_default)
        | None -> c.ch_default)
  else None

(** val host_at : int -> 'a1 channel -> string option **)

let host_at h c =
  host_during c (show_at h c.ch_shows)

(** val clash_in : int -> string list -> 'a1 channel list -> string option **)

let clash_in h =
  let rec clash_in0 h0 taken = function
  | [] -> None
  | c :: rest ->
    (match host_at h0 c with
     | Some p ->
       if existsb ((=) p) taken
       then Some p
       else clash_in0 h0 (p :: taken) rest
     | None -> clash_in0 h0 taken rest)
  in clash_in0 h

(** val first_clash :
    int list -> 'a1 channel list -> (int * string) option **)

let first_clash hours =
  let rec first_clash0 hours0 cs =
    match hours0 with
    | [] -> None
    | h :: later ->
      (match clash_in h [] cs with
       | Some p -> Some (h, p)
       | None -> first_clash0 later cs)
  in first_clash0 hours

(** val double_booked : 'a1 channel list -> (int * string) option **)

let double_booked cs =
  first_clash
    (seq 0 (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))))))))))))))))
    cs

(** val panel_during :
    'a1 channel -> string list -> 'a1 show option -> string list **)

let panel_during c everyone on =
  if c.ch_enabled
  then (match on with
        | Some s -> s.sh_panel
        | None -> (match c.ch_shows with
                   | [] -> everyone
                   | _ :: _ -> []))
  else []

(** val popped_up :
    bool -> string option -> 'a1 show option -> 'a1 channel **)

let popped_up enabled host = function
| Some s -> { ch_enabled = enabled; ch_default = None; ch_shows = (s :: []) }
| None -> { ch_enabled = enabled; ch_default = host; ch_shows = [] }

(** val hosted : string option -> 'a1 show -> 'a1 show **)

let hosted default s =
  if s.sh_reads
  then s
  else (match s.sh_host with
        | Some _ -> s
        | None ->
          { sh_start = s.sh_start; sh_end = s.sh_end; sh_reads = s.sh_reads;
            sh_host = default; sh_panel = s.sh_panel; sh_about = s.sh_about })

(** val retimed : 'a1 show list -> 'a1 channel -> 'a1 channel **)

let retimed timetable c =
  match timetable with
  | [] -> c
  | _ :: _ ->
    { ch_enabled = c.ch_enabled; ch_default = c.ch_default; ch_shows =
      (map (hosted c.ch_default) timetable) }

(** val minutes_apart : int -> int -> int -> bool **)

let minutes_apart window a b =
  (&&)
    ((<) window
      (( * ) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ
        0))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))
        ((+) ((fun a b -> if a <= b then 0 else a - b) a b)
          ((fun a b -> if a <= b then 0 else a - b) b a))))
    ((<) window
      (( * ) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ
        0))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))
        ((fun a b -> if a <= b then 0 else a - b) (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
          0))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))
          ((+) ((fun a b -> if a <= b then 0 else a - b) a b)
            ((fun a b -> if a <= b then 0 else a - b) b a)))))

(** val minutes_ok : int -> int list -> bool **)

let rec minutes_ok window = function
| [] -> true
| m :: rest ->
  (&&)
    ((&&)
      ((<) m (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ
        0)))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))
      (forallb (minutes_apart window m) rest))
    (minutes_ok window rest)

(** val without_channel :
    string -> (string * 'a1) list -> (string * 'a1) list **)

let without_channel name =
  let rec without_channel0 name0 = function
  | [] -> []
  | p :: rest ->
    let (id, x) = p in
    let others = without_channel0 name0 rest in
    if (=) name0 id then others else (id, x) :: others
  in without_channel0 name

(** val replacing :
    string -> 'a1 option -> (string * 'a1) list -> (string * 'a1) list **)

let replacing name entry entries =
  let others = without_channel name entries in
  (match entry with
   | Some x -> (name, x) :: others
   | None -> others)

type change =
| Open_channel
| Set_schedule
| Clear_schedule

(** val target : change -> bool -> bool -> bool **)

let target edit known saved =
  match edit with
  | Open_channel -> true
  | Set_schedule -> known
  | Clear_schedule -> (||) known saved

(** val editor : string list -> string -> bool **)

let editor newsroom name =
  existsb ((=) name) newsroom
