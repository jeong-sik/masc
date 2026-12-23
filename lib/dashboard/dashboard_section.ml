type t = { title : string; content : string list; empty_msg : string }

let row_prefix = "\n  "
let row_bytes line = String.length row_prefix + String.length line

let frame ~min_border_length title =
  let header = Printf.sprintf "== %s ==" title in
  let width = max min_border_length (String.length header + 4) in
  header ^ String.make (width - String.length header) '=', "\n" ^ String.make width '-'

let render (top, bottom) ~empty_msg rows =
  let lines = match rows with [] -> [empty_msg] | _ -> rows in
  String.concat row_prefix (top :: lines) ^ bottom

let format ~min_border_length { title; content; empty_msg } =
  render (frame ~min_border_length title) ~empty_msg content

let task_section = { title = "Tasks"; content = []; empty_msg = "(no tasks)" }

let fit ?max_rows ?room ~pending_more rows =
  let pending = max 0 pending_more in
  let pending_line =
    if pending = 0 then None else Some (Printf.sprintf "   ... +%d more pending" pending)
  in
  let all () =
    match pending_line with None -> rows | Some line -> rows @ [line]
  in
  match max_rows, room with
  | None, None -> all ()
  | _ ->
      let limit = Option.fold ~none:max_int ~some:(max 0) max_rows in
      let budget = Option.value room ~default:max_int in
      let length = List.length rows in
      let bytes = List.fold_left (fun n line -> n + row_bytes line) 0 rows in
      let tail = Option.fold ~none:0 ~some:row_bytes pending_line in
      if length = 0 || (length <= limit && bytes + tail <= budget) then all ()
      else
        (* Test the full view first. Its pending marker can be shorter
           than the omission marker for a prefix. Each retreat removes
           one row without rebuilding the text of any other section. *)
        let rec retreat shown bytes = function
          | [] -> all ()
          | row :: rest ->
              let shown = shown - 1 and bytes = bytes - row_bytes row in
              if shown > 0 && (shown > limit || bytes > budget) then retreat shown bytes rest
              else
                let omitted = Int64.add (Int64.of_int pending) (Int64.of_int (length - shown)) in
                let notice = Printf.sprintf "   ... +%Ld more not shown" omitted in
                if shown = 0 || bytes + row_bytes notice <= budget
                then List.rev_append rest [notice]
                else retreat shown bytes rest
        in
        retreat length bytes (List.rev rows)

let tasks ?max_rows ~pending_more rows =
  { task_section with content = fit ?max_rows ~pending_more rows }

let render_with_tasks ~min_border_length ?max_bytes ?(empty_tasks = task_section.empty_msg)
    ~before ~after ~pending_more rows =
  let top, bottom = frame ~min_border_length task_section.title in
  let first = String.concat "\n\n" (before @ [top]) in
  let last = String.concat "\n\n" (bottom :: after) in
  let room =
    Option.map (fun limit -> max 0 limit - String.length first - String.length last) max_bytes
  in
  render (first, last) ~empty_msg:empty_tasks (fit ?room ~pending_more rows)
