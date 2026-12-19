module Event = Operator_quiz_event

let folder = "operator-quiz"

module Lines = Addon_records.Log.Make (Event)

type t = Lines.t

let create state = Lines.create (Filename.concat state folder)
let path = Lines.path
let read = Lines.read
let append = Lines.append
let unreadable = Lines.unreadable

type kept = Pages | Requests

let kept_name = function Pages -> "pages" | Requests -> "requests"
let blobs state kept = Addon_records.Blobs.create (Filename.concat (Filename.concat state folder) (kept_name kept))
