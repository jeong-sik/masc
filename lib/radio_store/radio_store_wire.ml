module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_news_laws
module Story = Radio_store_story

open Result.Syntax
let change db sql values = Result.map (ignore : int -> unit) (Database.change db sql values)

type copy = {
  feed : string;
  publisher : string;
  title : string;
  published_at : float;
  expires_at : float;
}

type outcome = {
  fresh : string option;
  disputed : bool;
}

let as_words title = String.concat " " (Json.words title)

let copied copy =
  { Laws.cp_credit =
      { cr_source = copy.feed; cr_publisher = copy.publisher; cr_until = Instant.parts copy.expires_at };
    cp_title = as_words copy.title; cp_published = Instant.parts copy.published_at }

(* -- What the station has for an address. -- *)

type lead = {
  story : string;
  piece : string option;
  own : Laws.credit;
  standing : Laws.standing;
}

let credit_at row column =
  let* cr_source = Db.text_at row column in
  let* cr_publisher = Db.text_at row (column + 1) in
  let* until = Db.real_at row (column + 2) in
  Ok { Laws.cr_source; cr_publisher; cr_until = Instant.parts until }

let state_at row column =
  let* text = Db.text_at row column in
  Option.to_result ~none:(text ^ " is no state of a story")
    (List.find_opt (fun state -> String.equal (Story.state_to_string state) text) Story.states)

let lead_of db ~channel ~url =
  let* former =
    Database.rows db
      "SELECT n.title FROM news_corrections c JOIN newsroom_items n ON n.id = c.item_id WHERE n.channel = ? \
       AND json_extract(c.source_json, '$.url') = ? AND c.superseded_by IS NOT NULL"
      [ Db.text channel; Db.text url ] (fun row -> Result.map as_words (Db.text_at row 0)) in
  let read row =
    let* story = Db.text_at row 0 in
    let* title = Db.text_at row 1 in
    let* piece = Db.text_or_null_at row 2 in
    let* own = credit_at row 3 in
    let* published = Db.real_at row 6 in
    let* sd_state = state_at row 7 in
    let* sd_held = Column.flag_at row 8 in
    Ok { story; piece; own;
         standing =
           { sd_state; sd_held; sd_title = as_words title; sd_until = own.cr_until;
             sd_published = Instant.parts published; sd_former = former } } in
  let* leads =
    Database.rows db
      "SELECT s.item_id, n.title, n.aired_segment_id, s.source_id, s.publisher, s.expires_at, s.published_at, \
       n.status, c.item_id IS NOT NULL AND c.withdrawn_at IS NULL \
       FROM news_sources s JOIN newsroom_items n ON n.id = s.item_id \
       LEFT JOIN news_corrections c ON c.item_id = s.item_id WHERE s.channel = ? AND s.url = ?"
      [ Db.text channel; Db.text url ] read in
  Ok (List.nth_opt leads 0)

type dispute = {
  law : Laws.dispute;
  sources : string list;
}

let dispute_of db ~channel ~url =
  let* disputes =
    Database.rows db
      "SELECT published_at, withdrawn_at IS NOT NULL, sources_json FROM news_initial_conflicts \
       WHERE channel = ? AND url = ?" [ Db.text channel; Db.text url ]
      (fun row ->
         let* published = Db.real_at row 0 in
         let* ds_withdrawn = Column.flag_at row 1 in
         let* sources = Column.texts_at row 2 in
         Ok { law = { ds_published = Instant.parts published; ds_withdrawn }; sources }) in
  Ok (List.nth_opt disputes 0)

(* -- Feeds of one story. -- *)

let members db story =
  Database.rows db
    "SELECT source_id, publisher, expires_at FROM news_feed_memberships WHERE item_id = ? ORDER BY source_id"
    [ Db.text story ] (fun row -> credit_at row 0)

let others own credits = List.filter (fun credit -> not (Laws.same_feed own credit)) credits

let credit_values (credit : Laws.credit) =
  [ Db.text credit.cr_source; Db.text credit.cr_publisher; Db.real (Instant.instant credit.cr_until) ]

