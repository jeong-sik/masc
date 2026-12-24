(* The part of radio-store-driver that addons/tests/test_radio_news_in_ocaml.py
   asks. The id of a story is random, so the one who makes it also says under
   which name both sides keep it. *)

module Database = Radio_store.Database
module Db = Addon_database
module Laws = Radio_news_laws
module Story = Radio_store.Story
module Wire = Radio_store.Wire

let ( let* ) = Result.bind
let nothing = Radio_shift_requests.nothing
let or_nothing = Radio_shift_requests.or_nothing
let or_null = Radio_shift_requests.or_null
let texts = Radio_signal_requests.texts
let written = Radio_shift_requests.written
let yes = Radio_listener_requests.yes

let word write values name =
  Option.to_result (List.find_opt (fun value -> String.equal (write value) name) values) ~none:(name ^ " is no word")

let kind = word Story.kind_to_string Story.kinds
let state = word Story.state_to_string Story.states
let if_given read = Option.fold ~none:(Ok None) ~some:(fun name -> Result.map Option.some (read name))

let channel_feeds = function
  | channel, `List feeds -> Result.map (fun feeds -> channel, feeds) (texts feeds)
  | channel, (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) ->
    Error (channel ^ " needs its feeds")

let feeds = function
  | `Assoc channels -> Result.map Option.some (Masc_result_list.map channel_feeds channels)
  | `Null -> Ok None
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> Error "feeds of channels or nothing"

let names = function
  | `List names -> Result.map Option.some (texts names)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ -> Error "feeds or nothing"

let source ({ credit; url; published_at; verified_at } : Story.source) =
  `Assoc
    [ "feed", written credit.cr_source; "publisher", written credit.cr_publisher; "url", written url;
      "published", `Float published_at;
      "until", `Float (Radio_store.Instant.instant credit.cr_until);
      "verified", or_null (fun at -> `Float at) verified_at ]

let story (kept : Story.kept) =
  `Assoc
    [ "id", written kept.id; "channel", written kept.channel; "kind", written (Story.kind_to_string kept.kind);
      "author", written kept.author; "title", written kept.title; "body", written kept.body;
      "spoken", or_null written kept.spoken; "priority", `Int kept.priority;
      "state", written (Story.state_to_string kept.state); "by", or_null written kept.handled_by;
      "piece", or_null written kept.piece; "created", `Float kept.created_at; "updated", `Float kept.updated_at;
      "source", or_null source kept.source; "replaces", or_null written kept.replaces;
      "replaced by", or_null written kept.replaced_by ]

let until (source : Story.source) = `Float (Radio_store.Instant.instant source.credit.cr_until)

(* A lead as the desk sees it. *)
let lead (kept : Story.kept) =
  let credit (source : Story.source) = `List [ written source.credit.cr_publisher; until source ] in
  `List [ written kept.id; or_null credit kept.source ]

let leads there = `List (List.map lead there)

