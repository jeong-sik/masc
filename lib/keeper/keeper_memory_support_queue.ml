module Ids = Set_util.StringSet
module By_id = Set_util.StringMap
module Notification = Memory_support_laws.Notification

let close ~seeds ~rules ~on_derived =
  let rules = Array.of_list rules in
  let remaining = Array.map (fun (_, premise_ids) -> List.length premise_ids) rules in
  let dependents, _ =
    Array.fold_left
      (fun (dependents, rule_index) (_, premise_ids) ->
         let dependents =
           List.fold_left
             (fun acc premise_id ->
                let current =
                  By_id.find_opt premise_id acc |> Option.value ~default:[]
                in
                By_id.add premise_id (rule_index :: current) acc)
             dependents
             premise_ids
         in
         dependents, rule_index + 1)
      (By_id.empty, 0)
      rules
  in
  let current = ref seeds in
  let pending = Queue.create () in
  Ids.iter (fun id -> Queue.add id pending) seeds;
  let activate id =
    if not (Ids.mem id !current) then (
      current := Ids.add id !current;
      Queue.add id pending;
      on_derived id)
  in
  while not (Queue.is_empty pending) do
    let identity = Queue.take pending in
    By_id.find_opt identity dependents
    |> Option.value ~default:[]
    |> List.iter (fun rule_index ->
      match Notification.receive remaining.(rule_index) with
      | Spent -> ()
      | Wait left -> remaining.(rule_index) <- left
      | Fire ->
        remaining.(rule_index) <- 0;
        activate (fst rules.(rule_index)))
  done;
  !current
;;
