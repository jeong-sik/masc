type day =
  { date : string
  ; starts_at : float
  }

let seconds_per_day = 86_400.0

let require_time ts =
  if not (Float.is_finite ts) then invalid_arg "Dated_jsonl_kept_days: nonfinite time"
;;

(* [Float.rem] takes the sign of the dividend. Before the epoch, a
   nonzero remainder puts midnight one day below the truncated multiple. *)
let day_of ts =
  require_time ts;
  let remainder = Float.rem ts seconds_per_day in
  let multiple = ts -. remainder in
  let starts_at = if remainder < 0. then multiple -. seconds_per_day else multiple in
  { date = Jsonl_writer.day_key ~ts:starts_at; starts_at }
;;

let days_between ~since ~until =
  require_time since;
  require_time until;
  if since > until
  then []
  else (
    let last = day_of until in
    let rec from (day : day) acc =
      if day.starts_at > last.starts_at
      then List.rev acc
      else from (day_of (day.starts_at +. seconds_per_day)) (day :: acc)
    in
    from (day_of since) [])
;;

type 'a file =
  { path : string
  ; day : day
  ; cursor : Dated_jsonl.append_cursor
  ; value : 'a
  }

type selection =
  { base_dir : string
  ; days : day list
  ; directories : Dated_jsonl.directory_listing
  }

type 'a t =
  { selection : selection option
  ; files : 'a file array
      (* Oldest day first; a day's files in the order the store lists them. *)
  }

let empty = { selection = None; files = [||] }

(* [Cursor_invalidated] answers only a cursor that was passed, so the read
   from the start below cannot be invalidated again. *)
let read_file ~init ~f ~on_reset ~(previous : 'a file option) path =
  let read cursor value =
    Dated_jsonl.fold_selected_file_appended_entries_result path ~cursor ~init:value ~f
  in
  let from_start () =
    match read None init with
    | Error _ as error -> error
    | Ok (Dated_jsonl.Appended (value, cursor)) -> Ok (cursor, value)
    | Ok Dated_jsonl.Cursor_invalidated ->
      Error
        (Dated_jsonl.Io_error
           { operation = Dated_jsonl.Check_selection
           ; path
           ; detail = "a read from the start was refused as a moved cursor"
           })
  in
  match previous with
  | None -> from_start ()
  | Some file ->
    (match read (Some file.cursor) file.value with
     | Error _ as error -> error
     | Ok (Dated_jsonl.Appended (value, cursor)) -> Ok (cursor, value)
     | Ok Dated_jsonl.Cursor_invalidated -> on_reset (); from_start ())
;;

let names_unchanged selection =
  Dated_jsonl.directory_listing_unchanged selection.directories
;;

let same_days days selection =
  List.equal
    (fun a b -> String.equal a.date b.date && Float.equal a.starts_at b.starts_at)
    selection.days days
;;

let same_request store days selection =
  String.equal selection.base_dir (Dated_jsonl.base_dir store) && same_days days selection
;;

let unchanged ~days kept =
  match kept.selection with
  | None -> false
  | Some selection ->
    same_days days selection
    && names_unchanged selection
    && Array.for_all
         (fun (file : _ file) -> Dated_jsonl.append_cursor_unchanged file.cursor)
         kept.files
;;

let selected_files store ~refresh days =
  let dates = List.map (fun day -> day.date) days in
  Dated_jsonl.observe_day_file_paths store ~refresh ~dates
;;

let previous_files = function
  | [||] -> (fun _ -> None)
  | [| file |] -> (fun path -> if String.equal path file.path then Some file else None)
  | kept ->
    let index = Hashtbl.create (Array.length kept) in
    Array.iter (fun file -> Hashtbl.replace index file.path file) kept;
    Hashtbl.find_opt index
;;

let read_selection store ~days ~init ~f kept =
  let open Result.Syntax in
  let previous = previous_files kept.files in
  let rec over_files (day : day) acc = function
    | [] -> Ok acc
    | path :: rest ->
      let* cursor, value = read_file ~init ~f ~on_reset:ignore ~previous:(previous path) path in
      over_files day ({ path; day; cursor; value } :: acc) rest
  in
  let rec over_days acc = function
    | [] -> Ok (Array.of_list (List.rev acc))
    | (day, paths) :: rest ->
      let* acc = over_files day acc paths in
      over_days acc rest
  in
  let* paths, _ = selected_files store ~refresh:false days in
  over_days [] (List.combine days paths)
;;

let capture_selection store ~days files =
  let open Result.Syntax in
  let* after, directories = selected_files store ~refresh:true days in
  let base_dir = Dated_jsonl.base_dir store in
  let rec matches index = function
    | [] -> index = Array.length files
    | path :: rest ->
      index < Array.length files
      && String.equal files.(index).path path
      && matches (index + 1) rest
  in
  if matches 0 (List.concat after)
  then Ok { base_dir; days; directories }
  else
    (* The listing succeeded. A changed membership requires a fresh selection. *)
    Error
      (Dated_jsonl.Io_error
         { operation = Dated_jsonl.Check_selection
         ; path = base_dir
         ; detail = "selected day files changed during incremental read"
         })
;;

(* Verify names and file identities before publishing any new cursors.
   A failed observation never retries a callback. *)
let publish store ~days selection files =
  let open Result.Syntax in
  let* current =
    match selection with
    | Some known when names_unchanged known -> Ok known
    | Some _ | None -> capture_selection store ~days files
  in
  let rec check i =
    if i = Array.length files then Ok { selection = Some current; files }
    else
      let* () = Dated_jsonl.check_append_cursor files.(i).cursor in
      check (i + 1)
  in
  check 0
;;

(* Scan each prior cursor once. Only copy the index on the first changed
   file, keeping earlier snapshots intact even if a later callback fails.
   A reset can be a rotation, so it forces a new membership check. *)
let extend store ~days ~init ~f kept selection =
  let open Result.Syntax in
  let reusable = ref (Some selection) in
  let on_reset () = reusable := None in
  let rec loop i files =
    if i = Array.length files then
      if files == kept.files then Ok kept
      else publish store ~days !reusable files
    else
      let file = files.(i) in
      if Dated_jsonl.append_cursor_unchanged file.cursor then loop (i + 1) files
      else
        let* cursor, value = read_file ~init ~f ~on_reset ~previous:(Some file) file.path in
        let next = if files == kept.files then Array.copy files else files in
        next.(i) <- { file with cursor; value };
        loop (i + 1) next
  in
  loop 0 kept.files
;;

let refresh store ~days ~init ~f kept =
  let open Result.Syntax in
  match kept.selection with
  | Some selection when same_request store days selection && names_unchanged selection ->
    extend store ~days ~init ~f kept selection
  | Some _ | None ->
    let* files = read_selection store ~days ~init ~f kept in
    publish store ~days None files
;;

let same_values left right =
  Array.length left.files = Array.length right.files
  && Array.for_all2
       (fun (a : _ file) (b : _ file) ->
          a.value == b.value && Float.equal a.day.starts_at b.day.starts_at)
       left.files
       right.files
;;

let fold kept ~init ~f =
  Array.fold_left (fun acc (file : _ file) -> f acc file.day file.value) init kept.files
;;
