(* What the board of the dashboard can read, as
   dashboard/src/workspaces/design-board/design-answers.ts has it, for the tests
   of masc.design_studio_worker. *)

open Design_studio_worker
open Argument_shape

(* What the worker can say. The test of the board reads it, too
   (dashboard/src/workspaces/design-board/design-answers.test.ts), so a field or a
   word that only one side knows stops one of the two tests. *)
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
    and+ _ = need "picture" Words.sha and+ _ = need "glance" Words.sha and+ _ = may "render" Words.sha in
    frame)

let promise = closed (
    let+ what = need "text" text and+ verdict = need "verdict" (word "verdict") and+ say = need "say" any_text in
    String.concat ", " [ verdict; what; say ])

type draft = {
  n : int; state : string; why : string option; frames : string list; page : string option; faults : int;
  promises : string list; implementation : string option }

let draft = closed (
    let+ n = need "n" from_one and+ _ = need "from" (or_null from_one) and+ _ = need "took" (Foundation.by_facet text)
    and+ _ = need "wears" (or_null text) and+ _ = need "note" any_text and+ _ = need "who" any_text
    and+ _ = need "at" number and+ state = need "state" (word "state")
    and+ why = may "why" text and+ frames = need "shots" (many shot) and+ page = may "page" Words.sha
    and+ faults = need "faults" count
    and+ implementation = may "implementation" text
    and+ _ = need "report" (many any_text) and+ promises = need "promises" (many promise) in
    { n; state; why; frames; page; faults; promises; implementation })

(* An account, or nothing. *)
let person = need "who" (or_null any_text)

let answer = closed (
    let+ said = need "answer" (word "answer") and+ draft = may "draft" from_one
    and+ _ = need "because" (many Foundation.facet) and+ words = need "words" any_text
    and+ who = person and+ _ = need "at" number in
    draft, String.concat " " [ Option.value who ~default:"no account"; said; words ])

let above = closed (
    let+ what = need "what" (word "what") and+ say = need "say" text in
    what, say)

let round = closed (that (function
    | _, order, Some (Some draft, _), _ when not (List.mem draft order) ->
      Error "the answer names a draft that was not shown"
    | n, _, Some (_, answer), None -> Ok (Printf.sprintf "%d %s" n answer)
    | n, _, None, Some why -> Ok (Printf.sprintf "%d withdrawn: %s" n why)
    | n, _, None, None -> Ok (Printf.sprintf "%d open" n)
    | _, _, Some _, Some _ -> Error "it was answered and withdrawn")
    (let+ _ = need "design" text and+ n = need "round" from_one and+ _ = need "ask" text
     and+ _ = need "question" any_text and+ _ = need "decides" (or_null above)
     and+ _ = need "because" (or_null text) and+ order = need "order" (many ~least:1 from_one)
     and+ _ = need "differ" (many Foundation.facet) and+ _ = need "shown" (by_name (many shot))
     and+ _ = need "who" any_text and+ _ = need "at" number and+ answer = need "answer" (or_null answer)
     and+ withdrawn = need "withdrawn" (or_null any_text) in
     n, order, answer, withdrawn))

let card = closed (
    let+ design = need "design" text and+ project = may "project" text and+ wears = may "wears" text
    and+ _ = need "brief" any_text and+ _ = need "owner" any_text and+ drafts = need "drafts" from_one
    and+ last = need "last" draft and+ release = need "release" (or_null text) and+ _ = need "at" number in
    let told what = Option.fold ~none:"" ~some:(fun name -> what ^ name) in
    Printf.sprintf "%s: %d drafts, the last one is %d. Out: %s%s%s" design drafts last.n
      (Option.value release ~default:"") (told ". In: " project) (told ". Wears: " wears))

let next = may "next_offset" from_one

let front = closed (
    let+ waiting = need "waiting" (many round) and+ cards = need "cards" (by_name card)
    and+ designs = need "designs" (many card) and+ next = next in
    waiting, cards, designs, next)

(* What is told of a picture when nothing else of its draft is. *)
let drawing =
  let+ state = need "state" (word "state") and+ _ = may "why" text and+ frames = need "shots" (many shot) in
  String.concat " " (state :: frames)

let keepers = need "keepers" (many any_text)

type project = { keepers : string list; designs : string list; foundations : string list; parts : string list }

