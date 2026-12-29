open Masc_tui_core

type attention_bucket =
  | Bucket_asks
  | Bucket_approvals
  | Bucket_confirmations

type attention_item = {
  id : string;
  bucket : attention_bucket;
  kind : Health.attention_kind;
  title : string;
  summary : string;
  created_at_unix : float option;
  keeper : string option;
}

type charge = No_turns | Measured of float | Incomplete
type daily_costs = (string * charge) list Observed.t

type company_group = {
  company : string;
  keepers : Wire_keepers_roster.keeper_summary list;
  running_count : int;
  working_count : int;
  failing_count : int;
  paused_count : int;
  attention_count : int;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  turns_24h : int;
  turns_complete : bool;
  cost_24h_usd : float Observed.t;
  sparkline_24h : float list;
}

let company_sort_rank = function
  | "Other" -> 1
  | _ -> 0

let resolve_company (k : Wire_keepers_roster.keeper_summary) =
  match
    Wire_keepers_roster.classify_company_single
      ~group:k.Wire_keepers_roster.group k.Wire_keepers_roster.name
  with
  | Some c -> c
  | None -> "Other"

let sum_cost readings =
  let rows = Option.value ~default:[] (Observed.to_option readings) in
  let costs = Hashtbl.create (List.length rows) in
  List.iter (fun (keeper, cost) ->
    let value = if Hashtbl.mem costs keeper then Incomplete else cost in
    Hashtbl.replace costs keeper value) rows;
  fun owners ->
    let counted = Hashtbl.create (List.length owners) in
    let rec add sum measured = function
      | [] ->
        if measured && Float.is_finite sum then Observed.map (fun _ -> sum) readings
        else Observed.unreported
      | name :: rest ->
        if Hashtbl.mem counted name then Observed.unreported
        else (
          Hashtbl.add counted name ();
          match Hashtbl.find_opt costs name with
          | Some No_turns -> add sum measured rest
          | Some (Measured value) when Float.is_finite value && value >= 0. ->
              add (sum +. value) true rest
          | Some (Incomplete | Measured _) | None -> Observed.unreported)
    in
    add 0. false owners

let group_cost readings =
  let sum = sum_cost readings in
  fun members ->
    sum (List.map (fun (row : Wire_keepers_roster.keeper_summary) -> row.name) members)

let total_cost readings =
  let rows = Option.value ~default:[] (Observed.to_option readings) in
  sum_cost readings (List.map fst rows)

