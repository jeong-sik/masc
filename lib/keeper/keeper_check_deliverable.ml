type error =
  | No_files
  | Duplicate_path of string
  | Path_too_long of string
  | Too_large of { cap : int }

let error_to_string = function
  | No_files -> "check_deliverable_empty: name at least one file"
  | Duplicate_path path -> Printf.sprintf "check_deliverable_duplicate_path: %s is named twice" path
  | Path_too_long path ->
    Printf.sprintf
      "check_deliverable_path_too_long: %s does not fit a tar header (100 bytes, or 155 before a / and 100 after)"
      path
  | Too_large { cap } ->
    Printf.sprintf "check_deliverable_too_large: the files come to more than %d bytes" cap
;;

(* The same reason as the ceiling on one text evidence file: the whole archive
   is one string in memory while it is packed, stored and sent. *)
let max_bytes = Workspace_verification_store.text_artifact_max_bytes

let block = 512
let name_field = 100
let prefix_field = 155

let padding size =
  match size mod block with
  | 0 -> 0
  | rest -> block - rest
;;

(* [name] and [prefix] as the header stores them: the whole path in [name]
   when it fits, otherwise split at the last [/] that leaves both parts in
   their fields. *)
let split_path path =
  let length = String.length path in
  if length <= name_field
  then Some ("", path)
  else (
    let rec at index =
      if index < 0
      then None
      else if Char.equal path.[index] '/'
              && index <= prefix_field
              && length - index - 1 <= name_field
              && length - index - 1 > 0
      then Some (String.sub path 0 index, String.sub path (index + 1) (length - index - 1))
      else at (index - 1)
    in
    at (min (length - 1) prefix_field))
;;

let octal ~width value = Printf.sprintf "%0*o\000" (width - 1) value

let header ~prefix ~name ~size =
  let bytes = Bytes.make block '\000' in
  let put offset text = Bytes.blit_string text 0 bytes offset (String.length text) in
  put 0 name;
  put 100 (octal ~width:8 0o644);
  put 108 (octal ~width:8 0);
  put 116 (octal ~width:8 0);
  put 124 (octal ~width:12 size);
  put 136 (octal ~width:12 0);
  put 148 (String.make 8 ' ');
  put 156 "0";
  put 257 "ustar\000";
  put 263 "00";
  put 345 prefix;
  let sum = ref 0 in
  Bytes.iter (fun c -> sum := !sum + Char.code c) bytes;
  put 148 (Printf.sprintf "%06o\000 " !sum);
  Bytes.unsafe_to_string bytes
;;

let pack files =
  let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) files in
  let rec duplicate = function
    | (a, _) :: ((b, _) :: _ as rest) ->
      if String.equal a b then Some a else duplicate rest
    | [ _ ] | [] -> None
  in
  let entry_bytes (_, content) =
    let size = String.length content in
    block + size + padding size
  in
  match sorted, duplicate sorted with
  | [], _ -> Error No_files
  | _ :: _, Some path -> Error (Duplicate_path path)
  | _ :: _, None ->
    let total = List.fold_left (fun sum file -> sum + entry_bytes file) (2 * block) sorted in
    if total > max_bytes
    then Error (Too_large { cap = max_bytes })
    else (
      let buffer = Buffer.create total in
      let rec add = function
        | [] ->
          Buffer.add_string buffer (String.make (2 * block) '\000');
          Ok (Buffer.contents buffer)
        | (path, content) :: rest ->
          (match split_path path with
           | None -> Error (Path_too_long path)
           | Some (prefix, name) ->
             let size = String.length content in
             Buffer.add_string buffer (header ~prefix ~name ~size);
             Buffer.add_string buffer content;
             Buffer.add_string buffer (String.make (padding size) '\000');
             add rest)
      in
      add sorted)
;;
