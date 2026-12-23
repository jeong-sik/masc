let named name =
  let wanted = String.lowercase_ascii name in
  fun (key, value) ->
    if String.equal (String.lowercase_ascii key) wanted then Some value else None

let values name fields = List.filter_map (named name) fields
let value name fields = List.find_map (named name) fields

let is_token text =
  (not (String.equal text ""))
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
         | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~' -> true
         | _ -> false)
       text

let media_type_name_max_length = 127

let is_media_type_name name =
  let length = String.length name in
  length > 0
  && length <= media_type_name_max_length
  && Char.Ascii.is_alphanum name.[0]
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
         | '!' | '#' | '$' | '&' | '-' | '^' | '_' | '.' | '+' -> true
         | _ -> false)
       name
