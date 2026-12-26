module P = Patchbay_passage
module Days = Dated_jsonl_kept_days
module String_map = Map.Make (String)

open Result.Syntax

(* [masc_root] is [<base>/.masc]. *)
let location masc_root =
  Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Patchbay_passages)

let append ~masc_root (line : P.t) =
  let store = Dated_jsonl.open_store (location masc_root) in
  let committed = ref false in
  match
    Dated_jsonl.append_notifying_commit ~ts:line.at store (P.to_yojson line)
      ~on_committed:(fun () -> committed := true)
  with
  | () -> Ok ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Dated_jsonl.Append_guard_skipped ->
      Error "the append guard declined the write"
  | exception exn ->
      (* What fails after the commit is the pruning that follows it. The line
         is in the file. *)
      if !committed then Ok () else Error (Printexc.to_string exn)

type reading = {
  tallies : P.tallies;
  slots : P.slot_counts;
  oldest_at : float option;
  unreadable_lines : int;
}

let empty_reading =
  {
    tallies = P.no_tallies;
    slots = P.no_slot_counts;
    oldest_at = None;
    unreadable_lines = 0;
  }

let older a b =
  match (a, b) with
  | None, other | other, None -> other
  | Some at_a, Some at_b -> Some (Float.min at_a at_b)

let merge_readings a b =
  {
    tallies = P.merge_tallies a.tallies b.tallies;
    slots = P.merge_slot_counts a.slots b.slots;
    oldest_at = older a.oldest_at b.oldest_at;
    unreadable_lines = a.unreadable_lines + b.unreadable_lines;
  }

let line_of_entry = function
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
      Error
        (Printf.sprintf "%s%s: %s" path
           (match line_number with
           | Some number -> ":" ^ string_of_int number
           | None -> "")
           detail)
  | Dated_jsonl.Parsed json -> P.of_yojson json

let take_line reading entry =
  match line_of_entry entry with
  | Ok line ->
      {
        reading with
        tallies = P.tally_line reading.tallies line;
        slots = P.count_slot reading.slots line;
        oldest_at = older reading.oldest_at (Some line.at);
      }
  | Error detail ->
      Log.Keeper.warn "patchbay_passage_store: a line was not read: %s" detail;
      { reading with unreadable_lines = reading.unreadable_lines + 1 }

(* An unreadable line is counted and logged when [read] reads the same file
   with [take_line]. *)
let take_row rows entry =
  match line_of_entry entry with
  | Ok line -> P.index_delivered_row rows line
  | Error _ -> rows

let take_event events entry =
  match line_of_entry entry with
  | Ok line -> P.add_delivered_event events line
  | Error _ -> events

(* What the day files said, kept between reads, for one [masc_root]. *)
type kept = {
  lines : reading Days.t;  (** Every day the record holds. *)
  rows : P.delivered_rows Days.t;  (** The days rows are waiting from. *)
  events : P.delivered_events Days.t;
      (** Every day the record holds, apart from [rows]: [waiting] narrows
          [rows] to the days it is asked about. *)
}

let nothing_kept =
  { lines = Days.empty; rows = Days.empty; events = Days.empty }

let kept_by_root : kept String_map.t Atomic.t = Atomic.make String_map.empty

let kept_of masc_root =
  Option.value
    (String_map.find_opt masc_root (Atomic.get kept_by_root))
    ~default:nothing_kept

(* Two readers may refresh from the same kept value. Each result is a whole
   reading of the files, so whichever is stored last is right. *)
let rec keep masc_root change =
  let before = Atomic.get kept_by_root in
  let current =
    Option.value (String_map.find_opt masc_root before) ~default:nothing_kept
  in
  let after = String_map.add masc_root (change current) before in
  if not (Atomic.compare_and_set kept_by_root before after) then
    keep masc_root change

let read_error error = Dated_jsonl.read_error_to_string error

let last = function
  | [] -> None
  | first :: rest -> Some (List.fold_left (fun _ item -> item) first rest)

(* The day of the oldest day file, as the store names days: ["YYYY-MM-DD"].
   A month directory with no day file is passed over. *)
let oldest_date store =
  let rec in_months = function
    | [] -> Ok None
    | month_path :: newer -> (
        let* day_files =
          Dated_jsonl.day_file_paths_newest_first_result month_path
        in
        match last day_files with
        | None -> in_months newer
        | Some day_file ->
            Ok
              (Some
                 (Filename.basename month_path
                 ^ "-"
                 ^ Dated_jsonl.Layout.day_number_of_day_file_name
                     (Filename.basename day_file))))
  in
  let* months = Dated_jsonl.month_dir_paths_newest_first_result store in
  in_months (List.rev months)

(* Every day from the oldest day file's to [now]'s, oldest first. Dates in
   this form order as text. *)
let days_held store ~now =
  let* oldest = oldest_date store in
  match oldest with
  | None -> Ok []
  | Some oldest ->
      let rec back (day : Days.day) acc =
        if String.compare day.date oldest < 0 then acc
        else back (Days.day_of (day.starts_at -. Days.seconds_per_day)) (day :: acc)
      in
      Ok (back (Days.day_of now) [])

let guarded read =
  try read () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

