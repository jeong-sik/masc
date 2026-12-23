let ( let* ) = Result.bind

type line = Trpg_event.t list

module Lines = Addon_records.Log.Make (struct
  type t = line

  let name = function [] -> "a write of nothing" | event :: _ -> Trpg_event.name event
  let to_json line : Yojson.Safe.t = `Assoc [ "events", `List (List.map Trpg_event.to_json line) ]

  let of_json value =
    let* get = Trpg_json.exact value [ "events" ] "a line of the log" in
    let* line = Trpg_json.each (get "events") "events" (fun label event -> Trpg_event_reader.of_json event label) in
    match line with
    | [] -> Trpg_json.refuse "a line of the log holds at least one event"
    | _ :: _ -> Ok line

  let equal one other = Yojson.Safe.equal (to_json one) (to_json other)
end)

type t = Lines.t

let table_folder = "trpg-table"
let create = Lines.create_in
let path = Lines.path
let read = Lines.read
let confirm = Lines.confirm
let append ?writes log line = Lines.append ?writes log [ line ]
let unreadable = Lines.unreadable
