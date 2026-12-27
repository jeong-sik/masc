module Account = Design_studio_account
module Address = Design_studio_address
module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Laws = Design_records_laws
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Store = Design_studio_store
module Tools = Design_studio_tools

open Result.Syntax

type how = Same | Much_the_same | Other

(* The frame, and what was measured there. [None]: no frame is in both. *)
type pair = { one : int; other : int; at : (string * Protocol.alike) option }
type t = pair list

(* -- What the engine measured is decided here. -- *)

let reaches from share = match Laws.held (Some from) None [ share ] with
  | Laws.Kept -> Some true
  | Broken (_ : int list) -> Some false
  (* The engine sent numbers that say nothing. *)
  | Not_measured | Not_comparable -> None

let of_an_aspect ({ aspect; share; from } : Protocol.measured) =
  Option.map (fun it_does -> aspect, if it_does then Same else Other) (reaches from share)

let of_the_build ({ share; from; near; say = _ } : Protocol.built) = match reaches from share, reaches near share with
  | Some true, (Some _ | None) -> Some (Aspect.Build, Same)
  | Some false, Some true -> Some (Build, Much_the_same)
  | Some false, Some false -> Some (Build, Other)
  | Some false, None | None, (Some _ | None) -> None

let how { at; _ } = match at with
  | None -> []
  | Some (_, ({ aspects; build } : Protocol.alike)) ->
    List.filter_map of_an_aspect aspects @ Option.to_list (Option.bind build of_the_build)

let is aspect pair = List.assoc_opt aspect (how pair)
let others pair = List.filter (fun aspect -> is aspect pair = Some Other) Aspect.all

(* Another one as soon as one of them is, and the same only when each of them is. *)
let all_of hows =
  if List.mem (Some Other) hows then Some Other
  else if hows = [] || List.mem None hows then None
  else if List.mem (Some Much_the_same) hows then Some Much_the_same
  else Some Same

let that_are how pairs = List.filter (fun aspect -> all_of (List.map (is aspect) pairs) = Some how) Aspect.all
let differ pairs = that_are Other pairs

(* Two that decide the same colours can still use more of one and less of another,
   and then nobody would call them the same. *)
let is_seen aspect = aspect <> Aspect.Facet Colour

let common = function
  | [] -> None
  | _ :: _ as pairs ->
    Some { Rounds.same = List.filter is_seen (that_are Same pairs); near = that_are Much_the_same pairs }

(* -- Asking the engine. -- *)

let widest_in_both (one : Protocol.drawn) (other : Protocol.drawn) =
  let in_both (shown : Protocol.shown) =
    Option.map (fun there -> shown, there)
      (List.find_opt (fun (there : Protocol.shown) -> String.equal there.frame shown.frame) other.shown) in
  let wider widest (((shown : Protocol.shown), _) as both) = match widest with
    | Some ((before : Protocol.shown), _) when before.width >= shown.width -> widest
    | Some _ | None -> Some both in
  List.fold_left wider None (List.filter_map in_both one.shown)

(* One engine and one browser made both. *)
let compared (kit : Kit.t) (one, (first : Drawings.made)) (other, (second : Drawings.made)) =
  match widest_in_both first.drawn second.drawn with
  | None -> Ok { one; other; at = None }
  | Some (here, there) ->
    let+ alike = Engine.ask ~drawn_by:second.maker kit.engine ~until:kit.until
        (Protocol.alike ~one:here.facts ~other:there.facts) in
    { one; other; at = Some (here.frame, alike) }

let rec each_two = function
  | [] -> []
  | one :: others -> List.map (fun other -> one, other) others @ each_two others

(* What another engine drew is drawn again. A drawing that lacks a font is kept
   by nobody, and would be made once more for each comparison. *)
let by_one_maker (kit : Kit.t) ~engine (before, (first : Drawings.made)) (after, (second : Drawings.made)) =
  if first.maker = second.maker && String.equal first.maker.engine engine then Ok (first, second)
  else Drawings.pair kit.drawings ~engine ~before ~after second ~until:kit.until

