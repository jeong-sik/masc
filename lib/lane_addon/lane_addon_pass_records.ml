open Result.Syntax
module String_map = Map.Make (String)
module String_set = Lane_addon_inventory.String_set

type record = Lane_addon_retained_binding.configuration_owner * Lane_addon_retained_binding.retained_binding

type t = {
  removal : Lane_addon_superseded_removal.superseded_removal;
  faults : Lane_addon_retained_binding.retained_fault list;
  runtimes : Lane_addon_types.runtime list;
  unfinished : record list;
  past : record list String_map.t;
  ran : record list;
  beside : String_set.t;
}

let none = { removal = Lane_addon_superseded_removal.no_removal; faults = []; runtimes = [];
  unfinished = []; past = String_map.empty; ran = []; beside = String_set.empty }

let runtime_of_record ((_, binding) : record) =
  Option.bind (List.assoc_opt "package" binding.binding_fields) (fun json ->
    (let* package = Lane_addon_json.object_ json in Lane_addon_retained_binding.retained_runtime package)
    |> Result.to_option |> Option.join)

let of_reading ~now ~(before : Lane_addon_inventory.held) ~(held : Lane_addon_inventory.held) ~folders (reading : Lane_addon_retained_binding.retained_reading) =
  let superseded = Lane_addon_superseded_removal.superseded_count ~now ~held reading in
  let ran, past = List.partition (Lane_addon_inventory.is_running held) reading.readable in
  let owned = List.filter_map (fun (binding : Lane_addon_retained_binding.retained_binding) ->
    Option.map (fun owner -> owner, binding) binding.binding_owner) in
  let past = owned past in
  let unfinished = List.filter (fun ((_, binding) : record) ->
    not (Lane_addon_retained_binding.record_is_detached binding.binding_fields)) past in
  superseded,
  { removal = Lane_addon_superseded_removal.superseded_removal ~held ~folders ~reading superseded;
    faults = reading.faults;
    runtimes = List.filter_map runtime_of_record unfinished |> List.sort_uniq Stdlib.compare;
    unfinished;
    past = List.fold_left (fun by_id (((owner : Lane_addon_retained_binding.configuration_owner), _) as record) ->
      String_map.add_to_list owner.id record by_id) String_map.empty (List.rev past);
    ran = owned ran;
    beside = List.fold_left String_set.union before.running [before.recovering; held.recovering] }

let read m ~folders =
  let before = Lane_addon_inventory.held m in
  let* reading = Lane_addon_inventory.read_retained_bindings m in
  let held = Lane_addon_inventory.held m and now = Time_compat.now () in
  Ok (Lane_addon_instance.offload (fun () -> of_reading ~now ~before ~held ~folders reading))

let of_declaration m t id =
  Option.value ~default:[] (String_map.find_opt id t.past)
  @ List.filter (fun ((owner, binding) : record) ->
      String.equal owner.id id && not (Hashtbl.mem m.Lane_addon_instance.entries binding.instance_id)) t.ran

let ended_beside m t instance_id =
  String_set.mem instance_id t.beside
  && not (Hashtbl.mem m.Lane_addon_instance.entries instance_id || Hashtbl.mem m.Lane_addon_instance.recovering instance_id)
