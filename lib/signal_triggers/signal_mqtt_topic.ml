let ( let* ) = Result.bind
let max_string = 0xFFFF
let nul = '\000'
let level_separator = '/'

(* The wildcards a filter may hold and a topic name may not (4.7.1). *)
let multi_level = '#'
let single_level = '+'
let is_only wildcard word = String.length word = 1 && Char.equal word.[0] wildcard

(* Topics that start with it are the broker's own ($SYS): a filter that
   starts with a wildcard does not match them (4.7.2). *)
let system_prefix = "$"

type level = Exact of string | Plus | Hash
type filter = { text : string; levels : level list }
type filter_error = Empty_or_nul | Bad_hash | Bad_plus | Filter_not_utf8 | Filter_too_long

(* Level by level, [#] checked before [+], as validate_mqtt_topic_filter. *)
let levels_of text =
  let words = String.split_on_char level_separator text in
  let last = List.length words - 1 in
  let rec go index levels = function
    | [] -> Ok (List.rev levels)
    | word :: rest ->
      if String.contains word multi_level then
        if is_only multi_level word && index = last then go (index + 1) (Hash :: levels) rest else Error Bad_hash
      else if String.contains word single_level then
        if is_only single_level word then go (index + 1) (Plus :: levels) rest else Error Bad_plus
      else go (index + 1) (Exact word :: levels) rest in
  go 0 [] words

let filter text =
  if String.length text = 0 || String.contains text nul then Error Empty_or_nul
  else
    let* levels = levels_of text in
    if not (String.is_valid_utf_8 text) then Error Filter_not_utf8
    else if String.length text > max_string then Error Filter_too_long
    else Ok { text; levels }

let text filter = filter.text

let is_name topic =
  String.length topic > 0
  && not (String.contains topic nul || String.contains topic single_level || String.contains topic multi_level)

let starts_with_wildcard filter = match filter.levels with (Plus | Hash) :: _ -> true | Exact _ :: _ | [] -> false

let matches filter topic =
  let rec go levels words =
    match (levels, words) with
    | Hash :: _, (_ :: _ | []) -> true
    | (Plus | Exact _) :: _, [] -> false
    | Plus :: levels, _ :: words -> go levels words
    | Exact level :: levels, word :: words -> String.equal level word && go levels words
    | [], rest -> List.is_empty rest in
  is_name topic
  && (not (String.starts_with ~prefix:system_prefix topic && starts_with_wildcard filter))
  && go filter.levels (String.split_on_char level_separator topic)