let of_drafts (kit : Kit.t) (design : Designs.t) drawings =
  let asked draft = { Drawings.draft; brief = design.brief } in
  let of_two engine (((one : Drafts.t), first), ((other : Drafts.t), second)) =
    let* first, second = Result.map_error (fun ((asked : Drawings.asked), trouble) -> Kit.address asked.draft, trouble)
        (by_one_maker kit ~engine (asked one, first) (asked other, second)) in
    Result.map_error (fun trouble -> Kit.address other, Drawings.Unanswered trouble)
      (compared kit (one.n, first) (other.n, second)) in
  let measured = match each_two drawings with
    | [] -> Ok []
    | ((first, _), _) :: _ as pairs ->
      let* engine = Result.map_error (fun trouble -> Kit.address first, Drawings.Unanswered trouble)
          (Engine.name kit.engine ~until:kit.until) in
      (* All of them are begun before anybody is turned away. *)
      Masc_result_list.map Fun.id (List.map (of_two engine) pairs) in
  match measured with
  | Ok pairs -> Ok (Ok pairs)
  | Error (address, (Goes_on as trouble)) -> Error (Account.undone address ~so:"Nobody was asked" trouble)
  | Error (_, Unanswered (Starting | Not_yet | Maker_changed as trouble)) -> Error (Kit.refusal trouble)
  | Error (address, (Unanswered (Not_here _ | Refused _ | Took_too_long _ | Broke_off _ | Another_build _)
                    | Records _ | Flawed _ as trouble)) ->
    let why, (_ : string list) = Account.not_drawn address trouble in
    Ok (Error why)

(* -- What a Keeper reads of a round that it has asked. -- *)

let because say = if String.equal say "" then "" else ": " ^ say

(* Whether a draft comes out otherwise when it takes this from another one. *)
let brings facet ~from ~into = fst (Foundation.cross [ facet, from ] into) <> into

(* Both say something of it, and it is the same. *)
let decide_the_same foundations { one; other; at = _ } = function
  | Aspect.Build | Content -> false
  | Facet facet ->
    (match List.assoc_opt one foundations, List.assoc_opt other foundations with
     | Some one, Some other ->
       List.exists (fun (line : Foundation.line) -> line.sort = Foundation.Under facet) one.Foundation.lines
       && not (brings facet ~from:one ~into:other || brings facet ~from:other ~into:one)
     | Some (_ : Foundation.t), None | None, (Some _ | None) -> false)

(* What two foundations decide the same differs in the pages only by what was
   written into them. *)
let in_foundations foundations pair aspect = match is aspect pair with
  | Some (Same | Much_the_same) as how -> how
  | (Some Other | None) as how -> if decide_the_same foundations pair aspect then Some Much_the_same else how

(* The engine says it of two. *)
let by_what_stands_there = function
  | { one; other; at = Some (frame, { build = Some { say; _ }; _ }) } :: more ->
    let whose = match more with
      | [] -> ""
      | _ :: _ -> Printf.sprintf "%d and %d " one other in
    Printf.sprintf ", %sat %s%s" whose frame (because say)
  | { at = Some (_, { build = None; _ }) | None; _ } :: _ | [] -> ""

(* There is nothing to choose in these, or less than in what nobody asks about. *)
let one_choice decides pairs ~numbers ~foundations ~also =
  let told aspects ~same ?(near = same) ?(known_by = Fun.const "") instead =
    let is_in pair = all_of (List.map (in_foundations foundations pair) aspects) in
    let leaves_little pair = match is_in pair, also pair with
      | Some Same, _ | Some Much_the_same, _ :: _ -> true
      | Some Much_the_same, [] | (Some Other | None), _ -> false in
    match List.find_opt leaves_little pairs with
    | None -> []
    | Some first ->
      let drafts, among =
        if List.for_all leaves_little pairs then numbers, pairs else [ first.one; first.other ], [ first ] in
      let what = if all_of (List.map is_in among) = Some Same then same else near in
      let others = match List.filter (fun aspect -> not (List.mem aspect aspects)) (differ among) with
        | [] -> "Nothing else that is measured differs either."
        | _ :: _ as others ->
          Printf.sprintf "They differ in %s. Ask about one of these, or %s." (Aspect.in_words others) instead in
      [ Printf.sprintf "This round decides %s, and %s have %s%s." (Decides.text decides)
          (Reply.listed (List.map string_of_int drafts)) what (known_by among); others ] in
  match decides with
  | Decides.Look ->
    told (Decides.about Look) ~same:"the same look" ~near:"the same look in their foundations" "give one another look"
  | Build ->
    told [ Aspect.Build ] ~same:"the same build" ~near:"much the same build" ~known_by:by_what_stands_there
      "give one another build"
  | Parts -> told [ Aspect.Content ] ~same:"the same content" "put other things into one of them"
  | Words -> told [ Aspect.Content ] ~same:"the same content" "put other words into one of them"
  | Ready -> []

