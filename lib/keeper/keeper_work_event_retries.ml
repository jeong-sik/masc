module Queue = Keeper_event_queue
module Turn = Keeper_turn_log_finished
module Posts = Map.Make (String)
module Events = Set.Make (String)

type attempt = { number : int; outcome : Keeper_turn_log.outcome option }
type evidence = { attempts : attempt list; read_incomplete : bool }
type t = evidence Posts.t

let empty = Posts.empty
let for_post by_post ~post_id = Posts.find_opt post_id by_post

let read ~keepers_dir ~keeper_name ~current_turn ~max_turns stimuli =
  let requested =
    List.fold_left
      (fun events stimulus ->
        match Queue.patchbay_event stimulus with
        | Some event when String.equal stimulus.post_id (Queue.patchbay_event_post_id event) ->
            Events.add event.pe_event_id events
        | Some _ | None -> events)
      Events.empty stimuli
  in
  if max_turns <= 0 || Events.is_empty requested then empty
  else
    let trace = Ids.Turn_ref.trace_id current_turn in
    let visit ((left, seen) as state) ~turn_ref ~stimuli ~outcome =
      if not (String.equal trace (Ids.Turn_ref.trace_id turn_ref))
      then Private_jsonl_scan.Stop state
      else if Ids.Turn_ref.equal turn_ref current_turn
      then Private_jsonl_scan.Continue state
      else
        let matched =
          List.fold_left
            (fun events (stimulus : Keeper_turn_log.stimulus) ->
              match stimulus with
              | Patchbay_event { event } when Events.mem event requested -> Events.add event events
              | Patchbay_event _ | Board _ | Board_routing_pending _ | Board_attention _
              | Bootstrap | Tool_result _ | Schedule _ | Connector _ | Hitl _ | Ask _
              | Completion_rejected _ | Completion_approved _ | Task_cancelled _
              | Workspace_message _ | Delegate _ | Fork _ | Check_run _ -> events)
            Events.empty stimuli
        in
        let attempt = { number = Ids.Turn_ref.absolute_turn turn_ref; outcome } in
        let record event =
          Posts.update (Queue.patchbay_post_id ~event_id:event)
            (fun attempts -> Some (attempt :: Option.value ~default:[] attempts))
        in
        let next = left - 1, Events.fold record matched seen in
        if left = 1 then Private_jsonl_scan.Stop next
        else Private_jsonl_scan.Continue next
    in
    let path = Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
    let (_, seen), problem =
      Turn.fold_recent_admissions ~path ~keeper_name ~init:(max_turns, Posts.empty) ~f:visit
    in
    let read_incomplete = Option.is_some problem in
    Events.fold
      (fun event_id by_post ->
        let post_id = Queue.patchbay_post_id ~event_id in
        match Posts.find_opt post_id seen with
        | None when not read_incomplete -> by_post
        | attempts ->
            let attempts = Option.value ~default:[] attempts in
            let read_incomplete = read_incomplete || List.exists (fun a -> Option.is_none a.outcome) attempts in
            Posts.add post_id { attempts; read_incomplete } by_post)
      requested empty
;;
