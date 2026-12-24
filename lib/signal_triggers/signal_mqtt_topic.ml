let ( let* ) = Result.bind
let max_string = 0xFFFF
let nul = '\000'
let level_separator = '/'

(* The wildcards a filter may hold and a topic name may not (4.7.1). *)
let multi_level = '#'
let single_level = '+'
let is_only wildcard word = String.length word = 1 && Char.equal word.[0] wildcard

(* Topics that start with it are the broker's own ($SYS). *)
let system_prefix = "$"

module Laws = Signal_topic_laws

type filter = { text : string; asks : string Laws.filter }
type filter_error = Empty_or_nul | Bad_hash | Bad_plus | Filter_not_utf8 | Filter_too_long

(* Level by level, [#] checked before [+]. *)
let asks_of text =
  let words = String.split_on_char level_separator text in
  let last = List.length words - 1 in
  let rec go index levels = function
    | [] -> Ok { Laws.levels = List.rev levels; below = false }
    | word :: rest ->
      if String.contains word multi_level then
        if is_only multi_level word && index = last then Ok { Laws.levels = List.rev levels; below = true } else Error Bad_hash
      else if String.contains word single_level then
        if is_only single_level word then go (index + 1) (Laws.Any :: levels) rest else Error Bad_plus
      else go (index + 1) (Laws.Word word :: levels) rest in
  go 0 [] words

let filter text =
  if String.length text = 0 || String.contains text nul then Error Empty_or_nul
  else
    let* asks = asks_of text in
    if not (String.is_valid_utf_8 text) then Error Filter_not_utf8
    else if String.length text > max_string then Error Filter_too_long
    else Ok { text; asks }

let text filter = filter.text

let is_name topic =
  String.length topic > 0
  && not (String.contains topic nul || String.contains topic single_level || String.contains topic multi_level)

let wanted filters topic =
  is_name topic
  && Laws.wanted String.equal
       (List.map (fun filter -> filter.asks) filters)
       { Laws.words = String.split_on_char level_separator topic;
         brokers_own = String.starts_with ~prefix:system_prefix topic }
