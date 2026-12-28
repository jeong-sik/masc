module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Store = Design_studio_store

open Result.Syntax

type target = Id of string | Control of { page : string; index : int }
type motion = Cut | Fade | Slide
type result_of_press = Open | Close | Check | Uncheck | Go of { destination : int; motion : motion }
type step = { target : target; label : string; result : result_of_press; comment : string option }
type t = { design : string; draft : int; frame : string; name : string; steps : step list }
type save = { previous : int; flow : t }
type outcome = Saved of int | Changed of int | No_frame of int | Denied | Too_large

let format = "masc.design-flow/v1"

let name = Argument_shape.(checked (fun s ->
    if blank_at_an_end s then Error "must not begin or end with whitespace" else Ok s) text)

let target = Argument_shape.(by_kind [
    "id", (let+ id = need "id" text in Id id);
    "control", (let+ page = need "page" Design_studio_words.sha and+ index = need "index" count in
                Control { page; index }) ])

let positive = Argument_shape.(whole ~least:1 ~most:largest)
let motions = [ "cut", Cut; "fade", Fade; "slide", Slide ]
let press = Argument_shape.(
    let common = let+ target = need "target" target and+ label = need "label" text
      and+ comment = may "comment" text in
      fun result -> { target; label; result; comment } in
    let simple result = let+ make = common in make result in
    by_kind [
      "open", simple Open; "close", simple Close; "check", simple Check; "uncheck", simple Uncheck;
      "go", (let+ make = common and+ destination = need "to" positive
             and+ motion = need "motion" (one_of motions) in make (Go { destination; motion })) ])

let body = Argument_shape.(closed (
    let+ () = need "format" (one_of [ format, () ])
    and+ design = need "design" (checked Design_studio_address.design_of_text text)
    and+ draft = need "draft" positive
    and+ frame = need "frame" text
    and+ name = need "name" name
    and+ steps = need "steps" (many ~least:1 press) in
    { design; draft; frame; name; steps }))

let fields = Argument_shape.(
    let+ previous = need "previous" (told "The last revision read for this name, zero for a new flow" count)
    and+ flow = need "flow" body in { previous; flow })

