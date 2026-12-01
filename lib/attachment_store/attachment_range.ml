(* One byte range of an attachment request. See attachment_range.mli. *)

type t =
  | From of int
  | Between of
      { first : int
      ; last : int
      }
  | Suffix of int

let unit_prefix = "bytes="

(* [int_of_string_opt] alone also reads signs, underscores and base prefixes. *)
let ascii_digits text =
  if (not (String.equal text ""))
     && String.for_all
          (function
            | '0' .. '9' -> true
            | _ -> false)
          text
  then int_of_string_opt text
  else None
;;

let of_ends first last =
  match String.trim first, String.trim last with
  | "", "" -> None
  | "", length ->
    (match ascii_digits length with
     | Some length when length > 0 -> Some (Suffix length)
     | Some _ | None -> None)
  | first, "" -> Option.map (fun first -> From first) (ascii_digits first)
  | first, last ->
    (match ascii_digits first, ascii_digits last with
     | Some first, Some last when last >= first -> Some (Between { first; last })
     | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)
;;

let of_header value =
  let value = String.trim value in
  if not (String.starts_with ~prefix:unit_prefix (String.lowercase_ascii value))
  then None
  else (
    let prefix_length = String.length unit_prefix in
    let spec =
      String.sub value prefix_length (String.length value - prefix_length)
    in
    if String.contains spec ','
    then None
    else (
      match String.split_on_char '-' spec with
      | [ first; last ] -> of_ends first last
      | [] | [ _ ] | _ :: _ :: _ :: _ -> None))
;;

let to_header = function
  | From first -> Printf.sprintf "%s%d-" unit_prefix first
  | Between { first; last } -> Printf.sprintf "%s%d-%d" unit_prefix first last
  | Suffix length -> Printf.sprintf "%s-%d" unit_prefix length
;;

type resolved =
  | Satisfiable of
      { start_pos : int
      ; end_pos : int
      }
  | Unsatisfiable

let resolve ~total range =
  let from first last =
    if first < total
    then Satisfiable { start_pos = first; end_pos = Int.min last (total - 1) }
    else Unsatisfiable
  in
  if total <= 0
  then Unsatisfiable
  else (
    match range with
    | From first -> from first (total - 1)
    | Between { first; last } -> from first last
    | Suffix length -> from (Int.max 0 (total - length)) (total - 1))
;;
