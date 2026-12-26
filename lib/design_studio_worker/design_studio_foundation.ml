module Laws = Design_lines_laws

type facet = Colour | Type | Scale | Space | Shape | Motion

let facets = [ Colour; Type; Scale; Space; Shape; Motion ]

let facet_text = function
  | Colour -> "colour"
  | Type -> "type"
  | Scale -> "scale"
  | Space -> "space"
  | Shape -> "shape"
  | Motion -> "motion"

let facet = Argument_shape.one_of (List.map (fun facet -> facet_text facet, facet) facets)

let by_facet value = Argument_shape.(
    let of_one facet rest =
      let+ given = may (facet_text facet) value and+ rest = rest in
      Option.to_list (Option.map (fun value -> facet, value) given) @ rest in
    closed (List.fold_right of_one facets (let+ () = nothing in [])))

type sort =
  | Top
  | Under of facet
  | Promise of facet option

let sort_text = function
  | Top -> "top"
  | Under facet -> facet_text facet
  | Promise None -> "keep"
  | Promise (Some facet) -> "keep " ^ facet_text facet

let sorts = Top :: Promise None :: List.concat_map (fun facet -> [ Under facet; Promise (Some facet) ]) facets

type said = { written : string; wrong : string option }
type line = (string, sort, said) Laws.line
type t = { name : string; about : string option; lines : line list }

let line : line Argument_shape.t = Argument_shape.(closed (
    let+ key = need "key" text and+ sort = need "sort" (one_of (List.map (fun sort -> sort_text sort, sort) sorts))
    and+ needs = need "needs" (many text) and+ written = need "text" text and+ wrong = may "wrong" text in
    { Laws.key; sort; needs; text = { written; wrong } }))

let shape = Argument_shape.(closed (
    let+ name = need "name" text and+ about = may "about" any_text and+ lines = need "lines" (many line) in
    { name; about; lines }))

