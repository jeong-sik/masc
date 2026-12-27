module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Loss = Design_studio_loss
module Shape = Argument_shape
module Words = Design_studio_words

include Design_studio_wire

let version = 3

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

type edit =
  | Swap of { inside : string option; old : string; new_ : string }
  | Put of { markup : string; where : where; beside : string }
  | Move of { mark : string; where : where; beside : string }
  | Remove of string

let edit_json edit : Yojson.Safe.t =
  let there where beside = [ "where", string (where_text where); "of", string beside ] in
  `Assoc (match edit with
      | Swap { inside; old; new_ } -> optional "in" inside string @ [ "old", string old; "new", string new_ ]
      | Put { markup; where; beside } -> ("put", string markup) :: there where beside
      | Move { mark; where; beside } -> ("move", string mark) :: there where beside
      | Remove mark -> [ "remove", string mark ])

type edited = {
  sheet : string;
  parts : (string * string) list;
  marks : (string * string) list;
  touched : string list;
}

let edit ~sheet ~parts edits =
  question Reading "edit" (texts_of ~sheet ~parts @ [ "edits", `List (List.map edit_json edits) ])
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

type spot = { frame : string; x : float; y : float; width : float; height : float }

type shown = {
  frame : string;
  width : int;
  height : int;
  picture : string;
  glance : string;
  outline : string;
  facts : string;
}

type habit = { key : string; say : string }
type reading = { value : Laws.share; say : string; meant : string option; spots : spot list }

type bound = {
  promise : string;
  house : string option;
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
  habits : habit list;
  usual : string option;
  whole : bool;
}

let share = Shape.(checked (function
    | [ parts; whole ] -> Ok { Laws.parts; whole }
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "must be the parts and the whole")
    (many (whole ~least:(- largest) ~most:largest)))

let spot = Shape.(closed (
    let+ frame = need "frame" text and+ x = need "x" number and+ y = need "y" number
    and+ width = need "width" number and+ height = need "height" number in
    { frame; x; y; width; height }))

(* An answer has them only when there are some. *)
let spots key = Shape.(let+ spots = may key (many spot) in Option.value spots ~default:[])

let shown = Shape.(closed (
    let+ frame = need "frame" text and+ width = need "width" size and+ height = need "height" size
    and+ picture = need "picture" sha and+ glance = need "glance" sha and+ outline = need "outline" sha
    and+ facts = need "facts" sha in
    { frame; width; height; picture; glance; outline; facts }))

let reading = Shape.(closed (
    let+ value = need "value" share and+ say = need "say" any_text and+ meant = may "meant" any_text
    and+ spots = spots "spots" in
    { value; say; meant; spots }))

let bound = Shape.(
    let of_the_house = "house", true in
    let sorts = of_the_house :: List.map (fun sort -> Foundation.sort_text sort, false) Foundation.sorts in
    let house = that (function
        | true, (Some (_ : string) as check) -> Ok check
        | false, None -> Ok None
        | true, None -> Error "a promise of every design has a name"
        | false, Some _ -> Error "a promise of a foundation is called by its line")
        (let+ of_the_house = need "sort" (one_of sorts) and+ check = may "check" text in of_the_house, check) in
    closed (
      let+ promise = need "text" text and+ house = house and+ low = may "low" share and+ high = may "high" share
      and+ readings = need "readings" (many reading) in
      { promise; house; low; high; readings }))

let habit = Shape.(closed (let+ key = need "key" text and+ say = need "say" any_text in { key; say }))

let text_or_null = Shape.(checked (function
    | `Null -> Ok None
    | `String text -> Ok (Some text)
    | _ -> Error "must be a text or null") anything)

let drawn_fields = Shape.(
    let+ page = need "page" sha and+ shown = need "frames" (many shown) and+ bounds = need "bounds" (many bound)
    and+ lacking = need "lacking" (many any_text) and+ notes = need "notes" (many any_text)
    and+ habits = need "habits" (many habit) and+ usual = need "usual" text_or_null
    and+ whole = need "whole" flag in
    { page; shown; bounds; lacking; notes; habits; usual; whole })

let drawn = Shape.closed drawn_fields

