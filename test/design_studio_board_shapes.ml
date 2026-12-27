(* What the board of the dashboard can read, as
   dashboard/src/workspaces/design-board/design-answers.ts has it, for the tests
   of masc.design_studio_worker. *)

open Design_studio_worker
open Argument_shape

(* What the worker can say. The test of the board reads it, too
   (dashboard/src/workspaces/design-board/design-answers.test.ts), so a field or a
   word that only one side knows stops one of the two tests. It is read as soon as
   a test begins that has this module, so each of them names the file in its deps. *)
let example = Yojson.Safe.from_file "../dashboard/src/api/fixtures/design-studio-answers.json"

(* The words that stand there under this name, wherever it is. *)
let rec words_under name : Yojson.Safe.t -> string list = function
  | `Assoc fields ->
    List.concat_map (fun (key, value) -> match value with
        | `String word when String.equal key name -> [ word ]
        | value -> words_under name value) fields
  | `List list -> List.concat_map (words_under name) list
  | _ -> []

let from_one = whole ~least:1 ~most:largest

let word name =
  one_of (List.map (fun word -> word, word) (List.sort_uniq String.compare (words_under name example)))

let or_null shape = checked (function
    | `Null -> Ok None
    | value -> Result.map Option.some (read shape "it" value)) anything

let shot = closed (
    let+ frame = need "frame" text and+ _ = need "width" from_one and+ _ = need "height" from_one
    and+ _ = need "picture" Words.sha and+ _ = need "glance" Words.sha in
    frame)

let promise = closed (
    let+ what = need "text" text and+ verdict = need "verdict" (word "verdict") and+ say = need "say" any_text in
    String.concat ", " [ verdict; what; say ])

(* Some of it can lie beside the page. *)
let spot = closed (
    let anywhere = whole ~least:(- largest) ~most:largest in
    let+ x = need "x" anywhere and+ y = need "y" anywhere and+ width = need "width" from_one
    and+ height = need "height" from_one in
    Printf.sprintf "%dx%d at (%d, %d)" width height x y)

let flaw = closed (
    let+ check = need "check" text and+ at = need "at" (by_name (many ~least:1 spot)) in
    String.concat "; " (check :: List.map (fun (frame, spots) -> frame ^ ": " ^ String.concat ", " spots) at))

(* Where something was on the draft before, and where it is now. *)
let since = closed (
    let moved = closed (
        let+ was = need "was" (many spot) and+ is = need "is" (many spot) in
        Printf.sprintf "[%s] -> [%s]" (String.concat ", " was) (String.concat ", " is)) in
    let+ changed = need "changed" (by_name moved) and+ unasked = need "unasked" (by_name moved) in
    let told = List.map (fun (frame, moved) -> frame ^ ": " ^ moved) in
    told changed, told unasked)

type draft = {
  n : int; state : string; why : string option; frames : string list; faults : int; flaws : string list;
  promises : string list }

let draft = closed (
    let+ n = need "n" from_one and+ _ = need "from" (or_null from_one) and+ _ = need "took" (Foundation.by_facet text)
    and+ _ = need "wears" (or_null text) and+ _ = need "note" any_text and+ _ = need "who" any_text
    and+ _ = need "at" number and+ state = need "state" (word "state")
    and+ why = may "why" text and+ frames = need "shots" (many shot) and+ faults = need "faults" count
    and+ flaws = need "flaws" (many flaw) and+ _ = need "report" (many any_text)
    and+ promises = need "promises" (many promise) in
    { n; state; why; frames; faults; flaws; promises })

let answer = closed (
    let+ said = need "answer" (word "answer") and+ draft = may "draft" from_one
    and+ _ = need "because" (many Foundation.facet) and+ words = need "words" any_text
    and+ who = need "who" any_text and+ _ = need "at" number in
    draft, String.concat " " [ who; said; words ])

let round = closed (that (function
    | _, order, Some (Some draft, _), _ when not (List.mem draft order) ->
      Error "the answer names a draft that was not shown"
    | n, _, Some (_, answer), None -> Ok (Printf.sprintf "%d %s" n answer)
    | n, _, None, Some why -> Ok (Printf.sprintf "%d withdrawn: %s" n why)
    | n, _, None, None -> Ok (Printf.sprintf "%d open" n)
    | _, _, Some _, Some _ -> Error "it was answered and withdrawn")
    (let+ _ = need "design" text and+ n = need "round" from_one and+ _ = need "ask" text
     and+ _ = need "question" any_text and+ order = need "order" (many ~least:1 from_one)
     and+ _ = need "differ" (many Foundation.facet) and+ _ = need "shown" (by_name (many shot))
     and+ _ = need "who" any_text and+ _ = need "at" number and+ answer = need "answer" (or_null answer)
     and+ withdrawn = need "withdrawn" (or_null any_text) in
     n, order, answer, withdrawn))

let card = closed (
    let+ design = need "design" text and+ _ = need "brief" any_text and+ _ = need "owner" any_text
    and+ drafts = need "drafts" from_one and+ last = need "last" draft and+ release = need "release" (or_null text)
    and+ _ = need "at" number in
    Printf.sprintf "%s: %d drafts, the last one is %d. Out: %s" design drafts last.n (Option.value release ~default:""))

let next = may "next_offset" from_one

let front = closed (
    let+ waiting = need "waiting" (many round) and+ cards = need "cards" (by_name card)
    and+ designs = need "designs" (many card) and+ next = next in
    waiting, cards, designs, next)

let pin = closed (
    let+ id = need "id" from_one and+ draft = need "draft" from_one and+ frame = need "frame" text
    and+ x = need "x" count and+ y = need "y" count and+ mark = may "mark" any_text and+ on = may "on" any_text
    and+ say = need "say" any_text and+ _ = need "at" number in
    let there = String.concat " " (Option.to_list mark @ Option.to_list on) in
    id, Printf.sprintf "%d at %s (%d, %d) [%s]: %s" draft frame x y there say)

let release = closed (
    let chosen = closed (
        let+ who = need "who" any_text and+ round = need "round" from_one and+ _ = need "at" number in
        Printf.sprintf "%s in round %d" who round) in
    let+ version = need "version" text and+ draft = need "draft" from_one and+ kind = need "kind" (word "kind")
    and+ _ = need "at" number and+ who = need "who" any_text and+ chosen = need "chosen" (or_null chosen)
    and+ tar = need "tar" Words.sha and+ bytes = need "bytes" from_one in
    let chosen = Option.value chosen ~default:"nobody" in
    Printf.sprintf "%s %s, draft %d by %s, chosen by %s" version kind draft who chosen, (tar, bytes))

let readers = need "readers" (many any_text)

type story = {
  drafts : draft list; rounds : string list; pins : (int * string) list; releases : (string * (string * int)) list;
  let_in : string list; next : int option }

let story = closed (
    let+ _ = need "design" text and+ _ = need "brief" any_text and+ _ = need "lang" any_text
    and+ _ = need "frames" (many text) and+ _ = need "owner" any_text and+ let_in = readers
    and+ drafts = need "drafts" (many draft) and+ rounds = need "rounds" (many round)
    and+ pins = need "pins" (many pin) and+ releases = need "releases" (many release) and+ next = next in
    { drafts; rounds; pins; releases; let_in; next })

type piece = { media : string; bytes : int; from : int; base64 : string; next : int option }

let piece = closed (
    let+ _ = need "sha" Words.sha and+ media = need "type" text and+ bytes = need "bytes" from_one
    and+ from = need "from" count and+ base64 = need "base64" text and+ next = may "next" from_one in
    { media; bytes; from; base64; next })
