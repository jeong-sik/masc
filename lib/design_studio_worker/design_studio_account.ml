module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Report = Design_studio_report
module Store = Design_studio_store
module Tools = Design_studio_tools

open Result.Syntax

type since = { parent : string; came : (Judge.since, string) result  (* Or why nobody can tell. *) }

type t = {
  address : string;
  made : (Drawings.made, Drawings.trouble) result;
  since : since option;
}

(* -- Why there is no drawing. -- *)

let of_a_flaw = function
  | Foundation.Cannot_be_read lines ->
    let count = List.length lines in
    Printf.sprintf "%d %s of its foundation cannot be read" count (if count = 1 then "line" else "lines"),
    List.map (fun (line : Foundation.line) ->
        "  " ^ line.text.written ^ Option.fold line.text.wrong ~none:"" ~some:(fun wrong -> "    " ^ wrong)) lines
  | Decided_twice name -> name ^ " is decided twice in its foundation", []
  | One_in_css { first; later } ->
    Printf.sprintf "%s and %s are one name in the page, %s: use one of them, and drop the other" first later
      (Foundation.in_css first), []
  | Lacks { who; what } -> Printf.sprintf "%s needs %s, and no line of its foundation decides that" who what, []
  | Runs_in_a_circle names -> "these names need each other in a circle: " ^ String.concat ", " names, []

let to_amend address lines =
  Reply.call Tools.edit_name [ "draft", `String address; "foundation", `String (String.concat "\n" lines) ]

(* The call can be sent as it stands, or says where something has to be written. *)
let mend address mending =
  let line = function
    | Foundation.Write begun -> begun ^ "…"
    | Drop key -> "drop " ^ key in
  let is_to_write = function
    | Foundation.Write (_ : string) -> true
    | Drop (_ : string) -> false in
  let call = to_amend address (List.map line mending) in
  match mending with
  | [] -> []
  | _ :: _ when List.exists is_to_write mending -> [ "Fill in each … and send " ^ call ]
  | [ _ ] -> [ call ^ " leaves it out" ]
  | _ :: _ :: _ -> [ call ^ " leaves them out" ]

(* The same page comes out the same, so that nobody is sent to draw it again. *)
let what_to_do address trouble =
  let look = Tools.to_look [ address ] in
  match Kit.remedy trouble with
  | Another_text no ->
    (match no.why with
     | Protocol.Unsettled -> [ "Send only the lines that change: " ^ to_amend address [ "name = value" ] ]
     | Bad_question | Unreadable | Not_applied | No_browser | Browser_ended | Too_heavy | No_place | Bytes_differ
     | Fault -> [])
  | Another_try -> [ look ^ " tries again" ]
  | The_operator -> [ Printf.sprintf "%s After that %s draws it." Reply.for_the_operator look ]

let not_drawn address = function
  | Drawings.Records why -> why, [ Reply.for_the_operator ]
  | Flawed { flaw; mending } ->
    let why, lines = of_a_flaw flaw in
    why, lines @ mend address mending
  | Unanswered trouble -> Engine.words_of trouble, what_to_do address trouble
  | Goes_on ->
    "its drawing is still being made",
    [ Printf.sprintf "%s shows it, and %s says what came of it" (Tools.to_look [ address ])
        (Tools.to_read address ~what:Tools.Report) ]

let undone address ~so trouble =
  let why, more = not_drawn address trouble in
  let say = String.concat "\n" (Printf.sprintf "%s. %s is not drawn: %s." so address why :: more) in
  match trouble with
  | Drawings.Goes_on ->
    Reply.Down (Printf.sprintf "%s yet: %s is still being drawn. Send the same call again." so address)
  | Flawed _ -> Wrong say
  | Records _ -> Down say
  | Unanswered trouble ->
    (match Kit.remedy trouble with
     | Another_text _ -> Wrong say
     | Another_try | The_operator -> Down say)

(* -- A draft in a few words. -- *)

let origin (draft : Drafts.t) =
  let parent = Option.map (fun n -> "from " ^ Address.draft draft.design n) draft.parent in
  let took = List.map (fun (facet, address) ->
      Printf.sprintf "%s of %s" (Foundation.facet_text facet) address) draft.took in
  let wears = Option.map (fun address -> "foundation of " ^ address) draft.wears in
  ("by " ^ draft.who) :: Option.to_list parent @ took @ Option.to_list wears

let state (kit : Kit.t) (design : Designs.t) draft =
  match Drawings.state kit.drawings { draft; brief = design.brief } with
  | Drawings.Being_drawn -> "being drawn"
  | Never_drawn -> "not drawn yet"
  | Not_drawn trouble -> "not drawn: " ^ fst (not_drawn (Kit.address draft) trouble)
  | Drawn drawn ->
    let own = List.filter (fun (judged : Judge.judged) -> Option.is_none judged.bound.house) (Judge.promises drawn) in
    let count verdict = List.length (List.filter (fun (judged : Judge.judged) -> judged.verdict = verdict) own) in
    let unmeasured = match count Judge.Not_measured with
      | 0 -> ""
      | some -> Printf.sprintf ", %d not measured" some in
    Printf.sprintf "%d of %d promises kept%s, %d to fix" (count Judge.Kept) (List.length own) unmeasured
      (Judge.faults drawn)

