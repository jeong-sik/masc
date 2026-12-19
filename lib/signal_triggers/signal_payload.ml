type t = { kind : Signal_kind.t; fields : (string * Yojson.Safe.t) list; observed_at : Signal_time.t; text : string }

let make kind fields ~observed_at =
  let value =
    `Assoc
      ((("trigger_kind", `String (Signal_kind.to_string kind)) :: fields)
       @ [ ("observed_at", `Float (Signal_time.seconds observed_at)) ]) in
  Result.map (fun text -> { kind; fields; observed_at; text }) (Signal_json.to_string value)

let kind payload = payload.kind
let fields payload = payload.fields
let observed_at payload = payload.observed_at
let text payload = payload.text
