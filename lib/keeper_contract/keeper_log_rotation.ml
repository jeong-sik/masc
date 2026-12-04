let backup_number ~basename name =
  let prefix = basename ^ "." in
  if String.starts_with ~prefix name then
    let suffix = String.sub name (String.length prefix)
      (String.length name - String.length prefix) in
    match int_of_string_opt suffix with
    | Some number when number > 0 && String.equal suffix (string_of_int number) ->
      Some number
    | Some _ | None -> None
  else None

let jsonl_suffix = ".jsonl"

let is_current_jsonl name =
  String.ends_with ~suffix:jsonl_suffix name
  && not (String.equal name jsonl_suffix)
  && String.equal (Filename.basename name) name

type segment =
  { filename : string
  ; current_filename : string
  ; backup : int option
  }

let jsonl_segment filename =
  if is_current_jsonl filename then Some { filename; current_filename = filename; backup = None }
  else
    let current_filename = Filename.remove_extension filename in
    if is_current_jsonl current_filename then
      Option.map (fun n -> { filename; current_filename; backup = Some n })
        (backup_number ~basename:current_filename filename)
    else None

let compare_oldest_first left right =
  match String.compare left.current_filename right.current_filename with
  | 0 ->
    (* The writer renames the current file to .1 and each backup to .(n+1). *)
    Option.compare Int.compare right.backup left.backup
  | order -> order