(* A feed that is there keeps the deadline that it had first. *)
let join db story credits =
  Masc_result_list.iter (fun credit ->
      change db
        "INSERT OR IGNORE INTO news_feed_memberships(item_id, source_id, publisher, expires_at) \
         VALUES(?, ?, ?, ?)" (Db.text story :: credit_values credit)) credits

(* The listeners see the publisher as the title of the piece. *)
let give_credit db story (credit : Laws.credit) =
  let* () =
    change db "UPDATE news_sources SET source_id = ?, publisher = ?, expires_at = ? WHERE item_id = ?"
      (credit_values credit @ [ Db.text story ]) in
  change db
    "UPDATE segments SET title = ?1 WHERE status = 'queued' AND id IN ( \
     SELECT aired_segment_id FROM newsroom_items WHERE id = ?2 UNION ALL \
     SELECT r.voice_segment_id FROM radio_scripts r JOIN radio_script_versions v USING(script_id, revision) \
     JOIN segments line ON line.id = r.voice_segment_id AND line.status = 'queued' \
     WHERE json_extract(v.copy_json, '$.newsroom.id') = ?2)"
    [ Db.text credit.cr_publisher; Db.text story ]

let remember db story own ~published live ~at =
  match Laws.joins own published live with
  | [] -> Ok ()
  | joined ->
    let credits = own :: joined in
    let* () = join db story credits in
    let* members = members (Database.reading db) story in
    let names = List.map (fun (credit : Laws.credit) -> credit.cr_source) credits in
    (match Laws.follows (Instant.parts at) names own (others own members) with
     | Laws.Credited credit -> give_credit db story credit
     (* Its own feed is one of these, so the story does not end. *)
     | Laws.Stays | Laws.Ends -> Ok ())

(* -- The archive. -- *)

let json value =
  Result.map_error Json.describe
    (Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false value)

let citation (source : Story.source) =
  [ "source_id", `String source.credit.cr_source; "publisher", `String source.credit.cr_publisher;
    "url", `String source.url; "published_at", `Float source.published_at;
    "expires_at", `Float (Instant.instant source.credit.cr_until) ]

let written_source (source : Story.source) =
  `Assoc (citation source @
    [ "verified_at", Option.fold ~none:`Null ~some:(fun at -> `Float at) source.verified_at ])

let review (pick : Story.pick) ~until =
  [ "editor", Option.fold ~none:`Null ~some:(fun editor -> `String editor) pick.pick.pk_editor;
    "checked_at", `Float pick.checked_at; "recommend_from", `Float pick.from; "recommend_until", `Float until ]

let written_pick (pick : Story.pick) =
  `Assoc (("item_id", `String pick.story) :: ("edition", `String pick.edition) :: review pick ~until:pick.until)

let written_member story (credit : Laws.credit) =
  `Assoc
    [ "item_id", `String story; "source_id", `String credit.cr_source; "publisher", `String credit.cr_publisher;
      "expires_at", `Float (Instant.instant credit.cr_until) ]

let archive db lead ~at ~(cancel : Story.cancels) ~(withdraw : Story.cancels) =
  let reading = Database.reading db in
  let* story = Story.find reading lead.story in
  let* source =
    Option.to_result (Option.bind story (fun (story : Story.kept) -> story.source)) ~none:"a lead has no source" in
  let* source = json (written_source source) in
  let* pick = Story.pick_of reading lead.story in
  let* review = match pick with
    | None -> Ok None
    | Some pick -> Result.map Option.some (json (written_pick pick)) in
  let* members = members reading lead.story in
  let* members = json (`List (List.map (written_member lead.story) members)) in
  let* () =
    change db
      "INSERT INTO news_corrections(item_id, superseded_at, source_json, review_json, memberships_json) \
       VALUES(?, ?, ?, ?, ?)"
      [ Db.text lead.story; Db.real at; Db.text source; Db.text_or_null review; Db.text members ] in
  let* () = Story.becomes db lead.story Laws.Dismissed ~at in
  let* () = Option.fold lead.piece ~none:(Ok ()) ~some:(cancel db) in
  withdraw db lead.story

(* -- New leads. -- *)

