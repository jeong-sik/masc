module T = Fusion_types
module P = Fusion_policy

type node = Input | Seat of T.seat | Output
type cable = { source : node; target : node }
type t = cable list

let equal_node a b = a = b
let ( let* ) = Result.bind

let node_to_yojson = function
  | Input -> `Assoc ["kind",`String "input"]
  | Output -> `Assoc ["kind",`String "output"]
  | Seat (T.Panel_seat id) -> `Assoc ["kind",`String "panel"; "id",`String id]
  | Seat (T.Judge_seat role) ->
      let fields = match role with
        | First id -> ["id",`String id] | Stage_meta index -> ["index",`Int index]
        | Single | Meta | Refine_pass | Final_meta -> [] in
      `Assoc (["kind",`String "judge"; "role",`String (T.judge_role_kind_label (T.judge_role_kind role))] @ fields)

let node_to_string node = Yojson.Safe.to_string (node_to_yojson node)
let ordered = List.sort (fun (a,_) (b,_) -> String.compare a b)
let node_of_yojson = function
  | `Assoc raw ->
      (match ordered raw with
       | ["kind",`String "input"] -> Ok Input
       | ["kind",`String "output"] -> Ok Output
       | ["id",`String id; "kind",`String "panel"] when String.trim id<>"" -> Ok (Seat (T.Panel_seat id))
       | ["id",`String id; "kind",`String "judge"; "role",`String "first"] when String.trim id<>"" ->
           Ok (Seat (T.Judge_seat (T.First id)))
       | ["index",`Int index; "kind",`String "judge"; "role",`String "stage_meta"]
         when index > 0 -> Ok (Seat (T.Judge_seat (T.Stage_meta index)))
       | ["kind",`String "judge"; "role",`String name] ->
           let* kind = T.judge_role_kind_of_label name in
           (match kind with
            | Judge_single -> Ok (Seat (T.Judge_seat Single)) | Judge_meta -> Ok (Seat (T.Judge_seat Meta))
            | Judge_refine -> Ok (Seat (T.Judge_seat Refine_pass)) | Judge_final_meta -> Ok (Seat (T.Judge_seat Final_meta))
            | Judge_first | Judge_stage_meta -> Error "Fusion judge node lacks its identity")
       | _ -> Error "invalid or ambiguous Fusion seat node")
  | _ -> Error "Fusion seat node must be an object"

let to_yojson graph =
  `Assoc ["cables", `List (List.map (fun c -> `Assoc ["source",node_to_yojson c.source; "target",node_to_yojson c.target]) graph)]