(* -- What is otherwise. -- *)

(* The drawings of both at the same frames. *)
let facts_of_both (before : Protocol.drawn) (after : Protocol.drawn) =
  List.filter_map (fun (shown : Protocol.shown) ->
      Option.map (fun (first : Protocol.shown) -> first.facts, shown.facts)
        (List.find_opt (fun (first : Protocol.shown) -> String.equal first.frame shown.frame) before.shown)) after.shown

let compared (kit : Kit.t) ({ design; draft; address } : Kit.seen) n made =
  let records = Store.read kit.store (fun db ->
      let* parent = Drafts.find db ~design:draft.design n in
      let+ change = Drafts.change db ~design:draft.design draft.n in
      parent, change) in
  let* parent, change = Result.map_error (fun (_ : string) -> "its records cannot be read") records in
  match parent, change with
  | None, (Some _ | None) | Some _, None -> Error "its records are gone"
  | Some parent, Some change ->
    let asked draft = { Drawings.draft; brief = design.brief } in
    let later why = Printf.sprintf "%s. %s tries again" why (Tools.to_read address ~what:Tools.Report) in
    let unanswered why trouble = match Kit.remedy trouble with
      | Another_text _ -> why
      | Another_try -> later why
      | The_operator -> Printf.sprintf "%s. %s" why Reply.for_the_operator in
    let of_the_engine answer =
      Result.map_error (fun trouble -> unanswered (Engine.words_of trouble) trouble) answer in
    let has_no_drawing ((asked : Drawings.asked), trouble) =
      let address = Kit.address asked.draft in
      let because, (_ : string list) = not_drawn address trouble in
      (* One of an engine or of a browser that is no longer here can be there all the same. *)
      let drawn = match Drawings.latest kit.drawings asked with
        | Some (_ : Drawings.made) -> "has no drawing by the present engine"
        | None -> "is not drawn" in
      let why = Printf.sprintf "%s %s: %s" address drawn because in
      match trouble with
      | Drawings.Goes_on -> later why
      | Records _ | Flawed _ -> why
      | Unanswered trouble -> unanswered why trouble in
    let* engine = of_the_engine (Engine.name kit.engine ~until:kit.until) in
    let* before, after = Result.map_error has_no_drawing
        (Drawings.pair kit.drawings ~engine ~before:(asked parent) ~after:(asked draft) made ~until:kit.until) in
    (match List.split (facts_of_both before.drawn after.drawn) with
     | [], _ -> Error "the two were drawn at other frames"
     | first, second ->
       let+ difference = of_the_engine
           (Engine.ask ~drawn_by:after.maker kit.engine ~until:kit.until
              (Protocol.differ ~before:first ~after:second ~marks:change.marks)) in
       after, Judge.since ~before:before.drawn ~after:after.drawn ~edited:change.edited difference)

(* The draft before the one that went out may be closed to whoever reads a release. *)
let of_draft (kit : Kit.t) ({ design; draft; address } as seen : Kit.seen) ~fetch =
  let made = Drawings.make kit.drawings { draft; brief = design.brief } ~fetch ~until:kit.until in
  let parent = if String.equal address (Kit.address draft) then draft.parent else None in
  match made, parent with
  | Error _, (Some _ | None) | Ok _, None -> { address; made; since = None }
  | Ok there, Some n ->
    let parent = Address.draft draft.design n in
    (match compared kit seen n there with
     | Ok (after, since) ->
       { address; made = Ok after; since = Some { parent; came = Ok since } }
     | Error why -> { address; made; since = Some { parent; came = Error why } })

let drawn { made; _ } = Result.map (fun (made : Drawings.made) -> made.drawn) made

(* -- In words. -- *)

let lacks (drawn : Protocol.drawn) ~called ~told = if drawn.whole then [] else
    [ Printf.sprintf "%s was drawn without something that it needs, such as a font: %s says what. The call that made \
                      it fetches that when it comes again." called told ]

let lines detail { address; made; since } = match made with
  | Error trouble -> snd (not_drawn address trouble)
  | Ok { drawn; maker = _ } ->
    lacks drawn ~called:address ~told:"the report"
    @ (match since with
        | None -> Report.of_drawing detail drawn
        | Some { parent; came = Ok since } -> Report.since detail ~parent since drawn
        | Some { parent; came = Error why } ->
          Printf.sprintf "It cannot be held against %s: %s" parent why :: Report.of_drawing detail drawn)

let whole account = String.concat "\n" (lines Report.Whole account)

let short account =
  let text = String.concat "\n" (lines Report.Short account) in
  let everything = Tools.to_read account.address ~what:Tools.Report in
  [ Reply.Long { title = None; text; from = 0; call = Fun.const everything };
    Lines (if String.equal text (whole account) then [] else [ "All that was measured: " ^ everything ]) ]