let add db ~channel ~title ~at =
  Result.map (fun (story : Story.kept) -> story.id)
    (Story.add db ~channel ~kind:Laws.Bulletin ~author:"station-wire" ~title
       ~body:"Unverified headline. Read the source and write your own live update." ~priority:1 ~at ())

let first_lead db ~channel ~url live ~at =
  match live with
  | [] -> Error "a new lead has no copy"
  | copy :: _ ->
    let own = (copied copy).cp_credit and published = Instant.parts copy.published_at in
    let* () =
      change db "DELETE FROM news_initial_conflicts WHERE channel = ? AND url = ?"
        [ Db.text channel; Db.text url ] in
    let* story = add db ~channel ~title:copy.title ~at in
    let* () =
      change db
        "INSERT INTO news_sources(item_id, channel, source_id, publisher, url, published_at, expires_at) \
         VALUES(?, ?, ?, ?, ?, ?, ?)"
        [ Db.text story; Db.text channel; Db.text copy.feed; Db.text copy.publisher; Db.text url;
          Db.real copy.published_at; Db.real copy.expires_at ] in
    let* () = remember db story own ~published (List.map copied live) ~at in
    Ok story

let replace db lead ~channel live ~at =
  let* members = members (Database.reading db) lead.story in
  let credits = Laws.edition (Instant.parts at) lead.own (others lead.own members) (List.map copied live) in
  let brought (credit : Laws.credit) = List.find_opt (fun copy -> String.equal copy.feed credit.cr_source) live in
  match Laws.longest None credits with
  | None -> Ok None
  | Some credit ->
    let* copy = Option.to_result (brought credit) ~none:"a feed gets the credit for an article that it did not bring" in
    let* story = add db ~channel ~title:copy.title ~at in
    let of_the_old sql = change db sql [ Db.text lead.story ] in
    let* () =
      change db "UPDATE news_corrections SET superseded_by = ? WHERE item_id = ?"
        [ Db.text story; Db.text lead.story ] in
    let* () = of_the_old "DELETE FROM news_editor_picks WHERE item_id = ?" in
    let* () = of_the_old "DELETE FROM news_feed_memberships WHERE item_id = ?" in
    let* () =
      change db
        "UPDATE news_sources SET item_id = ?, source_id = ?, publisher = ?, expires_at = ?, verified_at = NULL \
         WHERE item_id = ?" (Db.text story :: credit_values credit @ [ Db.text lead.story ]) in
    let* () = join db story credits in
    Ok (Some story)

(* -- Disputes about an address without a lead. -- *)

let open_dispute db ~channel ~url live =
  match live with
  | [] -> Error "a dispute has no copy"
  | copy :: rest ->
    let first = List.fold_left (fun first copy -> Float.min first copy.published_at) copy.published_at rest in
    let* sources = Column.texts (List.sort_uniq String.compare (List.map (fun copy -> copy.feed) live)) in
    change db
      "INSERT INTO news_initial_conflicts(channel, url, published_at, sources_json) VALUES(?, ?, ?, ?)"
      [ Db.text channel; Db.text url; Db.real first; sources ]

let keep_dispute db ~channel ~url dispute live =
  let same copy = Instant.parts copy.published_at = dispute.law.ds_published in
  let observed = List.map (fun copy -> copy.feed) (List.filter same live) in
  if List.for_all (fun feed -> List.mem feed dispute.sources) observed then Ok ()
  else
    let* sources = Column.texts (List.sort_uniq String.compare (dispute.sources @ observed)) in
    change db "UPDATE news_initial_conflicts SET sources_json = ? WHERE channel = ? AND url = ?"
      [ sources; Db.text channel; Db.text url ]

(* -- One reading of the feeds. -- *)

