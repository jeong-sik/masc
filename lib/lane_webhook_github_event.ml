type t = Pull_request | Other of string

let header = "x-github-event"

let restore = function
  | "pull_request" -> Ok Pull_request
  | value when Http_field.is_token value -> Ok (Other value)
  | _ -> Error "the GitHub event is not an HTTP token"

let of_headers headers =
  match Http_field.values header headers with
  | [ value ] -> restore (String.trim value)
  | [] -> Error "the delivery names no event in X-GitHub-Event"
  | _ :: _ :: _ -> Error "the delivery names more than one event in X-GitHub-Event"

let to_string = function Pull_request -> "pull_request" | Other value -> value
