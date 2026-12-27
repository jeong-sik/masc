(* The part of radio-store-driver that addons/tests/test_radio_listeners_in_ocaml.py
   asks. The id of a request is random, so the one who makes it also says under
   which name both sides keep it. *)

module Database = Radio_store.Database
module Db = Addon_database
module Laws = Radio_requests_laws
module Piece = Radio_store.Piece
module Reactions = Radio_store.Reactions
module Requests = Radio_store.Requests

open Result.Syntax
let instant_or_nothing = Radio_shift_requests.instant_or_nothing
let nothing = Radio_shift_requests.nothing
let or_nothing = Radio_shift_requests.or_nothing
let or_null = Radio_shift_requests.or_null
let texts = Radio_signal_requests.texts
let written = Radio_shift_requests.written
let yes answer = Result.map (fun answer -> `Bool answer) answer

let request ({ id; request; listener; query; note; handled_by; created_at; updated_at } : Requests.kept) =
  `Assoc
    [ "id", written id; "channel", written request.rq_channel; "song", or_null written request.rq_song;
      "state", written (Requests.state_to_string request.rq_state); "reply", or_null written request.rq_reply;
      "listener", written listener; "query", written query; "note", written note; "by", or_null written handled_by;
      "created", `Float created_at; "updated", `Float updated_at ]

let read (kept : Requests.kept) =
  `List [ written kept.id; or_null written (if kept.request.rq_coming then kept.request.rq_reply else None) ]

let state name = Option.to_result (Requests.state_of_string name) ~none:(name ^ " is no state")

let settlement = function
  | "replied" -> Ok Laws.Answered_in_words
  | "dismissed" -> Ok Laws.Turned_down
  | name -> Error (name ^ " is no settlement")

let kind name =
  Option.to_result (List.find_opt (fun kind -> String.equal (Reactions.kind_to_string kind) name) Reactions.kinds)
    ~none:(name ^ " is no reaction")

let piece db id = Result.bind (Piece.find db id) (Option.to_result ~none:"no such piece")

let named db name add =
  let* added = add db in
  match added with
  | Requests.Full -> Error Requests.full_message
  | Requests.Repeated _ | Requests.Submission_mismatch | Requests.Closed ->
    Error "expected a new request without a receipt"
  | Requests.Added kept ->
    let* (_ : int) =
      Database.change db "UPDATE listener_requests SET id = ? WHERE id = ?" [ Db.text name; Db.text kept.id ] in
    Ok (request { kept with id = name })

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "request"; `String name; `String channel; `String listener; `String query; `String note; song;
            `Float at ] ->
    let* song = or_nothing song in
    Database.transaction db (fun db ->
        named db name (fun db -> Requests.add db ~channel ~listener ~query ~note ?song ~accepting:true ~at ()))
  | `List [ `String "find request"; `String id ] -> Result.map (or_null request) (Requests.find db id)
  | `List [ `String "unanswered"; channel; since ] ->
    let* channel = or_nothing channel in
    let* since = instant_or_nothing since in
    Result.map (fun there -> `Int (List.length there)) (Requests.unanswered db ?channel ?since ())
  | `List [ `String "hold airtime"; `String channel; since ] ->
    let* since = instant_or_nothing since in
    yes (Requests.hold_airtime db ~channel ?since ())
  | `List [ `String "songs asked for"; `String channel ] ->
    Result.map (fun songs -> `List (List.map written songs)) (Requests.songs db ~channel)
  | `List [ `String "carried"; `String channel; `String piece; `Bool songs_only ] ->
    yes (Requests.carried db ~channel ~piece ~songs_only)
  | `List [ `String "requests"; channel; wanted; since; `List prepared; `Int most ] ->
    let* channel = or_nothing channel in
    let* wanted = or_nothing wanted in
    let* state = Option.fold ~none:(Ok None) ~some:(fun name -> Result.map Option.some (state name)) wanted in
    let* since = instant_or_nothing since in
    let* prepared = texts prepared in
    Result.map (fun there -> `List (List.map read there))
      (Requests.inbox db ?channel ?state ?since ~prepared ~most ())
  | `List [ `String "check request"; `String id; `String channel; song ] ->
    let* song = or_nothing song in
    Result.map (fun (kept : Requests.kept) -> written kept.id) (Requests.check db id ~channel ?song ())
  | `List [ `String "attach"; `String id; `String reply ] ->
    let* reply = piece db reply in
    nothing (Database.transaction db (fun db -> Requests.attach db id reply))
  | `List [ `String "settle"; `String id; `String how; `String by; `Float at ] ->
    let* how = settlement how in
    yes (Database.transaction db (fun db -> Requests.settle db id how ~by ~at))
  | `List [ `String "aired"; `String id; `Float at ] ->
    let* piece = piece db id in
    nothing (Database.transaction db (fun db -> Requests.aired db piece ~at))
  | `List [ `String "react"; `String channel; `Int start; `String name ] ->
    let* kind = kind name in
    nothing (Database.transaction db (fun db -> Reactions.add db ~channel ~start kind))
  | `List [ `String "reactions"; `String channel; `Int start ] ->
    let* counts =
      Masc_result_list.map
        (fun kind ->
           Result.map (fun count -> Reactions.kind_to_string kind, `Int count)
             (Reactions.count db ~channel ~start kind)) Reactions.kinds in
    Ok (`Assoc counts)
  | request -> Radio_panel_requests.act db request
