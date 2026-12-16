type t = string

let header = "x-github-event"

(* RFC 9110 §5.6.2 token: the characters a header may use for a name with no
   quoting. GitHub's names are lowercase words joined by underscores; masc's
   own deliveries name masc.patchbay. *)
let is_token value =
  value <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
         | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~' ->
             true
         | _ -> false)
       value

let restore value =
  if is_token value then Ok value else Error "the GitHub event is not an HTTP token"

let of_headers headers =
  match
    List.filter_map
      (fun (name, value) ->
        if String.equal (String.lowercase_ascii name) header then Some (String.trim value) else None)
      headers
  with
  | [ value ] -> restore value
  | [] -> Error "the delivery names no event in X-GitHub-Event"
  | _ :: _ :: _ -> Error "the delivery names more than one event in X-GitHub-Event"

let to_string value = value