let optional key value = Option.to_list (Option.map (fun text -> key, `String text) value)

let line_json (line : line) : Yojson.Safe.t =
  `Assoc ([ "key", `String line.key; "sort", `String (sort_text line.sort);
            "needs", `List (List.map (fun name -> `String name) line.needs); "text", `String line.text.written ]
          @ optional "wrong" line.text.wrong)

let to_json { name; about; lines } : Yojson.Safe.t =
  `Assoc ([ "name", `String name ] @ optional "about" about @ [ "lines", `List (List.map line_json lines) ])

let is_promise (line : line) = match line.sort with Promise _ -> true | Top | Under _ -> false

let text { name; about; lines } =
  let written chosen = List.filter_map (fun (line : line) -> if chosen line then Some line.text.written else None) lines in
  let under facet = match written (fun line -> line.sort = Under facet) with
    | [] -> []
    | found -> facet_text facet :: List.map (fun text -> "  " ^ text) found in
  let title = "foundation " ^ name ^ Option.fold about ~none:"" ~some:(Printf.sprintf " \"%s\"") in
  String.concat "\n"
    ((title :: written (fun line -> line.sort = Top)) @ List.concat_map under facets @ written is_promise)

(* -- The order of its names. -- *)

type flaw =
  | Cannot_be_read of line list
  | Decided_twice of string
  | One_in_css of { first : string; later : string }
  | Lacks of { who : string; what : string }
  | Runs_in_a_circle of string list

let in_css name = "--" ^ String.map (function '.' -> '-' | letter -> letter) name

(* The engine tells of it when a foundation comes whole. Here a line is added, or
   a facet is taken from a draft that spells the name in the other way. *)
let rec two_in_one = function
  | [] -> None
  | first :: more ->
    (match List.find_opt (fun name -> String.equal (in_css first) (in_css name)) more with
     | Some later -> Some (One_in_css { first; later })
     | None -> two_in_one more)

(* A promise needs names and nothing needs a promise, so a name that a promise
   lacks is found here, too. *)
let order = function
  | None -> Ok []
  | Some { lines; _ } ->
    (match List.filter (fun (line : line) -> Option.is_some line.text.wrong) lines with
     | _ :: _ as wrong -> Error (Cannot_be_read wrong)
     | [] ->
       (match Laws.order String.equal lines with
        | Laws.Ordered keys ->
          let promises, names = List.partition is_promise lines in
          let keys_of = List.map (fun (line : line) -> line.key) in
          (match two_in_one (keys_of names) with
           | Some flaw -> Error flaw
           | None ->
             let promises = keys_of promises in
             Ok (List.filter (fun key -> not (List.mem key promises)) keys))
        | Twice key -> Error (Decided_twice key)
        | Missing (who, what) -> Error (Lacks { who; what })
        | Circle keys -> Error (Runs_in_a_circle keys)))

(* -- What mends a flaw. -- *)

type mending =
  | Write of string
  | Drop of string

let mending { lines; _ } flaw =
  let line_of key = Option.to_list (List.find_opt (fun (line : line) -> String.equal line.key key) lines) in
  let at_fault = match flaw with
    | Cannot_be_read wrong -> wrong
    | Decided_twice key | One_in_css { first = _; later = key } | Lacks { who = key; what = _ }
    | Runs_in_a_circle (key :: _) -> line_of key
    | Runs_in_a_circle [] -> [] in
  (* A line that says no name is known by all that it says. *)
  let says_no_name (line : line) = String.equal line.key line.text.written in
  let names = List.filter (fun line -> not (is_promise line || says_no_name line)) lines in
  let has_the_name_of_another (line : line) =
    match List.find_opt (fun (name : line) -> String.equal (in_css name.key) (in_css line.key)) names with
    | Some first -> not (String.equal first.key line.key)
    | None -> false in
  let mend (line : line) =
    if is_promise line then [ Drop line.key; Write "keep " ]
    else if says_no_name line || has_the_name_of_another line then [ Drop line.key ]
    else [ Write (line.key ^ " = ") ] in
  (* To drop one line two times is refused. *)
  let rec once = function
    | [] -> []
    | (line : line) :: more ->
      line :: once (List.filter (fun (other : line) -> not (String.equal other.key line.key)) more) in
  List.concat_map mend (once at_fault)

(* -- Another foundation out of this one. -- *)

type change = (string, sort, said) Laws.change

let change : change Argument_shape.t = Argument_shape.(closed (
    that (function
        | Some line, None -> Ok (Laws.Put line)
        | None, Some key -> Ok (Laws.Drop key)
        | Some _, Some _ | None, None -> Error "a change sets one line or drops one")
      (let+ set = may "set" line and+ drop = may "drop" text in set, drop)))

let amend changes foundation = match Laws.amend String.equal changes foundation.lines with
  | Laws.Amended lines -> Ok { foundation with lines }
  | Not_there key -> Error key

let cross taken foundation =
  let take (lines, stayed) facet = match List.assoc_opt facet taken with
    | None -> lines, stayed
    | Some from ->
      let lines, kept = Laws.take String.equal (fun sort -> sort = Under facet) lines from.lines in
      let kept = match stayed with
        | None -> kept
        | Some stayed -> List.filter (fun name -> List.mem name kept) stayed in
      lines, Some kept in
  let lines, stayed = List.fold_left take (foundation.lines, None) facets in
  let stayed = Option.value stayed ~default:[] in
  let is_taken (line : line) = List.exists (fun (facet, _) -> line.sort = Under facet) taken in
  { foundation with lines },
  List.filter_map (fun (line : line) ->
      if is_taken line && List.mem line.key stayed then Some line.key else None) lines

(* Whoever writes a line aligns it as they like. *)
let words_of line = List.filter (fun word -> not (String.equal word "")) (String.split_on_char ' ' line)

let differ foundations =
  let under facet = function
    | None -> []
    | Some { lines; _ } ->
      List.sort (List.compare String.compare) (List.filter_map (fun (line : line) ->
          if line.sort = Under facet then Some (words_of line.text.written) else None) lines) in
  let is_not_the_same facet = match List.map (under facet) foundations with
    | [] -> false
    | first :: others -> List.exists (fun other -> other <> first) others in
  List.filter is_not_the_same facets

let changed before after =
  let names = function
    | None -> []
    | Some { lines; _ } -> List.filter (fun line -> not (is_promise line)) lines in
  let before = names before and after = names after in
  let find lines key = List.find_opt (fun (line : line) -> String.equal line.key key) lines in
  List.map (fun (line : line) -> line.key) (before @ after)
  |> List.sort_uniq String.compare
  |> List.filter (fun key -> find before key <> find after key)
