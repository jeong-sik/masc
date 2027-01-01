module Fields = Json_decode_fields
module Shape = Argument_shape
module Ledger = Server_world_memory
module Positions = Set.Make (Int)
module States = Map.Make (struct
    type t = string * string
    let compare = Stdlib.compare
  end)

open Result.Syntax

type kind = Turn | Task | Goal | Memory | Board | Candle
type mode = Observe | Imagine

type record =
  { kind : kind
  ; state : string
  ; heading : (string * Yojson.Safe.t) list
  ; text : String_util.truncation
  ; next : int option
  ; relations : Ledger.link list
  }

type input = Observed of record | Stored of Ledger.reference

type request =
  { scope : (string * Yojson.Safe.t) list
  ; inputs : input array
  ; target : Ledger.target
  ; incomplete : kind list
  ; period : Ledger.period option
  }

type t =
  { context : (string * Yojson.Safe.t) list
  ; rows : record array
  ; ledger : Ledger.t
  ; target : Ledger.target
  }

type page = { first : int; last : int }

type draft =
  { selected : int list
  ; text : string
  ; sources : int list
  ; objections : int list
  ; other_memory : int list
  }

type verdict = Supported | Unsupported | Insufficient

type stage = Select | Narrate | Review

let stage_name = function Select -> "select" | Narrate -> "narrate" | Review -> "review"