let target_json : target -> Yojson.Safe.t = function
  | Id id -> `Assoc [ "kind", `String "id"; "id", `String id ]
  | Control { page; index } ->
    `Assoc [ "kind", `String "control"; "page", `String page; "index", `Int index ]

let step_json { target; label; result; comment } : Yojson.Safe.t =
  let kind, more = match result with
    | Open -> "open", []
    | Close -> "close", []
    | Check -> "check", []
    | Uncheck -> "uncheck", []
    | Go { destination; motion } ->
      let text = match motion with Cut -> "cut" | Fade -> "fade" | Slide -> "slide" in
      "go", [ "to", `Int destination; "motion", `String text ] in
  `Assoc ([ "kind", `String kind; "target", target_json target; "label", `String label ]
          @ more @ Option.to_list (Option.map (fun words -> "comment", `String words) comment))

let json flow : Yojson.Safe.t =
  `Assoc [ "format", `String format; "design", `String flow.design; "draft", `Int flow.draft;
           "frame", `String flow.frame; "name", `String flow.name;
           "steps", `List (List.map step_json flow.steps) ]

let key design draft name = [ Store.text design; Store.number draft; Store.text name ]

let accessible db ~keeper design =
  match keeper with
  | None -> Designs.find db design
  | Some keeper ->
    let+ door = Designs.door db ~keeper design in
    match door with Designs.Open design -> Some design | Closed _ | Nothing_there -> None

let missing db drawings (design : Designs.t) flow =
  let rec check = function
    | [] -> Ok None
    | number :: rest ->
      let* found = Drafts.find db ~design:flow.design number in
      (match found with
       | Some draft when Option.is_some (Drawings.frame ~db drawings { draft; brief = design.brief } flow.frame) ->
         check rest
       | None | Some _ -> Ok (Some number)) in
  let next = List.filter_map (fun step -> match step.result with
      | Go { destination; _ } -> Some destination
      | Open | Close | Check | Uncheck -> None) flow.steps in
  check (List.sort_uniq Int.compare (flow.draft :: next))

let file revision body : Yojson.Safe.t =
  `Assoc [ "revision", `Int revision; "flow", body ]

let save store ~drawings ~keeper ~now ~fits { previous; flow } =
  Store.write store (fun db ->
      let* design = accessible db ~keeper flow.design in
      match design with
      | None -> Ok (if Option.is_some keeper then Denied else No_frame flow.draft)
      | Some design ->
        let args = key flow.design flow.draft flow.name in
        let* latest = Store.first db
            "SELECT revision, body FROM flows WHERE design = ? AND draft = ? AND name = ? \
             ORDER BY revision DESC LIMIT 1" args (fun row ->
              let* revision = Store.number_at row 0 in
              let+ saved = Store.json_at body row 1 in
              revision, saved) in
        let current = Option.fold ~none:0 ~some:fst latest in
        (* The first answer can be lost after commit. Do not make a new
           revision for the same request, or hide a later writer's change. *)
        if Option.fold ~none:false ~some:(fun (_, saved) -> saved = flow) latest
           && (previous = current || previous + 1 = current)
        then Ok (Saved current)
        else if previous <> current then Ok (Changed current)
        else
          let* unavailable = missing db drawings design flow in
          match unavailable with
          | Some draft -> Ok (No_frame draft)
          | None ->
            let revision = current + 1 and contents = json flow in
            (* The read reply has a larger envelope than the save request.
               Do not commit a file the board can never open again. *)
            if not (fits (file revision contents)) then Ok Too_large
            else
              let+ () = Store.add db
                  "INSERT INTO flows(design, draft, name, revision, body, keeper, at) VALUES (?, ?, ?, ?, ?, ?, ?)"
                  (args @ [ Store.number revision; Store.json contents; Store.text_or_null keeper; Store.real now ]) in
              Saved revision)

let index db ~design ~draft ~before ~at_once ~fits =
  let+ rows = Store.rows db
      "SELECT seq, name, revision FROM flows WHERE design = ? AND draft = ? AND seq < ? \
       ORDER BY seq DESC LIMIT ?"
      [ Store.text design; Store.number draft; Store.number (Option.value before ~default:max_int);
        Store.number (at_once + 1) ] (fun row ->
        let* seq = Store.number_at row 0 in
        let* name = Store.text_at row 1 in
        let+ revision = Store.number_at row 2 in
        seq, `Assoc [ "name", `String name; "revision", `Int revision ]) in
  let total = List.length rows in
  let rec page count =
    let entries = List.take count rows in
    let next = match List.rev entries with
      | (seq, _) :: _ when count < total -> [ "next_before", `Int seq ]
      | [] | _ :: _ -> [] in
    let result = `Assoc (("entries", `List (List.map snd entries)) :: next) in
    if count > 1 && not (fits result) then page (count / 2) else result in
  page (min at_once total)

let version ~design ~draft row =
  let* name = Store.text_at row 0 in
  let* revision = Store.number_at row 1 in
  let* flow = Store.json_at body row 2 in
  if flow.design <> design || flow.draft <> draft || flow.name <> name then Error "flow address mismatch"
  else Ok (file revision (json flow))

let revision db ~design ~draft ~name number =
  Store.first db
    "SELECT name, revision, body FROM flows WHERE design = ? AND draft = ? AND name = ? AND revision = ?"
    (key design draft name @ [ Store.number number ]) (version ~design ~draft)

let for_keeper db ~keeper ~design ~draft =
  let* allowed = accessible db ~keeper:(Some keeper) design in
  if Option.is_none allowed then Ok None
  else
    let+ entries = Store.rows db
        "SELECT name, revision, body FROM flows WHERE design = ? AND draft = ? ORDER BY seq"
        [ Store.text design; Store.number draft ] (version ~design ~draft) in
    Some (String.concat "\n" (List.map Yojson.Safe.to_string entries))
