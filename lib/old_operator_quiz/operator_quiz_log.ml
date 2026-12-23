let folder = "operator-quiz"

module Lines = Addon_records.Log.Make (struct
  include Operator_quiz_event

  let of_json = Operator_quiz_event_reader.of_json
end)

type t = Lines.t

let create state = Lines.create (Filename.concat state folder)
let path = Lines.path
let read = Lines.read
let confirm = Lines.confirm
let append = Lines.append
let unreadable = Lines.unreadable

type kept = Pages | Requests

let kept_name = function Pages -> "pages" | Requests -> "requests"
let blobs state kept = Addon_records.Blobs.create (Filename.concat (Filename.concat state folder) (kept_name kept))
