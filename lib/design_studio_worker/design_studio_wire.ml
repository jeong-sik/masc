module Shape = Argument_shape

type kind = Greeting | Reading | Fetching | Drawing
type 'a question = { kind : kind; asks : (string * Yojson.Safe.t) list; answered : 'a Shape.t }

let question kind ask fields answered = { kind; asks = ("ask", `String ask) :: fields; answered }
let kind question = question.kind
let text question = Yojson.Safe.to_string (`Assoc question.asks)
let line ~id question = Yojson.Safe.to_string (`Assoc (("id", `Int id) :: question.asks))

(* -- Answers. -- *)

type why =
  | Bad_question
  | Unreadable
  | Not_applied
  | Unsettled
  | No_browser
  | Browser_ended
  | Too_heavy
  | No_place
  | Bytes_differ
  | Fault

type no = { why : why; say : string list }

let no = Shape.(closed (
    let+ why = need "why" (one_of [
        "bad_question", Bad_question; "unreadable", Unreadable; "not_applied", Not_applied; "unsettled", Unsettled;
        "no_browser", No_browser; "browser_ended", Browser_ended; "too_heavy", Too_heavy; "no_place", No_place;
        "bytes_differ", Bytes_differ; "fault", Fault ])
    and+ say = need "say" (many any_text) in
    { why; say }))

let refusal = Shape.read no "a refusal"

let answer line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error why -> Error why
  | `Assoc fields ->
    (match List.assoc_opt "id" fields, List.assoc_opt "ok" fields, List.assoc_opt "no" fields with
     | Some (`Int id), Some answer, None -> Ok (id, Ok answer)
     | Some (`Int id), None, Some refusal -> Ok (id, Error refusal)
     | (Some _ | None), (Some _ | None), (Some _ | None) -> Error "it is neither an answer nor a refusal")
  | _ -> Error "it is not an object"

let read question answer = Shape.read question.answered "an answer" answer