let draw draft ~frames ~brief =
  question Drawing "draw" [ "draft", draft_json draft; "frames", strings frames; "brief", string brief ]
    Shape.(closed (let+ drawn, sent = as_sent drawn_fields in drawn, `Assoc sent))

type changed = { key : string; because : string list; line : string; was : spot list; is : spot list }
type difference = { changed : changed list; same : string list }

let page_itself = "<page>"

let differ ~before ~after ~marks =
  let pairs pairs : Yojson.Safe.t = `List (List.map (fun (before, after) -> strings [ before; after ]) pairs) in
  question Reading "differ"
    ([ "before", strings before; "after", strings after ] @ optional "marks" marks pairs)
    Shape.(
      let changed = closed (
          let+ key = need "key" text and+ because = need "because" (many text) and+ line = need "say" any_text
          and+ was = spots "was" and+ is = spots "is" in
          { key; because; line; was; is }) in
      closed (
        let+ changed = need "changes" (many changed) and+ same = need "same" (many any_text) in
        { changed; same }))

let place ~facts ~x ~y =
  question Reading "place" [ "facts", string facts; "x", `Int x; "y", `Int y ]
    Shape.(closed (let+ mark = may "mark" text and+ say = need "say" any_text in mark, say))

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

let cell ?frame label { bytes; across; down; says = _ } : Yojson.Safe.t =
  `Assoc ([ "label", string label; "picture", string bytes; "width", `Int across; "height", `Int down ]
          @ optional "frame" frame string)

let in_one cells more =
  question Drawing "beside" (("cells", `List cells) :: more) (picture Shape.(let+ () = nothing in []))

let beside cells = in_one (List.map (fun (label, picture) -> cell label picture) cells) []

let from_far cells =
  in_one (List.map (fun (label, frame, picture) -> cell label picture ~frame) cells) [ "far", `Bool true ]

type print = { size : string option; bleed : string option }

(* What is in the tar, the tar says itself. A sheet of a fixed size is printed
   for it, which takes the browser. *)
let carry draft ({ page; shown; _ } : drawn) ~name ~version ~story ~print =
  let picture ({ frame; picture; _ } : shown) : Yojson.Safe.t =
    `Assoc [ "frame", string frame; "picture", string picture ] in
  let paper { size; bleed } : Yojson.Safe.t =
    `Assoc (optional "size" size string @ optional "bleed" bleed string) in
  question Drawing "carry"
    ([ "draft", draft_json draft; "page", string page; "pictures", `List (List.map picture shown);
       "name", string name; "version", string version; "story", strings story ] @ optional "print" print paper)
    Shape.(closed (
        let+ tar = need "tar" sha and+ (_ : int) = need "bytes" size and+ (_ : Yojson.Safe.t) = need "files" anything
        and+ (_ : Yojson.Safe.t) = need "lost" anything in
        tar))

(* -- What was made elsewhere. -- *)

type source = Page | Css | Tokens | Tailwind | Design_md

let source_text = function
  | Page -> "page"
  | Css -> "css"
  | Tokens -> "tokens"
  | Tailwind -> "tailwind"
  | Design_md -> "design.md"

let sources = List.map (fun source -> source_text source, source) [ Page; Css; Tokens; Tailwind; Design_md ]
let source = Shape.one_of sources

type lifted = { foundation : string; sheet : string option; told : string list; lost : Loss.t list }

let lifted_from what ~bytes ~name ~lang =
  question Drawing "lift" [ "from", string what; "bytes", string bytes; "name", string name; "lang", string lang ]

let lift source ~bytes ~name ~lang =
  lifted_from (source_text source) ~bytes ~name ~lang
    Shape.(closed (
        that (fun lifted -> match source, lifted.sheet with
            | Page, None -> Error "must have a sheet, since a page was read"
            | Page, Some _ | (Css | Tokens | Tailwind | Design_md), (Some _ | None) -> Ok lifted)
          (let+ foundation = need "foundation" text and+ sheet = may "sheet" any_text
           and+ told = need "say" (many any_text) and+ lost = need "lost" (many Loss.shape) in
           { foundation; sheet; told; lost })))

(* The question has a name and a language, whatever it is about. Nothing of a
   picture gets one of them. *)
let colours ~bytes =
  lifted_from "picture" ~bytes ~name:"picture" ~lang:"en"
    Shape.(closed (let+ told = need "say" (many any_text) and+ () = need "lost" nothing_in_it in told))