(* What the listeners see while a bulletin plays. *)
let credit_line (source : Story.source) =
  `List [ written source.credit.cr_publisher; written source.url; `Float source.published_at; until source;
          or_null (fun at -> `Float at) source.verified_at ]

let the_story db id = Result.bind (Story.find db id) (Option.to_result ~none:"no such story")

let copy = function
  | `List [ `String feed; `String publisher; `String title; `Float published_at; `Float expires_at ] ->
    Ok { Wire.feed; publisher; title; published_at; expires_at }
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "a copy of an article"

(* The queue is not in OCaml yet. These are its two ways to drop a bulletin. *)
let cancel at db piece =
  Result.map (ignore : int -> unit)
    (Database.change db "UPDATE segments SET status = 'cancelled', ends_at = ? WHERE id = ?"
       [ Db.real at; Db.text piece ])

let drop db piece =
  Result.map (ignore : int -> unit)
    (Database.change db "UPDATE segments SET status = 'cancelled' WHERE id = ? AND status = 'queued'"
       [ Db.text piece ])

(* Every row that names a story. They refer to each other, so the file checks them at the end. *)
let rename db id name =
  let* (_ : int) = Database.change db "PRAGMA defer_foreign_keys = ON" [] in
  Masc_result_list.iter
    (fun (table, column) ->
       Result.map (ignore : int -> unit)
         (Database.change db (Printf.sprintf "UPDATE %s SET %s = ? WHERE %s = ?" table column column)
            [ Db.text name; Db.text id ]))
    [ "newsroom_items", "id"; "news_sources", "item_id"; "news_feed_memberships", "item_id";
      "news_corrections", "superseded_by" ]

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "story"; `String name; `String channel; `String of_kind; `String author; `String title;
            `String body; spoken; `Int priority; `String as_; by; piece; `Float at ] ->
    let* kind = kind of_kind in
    let* state = state as_ in
    let* spoken = or_nothing spoken in
    let* by = or_nothing by in
    let* piece = or_nothing piece in
    let* kept =
      Database.transaction db (fun db ->
          let* kept = Story.add db ~channel ~kind ~author ~title ~body ?spoken ~priority ~state ?by ?piece ~at () in
          let* () = rename db kept.id name in
          the_story (Database.reading db) name) in
    Ok (story kept)
  | `List [ `String "find story"; `String id ] -> Result.map (or_null story) (Story.find db id)
  | `List [ `String "stories"; channel; of_kind; as_; `Int most; `Float at; taken ] ->
    let* channel = or_nothing channel in
    let* kind = Result.bind (or_nothing of_kind) (if_given kind) in
    let* state = Result.bind (or_nothing as_) (if_given state) in
    let* feeds = feeds taken in
    let* stories = Story.list db ?channel ?kind ?state ~at ~feeds () in
    Ok (`List (`Int (List.length stories) :: List.map story (List.filteri (fun index _ -> index < most) stories)))
  | `List [ `String "decide"; `String id; `String to_; `String by; piece; spoken; `Float at ] ->
    let* state = state to_ in
    let* piece = or_nothing piece in
    let* spoken = or_nothing spoken in
    yes (Database.transaction db (fun db -> Story.decide db id state ~by ?piece ?spoken ~at ()))
  | `List [ `String "read out"; `String id; `String words; `Float at ] ->
    nothing (Database.transaction db (fun db -> Story.read_out db id ~words ~at))
  | `List [ `String "story of"; `String piece ] ->
    let* kept = Story.on_piece db piece in
    let* heard = Story.heard_source db piece in
    Ok (`List [ or_null story kept; or_null credit_line heard ])
  | `List [ `String "edition"; `String id ] ->
    let* kept = the_story db id in
    let* edition = Story.edition kept in
    Ok (`List [ or_null written edition; or_null (fun at -> `Float at) (Story.deadline kept) ])
  | `List [ `String "airs"; `String piece; `Float at ] ->
    nothing (Database.transaction db (fun db -> Story.airs db ~piece ~at))
  | `List [ `String "expire bulletin"; `String piece; `Float at ] ->
    nothing (Database.transaction db (fun db -> Story.expire db ~cancel:(cancel at) ~piece ~at))
  | `List [ `String "recommend"; `String id; editor; `Float at; `Float from; `Float until ] ->
    let* editor = or_nothing editor in
    let* kept = the_story db id in
    nothing (Database.transaction db (fun db -> Story.recommend db kept ~editor ~at ~from ~until))
  | `List [ `String "recommended"; `String channel; editor; `Float at ] ->
    let* editor = or_nothing editor in
    let* picks = Story.recommended db ~channel ~editor ~at in
    let pick (one : Story.pick) =
      `List [ written one.story; written one.edition; or_null written one.pick.pk_editor; `Float one.checked_at;
              `Float one.from; `Float one.until ] in
    Ok (`List (List.map pick picks))
  | `List [ `String "copies"; `String name; `String channel; `String url; `List copies; `Float at; `Bool on_air;
            `Bool complete ] ->
    let* copies = Masc_result_list.map copy copies in
    Database.transaction db (fun db ->
        let withdrawn = ref [] in
        let withdraw _ story = withdrawn := story :: !withdrawn; Ok () in
        let* { fresh; disputed } =
          Wire.take db ~channel ~url copies ~at ~on_air ~complete ~cancel:(cancel at) ~withdraw in
        let* () = Option.fold fresh ~none:(Ok ()) ~some:(fun id -> rename db id name) in
        Ok (`List [ `Bool (Option.is_some fresh); `Bool disputed; `List (List.map written !withdrawn) ]))
  | `List [ `String "follow"; `Assoc channels; `Float at ] ->
    let* feeds = Masc_result_list.map channel_feeds channels in
    nothing (Database.transaction db (fun db -> Wire.follow db feeds ~at ~cancel:(cancel at)))
  | `List [ `String "retire"; taken; `Float at ] ->
    let* feeds = feeds taken in
    nothing (Database.transaction db (fun db -> Wire.retire db feeds ~at ~cancel:drop))
  | `List [ `String "leads"; `String channel; `Float at; taken; `Int most ] ->
    let* names = names taken in
    Result.map (fun there -> leads (List.filteri (fun index _ -> index < most) there))
      (Wire.leads db ~channel ~at names)
  | `List [ `String "by deadline"; `String channel; `String as_; `Float at; taken ] ->
    let* state = state as_ in
    let* names = names taken in
    Result.map leads (Wire.by_deadline db ~channel ~state ~at names)
  | `List [ `String "waiting"; `String channel; `Float at; items ] ->
    let* items = names items in
    let* there = Wire.leads db ~channel ~at None in
    let ids = List.map (fun (kept : Story.kept) -> kept.id) there in
    let one = match items with
      | None -> ids <> []
      | Some items -> List.exists (fun id -> List.mem id items) ids in
    Ok (`List [ `List (List.map written (List.sort String.compare ids)); `Bool one ])
  | `List [ `String "by feed"; `String channel; `Float at; `List taken ] ->
    let* names = texts taken in
    Result.map leads (Wire.by_feed db ~channel ~at names)
  | request -> Radio_listener_requests.act db request
