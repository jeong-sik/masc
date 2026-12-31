module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Shape = Argument_shape
module Words = Design_studio_words

include Design_studio_wire

let version = 4

let string text : Yojson.Safe.t = `String text
let strings texts : Yojson.Safe.t = `List (List.map string texts)
let optional key value of_value = Option.to_list (Option.map (fun value -> key, of_value value) value)

let sha = Words.sha
let size = Shape.count

(* -- Texts. -- *)

type hello = { engine : string; browser : (string, no) result }

let hello ~kept ~drawn ~fonts ~browser =
  question Greeting "hello"
    ([ "protocol", `Int version; "kept", string kept; "drawn", string drawn; "fonts", string fonts ]
     @ optional "browser" browser string)
    Shape.(closed (
        that (function
            | (engine, Some version), None -> Ok { engine; browser = Ok version }
            | (engine, None), Some why -> Ok { engine; browser = Error why }
            | (_, Some _), Some _ | (_, None), None -> Error "a browser is there, or there is a reason why not")
          (let+ engine = need "engine" text and+ browser = may "browser" text and+ none = may "none" no in
           (engine, browser), none)))

let foundation written = question Reading "read" [ "text", string written ] Foundation.shape

let changes written ~known =
  let known = List.map (fun (line : Foundation.line) ->
      `Assoc [ "key", string line.key; "sort", string (Foundation.sort_text line.sort) ]) known in
  question Reading "changes" [ "text", string written; "known", `List known ]
    Shape.(closed (need "changes" (many Foundation.change)))

let frames written =
  question Reading "frames" [ "frames", strings written ] Shape.(closed (need "frames" (many text)))

let texts_of ~sheet ~parts =
  [ "sheet", string sheet;
    "parts", `List (List.map (fun { Words.part; markup } ->
        `Assoc [ "name", string part; "text", string markup ]) parts) ]

let element ~sheet ~parts mark =
  question Reading "element" (texts_of ~sheet ~parts @ [ "mark", string mark ])
    Shape.(closed (let+ markup = need "text" any_text and+ part = may "in" text in markup, part))

type where = Before | After | First | Last

let where_text = function Before -> "before" | After -> "after" | First -> "first" | Last -> "last"

type widths = { from : int option; below : int option }

type edit =
  | Swap of { inside : string option; old : string; new_ : string }
  | Put of { markup : string; where : where; beside : string }
  | Move of { mark : string; where : where; beside : string }
  | Remove of string
  | Give of { given : Yojson.Safe.t; mark : string; facts : string; every : bool; only : widths option }

let widths_json { from; below } : Yojson.Safe.t =
  let px px : Yojson.Safe.t = `Int px in
  `Assoc (optional "from" from px @ optional "below" below px)

let edit_json edit : Yojson.Safe.t =
  let there where beside = [ "where", string (where_text where); "of", string beside ] in
  `Assoc (match edit with
      | Swap { inside; old; new_ } -> optional "in" inside string @ [ "old", string old; "new", string new_ ]
      | Put { markup; where; beside } -> ("put", string markup) :: there where beside
      | Move { mark; where; beside } -> ("move", string mark) :: there where beside
      | Remove mark -> [ "remove", string mark ]
      | Give { given; mark; facts; every; only } ->
        [ "give", given; "of", string mark; "facts", string facts ]
        @ (if every then [ "every", `Bool true ] else []) @ optional "only" only widths_json)

type edited = {
  sheet : string;
  parts : (string * string) list;
  marks : (string * string) list;
  touched : string list;
}

let edit ~sheet ~parts ~decided edits =
  let decided = optional "decided" decided (fun (foundation, order) ->
      `Assoc [ "foundation", Foundation.to_json foundation; "order", strings order ]) in
  question Reading "edit" (texts_of ~sheet ~parts @ [ "edits", `List (List.map edit_json edits) ] @ decided)
    Shape.(
      let part = closed (let+ name = need "name" text and+ markup = need "text" any_text in name, markup) in
      closed (
        let+ sheet = need "sheet" any_text and+ parts = need "parts" (many part)
        and+ marks = need "marks" (many Design_studio_address.marks) and+ touched = need "edited" (many text) in
        { sheet; parts; marks; touched }))

(* -- Drawings. -- *)

type draft = { words : Words.t; order : string list }

let draft_json { words; order } = Words.to_ask words ~order

let fonts draft =
  question Fetching "fonts" [ "draft", draft_json draft ]
    Shape.(
      let one = closed (let+ (_ : string) = need "family" text and+ (_ : string) = need "why" any_text in ()) in
      closed (let+ (_ : unit list) = need "missing" (many one) in ()))

type shown = {
  frame : string;
  width : int;
  height : int;
  picture : string;
  glance : string;
  outline : string;
  facts : string;
}

type reading = { value : Laws.share; say : string; meant : string option }

type bound = {
  promise : string;
  house : bool;
  low : Laws.share option;
  high : Laws.share option;
  readings : reading list;
}

type drawn = {
  page : string;
  shown : shown list;
  bounds : bound list;
  lacking : string list;
  notes : string list;
  whole : bool;
}

let share = Shape.(checked (function
    | [ parts; whole ] -> Ok { Laws.parts; whole }
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "must be the parts and the whole")
    (many (whole ~least:(- largest) ~most:largest)))

let shown = Shape.(closed (
    let+ frame = need "frame" text and+ width = need "width" size and+ height = need "height" size
    and+ picture = need "picture" sha and+ glance = need "glance" sha and+ outline = need "outline" sha
    and+ facts = need "facts" sha in
    { frame; width; height; picture; glance; outline; facts }))

let reading = Shape.(closed (
    let+ value = need "value" share and+ say = need "say" any_text and+ meant = may "meant" any_text in
    { value; say; meant }))

let bound = Shape.(
    let of_the_house = "house", true in
    let sorts = of_the_house :: List.map (fun sort -> Foundation.sort_text sort, false) Foundation.sorts in
    closed (
      let+ promise = need "text" text and+ house = need "sort" (one_of sorts) and+ low = may "low" share
      and+ high = may "high" share and+ readings = need "readings" (many reading) in
      { promise; house; low; high; readings }))

let drawn_fields = Shape.(
    let+ page = need "page" sha and+ shown = need "frames" (many shown) and+ bounds = need "bounds" (many bound)
    and+ lacking = need "lacking" (many any_text) and+ notes = need "notes" (many any_text)
    and+ whole = need "whole" flag in
    { page; shown; bounds; lacking; notes; whole })

let drawn = Shape.closed drawn_fields

let draw draft ~frames ~brief =
  question Drawing "draw" [ "draft", draft_json draft; "frames", strings frames; "brief", string brief ]
    Shape.(closed (let+ drawn, sent = as_sent drawn_fields in drawn, `Assoc sent))

type changed = { key : string; because : string list; line : string }
type difference = { changed : changed list; same : string list }

let differ ~before ~after ~marks =
  let pairs pairs : Yojson.Safe.t = `List (List.map (fun (before, after) -> strings [ before; after ]) pairs) in
  question Reading "differ"
    ([ "before", strings before; "after", strings after ] @ optional "marks" marks pairs)
    Shape.(
      let changed = closed (
          let+ key = need "key" text and+ because = need "because" (many text) and+ line = need "say" any_text in
          { key; because; line }) in
      closed (
        let+ changed = need "changes" (many changed) and+ same = need "same" (many any_text) in
        { changed; same }))

let place ~facts ~x ~y =
  question Reading "place" [ "facts", string facts; "x", `Int x; "y", `Int y ]
    Shape.(closed (let+ mark = may "mark" text and+ say = need "say" any_text in mark, say))

type named = { say : string; x : float; y : float; width : float; height : float }

let named ~facts mark =
  question Reading "named" [ "facts", string facts; "mark", string mark ] Shape.(closed (
      let+ say = need "say" any_text and+ x = need "x" number and+ y = need "y" number
      and+ width = need "width" number and+ height = need "height" number in
      { say; x; y; width; height }))

(* Only what was measured, never a draft's source, style rules or arbitrary attributes. *)
let measured_fields = Shape.(
    let words all = one_of (List.map (fun word -> word, ()) all) in
    let length = checked (fun value -> if value >= 0. then Ok value else Error "must not be negative") number in
    let named = closed (let+ _ = may "size" text and+ _ = may "ink" text in ()) in
    let font = closed (
        let+ _ = need "family" text and+ _ = need "size" length and+ _ = need "weight" length
        and+ _ = may "style" text and+ _ = may "ink" text and+ _ = may "named" named and+ _ = may "lead" length
        and+ _ = may "tracking" number and+ _ = may "align" (words [ "start"; "center"; "end"; "justify" ]) in ()) in
    let taken = words [ "fixed"; "hug"; "fill"; "share" ] and set = words [ "row"; "column"; "grid" ] in
    let sets = closed (let+ _ = need "as" set and+ _ = need "gap" length in ()) in
    let room = closed (
        let+ _ = may "width" taken and+ _ = may "height" taken and+ _ = may "free" flag and+ _ = may "among" set
        and+ _ = may "pads" (many length) and+ _ = may "radius" length and+ _ = may "opacity" length
        and+ _ = may "sets" sets in ()) in
    let measured = closed (
        let+ mark = need "mark" text and+ _ = need "tag" text and+ _ = need "label" any_text
        and+ _ = may "part" text and+ _ = may "around" count and+ _ = need "x" number and+ _ = need "y" number
        and+ _ = need "width" length and+ _ = need "height" length and+ _ = may "fill" text
        and+ _ = may "ground" text and+ _ = may "font" font and+ _ = may "room" room in mark) in
    let colour = closed (let+ _ = need "name" text and+ _ = need "is" text in ()) in
    let letters = closed (let+ _ = need "name" text and+ _ = need "px" length in ()) in
    let+ marks = need "elements" (many measured) and+ _ = need "colours" (many colour)
    and+ _ = need "sizes" (many letters) in
    marks)

let measurements : (string list * Yojson.Safe.t) Shape.t =
  Shape.(closed (let+ marks, sent = as_sent measured_fields in marks, `Assoc sent))

let measured ~facts = question Reading "measured" [ "facts", string facts ] measurements

let trial : Yojson.Safe.t Shape.t = Shape.(closed (
    let+ _, sent = as_sent (
        let+ _ = need "picture" sha and+ _ = need "width" size and+ _ = need "height" size and+ _ = measured_fields in
        ()) in
    `Assoc sent))

let tried draft ~frame ~facts edits =
  question Drawing "try"
    [ "draft", draft_json draft; "frame", string frame; "facts", string facts;
      "edits", `List (List.map edit_json edits) ] trial

type picture = { bytes : string; across : int; down : int; says : string list }

let picture says = Shape.(closed (
    let+ bytes = need "picture" sha and+ across = need "width" size and+ down = need "height" size and+ says = says in
    { bytes; across; down; says }))

type state = Hover | Focus | Pressed | Open | Checked | Disabled | Wrong
type stress = Long | Short | Empty | Many | Large

type change = Into of state | With of stress
type how = At_rest | Changed of change | At_moments of int list | In_cases of (change * string option) list

let state_text = function
  | Hover -> "hover"
  | Focus -> "focus"
  | Pressed -> "pressed"
  | Open -> "open"
  | Checked -> "checked"
  | Disabled -> "disabled"
  | Wrong -> "wrong"

let stress_text = function Long -> "long" | Short -> "short" | Empty -> "empty" | Many -> "many" | Large -> "large"

let changed_to = function
  | Into state -> "state", string (state_text state)
  | With stress -> "stress", string (stress_text stress)

let look draft ~frame ~at ~scale how =
  let case (change, at) : Yojson.Safe.t = `Assoc (changed_to change :: optional "at" at string) in
  let done_first = match how with
    | At_rest -> []
    | Changed change -> [ changed_to change ]
    | At_moments moments -> [ "moments", `List (List.map (fun ms -> `Int ms) moments) ]
    | In_cases cases -> [ "cases", `List (List.map case cases) ] in
  question Drawing "look"
    ([ "draft", draft_json draft; "frame", string frame ] @ optional "at" at string @ [ "scale", `Int scale ]
     @ done_first)
    (picture Shape.(need "say" (many any_text)))

let beside cells =
  let cell (label, { bytes; across; down; says = _ }) : Yojson.Safe.t =
    `Assoc [ "label", string label; "picture", string bytes; "width", `Int across; "height", `Int down ] in
  question Drawing "beside" [ "cells", `List (List.map cell cells) ]
    (picture Shape.(let+ () = nothing in []))

(* What is in the tar, the tar says itself. The page is laid out on a phone for
   it, so it waits for its turn at the browser as a drawing does. *)
let carry draft ({ page; shown; _ } : drawn) ~name ~version ~story =
  let picture ({ frame; picture; _ } : shown) : Yojson.Safe.t =
    `Assoc [ "frame", string frame; "picture", string picture ] in
  question Drawing "carry"
    ([ "draft", draft_json draft; "page", string page; "pictures", `List (List.map picture shown);
       "name", string name; "story", strings story ] @ optional "version" version string)
    Shape.(closed (
        let+ tar = need "tar" sha and+ (_ : int) = need "bytes" size and+ (_ : Yojson.Safe.t) = need "files" anything
        and+ (_ : Yojson.Safe.t) = need "lost" anything in
        tar))