(* Whoever picks one of these picks more than they were asked about. *)
let several_choices (design : Designs.t) decides (also, pair) ~numbers ~foundations =
  let word = Decides.text decides and address = Address.draft design.name in
  let what, into, from, wanted = match decides with
    | Decides.Look -> "One page in both looks", pair.one, pair.other, Decides.about decides
    | Build | Parts | Words | Ready ->
      Printf.sprintf "%d in the look of %d" pair.other pair.one, pair.other, pair.one, also in
  (* design_edit refuses a call that would change nothing. *)
  let taken, by_hand = List.partition_map (fun aspect ->
      match aspect, List.assoc_opt into foundations, List.assoc_opt from foundations with
      | Aspect.Facet facet, Some into, Some from when brings facet ~from ~into -> Either.Left facet
      | (Facet _ | Build | Content), (Some _ | None), (Some _ | None) -> Right aspect) wanted in
  let by_a_call = match taken with
    | [] -> []
    | _ :: _ ->
      let take = Drafts.took_json (List.map (fun facet -> facet, address from) taken) in
      [ Printf.sprintf "%s: %s" what (Reply.call Tools.edit_name [ "draft", `String (address into); "take", take ]) ] in
  let by_hand = match decides, taken, by_hand with
    | Look, [], _ -> [ what ^ ": only you can do that." ]
    | Look, _ :: _, _ | (Build | Parts | Words | Ready), _, [] -> []
    | (Build | Parts | Words | Ready), _, _ :: _ ->
      [ Printf.sprintf "The same %s in both: only you can do that." (Aspect.in_words by_hand) ] in
  let stay = List.filter (fun n -> n <> pair.other) numbers in
  (Printf.sprintf "This round decides %s, and %d and %d also differ in %s. Whoever picks one for its %s gets that with \
                   it." word pair.one pair.other (Aspect.in_words also) word
   :: by_a_call)
  @ by_hand
  @ [ Printf.sprintf "Then design_show %s and the new one, which takes this round back."
        (String.concat ", " (List.map string_of_int stay)) ]

let told design decides pairs ~numbers ~foundations =
  let also pair = List.filter (fun aspect -> not (List.mem aspect (Decides.about decides))) (others pair) in
  let most_first (one, _) (other, _) = List.compare_lengths other one in
  match decides, one_choice decides pairs ~numbers ~foundations ~also with
  | Decides.Ready, _ -> []
  | (Look | Build | Parts | Words), (_ :: _ as lines) -> lines
  | (Look | Build | Parts | Words), [] ->
    (match List.stable_sort most_first (List.map (fun pair -> also pair, pair) pairs) with
     | ((_ :: _, _) as most) :: _ -> several_choices design decides most ~numbers ~foundations
     | ([], _) :: _ | [] -> [])

(* -- What it reads of a page that it typed. -- *)

let stands_on (design : Designs.t) (frame, { other; _ }, (built : Protocol.built)) =
  let address = Address.draft design.name other in
  Printf.sprintf "At %s it stands on the skeleton of %s%s. That is as it should be when it takes the place of %s, or \
                  shows the same page in another look. As another build it is one page twice: put something else \
                  first, or divide the page another way." frame address (because built.say) address

let nearest pairs =
  let on_one_skeleton pair = match pair.at, is Aspect.Build pair with
    | Some (frame, { build = Some built; _ }), Some (Same | Much_the_same) -> Some (frame, pair, built)
    | Some (_, { build = Some _; _ }), (Some Other | None) | Some (_, { build = None; _ }), _ | None, _ -> None in
  let nearer ((_, _, (one : Protocol.built)) as before) ((_, _, (other : Protocol.built)) as after) =
    if Laws.at_most other.share one.share then before else after in
  match List.filter_map on_one_skeleton pairs with
  | [] -> None
  | first :: others -> Some (List.fold_left nearer first others)

let beside (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) =
  let drawing (draft : Drafts.t) = Drawings.latest kit.drawings { draft; brief = design.brief } in
  match drawing draft with
  | None -> []
  | Some made ->
    let drafts = match Store.read kit.store (fun db -> Drafts.of_design db design.name) with
      | Ok drafts -> drafts
      (* The store tells its own trouble, and the draft is kept. *)
      | Error (_ : string) -> [] in
    let is_the_last_one (other : Drafts.t) =
      not (List.exists (fun (later : Drafts.t) -> later.parent = Some other.n) drafts) in
    let is_a_choice (other : Drafts.t) =
      other.n <> draft.n && (is_the_last_one other || draft.parent = Some other.n) in
    let there = List.filter_map (fun (other : Drafts.t) -> match drawing other with
        | Some before when before.maker = made.maker -> Some (other.n, before)
        | Some _ | None -> None) (List.filter is_a_choice drafts) in
    (match Masc_result_list.map (compared kit (draft.n, made)) there with
     | Ok pairs -> Option.to_list (Option.map (stands_on design) (nearest pairs))
     (* Whoever drew it hears of the drawing all the same. *)
     | Error trouble ->
       prerr_endline (Printf.sprintf "Design Studio did not hold %s against the other drafts: %s" (Kit.address draft)
                        (Engine.words_of trouble));
       [])