let take db ~channel ~url copies ~at ~on_air ~complete ~cancel ~withdraw =
  let reading = Database.reading db in
  let now = Instant.parts at in
  let* lead = lead_of reading ~channel ~url in
  let* dispute = if Option.is_some lead then Ok None else dispute_of reading ~channel ~url in
  let known = match lead, dispute with
    | Some lead, (Some _ | None) -> Laws.Known lead.standing
    | None, Some dispute -> Laws.First_disputed dispute.law
    | None, None -> Laws.Unknown in
  let live = List.filter (fun copy -> Laws.current now (copied copy)) copies in
  let the_lead = Option.to_result lead ~none:"the rules speak of a lead that is not there" in
  let leaves lead archived = if archived then archive db lead ~at ~cancel ~withdraw else Ok () in
  let remembers lead =
    remember db lead.story lead.own ~published:lead.standing.sd_published (List.map copied live) ~at in
  let nothing = { fresh = None; disputed = false } and disputed = { fresh = None; disputed = true } in
  match Laws.judges now on_air complete known (List.map copied copies) with
  | Laws.Ignore -> Ok nothing
  | Laws.Repeat -> Ok disputed
  | Laws.Correct ->
    let* lead = the_lead in
    let* () =
      change db "INSERT OR IGNORE INTO news_air_corrections(item_id, corrected_at) VALUES(?, ?)"
        [ Db.text lead.story; Db.real at ] in
    Ok nothing
  | Laws.Open_dispute -> Result.map (fun () -> disputed) (open_dispute db ~channel ~url live)
  | Laws.Keep_dispute ->
    let* dispute = Option.to_result dispute ~none:"the rules speak of a dispute that is not there" in
    Result.map (fun () -> disputed) (keep_dispute db ~channel ~url dispute live)
  | Laws.Hold archived ->
    let* lead = the_lead in
    let* () = leaves lead archived in
    Result.map (fun () -> disputed) (remembers lead)
  | Laws.First ->
    let* story = first_lead db ~channel ~url live ~at in
    Ok { fresh = Some story; disputed = false }
  | Laws.Replace archived ->
    let* lead = the_lead in
    let* () = leaves lead archived in
    let* fresh = replace db lead ~channel live ~at in
    Ok { fresh; disputed = Option.is_none fresh }
  | Laws.Confirm ->
    let* lead = the_lead in
    Result.map (fun () -> nothing) (remembers lead)

(* -- Other feeds, and stories that got too old. -- *)

let ends db id piece state ~at ~(cancel : Story.cancels) =
  let* () = Story.becomes db id state ~at in
  Option.fold piece ~none:(Ok ()) ~some:(cancel db)

let names_of feeds channel = Option.value (List.assoc_opt channel feeds) ~default:[]

let give_up_disputes db feeds ~at =
  let* open_ =
    Database.rows (Database.reading db)
      "SELECT channel, url, sources_json FROM news_initial_conflicts WHERE withdrawn_at IS NULL" []
      (fun row ->
         let* channel = Db.text_at row 0 in
         let* url = Db.text_at row 1 in
         Result.map (fun sources -> channel, url, sources) (Column.texts_at row 2)) in
  Masc_result_list.iter (fun (channel, url, sources) ->
      if not (Laws.gives_up (names_of feeds channel) sources) then Ok ()
      else
        change db "UPDATE news_initial_conflicts SET withdrawn_at = ? WHERE channel = ? AND url = ?"
          [ Db.real at; Db.text channel; Db.text url ]) open_

(* An archived story that nothing has replaced yet can still come back, so it
   follows the feeds too. Its archive keeps the source as it was, so the live
   one is read here. *)
let held db =
  Database.rows (Database.reading db)
    "SELECT s.item_id, s.channel, s.source_id, s.publisher, s.expires_at FROM news_sources s \
     JOIN news_corrections c ON c.item_id = s.item_id WHERE c.withdrawn_at IS NULL" []
    (fun row ->
       let* story = Db.text_at row 0 in
       let* channel = Db.text_at row 1 in
       Result.map (fun own -> story, channel, own) (credit_at row 2))

