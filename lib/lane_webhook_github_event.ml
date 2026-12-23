type t = string

let header = "x-github-event"

let restore value =
  if Http_field.is_token value then Ok value else Error "the GitHub event is not an HTTP token"

let of_headers headers =
  match Http_field.values header headers with
  | [ value ] -> restore (String.trim value)
  | [] -> Error "the delivery names no event in X-GitHub-Event"
  | _ :: _ :: _ -> Error "the delivery names more than one event in X-GitHub-Event"

let to_string value = value
