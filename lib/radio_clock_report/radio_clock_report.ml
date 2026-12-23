open Radio_clock_laws
module L = Radio_clock_log
module S = Shadow_comparison_laws

type status =
  | Matched
  | Explained
  | Unexplained
  | Drift
  | Refused
  | Unanswered of Radio_clock_log.unavailable
  | Unexplained_unanswered
  | Fault
  | Between
  | Unreadable

module By_status = Map.Make (struct type t = status let compare = Stdlib.compare end)
module By_reason = Map.Make (struct type t = reason let compare = Stdlib.compare end)
module By_channel = Map.Make (String)

type counts = int By_status.t

let count counts key = Option.value ~default:0 (By_status.find_opt key counts)
let total counts = By_status.fold (fun _ n sum -> sum + n) counts 0
let reproduced counts = count counts Matched + count counts Explained + count counts Unexplained

let missing counts =
  By_status.bindings counts
  |> List.filter_map (function
       | Unanswered why, n -> Some (why, n)
       | (Matched | Explained | Unexplained | Drift | Refused | Unexplained_unanswered
         | Fault | Between | Unreadable), _ -> None)

type span = { first : float; last : float }
type channel = { name : string; counts : counts; span : span option }

type occurrences = { hits : int; first_line : int }
type difference = {
  status : status;
  observed : action;
  recorded : action option;
  current : action;
  material : Radio_clock_wire.material_difference option;
}
type issue =
  | Invalid of string
  | State_error of string * float * string
  | Refusal of string * float * string
  | Unavailable of string * float * Radio_clock_log.unavailable
  | Disagreement of string * float * difference

type failure =
  | No_answers
  | Missing_channel of string
  | Short_span of string * span
  | Rejected of status * int

type t = {
  counts : counts;
  channels : channel list;
  reasons : (reason * occurrences option) list;
  issues : (int * issue) list;
  failures : failure list;
}

let required_hours = 72
let hours window = (window.last -. window.first) /. 3600.

let rejected = function
  | Unreadable | Fault | Refused | Unexplained | Unexplained_unanswered | Drift
  | Unanswered (L.Other_names | L.Not_runnable) -> true
  | Matched | Explained | Between | Unanswered (L.Starting | L.Late | L.Exited) -> false

let failures counts channels =
  let failed = By_status.fold (fun key n rest ->
    if rejected key then Rejected (key, n) :: rest else rest) counts [] in
  let failed = if reproduced counts = 0 then No_answers :: failed else failed in
  let coverage (c : channel) rest =
    match c.span with
    | None -> Missing_channel c.name :: rest
    | Some interval when hours interval < float_of_int required_hours ->
        Short_span (c.name, interval) :: rest
    | Some _ -> rest
  in
  List.fold_right coverage channels failed

type state = {
  by_channel : channel By_channel.t;
  matches : occurrences By_reason.t;
  issues_rev : (int * issue) list;
  bad_lines : int;
}

let empty = {
  by_channel = By_channel.empty;
  matches = By_reason.empty;
  issues_rev = [];
  bad_lines = 0;
}

let invalid line why acc =
  { acc with bad_lines = acc.bad_lines + 1; issues_rev = (line, Invalid why) :: acc.issues_rev }

let remember line acc key =
  let hit = function
    | None -> Some { first_line = line; hits = 1 }
    | Some o -> Some { o with hits = o.hits + 1 }
  in
  { acc with matches = By_reason.update key hit acc.matches }

let classify line ({ channel; at; event } : L.t) acc =
  let note key issue = key, { acc with issues_rev = (line, issue) :: acc.issues_rev } in
  match event with
  | L.Between -> Between, acc
  | L.Fault why -> note Fault (State_error (channel, at, why))
  | L.Pair { request; observed; evidence; answer } ->
      let assess recorded = Radio_clock_wire.assess_with_material request ~recorded ~observed ~evidence in
      let difference status recorded current material =
        note status (Disagreement (channel, at, { status; observed; recorded; current; material }))
      in
      match answer with
      | L.Refused why -> note Refused (Refusal (channel, at, why))
      | L.Unanswered ((L.Other_names | L.Not_runnable) as why) ->
          note (Unanswered why) (Unavailable (channel, at, why))
      | L.Unanswered ((L.Starting | L.Late | L.Exited) as why) -> (
          (* The station aired its own choice without waiting for this answer. *)
          let current = Radio_clock_wire.choice request in
          match assess current with
          | S.Unexplained, material -> difference Unexplained_unanswered None current material
          | S.Drift replayed, material -> difference Drift None replayed material
          | (S.Matched | S.Explained _), _ -> Unanswered why, acc)
      | L.Recorded recorded -> (
          match assess recorded with
          | S.Drift current, material -> difference Drift (Some recorded) current material
          | S.Matched, _ -> Matched, acc
          | S.Unexplained, material -> difference Unexplained (Some recorded) recorded material
          | S.Explained (first, rest), _ ->
              Explained, List.fold_left (remember line) acc (first :: rest))

let observe line (row : L.t) acc =
  let key, acc = classify line row acc in
  let name, at = row.channel, row.at in
  let c = match By_channel.find_opt name acc.by_channel with
    | None -> { name; counts = By_status.empty; span = None }
    | Some c -> c
  in
  let counts = By_status.add key (1 + count c.counts key) c.counts in
  let span =
    match key with
    | Matched | Explained | Unexplained ->
        (match c.span with
         | None -> Some { first = at; last = at }
         | Some w -> Some { first = min w.first at; last = max w.last at })
    | Drift | Refused | Unanswered _ | Unexplained_unanswered | Fault | Between | Unreadable -> c.span
  in
  { acc with by_channel = By_channel.add name { name; counts; span } acc.by_channel }

let finish acc =
  let channels = List.map snd (By_channel.bindings acc.by_channel) in
  let initial =
    if acc.bad_lines = 0 then By_status.empty
    else By_status.singleton Unreadable acc.bad_lines
  in
  let counts =
    List.fold_left (fun sum (c : channel) ->
      By_status.union (fun _ a b -> Some (a + b)) sum c.counts) initial channels
  in
  let reasons = List.map (fun k -> k, By_reason.find_opt k acc.matches) all_reasons in
  { counts; channels; reasons; issues = List.rev acc.issues_rev; failures = failures counts channels }

let read path =
  let consume ic =
    let size_at_open = In_channel.length ic in
    let complete acc =
      (* EOF can also return a line missing its final LF. In particular,
         losing exactly one byte must not make that record look complete. *)
      if In_channel.pos ic < size_at_open || In_channel.length ic < size_at_open
      then Error "the station log was truncated during the read"
      else Ok (finish acc)
    in
    let rec loop line left acc =
      if left = 0L then complete acc
      else
        match In_channel.input_line ic with
        | None -> Error "the station log was truncated during the read"
        | Some row ->
            (* input_line excludes LF. A longer row may have finished
               after this report opened its snapshot. *)
            let size = Int64.succ (Int64.of_int (String.length row)) in
            if size > left then complete (invalid line "incomplete final record" acc)
            else
              let acc =
                if String.for_all (function ' ' | '\t' | '\r' -> true | _ -> false) row then acc
                else
                  match L.decode row with
                  | Ok observed -> observe line observed acc
                  | Error why -> invalid line why acc
              in
              loop (line + 1) (Int64.sub left size) acc
    in
    loop 1 size_at_open empty
  in
  try In_channel.with_open_bin path consume with Sys_error reason -> Error reason