let project = closed (
    let in_which = need "designs" (many ~least:1 text) in
    let design = closed (
        let+ design = need "design" text and+ draft = need "draft" from_one and+ drawing = drawing in
        Printf.sprintf "%s/%d %s" design draft drawing) in
    let foundation = closed (
        let+ name = need "name" text and+ _ = need "about" (or_null any_text) and+ designs = in_which
        and+ drawing = drawing in
        Printf.sprintf "%s in %s: %s" name (String.concat ", " designs) drawing) in
    let part = closed (
        let+ name = need "name" text and+ designs = in_which and+ alike = need "alike" flag in
        Printf.sprintf "%s in %s%s" name (String.concat ", " designs) (if alike then "" else ", not alike")) in
    let+ _ = need "project" text and+ keepers = keepers and+ designs = need "designs" (many design)
    and+ foundations = need "foundations" (many foundation) and+ parts = need "parts" (many part) in
    { keepers; designs; foundations; parts })

let pin = closed (
    let+ id = need "id" from_one and+ draft = need "draft" from_one and+ frame = need "frame" text
    and+ x = need "x" count and+ y = need "y" count and+ mark = may "mark" any_text and+ on = may "on" any_text
    and+ _ = may "picture" Words.sha and+ _ = may "picked" text and+ say = need "say" any_text
    and+ who = may "who" text and+ _ = need "at" number in
    let there = String.concat " " (Option.to_list mark @ Option.to_list on)
    and by = Option.fold who ~none:"" ~some:(fun name -> " by " ^ name) in
    id, Printf.sprintf "%d at %s (%d, %d) [%s]%s: %s" draft frame x y there by say)

(* The draft that a person made of another one by hand. *)
let kept = closed (
    let+ n = need "draft" from_one and+ from = need "from" from_one and+ state = need "state" (word "state") in
    n, from, state)

let release = closed (
    let chosen = closed (
        let+ who = person and+ round = need "round" from_one and+ _ = need "at" number in
        Printf.sprintf "%s in round %d" (Option.value who ~default:"no account") round) in
    let+ version = need "version" text and+ draft = need "draft" from_one and+ kind = need "kind" (word "kind")
    and+ _ = need "at" number and+ who = need "who" any_text and+ chosen = need "chosen" (or_null chosen)
    and+ tar = need "tar" Words.sha and+ bytes = need "bytes" from_one in
    let chosen = Option.value chosen ~default:"nobody" in
    Printf.sprintf "%s %s, draft %d by %s, chosen by %s" version kind draft who chosen, (tar, bytes))

type code = {
  tar : string; bytes : int; files : (string * (int * int * string * bool)) list; begins : Yojson.Safe.t option }

(* How to begin with it is for the board alone, whose test reads that in the example. *)
let release_files = closed (
    let file = closed (
        let+ path = need "path" text and+ offset = need "from" from_one and+ length = need "bytes" count
        and+ sha = need "sha" Words.sha and+ plain = need "text" flag in
        path, (offset, length, sha, plain)) in
    let+ tar = need "tar" Words.sha and+ bytes = need "bytes" from_one and+ files = need "files" (many file)
    and+ begins = may "begin" anything in
    { tar; bytes; files; begins })

(* The files of a draft. There are none yet while they are packed. *)
let code = closed (need "code" (or_null release_files))

let readers = need "readers" (many any_text)

type story = {
  project : string option; drafts : draft list; rounds : string list; pins : (int * string) list; releases : (string * (string * int)) list;
  let_in : string list; next : int option }

let story = closed (
    let+ _ = need "design" text and+ project = may "project" text and+ _ = need "brief" any_text
    and+ _ = need "lang" any_text and+ _ = need "frames" (many text) and+ _ = need "owner" any_text and+ let_in = readers
    and+ drafts = need "drafts" (many draft) and+ rounds = need "rounds" (many round)
    and+ pins = need "pins" (many pin) and+ releases = need "releases" (many release) and+ next = next in
    { project; drafts; rounds; pins; releases; let_in; next })

type piece = { sha : string; media : string; bytes : int; from : int; base64 : string; next : int option }

let piece = closed (
    let+ sha = need "sha" Words.sha and+ media = need "type" text and+ bytes = need "bytes" from_one
    and+ from = need "from" count and+ base64 = need "base64" text and+ next = may "next" from_one in
    { sha; media; bytes; from; base64; next })

(* A piece of each, or why there is none. *)
let pictures =
  let unread = closed (let+ sha = need "sha" Words.sha and+ say = need "say" text in sha, say) in
  let one = checked (fun value -> match read piece "it" value with
      | Ok piece -> Ok (Either.Left piece)
      | Error _ -> Result.map Either.right (read unread "it" value)) anything in
  closed (need "pictures" (many ~least:1 one))
