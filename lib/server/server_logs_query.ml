type t =
  { limit : int
  ; level_filter : string
  ; applied_level : Log.level
  ; min_level : int
  ; module_filter : string
  ; since_seq : int option
  ; before_seq : int option
  ; categories : Log.category_selector list option
  ; exclude_categories : Log.category_selector list option
  }

let default_limit = 200
let max_limit = 3000

(* A cursor below zero is no cursor. *)
let seq_param req key =
  Server_utils.int_param ~name:key (Server_utils.query_param req key)
  |> Result.map (function Some seq when seq >= 0 -> Some seq | Some _ | None -> None)
;;

let category_selectors_param req key =
  match Server_utils.query_param req key with
  | None -> Ok None
  | Some raw ->
    let rec read acc = function
      | [] -> Ok (match List.rev acc with [] -> None | selectors -> Some selectors)
      | name :: rest ->
        (match Log.category_selector_of_string_opt name with
         | Some selector -> read (selector :: acc) rest
         | None -> Error name)
    in
    raw
    |> String.split_on_char ','
    |> List.map String.trim
    |> List.filter (fun name -> name <> "")
    |> read []
;;

let invalid_category_json ~param name =
  `Assoc
    [ "error", `String "invalid_log_category"
    ; "message", `String "each name must be a log category or uncategorized"
    ; "param", `String param
    ; "value", `String name
    ]
;;

let numbers_of_request req =
  let open Result.Syntax in
  let* limit = Server_utils.int_query_param req "limit" ~default:default_limit in
  let* since_seq = seq_param req "since_seq" in
  let+ before_seq = seq_param req "before_seq" in
  limit |> max 1 |> min max_limit, since_seq, before_seq
;;

let of_request req =
  match numbers_of_request req with
  | Error message ->
    Error (`Assoc [ "error", `String "invalid_log_number"; "message", `String message ])
  | Ok (limit, since_seq, before_seq) ->
  let level_filter =
    match Server_utils.query_param req "level" with
    | Some v -> v
    | None -> "DEBUG"
  in
  match Log.level_of_string_opt level_filter with
  | None ->
    Error
      (`Assoc
        [ "error", `String "invalid_log_level"
        ; "message", `String "level must be one of debug, info, warn, warning, error"
        ; "level", `String level_filter
        ])
  | Some applied_level ->
    (match
       ( category_selectors_param req "category"
       , category_selectors_param req "exclude_category" )
     with
     | Error name, _ -> Error (invalid_category_json ~param:"category" name)
     | Ok _, Error name -> Error (invalid_category_json ~param:"exclude_category" name)
     | Ok categories, Ok exclude_categories ->
       Ok
         { limit
         ; level_filter
         ; applied_level
         ; min_level = Log.level_to_int applied_level
         ; module_filter = Option.value ~default:"" (Server_utils.query_param req "module")
         ; since_seq
         ; before_seq
         ; categories
         ; exclude_categories
         })
;;

let read t =
  Log.Ring.recent ~limit:t.limit ~min_level:t.min_level ~module_filter:t.module_filter
    ?since_seq:t.since_seq ?before_seq:t.before_seq ?categories:t.categories
    ?exclude_categories:t.exclude_categories ()
;;

let installation_param req =
  match Server_utils.query_param req "installation" with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | installation -> Some installation)
;;

(* A worker row names its installation in [details.installation_id] (#56665). *)
let row_installation (entry : Log.Ring.entry) =
  match entry.details with
  | `Assoc fields ->
    (match List.assoc_opt "installation_id" fields with
     | Some (`String installation) -> Some installation
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let fold_file_lines path ~init ~f =
  if not (Sys.file_exists path)
  then Ok init
  else (
    match open_in_bin path with
    | exception Sys_error message -> Error message
    | channel ->
      let rec go acc line_no =
        match input_line channel with
        | exception End_of_file -> Ok acc
        | exception Sys_error message -> Error (Printf.sprintf "%s: %s" path message)
        | line ->
          (match f acc ~line_no line with
           | Ok acc -> go acc (line_no + 1)
           | Error _ as error -> error)
      in
      Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () -> go init 1))
;;

type installation_rows =
  { entries : Log.Ring.entry list
  ; unreadable_rows : int
  }

let installation_conflicts t =
  List.filter_map Fun.id
    [ (if String.equal t.module_filter "" then None else Some "module")
    ; Option.map (fun _ -> "category") t.categories
    ; Option.map (fun _ -> "exclude_category") t.exclude_categories
    ; Option.map (fun _ -> "since_seq") t.since_seq
    ; Option.map (fun _ -> "before_seq") t.before_seq
    ]
;;

let read_installation_rows ~logs_dir ~now ~installation ~limit ~min_level =
  let open Result.Syntax in
  (* The sink writes [details] with the same compact encoder, so a row of
     this installation always carries [needle]; the decoded field decides. *)
  let needle = "\"installation_id\":" ^ Yojson.Safe.to_string (`String installation) in
  let kept = Queue.create () in
  let unreadable = ref 0 in
  let read_day path =
    fold_file_lines path ~init:() ~f:(fun () ~line_no line ->
      if not (String_util.contains_substring line needle)
      then Ok ()
      else (
        match Yojson.Safe.from_string line with
        | exception Yojson.Json_error _ ->
          (* A torn row: the sink keeps what a crash or a partial write cut,
             and the boot loader skips such rows. Counted in the answer. *)
          incr unreadable;
          Ok ()
        | json ->
          (match Log.Ring.entry_of_json json with
           | exception Log.Ring.Entry_decode_error message ->
             Error (Printf.sprintf "%s line %d: %s" path line_no message)
           | entry ->
             if Option.equal String.equal (row_installation entry) (Some installation)
                && Log.level_to_int entry.level >= min_level
             then (
               Queue.add entry kept;
               if Queue.length kept > limit then ignore (Queue.pop kept));
             Ok ())))
  in
  let day offset = Log.Ring.log_file_path logs_dir (Log.format_utc_date_of (now -. offset)) in
  let* () = read_day (day 86_400.) in
  let* () = read_day (day 0.) in
  Ok { entries = List.rev (List.of_seq (Queue.to_seq kept)); unreadable_rows = !unreadable }
;;

let to_json ?installation ~config t ~ring_bounds entries =
  Server_dashboard_logs_json.build ?installation ~config ~limit:t.limit ~level_filter:t.level_filter
    ~applied_level:t.applied_level ~min_level:t.min_level ~module_filter:t.module_filter
    ~since_seq:t.since_seq ~before_seq:t.before_seq ~categories:t.categories
    ~exclude_categories:t.exclude_categories ~ring_bounds entries
;;