let follow db feeds ~at ~cancel =
  let now = Instant.parts at in
  let* () = give_up_disputes db feeds ~at in
  let* held = held db in
  let* () =
    Masc_result_list.iter (fun (story, channel, own) ->
        let* members = members (Database.reading db) story in
        match Laws.follows now (names_of feeds channel) own (others own members) with
        | Laws.Stays -> Ok ()
        | Laws.Credited credit -> give_credit db story credit
        | Laws.Ends ->
          change db "UPDATE news_corrections SET withdrawn_at = ? WHERE item_id = ?"
            [ Db.real at; Db.text story ]) held in
  let* stories = Story.found (Database.reading db) (Story.open_ ^ " AND s.item_id IS NOT NULL") [] in
  Masc_result_list.iter (fun (kept : Story.kept) ->
      match kept.source with
      | None -> Ok ()
      | Some source ->
        (match Laws.follows now (names_of feeds kept.channel) source.credit kept.others with
         | Laws.Stays -> Ok ()
         | Laws.Credited credit -> give_credit db kept.id credit
         | Laws.Ends -> ends db kept.id kept.piece Laws.Dismissed ~at ~cancel)) stories

(* No story is over before its own deadline, nor before it was made. *)
let retire db feeds ~at ~cancel =
  let* stories =
    Story.found (Database.reading db) (Story.open_ ^ " AND coalesce(s.expires_at, n.created_at) <= ?") [ Db.real at ] in
  Masc_result_list.iter (fun (kept : Story.kept) ->
      match Laws.retires Story.lasts (Instant.parts at) (Story.feeds_of feeds kept.channel) (Story.law kept) with
      | Laws.Stays -> Ok ()
      | Laws.Credited credit -> give_credit db kept.id credit
      | Laws.Ends -> ends db kept.id kept.piece Laws.Expired ~at ~cancel) stories

(* -- Leads for the desk. -- *)

(* A longer address does not fit in the list with one lead of each feed. *)
let longest_address = 240

let undecided ?url db ~channel =
  let lead (kept : Story.kept) =
    Option.map (fun (source : Story.source) ->
        { Laws.ld_id = kept.id; ld_state = kept.state; ld_published = Instant.parts source.published_at;
          ld_long = String.length source.url > longest_address; ld_own = source.credit; ld_others = kept.others },
        fun credit -> { kept with source = Some { source with credit } }) kept.source in
  let active = "n.channel = ?1 AND n.status IN ('pending', 'approved')" in
  let where, values = match url with
    | None -> active, [ Db.text channel ]
    | Some address ->
      (* Only the current (channel, URL) pair owns this address. A
         correction can retain the former source in its archive. *)
      active ^ " AND s.channel = ?1 AND s.url = ?2", [ Db.text channel; Db.text address ] in
  Result.map (List.filter_map lead) (Story.found db where ~order:"s.published_at DESC, n.id DESC" values)

let offered ~at names (lead, credited) = Option.map credited (Laws.offered (Instant.parts at) names lead)

let leads db ~channel ~at names =
  Result.map (List.filter_map (offered ~at names)) (undecided db ~channel)

type lookup = No_lead | Off_feed | Active of Story.kept

let lookup db ~channel ~url ~at names =
  let* candidates = undecided ~url db ~channel in
  match candidates with
  | [] -> Ok No_lead
  | [lead] ->
    (match offered ~at (Some names) lead with
     | None -> Ok Off_feed
     | Some story -> Ok (Active story))
  | _ -> Error "Multiple reports own the same channel and address"

let by_deadline db ~channel ~state ~at names =
  let until (kept : Story.kept) = Option.map (fun (source : Story.source) -> source.credit.cr_until) kept.source in
  let order (a : Story.kept) (b : Story.kept) = compare (until a, a.id) (until b, b.id) in
  let same (kept : Story.kept) = String.equal (Story.state_to_string kept.state) (Story.state_to_string state) in
  Result.map (fun leads -> List.sort order (List.filter same leads)) (leads db ~channel ~at names)

let by_feed db ~channel ~at names =
  let* leads = undecided db ~channel in
  let offered = Laws.one_each (Instant.parts at) names (List.map fst leads) in
  let whole ((lead : Laws.lead), credit) =
    Option.map (fun (_, credited) -> credited credit)
      (List.find_opt (fun ((one : Laws.lead), _) -> String.equal one.ld_id lead.ld_id) leads) in
  Ok (List.filter_map whole offered)