(* What every day file says up to [now], read as far as it has grown. *)
let refresh_lines store ~masc_root ~now =
  let refreshed =
    let* days = days_held store ~now in
    Days.refresh store ~days ~init:empty_reading ~f:take_line
      (kept_of masc_root).lines
  in
  match refreshed with
  | Error error -> Error (read_error error)
  | Ok lines ->
      keep masc_root (fun kept -> { kept with lines });
      Ok lines

let read ~masc_root ~now =
  guarded (fun () ->
      let store = Dated_jsonl.open_store (location masc_root) in
      let* lines = refresh_lines store ~masc_root ~now in
      Ok
        (Days.fold lines ~init:empty_reading ~f:(fun acc _day file ->
             merge_readings acc
               { file with slots = P.slots_of_day file.slots ~now })))

let delivered_events ~masc_root ~now =
  guarded (fun () ->
      let store = Dated_jsonl.open_store (location masc_root) in
      let refreshed =
        let* days = days_held store ~now in
        Days.refresh store ~days ~init:P.no_delivered_events ~f:take_event
          (kept_of masc_root).events
      in
      match refreshed with
      | Error error -> Error (read_error error)
      | Ok events ->
          keep masc_root (fun kept -> { kept with events });
          Ok (Days.fold events ~init:[] ~f:(fun older _day file -> file :: older)))

type cable_lines = {
  newest : P.t list;
  total : int;
}

let lines_of_tally (tally : P.tally) =
  List.fold_left
    (fun sum (count : P.undelivered_count) -> sum + count.lines)
    (tally.delivered + tally.already_held)
    tally.undelivered

(* A day file is in the order it was written, so consing leaves the day's
   newest line first. *)
let take_cable_line ~patch_id ~cable_id ~ends found entry =
  match line_of_entry entry with
  | Ok (line : P.t)
    when String.equal line.patch_id patch_id
         && String.equal line.cable_id cable_id
         &&
         (match ends with
         | None -> true
         | Some expected -> Patchbay_signal.equal_cable_ends line.ends expected)
    ->
      line :: found
  | Ok _ | Error _ -> found

let cable_lines_filtered ~masc_root ~now ~patch_id ~cable_id ~ends ~limit =
  guarded (fun () ->
      let store = Dated_jsonl.open_store (location masc_root) in
      let* lines = refresh_lines store ~masc_root ~now in
      let tally_of_file (file : reading) =
        match ends with
        | None -> P.tally_under file.tallies ~patch_id ~cable_id
        | Some ends -> P.tally_at file.tallies ~patch_id ~cable_id ~ends
      in
      (* How many lines of the cable each day holds, newest day first. A day
         whose file was rotated has more than one file, one after another. *)
      let days =
        Days.fold lines ~init:[]
          ~f:(fun newer (day : Days.day) (file : reading) ->
            match tally_of_file file with
            | None -> newer
            | Some tally -> (
                let count = lines_of_tally tally in
                match newer with
                | ((newest : Days.day), counted) :: older
                  when String.equal newest.date day.date ->
                    (newest, counted + count) :: older
                | [] | _ :: _ -> (day, count) :: newer))
      in
      (* A day that is read whole is counted from what was read, so a line
         appended since the tally is in the total too. *)
      let rec gather newest total wanted = function
        | [] -> Ok { newest; total }
        | _ :: _ as unread when wanted <= 0 ->
            Ok
              {
                newest;
                total =
                  List.fold_left (fun sum (_, count) -> sum + count) total unread;
              }
        | (day, _) :: older -> (
            match
              Days.refresh store ~days:[ day ] ~init:[]
                ~f:(take_cable_line ~patch_id ~cable_id ~ends)
                Days.empty
            with
            | Error error -> Error (read_error error)
            | Ok read_day ->
                (* The store lists a day's files oldest first. *)
                let of_day =
                  Days.fold read_day ~init:[] ~f:(fun found _day file ->
                      file @ found)
                in
                let taken = List.filteri (fun i _ -> i < wanted) of_day in
                gather (newest @ taken)
                  (total + List.length of_day)
                  (wanted - List.length taken)
                  older)
      in
      gather [] 0 limit days)

let cable_lines ~masc_root ~now ~patch_id ~cable_id ~limit =
  cable_lines_filtered ~masc_root ~now ~patch_id ~cable_id ~ends:None ~limit

let cable_lines_at ~masc_root ~now ~patch_id ~cable_id ~ends ~limit =
  cable_lines_filtered ~masc_root ~now ~patch_id ~cable_id ~ends:(Some ends)
    ~limit

let waiting ~masc_root ~pending =
  match pending with
  | [] ->
      keep masc_root (fun kept -> { kept with rows = Days.empty });
      Ok P.no_waiting
  | _ :: _ ->
      guarded (fun () ->
          let store = Dated_jsonl.open_store (location masc_root) in
          let days =
            List.sort_uniq
              (fun (a : Days.day) (b : Days.day) ->
                Float.compare a.starts_at b.starts_at)
              (List.map
                 (fun (row : P.queued_row) -> Days.day_of row.arrived_at)
                 pending)
          in
          match
            Days.refresh store ~days ~init:P.no_delivered_rows ~f:take_row
              (kept_of masc_root).rows
          with
          | Error error -> Error (read_error error)
          | Ok rows ->
              keep masc_root (fun kept -> { kept with rows });
              let delivered =
                Days.fold rows ~init:P.no_delivered_rows ~f:(fun acc _day file ->
                    P.merge_delivered_rows acc file)
              in
              Ok (P.waiting_by_cable delivered ~pending))
