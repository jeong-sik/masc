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
  cost_24h_usd : float;
  sparkline_24h : float list;
}

let prefix_before_dash name =
  match String.index_opt name '-' with
  | Some idx when idx > 0 -> Some (String.sub name 0 idx)
  | Some _ | None -> None

let company_sort_rank = function
  | "Other" -> 1
  | _ -> 0

let build_company_resolver (keepers : Wire_keepers_roster.keeper_summary list) =
  let prefix_counts = ref None in
  List.iter
    (fun (k : Wire_keepers_roster.keeper_summary) ->
      match Wire_keepers_roster.classify_company_single ~group:k.Wire_keepers_roster.group k.Wire_keepers_roster.name with
      | Some _ -> ()
      | None -> (
          match prefix_before_dash k.Wire_keepers_roster.name with
          | Some p ->
              let tbl =
                match !prefix_counts with
                | Some t -> t
                | None ->
                    let t = Hashtbl.create 16 in
                    prefix_counts := Some t;
                    t
              in
              let prev =
                match Hashtbl.find_opt tbl p with Some c -> c | None -> 0
              in
              Hashtbl.replace tbl p (prev + 1)
          | None -> ()))
    keepers;
  fun (k : Wire_keepers_roster.keeper_summary) ->
    match Wire_keepers_roster.classify_company_single ~group:k.Wire_keepers_roster.group k.Wire_keepers_roster.name with
    | Some c -> c
    | None -> (
        match (!prefix_counts, prefix_before_dash k.Wire_keepers_roster.name) with
        | Some tbl, Some p -> (
            match Hashtbl.find_opt tbl p with
            | Some c when c >= 2 -> p
            | Some _ | None -> "Other")
        | _, _ -> "Other")

let count_companies (keepers : Wire_keepers_roster.keeper_summary list) =
  match keepers with
  | [] -> 0
  | _ ->
      let resolve_company = build_company_resolver keepers in
      let seen : (string, unit) Hashtbl.t = Hashtbl.create 16 in
      List.iter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          let comp = resolve_company k in
          if not (Hashtbl.mem seen comp) then Hashtbl.add seen comp ())
        keepers;
      Hashtbl.length seen

let group_by_company ?(attention = []) ?(sandbox_profiles = [])
    ?(keeper_costs_24h = []) ?now_unix ?(turn_pulses = []) keepers =
  let resolve_company = build_company_resolver keepers in
  let profile_tbl =
    if sandbox_profiles = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length sandbox_profiles)) in
      List.iter (fun (n, p) -> Hashtbl.replace tbl n p) sandbox_profiles;
      Some tbl
    end
  in
  let cost_tbl =
    if keeper_costs_24h = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length keeper_costs_24h)) in
      List.iter (fun (n, c) -> Hashtbl.replace tbl n c) keeper_costs_24h;
      Some tbl
    end
  in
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
        let cost_24h_usd = ref 0.0 in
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
            | Some _, None | None, (Some _ | None) -> ());
            (match cost_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.Wire_keepers_roster.name with
                | Some c -> cost_24h_usd := !cost_24h_usd +. c
                | None -> ())))
          members;
        let sparkline_24h =
          match !spark_sums with
          | Some arr -> Array.to_list arr
          | None -> []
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
          cost_24h_usd = !cost_24h_usd;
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
