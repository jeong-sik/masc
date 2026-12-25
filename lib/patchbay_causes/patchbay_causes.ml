type visit_recipient = Keeper_visit of string | Stall_visit of string [@@deriving show]
let visit_recipient_to_yojson = function
  | Keeper_visit name -> `String name
  | Stall_visit address -> `Assoc ["stalled_at", `String address]

let visit_recipient_of_yojson = function
  | `String name -> Ok (Keeper_visit name)
  | `Assoc ["stalled_at", `String address] ->
      (match Patchbay_first_class.parse_module_addr address with
       | Ok (Mod_keeper _ | Mod_group _ | Mod_fusion _ | Mod_addon _) ->
           Ok (Stall_visit address)
       | Ok (Mod_goal _ | Mod_tasks | Mod_verifier | Mod_board _ | Mod_tool _
            | Mod_schedule _ | Mod_utility _ | Mod_walk _) | Error _ -> Error "invalid stalled destination")
  | _ -> Error "invalid cable recipient"

type cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]
let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0
let valid_root root =
  text root.root_event_id && text root.revision_digest && unique root.visits
  && List.for_all (fun v -> Result.is_ok (Patchbay_first_class.validate_slug v.patch_id)
                    && text v.cable_id && (match v.recipient with
                       | Keeper_visit name -> text name
                       | Stall_visit address -> text address)) root.visits
let roots_to_yojson roots = `List (List.map causal_root_to_yojson roots)
let roots_of_yojson = function
  | `List rows ->
      let rec loop acc = function
        | [] -> if unique acc then Ok (List.rev acc) else Error "duplicate causal root"
        | raw :: rest ->
            (match causal_root_of_yojson raw with
             | Ok root when valid_root root -> loop (root :: acc) rest
             | Ok _ -> Error "invalid cable visit or causal root identity"
             | Error detail -> Error detail) in
      loop [] rows
  | _ -> Error "causal roots must be an array"

let merge_causal_roots roots =
  let module Roots = Map.Make (struct
    type t = string * string
    let compare = Stdlib.compare
  end) in
  List.fold_left (fun merged (root:causal_root) ->
    let key = root.root_event_id,root.revision_digest in
    let visits = match Roots.find_opt key merged with
      | None -> root.visits
      | Some previous -> previous.visits @ root.visits in
    Roots.add key {root with visits=List.sort_uniq Stdlib.compare visits} merged)
    Roots.empty roots
  |> Roots.bindings |> List.map snd

let derived_output_causes ~parents ~event_id ~revision_digest =
  let parents = merge_causal_roots parents in
  if List.exists (fun parent ->
      String.equal parent.root_event_id event_id && String.equal parent.revision_digest revision_digest) parents
  then parents
  else
    let visits = List.concat_map (fun parent -> parent.visits) parents in
    merge_causal_roots ({root_event_id=event_id; revision_digest; visits} :: parents)

module Measurement = struct
  type resolution = Recorded | Aborted
  type t = {
    measurement_id : string; goal_id : string; keeper : string;
    turn : Shared_types.Turn_ref.t; revision : Agent_core_sha256.t; prior_roots : causal_root list;
    store_revision : int;
  }
  let to_yojson w =
    `Assoc ["measurement_id", `String w.measurement_id; "goal_id", `String w.goal_id;
            "keeper", `String w.keeper; "turn", Shared_types.Turn_ref.to_yojson w.turn;
            "revision", `String (Agent_core_sha256.to_hex w.revision);
            "prior_roots", roots_to_yojson w.prior_roots; "store_revision", `Int w.store_revision]
  let of_yojson =
    let invalid = "invalid pending Goal measurement witness" in
    function
    | `Assoc members ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) members with
       | ["goal_id",`String goal_id; "keeper",`String keeper; "measurement_id",`String measurement_id;
          "prior_roots",raw_roots; "revision",`String revision; "store_revision",`Int store_revision; "turn",raw_turn]
         when store_revision > 0 && List.for_all text [goal_id;keeper;measurement_id] ->
         let ( let* ) = Result.bind in
         let* revision = Agent_core_sha256.of_hex revision
           |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> invalid) in
         let* prior_roots = roots_of_yojson raw_roots in
         let* turn = Shared_types.Turn_ref.of_yojson raw_turn in
         Ok {measurement_id;goal_id;keeper;turn;revision;prior_roots;store_revision}
       | _ -> Error invalid)
    | _ -> Error "expected a Goal measurement witness object"
end