let of_yojson = function
  | `Assoc ["cables",`List raw] ->
      let cable = function
        | `Assoc fields ->
            (match ordered fields with
             | ["source",source; "target",target] ->
                 let* source = node_of_yojson source in
                 let* target = node_of_yojson target in Ok {source;target}
             | _ -> Error "Fusion seat cable requires exactly one source and target")
        | _ -> Error "Fusion seat cable must be an object" in
      let rec read acc = function
        | [] -> Ok (List.rev acc)
        | row :: rest -> let* value = cable row in read (value::acc) rest in
      read [] raw
  | _ -> Error "Fusion seat graph requires exactly one cables array"

let judge_catalog (p:P.preset) =
  let main : P.judge_spec =
    {jmodel=p.judge; jlabel=""; jsystem_prompt=p.judge_system_prompt; jweb_tools=false;
     jmax_output_tokens=p.judge_max_output_tokens; jtimeout_s=p.judge_timeout_s} in
  let first (spec:P.judge_spec) =
    let identity = P.panelist_id ~label:spec.jlabel ~model:spec.jmodel in T.First identity,(identity,spec) in
  List.map first p.judges @ [T.Single,(P.panelist_id ~label:"single" ~model:p.judge, main)]

let panel_node id = Seat (T.Panel_seat id)
let judge_node role = Seat (T.Judge_seat role)
let nodes preset =
  let p = P.Validated_preset.preset preset in
  Input :: (List.map panel_node (P.preset_panelist_ids p)
    @ List.map (fun (role,_) -> judge_node role) (judge_catalog p) @ [Output])

let default preset =
  let p = P.Validated_preset.preset preset in
  let panels = List.map panel_node (P.preset_panelist_ids p) in
  let firsts = List.filter_map (fun (role,_) -> if T.equal_judge_role role T.Single then None else Some (judge_node role)) (judge_catalog p) in
  let main = judge_node T.Single in
  let connect sources targets = List.concat_map (fun source -> List.map (fun target -> {source;target}) targets) sources in
  connect [Input] panels @
  (match firsts with [] -> connect panels [main] | _::_ -> connect panels firsts @ connect firsts [main])
  @ [{source=main;target=Output}]

type error =
  | Policy_denied of T.deny_reason
  | Profile_unavailable of string
  | Unknown_seat of T.seat
  | Invalid_cable of cable
  | Duplicate_cable of cable
  | Cycle of node
  | Missing_output
  | Multiple_outputs
  | Unreachable_output
  | Panel_results_mismatch of {expected:string list;actual:string list}

let error_to_string = function
  | Profile_unavailable detail -> detail
  | Policy_denied T.Disabled -> "Fusion policy is disabled"
  | Policy_denied (T.Preset_unknown name) -> Printf.sprintf "unknown Fusion preset %S" name
  | Policy_denied T.Depth_exceeded -> "nested Fusion computation is disabled"
  | Policy_denied (T.Roster_invalid detail) -> detail
  | Unknown_seat seat -> "seat is absent from the effective Fusion preset: " ^ node_to_string (Seat seat)
  | Invalid_cable c -> "incompatible Fusion cable: " ^ node_to_string c.source ^ " -> " ^ node_to_string c.target
  | Duplicate_cable c -> "duplicate Fusion cable: " ^ node_to_string c.source ^ " -> " ^ node_to_string c.target
  | Cycle node -> "cycle through Fusion seat " ^ node_to_string node
  | Missing_output -> "Fusion output needs a judge"
  | Multiple_outputs -> "Fusion output has more than one judge"
  | Unreachable_output -> "no path connects the Fusion input to its output"
  | Panel_results_mismatch {expected;actual} -> Printf.sprintf "Fusion panel returned [%s], expected [%s]"
      (String.concat ", " actual) (String.concat ", " expected)

type judge_step = {
  role : T.judge_role;
  identity : string;
  spec : P.judge_spec;
  panel_inputs : string list;
  judge_inputs : T.judge_role list;
}

type plan = {
  preset : P.Validated_preset.t;
  panels : P.panel_group list;
  judge_waves : judge_step list list;
  terminal : T.judge_role;
}

module Node = struct type t = node let compare = Stdlib.compare end
module Nodes = Set.Make(Node)
module Edges = Set.Make(struct type t = cable let compare = Stdlib.compare end)
module Adj = Map.Make(Node)
let neighbours table node = Option.value ~default:[] (Adj.find_opt node table)

let reachable table start =
  let rec visit seen = function
    | [] -> seen
    | n::rest when Nodes.mem n seen -> visit seen rest
    | n::rest -> visit (Nodes.add n seen) (neighbours table n @ rest) in
  visit Nodes.empty [start]

let valid_direction c = match c.target with
  | Input -> false
  | Seat (T.Panel_seat _) -> c.source=Input
  | Seat (T.Judge_seat _) -> (match c.source with Seat _ -> true | Input | Output -> false)
  | Output -> (match c.source with Seat (T.Judge_seat _) -> true | Input | Output | Seat (T.Panel_seat _) -> false)

let validate_preset preset graph =
  let catalog = nodes preset in
  let available = Nodes.of_list catalog in
  let known = function Seat s as n when not (Nodes.mem n available) -> Error (Unknown_seat s)
    | Seat _ | Input | Output -> Ok () in
  let rec check seen = function
    | [] -> Ok ()
    | edge::rest ->
        let* () = known edge.source in let* () = known edge.target in
        if not (valid_direction edge) then Error (Invalid_cable edge)
        else if Edges.mem edge seen then Error (Duplicate_cable edge)
        else check (Edges.add edge seen) rest in
  let* () = check Edges.empty graph in
  let build key value = List.fold_right (fun c table ->
      Adj.update (key c) (fun prior -> Some (value c :: Option.value ~default:[] prior)) table) graph Adj.empty in
  let incoming = build (fun c -> c.target) (fun c -> c.source) in
  let outgoing = build (fun c -> c.source) (fun c -> c.target) in
  (* Check the complete saved graph for cycles, including disconnected seats. *)
  let rec waves acc done_ waiting = match waiting with
    | [] -> Ok (List.rev acc)
    | first::_ ->
        let ready,deferred = List.partition (fun n -> List.for_all (fun parent -> Nodes.mem parent done_)
            (neighbours incoming n)) waiting in
        (match ready with
         | [] ->
             let rec cycle visited n =
               if Nodes.mem n visited then n else
               let parent = List.find (fun p -> not (Nodes.mem p done_)) (neighbours incoming n) in
               cycle (Nodes.add n visited) parent in
             Error (Cycle (cycle Nodes.empty first))
         | _::_ -> waves (ready::acc) (List.fold_left (fun s n -> Nodes.add n s) done_ ready) deferred) in
  let* all_waves = waves [] Nodes.empty catalog in
  let* terminal = match neighbours incoming Output with
    | [] -> Error Missing_output
    | [source] ->
        (match source with
         | Seat (T.Judge_seat role) -> Ok role
         | Input | Output | Seat (T.Panel_seat _) -> Error (Invalid_cable {source;target=Output}))
    | _::_::_ -> Error Multiple_outputs in
  (* Unplugged seats remain editable in the catalog. Only seats contributing
     to this output allocate a model or supply a value to another judge. *)
  let active = Nodes.inter (reachable outgoing Input) (reachable incoming Output) in
  if not (Nodes.mem Output active) then Error Unreachable_output else
  let p = P.Validated_preset.preset preset in
  let panels = List.filter_map (fun (g:P.panel_group) ->
      let models = List.filter (fun model -> Nodes.mem (panel_node (P.panelist_id ~label:g.label ~model)) active) g.models in
      if models=[] then None else Some {g with models}) p.panels in
  let judges = judge_catalog p in
  let step = function
    | Seat (T.Judge_seat role) as n when Nodes.mem n active ->
        let sources = List.filter (fun p -> Nodes.mem p active) (neighbours incoming n) in
        let panel_inputs = List.filter_map (function Seat (T.Panel_seat id) -> Some id | Input | Output | Seat (T.Judge_seat _) -> None) sources in
        let judge_inputs = List.filter_map (function Seat (T.Judge_seat prior) -> Some prior | Input | Output | Seat (T.Panel_seat _) -> None) sources in
        let identity,spec = List.assoc role judges in
        Some {role;identity;spec;panel_inputs;judge_inputs}
    | Input | Output | Seat (T.Panel_seat _) | Seat (T.Judge_seat _) -> None in
  let judge_waves = List.filter_map (fun wave -> match List.filter_map step wave with [] -> None | steps -> Some steps) all_waves in
  Ok {preset;panels;judge_waves;terminal}

let validate ?(roster=T.preset_roster) ~policy ~preset graph =
  let* () = P.decide_top_level ~policy ~preset |> Result.map_error (fun why -> Policy_denied why) in
  let* effective = P.effective_preset ~policy ~preset ~roster |> Result.map_error (fun why -> Policy_denied why) in
  validate_preset effective graph
