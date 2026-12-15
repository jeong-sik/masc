module FC = Patchbay_first_class
module S = Patchbay_signal
module G = Fusion_seat_graph
module Ids = Map.Make (String)

type utilities = (FC.slug * S.utility_spec) list

(* The Fusion policy accepts display names wider than Patchbay's slug
   grammar. Full SHA-256 slugs are reserved for encoded names, including
   a policy name which itself happens to be a hex digest. *)
let profile_address name =
  match FC.validate_slug name, Agent_core_sha256.consistent_of_hex_opt name with
  | Ok id, None -> Ok id
  | (Error _ | Ok _), Some _ | Error _, None ->
      Agent_core_sha256.(digest_string ("patchbay-fusion-profile:" ^ name) |> to_hex)
      |> FC.validate_slug

let lookup_profile ~(policy : Fusion_policy.t) address =
  let matches = List.filter (fun validated ->
      let name = (Fusion_policy.Validated_preset.preset validated).name in
      match profile_address name with
      | Ok id -> FC.equal_slug address id | Error _ -> false) policy.presets in
  match matches with
  | [preset] -> Ok (Some preset)
  | [] -> Ok None
  | _ :: _ :: _ -> Error ("ambiguous Fusion profile address: " ^ FC.slug_to_string address)

let resolve_profile ~policy address =
  match lookup_profile ~policy address with
  | Ok (Some preset) -> Ok preset
  | Ok None -> Error ("unknown Fusion profile: " ^ FC.slug_to_string address)
  | Error _ as error -> error

let members (utilities : utilities) : (string * S.fusion_seat) list =
  List.filter_map (fun (id, spec) ->
    match spec with
    | `Fusion_seat stage -> Some (FC.slug_to_string id, stage)
    | `Gate _ | `Switch _ -> None) utilities

let presets ~utilities =
  members utilities
  |> List.map (fun (_, (stage : S.fusion_seat)) -> stage.preset)
  |> List.sort_uniq Stdlib.compare

let endpoint stages = function
  | FC.Mod_utility id -> Ids.find_opt (FC.slug_to_string id) stages
  | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_keeper _ | FC.Mod_group _
  | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_goal _ | FC.Mod_tool _ | FC.Mod_addon _
  | FC.Mod_fusion _ | FC.Mod_walk _ -> None

let endpoints stages (cable : S.cable) =
  endpoint stages cable.from_jack.owner, endpoint stages cable.to_jack.target

let check ~utilities ~cables =
  let members = members utilities in
  let stages = Ids.of_seq (List.to_seq members) in
  let rec unique seen = function
    | [] -> Ok ()
    | (id, (stage : S.fusion_seat)) :: rest ->
        if List.exists (fun (other : S.fusion_seat) ->
             FC.equal_slug stage.preset other.preset && G.equal_node stage.node other.node) seen
        then Error ("duplicate Fusion seat at utility:" ^ id)
        else unique (stage :: seen) rest in
  let rec check_cables = function
    | [] -> Ok ()
    | (cable : S.cable) :: rest ->
        let invalid detail = Error ("Fusion cable " ^ cable.id ^ " " ^ detail) in
        match endpoints stages cable with
        | None, None -> check_cables rest
        | Some _, None | None, Some _ ->
            invalid "must join seats in the same preset; use the Fusion module for external events"
        | Some a, Some b ->
            if not (FC.equal_slug a.preset b.preset) then invalid "crosses Fusion presets"
            else if not (FC.equal_out_port cable.from_jack.port FC.Out_utility_fire
                         && FC.equal_in_port cable.to_jack.port FC.In_utility_trigger)
            then invalid "must connect out.fire to in.trigger"
            else if cable.filter <> S.Filter_any || Option.is_some cable.gate || cable.exclude_actor
                    || cable.wake <> FC.Wake_now
            then invalid "carries model evidence directly and cannot filter, gate or schedule it"
            else check_cables rest in
  let check_boundaries preset =
    let has node = List.exists (fun (_, (s : S.fusion_seat)) ->
        FC.equal_slug s.preset preset && G.equal_node s.node node) members in
    if has G.Input && has G.Output then Ok ()
    else Error ("Fusion preset " ^ FC.slug_to_string preset ^ " requires an input and an output") in
  Result.bind (unique [] members) (fun () ->
    Result.bind (check_cables cables) (fun () ->
      List.fold_left (fun result preset -> Result.bind result (fun () -> check_boundaries preset))
        (Ok ()) (presets ~utilities)))

let of_patch ~utilities ~cables ~preset =
  let stages = members utilities
    |> List.filter (fun (_, (s : S.fusion_seat)) -> FC.equal_slug preset s.preset)
    |> List.to_seq |> Ids.of_seq in
  if Ids.is_empty stages then None
  else Some (List.filter_map (fun cable ->
    match endpoints stages cable with
    | Some source, Some target -> Some {G.source = source.node; target = target.node}
    | None, None | Some _, None | None, Some _ -> None) cables)
