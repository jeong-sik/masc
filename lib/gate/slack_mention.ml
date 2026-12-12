type piece =
  | Text of string
  | User_mention of
      { user_id : string
      ; label : string option
      ; raw : string
      }

let is_id_char c = (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

(* A mention starting at [i] ("<@" then U or W): the piece and the index just
   past it, or [None] when the escape does not close as a mention. *)
let mention_at text i =
  let len = String.length text in
  let id_start = i + 2 in
  let id_end = ref id_start in
  while !id_end < len && is_id_char text.[!id_end] do incr id_end done;
  let id_end = !id_end in
  let user_id = String.sub text id_start (id_end - id_start) in
  if id_end < len && text.[id_end] = '>' && String.length user_id >= 2 then
    Some (User_mention { user_id; label = None; raw = String.sub text i (id_end + 1 - i) }, id_end + 1)
  else if id_end < len && text.[id_end] = '|' then
    match String.index_from_opt text id_end '>' with
    | Some close ->
      let label = String.sub text (id_end + 1) (close - id_end - 1) in
      if String.equal (String.trim label) "" then None
      else
        Some
          ( User_mention { user_id; label = Some label; raw = String.sub text i (close + 1 - i) }
          , close + 1 )
    | None -> None
  else None

let pieces text =
  let len = String.length text in
  let starts_mention i =
    i + 2 < len && text.[i] = '<' && text.[i + 1] = '@' && (text.[i + 2] = 'U' || text.[i + 2] = 'W')
  in
  (* [run_start] is where the current plain run began. *)
  let flush run_start i acc =
    if i > run_start then Text (String.sub text run_start (i - run_start)) :: acc else acc
  in
  let rec loop run_start i acc =
    if i >= len then List.rev (flush run_start i acc)
    else if starts_mention i then
      match mention_at text i with
      | Some (mention, next) -> loop next next (mention :: flush run_start i acc)
      | None -> loop run_start (i + 1) acc
    else loop run_start (i + 1) acc
  in
  loop 0 0 []

let user_ids text =
  List.fold_left
    (fun acc piece ->
      match piece with
      | User_mention { user_id; _ } when not (List.mem user_id acc) -> user_id :: acc
      | User_mention _ | Text _ -> acc)
    [] (pieces text)
  |> List.rev