let group_by_company ?(attention = []) ?(sandbox_profiles = [])
    ?(keeper_costs_24h = Observed.unreported) ?now_unix ?(turn_pulses = []) keepers =
  let profile_tbl =
    if sandbox_profiles = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length sandbox_profiles)) in
      List.iter (fun (n, p) -> Hashtbl.replace tbl n p) sandbox_profiles;
      Some tbl
    end
  in
  let cost_of = group_cost keeper_costs_24h in
  let pulse_tbl =
    if turn_pulses = [] || Option.is_none now_unix then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length turn_pulses)) in
      List.iter (fun (n, p) -> Hashtbl.replace tbl n p) turn_pulses;
      Some tbl
    end
  in
  let attn_tbl =
    if attention = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length attention)) in
      List.iter
        (fun (item : attention_item) ->
          match item.keeper with
          | Some kn ->
              let prev = Option.value ~default:0 (Hashtbl.find_opt tbl kn) in
              Hashtbl.replace tbl kn (prev + 1)
          | None -> ())
        attention;
      Some tbl
    end
  in
  let buckets : (string, Wire_keepers_roster.keeper_summary list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (k : Wire_keepers_roster.keeper_summary) ->
      let comp = resolve_company k in
      let k' = if String.equal k.Wire_keepers_roster.company comp then k else { k with Wire_keepers_roster.company = comp } in
      let prev =
        match Hashtbl.find_opt buckets comp with Some l -> l | None -> []
      in
      Hashtbl.replace buckets comp (k' :: prev))
    keepers;
  let groups =
    Hashtbl.fold
      (fun company rev_members acc ->
        let members =
          List.sort
            (fun (a : Wire_keepers_roster.keeper_summary) (b : Wire_keepers_roster.keeper_summary) ->
              String.compare a.Wire_keepers_roster.name b.Wire_keepers_roster.name)
            rev_members
        in
        let running_count = ref 0 in
        let working_count = ref 0 in
        let failing_count = ref 0 in
        let paused_count = ref 0 in
        let attention_count = ref 0 in
        let microvm_count = ref 0 in
        let ssh_count = ref 0 in
        let docker_count = ref 0 in
        let turns_24h = ref 0 in
        let complete = ref 0 in
        let spark_sums = ref None in
        List.iter
          (fun (k : Wire_keepers_roster.keeper_summary) ->
            (match k.Wire_keepers_roster.health with
            | Wire_keepers_roster.Keeper_failing -> incr failing_count
            | Wire_keepers_roster.Keeper_offline -> ()
            | Wire_keepers_roster.Keeper_paused -> incr paused_count
            | Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_booting | Wire_keepers_roster.Keeper_idle
            | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering
              when k.Wire_keepers_roster.paused ->
                incr paused_count
            | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_booting ->
                incr running_count;
                incr working_count
            | Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering ->
                incr running_count
            | Wire_keepers_roster.Keeper_idle ->
                if k.Wire_keepers_roster.keepalive_running then incr running_count);
            (match attn_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.Wire_keepers_roster.name with
                | Some n -> attention_count := !attention_count + n
                | None -> ()));
            (match profile_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.Wire_keepers_roster.name with
                | Some Wire_keepers_roster.Profile_microvm -> incr microvm_count
                | Some Wire_keepers_roster.Profile_remote_ssh -> incr ssh_count
                | Some Wire_keepers_roster.Profile_docker -> incr docker_count
                | Some (Wire_keepers_roster.Profile_other _) | None -> ()));
            (match (now_unix, pulse_tbl) with
            | Some now, Some tbl -> (
                match Hashtbl.find_opt tbl k.Wire_keepers_roster.name with
                | Some pulse ->
                    if Wire_turn_pulse.covers_window ~now_unix:now pulse then incr complete;
                    let counts = Wire_turn_pulse.aligned_24h_slot_counts ~now_unix:now pulse in
                    let out =
                      match !spark_sums with
                      | Some arr -> arr
                      | None ->
                          let arr = Array.make Wire_turn_pulse.pulse_window_slots_24h 0.0 in
                          spark_sums := Some arr;
                          arr
                    in
                    let member_turns = ref 0 in
                    for i = 0 to Wire_turn_pulse.pulse_window_slots_24h - 1 do
                      let n = Array.unsafe_get counts i in
                      member_turns := !member_turns + n;
                      if n > 0 then
                        Array.unsafe_set out i
                          (Array.unsafe_get out i +. Float.of_int n)
                    done;
                    turns_24h := !turns_24h + !member_turns
                | None -> ())
            | Some _, None | None, (Some _ | None) -> ()))
          members;
        let turns_complete = !complete = List.length members in
        let sparkline_24h =
          match !spark_sums with
          | Some arr when turns_complete -> Array.to_list arr
          | Some _ | None -> []
        in
        {
          company;
          keepers = members;
          running_count = !running_count;
          working_count = !working_count;
          failing_count = !failing_count;
          paused_count = !paused_count;
          attention_count = !attention_count;
          microvm_count = !microvm_count;
          ssh_count = !ssh_count;
          docker_count = !docker_count;
          turns_24h = !turns_24h;
          turns_complete;
          cost_24h_usd = cost_of members;
          sparkline_24h;
        }
        :: acc)
      buckets []
  in
  List.sort
    (fun (a : company_group) (b : company_group) ->
      let ra = company_sort_rank a.company in
      let rb = company_sort_rank b.company in
      if ra <> rb then Int.compare ra rb
      else String.compare a.company b.company)
    groups