type 'a step =
  { stage : stage
  ; prompt : string
  ; coverage : Ledger.coverage
  ; message : string
  ; schema : Yojson.Safe.t
  ; decode : Yojson.Safe.t -> ('a, string) result
  }

let kind_name = function
  | Turn -> "turn" | Task -> "task" | Goal -> "goal"
  | Memory -> "memory" | Board -> "board" | Candle -> "candle"
;;

let kind = function
  | `String "turn" -> Ok Turn
  | `String "task" -> Ok Task
  | `String "goal" -> Ok Goal
  | `String "memory" -> Ok Memory
  | `String "board" -> Ok Board
  | `String "candle" -> Ok Candle
  | _ -> Error "unknown world source"
;;

let mask text = Secret_key_name.mask_read_text ~redact:Prose_text_mask.redact text

let protected_text = Shape.checked (fun value -> Ok (mask value)) Shape.text

let nonblank json name =
  let* value = Fields.required_string_field json name in
  Shape.read protected_text name (`String value)
;;

(* A protected value can cross the cut. Always mask a complete field first. *)
let excerpt text =
  String_util.utf8_truncate ~max_chars:World_observer_limits.excerpt_chars ~suffix:"…" text
;;

let provider_field name part =
  let value = name, `String (String_util.to_string part) in
  if String_util.was_truncated part then [ value; name ^ "_truncated", `Bool true ] else [ value ]
;;

let optional name encode = function
  | None -> []
  | Some value -> [ name, encode value ]
;;

let integer n = `Int n
let string s = `String s
let numbers ns = `List (List.map integer ns)

(* Wire discriminants, independent of titles and localized descriptions.
   Goal phases share the Patchbay signal vocabulary. A directed post cannot
   enter a provider call even if a client includes it by mistake. *)
let read_state kind json =
  let* value = Fields.required_string_field json "state" in
  let valid =
    match kind with
    | Goal -> Option.is_some (Patchbay_signal.goal_phase_of_string value)
    | Task -> Option.is_some (Masc_domain.Task_status_tag.of_string value)
    | Board ->
      let module Board = Masc_board_handlers.Board_core_classify in
      Option.exists Board.is_listed_visibility (Board.visibility_of_string value)
    | Memory -> false  (* Only the ledger can name a memory's state. *)
    | Turn ->
      (* The turn can be live before any preview has arrived. *)
      String.equal value "running" || Option.is_some (Keeper_turn_preview.activity_of_string value)
    | Candle -> Graphql_candle.is_configuration_state value
  in
  if valid then Ok value else Error "unknown or ineligible world record state"
;;

let observation kind json =
  let* _ =
    Fields.object_fields ~context:"world record"
      ~required:[ "kind"; "state"; "title"; "text" ]
      ~optional:[ "next"; "actor"; "ref"; "at" ] json
  in
  let* state = read_state kind json in
  let* title = Fields.required_string_field json "title" in
  let* text = nonblank json "text" in
  let* ref_id = Fields.optional_string_field json "ref" in
  let* actor = Fields.optional_string_field json "actor" in
  let* at = Fields.optional_int_field json "at" in
  let* next = Fields.optional_int_field json "next" in
  if not (List.for_all String.is_valid_utf_8 (title :: List.filter_map Fun.id [ ref_id; actor ]))
  then Error "invalid world record"
  else (
    let optional_field name = function
      | None -> []
      | Some value -> provider_field name (excerpt (mask value))
    in
    let heading =
      [ "kind", string (kind_name kind); "state", string state ]
      @ provider_field "title" (excerpt (mask title))
      @ optional_field "ref" ref_id @ optional_field "actor" actor
      @ optional "at" integer at @ optional "next" integer next
    in
    Ok (Observed { kind; state; heading; text = excerpt text; next; relations = [] }))
;;

let record json =
  let* source = kind (Fields.member "kind" json) in
  match source with
  | Memory -> Result.map (fun key -> Stored key) (Ledger.reference json)
  | Turn | Task | Goal | Board | Candle -> observation source json
;;

let editions revision current_revision =
  [ "revision", integer revision; "current_revision", Json_encode.option integer current_revision ]
;;

let current_fields revision alignment =
  [ "revision", integer revision
  ; "curator_sources", string (World_memory_sources.alignment_to_string alignment) ]
;;

let memory (item : Ledger.item) =
  (* The store already bounds claims. The last clause may carry the
     exception to a rule, including on the opposing or previous side. *)
  let field value = string (mask value) in
  let link (link : Ledger.link) =
    `Assoc
      [ "from", integer link.source; "to", integer link.target
      ; "kind", string (World_memory_types.edge_kind_to_string link.kind) ]
  in
  let recorded seq = [ "scope", string "change"; "ref", string ("r" ^ string_of_int seq) ] in
  let origin = match item.origin with
    | Ledger.Current_fact { revision; alignment; _ } ->
      ("scope", string "current") :: current_fields revision alignment
    | Other_change seq -> recorded seq
    | Claim_change { seq; revision; current_revision; _ } ->
      recorded seq @ editions revision current_revision
  in
  let heading =
    [ "kind", string (kind_name Memory); "state", string item.state; "title", field item.title ]
    @ origin
    @ (if item.missing_relation then [ "incomplete_relations", `Bool true ] else [])
    @ (match item.context with
       | None -> []
       | Some (Ledger.Previous claim) -> [ "previous_claim", field claim ]
       | Some (Ledger.Opposing claim) -> [ "opposing_claim", field claim ])
    @ optional "actor" field item.actor @ optional "at" integer item.at_ms
    @ (match item.supporters with [] -> [] | names -> [ "supporters", `List (List.map field names) ])
    @ (match item.links with [] -> [] | links -> [ "relations", `List (List.map link links) ])
  in
  (* A free-form reason for linking two facts has no claim-size bound. *)
  { kind = Memory; state = item.state; heading; text = excerpt (mask item.detail)
  ; next = None; relations = item.links }
;;

let valid rows n = n >= 1 && n <= Array.length rows

let linked rows row =
  match row.next with
  | None -> true
  | Some n ->
    valid rows n
    && (match row.kind with
        | Turn -> rows.(n - 1).kind = Task
        | Task -> rows.(n - 1).kind = Goal
        | Goal | Memory | Board | Candle -> false)
;;

(* Counts describe the input to this question, never the whole installation.
   They remain the same for each page, the draft and the review. *)
let counts rows =
  Array.fold_left
    (fun acc row ->
      States.update (kind_name row.kind, row.state)
        (fun count -> Some (1 + Option.value ~default:0 count)) acc)
    States.empty rows
  |> States.bindings
  |> List.map (fun ((kind, state), count) ->
    `Assoc [ "kind", string kind; "state", string state; "count", integer count ])
;;

let read_period json =
  let* bounds = Fields.optional_object_field json "memory_range" in
  match bounds with
  | None -> Ok None
  | Some bounds ->
    let* _ = Fields.object_fields ~context:"memory range" ~required:[ "from_unix"; "to_unix" ]
      ~optional:[ "missing_evidence" ] bounds in
    let* start = Fields.required_nullable_float_field bounds "from_unix" in
    let* finish = Fields.required_nullable_float_field bounds "to_unix" in
    let* expected_missing = Fields.optional_int_field bounds "missing_evidence" in
    let dated value = Float.is_finite value && Option.is_some (Ptime.of_float_s value) in
    (match start, finish with
     | Some from_unix, Some to_unix when dated from_unix && dated to_unix && from_unix < to_unix
                                       && not (Option.exists (fun n -> n < 0) expected_missing) ->
       Ok (Some { Ledger.from_unix; to_unix; expected_missing })
     | _ -> Error "invalid memory range")
;;

(* A listing can stop at its normal boundary and also have a read error.
   Only the two windowed sources may refine an existing gap. Neither can
   downgrade missing evidence found by the ledger. *)
let outside_view fields incomplete =
  let* rows =
    if List.mem_assoc "outside_view" fields
    then Fields.required_list_field (`Assoc fields) "outside_view"
    else Ok []
  in
  let read row =
    let* _ = Fields.object_fields ~context:"listing limit" ~required:[ "kind"; "read_gap" ] row in
    let* source = kind (Fields.member "kind" row) in
    let* read_gap = Fields.required_bool_field row "read_gap" in
    match source with
    | (Board | Task) when List.mem source incomplete -> Ok (source, read_gap)
    | Board | Task | Turn | Goal | Candle | Memory -> Error "unexpected listing limit"
  in
  let* limits = Fields.decode_list "outside_view" read rows in
  let rec encode seen = function
    | [] -> Ok []
    | (source, read_gap) :: rest ->
      if List.mem source seen then Error "duplicate listing limit"
      else
        let+ tail = encode (source :: seen) rest in
        `Assoc [ "kind", string (kind_name source); "read_gap", `Bool read_gap ] :: tail
  in
  let+ items = encode [] limits in
  match items with [] -> [] | _ -> [ "outside_view", `List items ]
;;

let read body =
  let* fields = Server_json_object_body.fields body in
  let json = `Assoc fields in
  let* _ =
    Fields.object_fields ~context:"world observation"
      ~required:[ "mode"; "theme"; "question"; "focus"; "evidence"; "incomplete" ]
      ~optional:[ "compare_to"; "memory_range"; "outside_view"; "memory_matches" ] json
  in
  let* period = read_period json in
  let* mode = Fields.required_string_field json "mode" in
  let* mode =
    match mode with
    | "observe" -> Ok Observe
    | "imagine" -> Ok Imagine
    | _ -> Error "unknown observation mode"
  in
  let* theme = nonblank json "theme" in
  let* words = Fields.required_nullable_nonblank_string_field json "question" in
  let* focus = Fields.required_nullable_int_field json "focus" in
  let* compare_to = Fields.optional_int_field json "compare_to" in
  let* incomplete = Fields.required_list_field json "incomplete" in
  let* incomplete = Fields.decode_list "incomplete" kind incomplete in
  let* limits = outside_view fields incomplete in
  let* rows = Fields.required_list_field json "evidence" in
  let* rows = Fields.decode_list "evidence" record rows in
  let rows = Array.of_list rows in
  let stored_only () = Array.for_all (function Stored _ -> true | Observed _ -> false) rows in
  let* matches =
    if List.mem_assoc "memory_matches" fields
    then Result.map Option.some (Fields.required_int_field json "memory_matches")
    else Ok None
  in
  let* target =
    match focus, compare_to, matches with
    | None, None, None -> Ok Ledger.Scene
    | Some n, None, None when valid rows n -> Ok (Ledger.Pinned n)
    | Some 1, Some 2, None when Array.length rows = 2 && stored_only () ->
      Ok (Ledger.Compare (1, 2))
    | None, None, Some n when valid rows n && stored_only () && Option.is_none period
                              && List.for_all (fun gap -> gap = Memory) incomplete ->
      Ok (Ledger.Matches n)
    | _ -> Error "the focus or comparison does not match the records"
  in
  if Array.length rows = 0
  then Error "expected a nonempty scene with valid paths"
  else if String_util.utf8_length theme > 128
          || Option.exists (fun text ->
            not (String.is_valid_utf_8 text)
            || String_util.utf8_length text > World_observer_limits.question_chars) words
  then Error "expected a short title and question"
  else (
    let+ task =
      match mode, words with
      | Observe, _ -> Ok "observe"
      | Imagine, Some _ -> Ok "imagine"
      | Imagine, None -> Error "an imagined scene needs a question"
    in
    let context =
      [ "mode", string task
      ; "theme", string theme
      ; "question", Json_encode.option (fun text -> string (mask text)) words
      ; "focus", Json_encode.option integer focus
      ; "compare_to", Json_encode.option integer compare_to
      ] @ optional "memory_matches" integer matches @ limits
    in
    { scope = context; inputs = rows; target; incomplete; period })
;;

let target (request : request) = request.target
let period request = request.period

let references request =
  Array.to_list request.inputs
  |> List.mapi (fun i -> function Stored key -> Some (i + 1, key) | Observed _ -> None)
  |> List.filter_map Fun.id
;;

let prepare request ledger =
  let rec resolve acc i =
    if i = Array.length request.inputs then Ok (Array.of_list (List.rev acc))
    else
      let n = i + 1 in
      match request.inputs.(i) with
      | Observed row -> resolve (row :: acc) n
      | Stored _ ->
        (match Ledger.find ledger n with
         | None -> Error "missing memory"
         | Some item -> resolve (memory item :: acc) n)
  in
  let* rows = resolve [] 0 in
  let* () =
    match request.target with
    | Compare (earlier, later) ->
      if Ledger.can_compare ledger ~earlier ~later then Ok ()
      else Error "a comparison needs two ordered changes to one memory"
    | Scene | Pinned _ | Matches _ -> Ok ()
  in
  let scope, missing_changes =
    match Ledger.checked_period ledger with
    | None -> request.scope, false
    | Some { bounds = { from_unix; to_unix; _ }; missing_evidence; first_change_ms; last_change_ms } ->
      let range = `Assoc
        [ "from_unix", `Float from_unix; "to_unix", `Float to_unix
        ; "first_change_ms", Json_encode.option integer first_change_ms
        ; "last_change_ms", Json_encode.option integer last_change_ms
        ; "missing_evidence", integer missing_evidence ]
      in
      ("memory_range", range) :: request.scope, missing_evidence > 0
  in
  let gaps =
    if (missing_changes || Ledger.missing_relation ledger) && not (List.mem Memory request.incomplete) then
      Memory :: request.incomplete
    else request.incomplete
  in
  let incomplete = "incomplete", `List (List.map (fun k -> string (kind_name k)) gaps) in
  if not (Array.for_all (linked rows) rows) then Error "invalid paths"
  else Ok { context = ("counts", `List (counts rows)) :: incomplete :: scope
          ; rows; ledger; target = request.target }
;;

let catalog (scene : t) =
  match scene.target with
  | Scene -> Some { first = 1; last = Array.length scene.rows }
  | Matches last -> Some { first = 1; last }
  | Pinned _ | Compare _ -> None
;;

let split { first; last } =
  if first >= last then None
  else (
    let mid = first + ((last - first) / 2) in
    Some ({ first; last = mid }, { first = mid + 1; last }))
;;

let neighbours scene n ~include_link seen =
  List.fold_left (fun seen (link : Ledger.link) ->
    if include_link link.kind then
      Positions.add (if link.source = n then link.target else link.source) seen
    else seen) seen scene.rows.(n - 1).relations
;;

let with_links scene selected =
  let rec add seen n =
    if Positions.mem n seen then seen
    else (
      let seen = Positions.add n seen in
      match scene.rows.(n - 1).next with
      | None -> seen
      | Some parent -> add seen parent)
  in
  List.fold_left (fun seen n -> neighbours scene n ~include_link:(Fun.const true) (add seen n))
    Positions.empty selected
  |> Positions.elements
;;

let numbered scene ~details n =
  let row = scene.rows.(n - 1) in
  let fields = ("n", integer n) :: row.heading in
  `Assoc (if details then provider_field "text" row.text @ fields else fields)
;;

(* A selector may return no sources. A narrator has to cite records it
   saw. Both preserve the order of the model's distinct choices. *)
let citations ~least ~most item =
  Shape.many ~least ~most item
  |> Shape.marked ("uniqueItems", `Bool true)
  |> Shape.checked (fun ns ->
    if Positions.cardinal (Positions.of_list ns) = List.length ns then Ok ns
    else Error "expected distinct sources")
;;

let requiring_one required sources =
  let matches n = Result.is_ok (Shape.read required "source" (integer n)) in
  sources
  |> Shape.marked ("contains", Shape.schema required)
  |> Shape.checked (fun ns ->
    if List.exists matches ns then Ok ns
    else Error "expected citations grounded in the requested records")
;;

let step scene ~coverage ~stage ~input response =
  let prompt = match stage with
    | Select -> Prompt_names.world_observer_select
    | Narrate -> Prompt_names.world_observer
    | Review -> Prompt_names.world_observer_review
  in
  let name = stage_name stage in
  let schema = Shape.schema response in
  let message = `Assoc (("stage", string name) :: (scene.context @ input)) |> Yojson.Safe.to_string in
  let decode = Shape.read response name in
  { stage; prompt; coverage; message; schema; decode }
;;

let select scene { first; last } =
  let headings = List.init (last - first + 1) (fun i -> numbered scene ~details:false (first + i)) in
  let position = Shape.whole ~least:first ~most:last in
  let sources = citations ~least:0 ~most:(List.length headings) position in
  step scene ~coverage:Ledger.Catalog ~stage:Select
    ~input:[ "catalog", `List headings ] (Shape.closed (Shape.need "sources" sources))
;;

let evidence scene ns = "evidence", `List (List.map (numbered scene ~details:true) ns)

let objections scene sources =
  let include_link = function
    | World_memory_types.Contradicts -> true
    | Refines | Supersedes -> false
  in
  let seen = List.fold_left (fun seen n -> neighbours scene n ~include_link seen)
      Positions.empty sources in
  Positions.diff seen (Positions.of_list sources) |> Positions.elements
;;

let narrate (scene : t) selected =
  let selected, least, required =
    match scene.target with
    | Scene -> selected, 1, None
    | Matches last -> selected, 1, Some (Shape.whole ~least:1 ~most:last)
    | Pinned n -> List.init (Array.length scene.rows) succ, 1, Some (Shape.whole ~least:n ~most:n)
    (* Distinct choices from the two endpoints must include both. *)
    | Compare (first, last) -> [first; last], 2, None
  in
  let allowed = Positions.of_list selected in
  let position =
    Shape.count
    |> Shape.marked ("enum", numbers (Positions.elements allowed))
    |> Shape.checked (fun n ->
      if Positions.mem n allowed then Ok n else Error "reference outside the offered records")
  in
  let choices = citations ~least ~most:(Positions.cardinal allowed) position in
  let choices = match required with
    | None -> choices
    | Some focus -> requiring_one focus choices
  in
  let response = Shape.(closed (
    let+ text = need "text" protected_text
    and+ sources = need "sources" choices in
    let objections = objections scene sources in
    let extra = List.filter (fun n -> not (Positions.mem n allowed)) objections in
    let accounted = Positions.of_list (sources @ objections) in
    let other_memory = List.filter (fun n ->
      scene.rows.(n - 1).kind = Memory && not (Positions.mem n accounted)) selected in
    { selected = selected @ extra; text; sources; objections; other_memory }))
  in
  step scene ~coverage:(Ledger.Used selected) ~stage:Narrate ~input:[ evidence scene selected ] response
;;

let review scene draft =
  (* A later observation can qualify a claim without any recorded edge.
     Keep those records separate from both citations and known objections. *)
  let input = [ evidence scene draft.sources; "draft", string draft.text ] in
  let include_records name rows input =
    match rows with
    | [] -> input
    | _ :: _ -> (name, `List (List.map (numbered scene ~details:true) rows)) :: input
  in
  let input = input
    |> include_records "counterevidence" draft.objections
    |> include_records "other_memory" draft.other_memory in
  let verdict = Shape.one_of
      [ "supported", Supported; "unsupported", Unsupported; "insufficient", Insufficient ]
  in
  step scene ~coverage:(Ledger.Used draft.selected) ~stage:Review ~input
    (Shape.closed (Shape.need "verdict" verdict))
;;

let publish scene ~selectors ~narrator ~reviewer draft =
  (* A historical address can remain stable while its active revision
     changes between the browser read and admission. Bind the answer to
     exactly the comparison the providers saw, including uncited records. *)
  let edition n =
    match Ledger.find scene.ledger n with
    | Some { origin = Claim_change { revision; current_revision; _ }; _ } ->
      Some (`Assoc (("n", integer n) :: editions revision current_revision))
    | Some { origin = (Current_fact _ | Other_change _); _ } | None -> None
  in
  let classification n =
    match Ledger.find scene.ledger n with
    | Some { origin = Current_fact { revision; alignment; _ }; _ } ->
      Some (`Assoc (("n", integer n) :: current_fields revision alignment))
    | Some { origin = (Claim_change _ | Other_change _); _ } | None -> None
  in
  `Assoc
    [ "runtime_id", string narrator
    ; "selector_runtime_ids", `List (List.map string selectors)
    ; "reviewer_runtime_id", string reviewer
    ; "selected", numbers draft.selected
    ; "sources", numbers draft.sources
    ; "reviewed_memory", numbers (draft.objections @ draft.other_memory)
    ; "memory_editions", `List (List.filter_map edition draft.selected)
    ; "memory_classifications", `List (List.filter_map classification draft.selected)
    ; "text", string draft.text
    ]
;;
