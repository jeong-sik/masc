open Keeper_reaction_ledger_wire
open Result.Syntax

module Files = Map.Make (String)
module Counts = Map.Make (String)

type incident =
  { day : string
  ; row_in_day : int
  ; reason : row_quarantine_reason
  }

type reading =
  { rows : int
  ; quarantined : int
  ; counts : (string * int) list
  ; incidents : incident list
  ; recent : (current_row, row_quarantine_reason) result list
  }

type tally =
  { total : int
  ; damaged : int
  ; reasons : int Counts.t
  ; first_rev : (int * row_quarantine_reason) list
  }

type file =
  { cursor : Dated_jsonl.append_cursor
  ; tally : tally
  ; tail : (current_row, row_quarantine_reason) result list
  }

type t = { keeper : string; files : file Files.t; reading : reading }

let reading t = t.reading

(* Like the pending IDs in the same health response, bound displayed
   examples independently of the verdict. *)
let sample_count = 8
let empty = { total = 0; damaged = 0; reasons = Counts.empty; first_rev = [] }

let add ~keeper_name ~capacity queue tally entry =
  let row =
    match entry with
    | Dated_jsonl.Malformed_json _ -> Error Malformed_json_row
    | Parsed json -> decode_current_row ~keeper_name json
  in
  if capacity > 0 then (
    if Queue.length queue = capacity then ignore (Queue.take queue);
    Queue.add row queue);
  let total = tally.total + 1 in
  match row with
  | Ok _ -> { tally with total }
  | Error reason ->
      let reasons =
        Counts.update (row_quarantine_reason_to_string reason)
          (fun n -> Some (1 + Option.value ~default:0 n)) tally.reasons
      in
      let first_rev =
        if tally.damaged < sample_count then (total, reason) :: tally.first_rev
        else tally.first_rev
      in
      { total; damaged = tally.damaged + 1; reasons; first_rev }

let moved path =
  Error (Dated_jsonl.Io_error
    { operation = Check_selection; path; detail = "reaction ledger changed during health read" })

let read_file ~keeper_name ~capacity path previous =
  let scan cursor init tail =
    let queue = Queue.create () in
    List.iter (fun row -> Queue.add row queue) tail;
    let+ result =
      Dated_jsonl.fold_selected_file_appended_entries_result path ~cursor ~init
        ~f:(add ~keeper_name ~capacity queue)
    in
    match result with
    | Cursor_invalidated -> None
    | Appended (tally, cursor) ->
        Some { cursor; tally; tail = List.of_seq (Queue.to_seq queue) }
  in
  let fresh () =
    let* file = scan None empty [] in
    match file with Some file -> Ok file | None -> moved path
  in
  match previous with
  | None -> fresh ()
  | Some file ->
      let held = List.length file.tail in
      let needed = min capacity file.tally.total in
      (* An expanded window or a pruned successor can expose rows that
         were counted but not retained as events by the previous read. *)
      if held < needed then fresh ()
      else
        let tail = List.drop (held - needed) file.tail in
        if Dated_jsonl.append_cursor_unchanged file.cursor then Ok { file with tail }
        else
          let* updated = scan (Some file.cursor) file.tally tail in
          match updated with Some f -> Ok f | None -> fresh ()

let inventory store =
  Dated_jsonl.fold_all_day_file_paths_result store ~init:[]
    ~f:(fun paths path -> Ok (path :: paths))

let assemble oldest_first =
  let day = ref "" and ordinal = ref 0 in
  let counts = ref Counts.empty and first = ref [] in
  let rows = ref 0 and quarantined = ref 0 in
  List.iter (fun (path, file) ->
    let month = Filename.basename (Filename.dirname path) in
    let number = Dated_jsonl.Layout.day_number_of_day_file_name (Filename.basename path) in
    let date = month ^ "-" ^ number in
    if not (String.equal date !day) then (day := date; ordinal := 0);
    let tally = file.tally in
    let room = max 0 (sample_count - !quarantined) in
    List.rev tally.first_rev |> List.take room |> List.iter (fun (n, reason) ->
      first := { day = date; row_in_day = !ordinal + n; reason } :: !first);
    ordinal := !ordinal + tally.total;
    rows := !rows + tally.total;
    quarantined := !quarantined + tally.damaged;
    counts := Counts.union (fun _ a b -> Some (a + b)) !counts tally.reasons)
    oldest_first;
  { rows = !rows; quarantined = !quarantined; counts = Counts.bindings !counts
  ; incidents = List.rev !first; recent = List.concat_map (fun (_, f) -> f.tail) oldest_first }

let read store ~keeper_name ~limit ~previous =
  let prior =
    match previous with
    | Some t when String.equal keeper_name t.keeper -> t.files
    | Some _ | None -> Files.empty
  in
  let rec visit capacity acc = function
    | [] -> Ok acc
    | path :: rest ->
        let* file = read_file ~keeper_name ~capacity path (Files.find_opt path prior) in
        visit (capacity - List.length file.tail) ((path, file) :: acc) rest
  in
  let rec validate = function
    | [] -> Ok ()
    | (_, file) :: rest ->
        let* () = Dated_jsonl.check_append_cursor file.cursor in
        validate rest
  in
  let attempt () =
    let* paths = inventory store in
    let* files = visit (max limit 0) [] paths in
    let* selected = inventory store in
    if not (List.equal String.equal paths selected) then moved (Dated_jsonl.base_dir store)
    else
      let* () = validate files in
      Ok { keeper = keeper_name; files = Files.of_list files; reading = assemble files }
  in
  match attempt () with
  | Error e when Dated_jsonl.needs_fresh_window e -> attempt ()
  | (Ok _ | Error _) as answer -> answer
