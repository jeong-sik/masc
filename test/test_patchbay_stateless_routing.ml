(** What the routing engine answers for one event when it keeps nothing
    between events: a quorum, a condition on a cable, an event passed on
    through a Gate and a Switch, and a schedule tick. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module E = Patchbay_engine

let patch ~id toml =
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error error ->
      Alcotest.failf "patch %s: %s" id
        (Patchbay_toml.parse_error_to_string error)

let slug text =
  match Patchbay_toml.validate_patch_slug text with
  | Ok slug -> slug
  | Error message -> Alcotest.failf "slug %s: %s" text message

let roster group_id members : E.group_roster =
  { group_id = slug group_id; members }

let submitted ?(actor = "author") event_id : S.trigger_envelope =
  {
    event_id;
    source = FC.Mod_tasks;
    subject_key = "task-1";
    fact = S.Task_submitted;
    refs = [];
    actor = Some actor;
  }

let verdict ~producer verdict event_id : S.trigger_envelope =
  {
    event_id;
    source = FC.Mod_verifier;
    subject_key = "task-1";
    fact = S.Verification_verdict { verdict; producer = Some producer; flaw_progress = None };
    refs = [];
    actor = Some "verifier";
  }

let route ?(eval_gate = fun (_ : S.gate_condition) -> E.Gate_opens) ?prior_delivery
    ~rosters patches envelope =
  E.step_trigger ~patches ~rosters
    ~owner_of_subject:(fun ~subject_key:_ -> None)
    ~eval_gate:(fun ~assuming:_ -> eval_gate) ?prior_delivery envelope

(* The Keepers an answer wakes, in name order, each with the cable that
   delivers to it. *)
let woken effects =
  List.filter_map
    (function
      | E.Wake_keeper { keeper_name; cable_id; _ } -> Some (keeper_name, cable_id)
      | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
      | E.Withheld_delivery_unread _ | E.Withheld_no_member _ | E.Withheld_loop _ | E.Withheld_quorum_short _
      | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _ | E.Trigger_addon_refresh _
      | E.Trigger_addon_act _ | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
          None)
    effects
  |> List.sort compare

let woken_names effects = List.map fst (woken effects)

(* Whose Keeper each name is. One [unread] has an owner not read yet; one
   [restricted] belongs to a person. The rest are the operator's. *)
let owned_by ?(unread = fun (_ : string) -> false) restricted name =
  if unread name then Patchbay_loop_laws.Recipients.Unread
  else if restricted name then Patchbay_loop_laws.Recipients.Person "person"
  else Patchbay_loop_laws.Recipients.Open

let short_quorums effects =
  List.filter_map
    (function
      | E.Withheld_quorum_short { cable_id; required; available; _ } ->
          Some (cable_id, required, available)
      | E.Wake_keeper _ | E.Withheld_from_keeper _
      | E.Withheld_goal_links_unread _ | E.Withheld_delivery_unread _ | E.Withheld_no_member _
      | E.Withheld_loop _ | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _ | E.Trigger_addon_refresh _
      | E.Trigger_addon_act _ | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
          None)
    effects

let unread_gates effects =
  List.filter_map
    (function
      | E.Withheld_gate_unread { cable_id; _ } -> Some cable_id
      | E.Wake_keeper _ | E.Withheld_from_keeper _
      | E.Withheld_goal_links_unread _ | E.Withheld_delivery_unread _ | E.Withheld_no_member _
      | E.Withheld_loop _ | E.Withheld_quorum_short _ | E.Withheld_gate_shut _
      | E.Passed_on _ | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
      | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
          None)
    effects

(* The cables whose condition was shut when the event came. *)
let shut_gates effects =
  List.filter_map
    (function
      | E.Withheld_gate_shut { cable_id; _ } -> Some cable_id
      | E.Wake_keeper _ | E.Withheld_from_keeper _
      | E.Withheld_goal_links_unread _ | E.Withheld_delivery_unread _ | E.Withheld_no_member _
      | E.Withheld_loop _ | E.Withheld_quorum_short _ | E.Withheld_gate_unread _
      | E.Passed_on _ | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
      | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
          None)
    effects

(* The cables the event went on through, into a Gate or a Switch. *)
let passed_on effects =
  List.filter_map
    (function
      | E.Passed_on { cable_id; _ } -> Some cable_id
      | E.Wake_keeper _ | E.Withheld_from_keeper _
      | E.Withheld_goal_links_unread _ | E.Withheld_delivery_unread _ | E.Withheld_no_member _
      | E.Withheld_loop _ | E.Withheld_quorum_short _ | E.Withheld_gate_unread _
      | E.Withheld_gate_shut _ | E.Trigger_addon_refresh _
      | E.Trigger_addon_act _ | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
          None)
    effects

let names = Alcotest.(list string)
let deliveries = Alcotest.(list (pair string string))

let quorum_patch ?(exclude_actor = false) required =
  patch ~id:"quorum"
    (Printf.sprintf
       {|[patch]
name = "quorum"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "to-reviewers"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.quorum:%d"
wake = "now"
when = "any"
exclude_actor = %b
|}
       required exclude_actor)

let reviewers =
  roster "reviewers"
    [
      ("rev-a", E.Member_idle);
      ("rev-b", E.Member_busy);
      ("rev-c", E.Member_idle);
      ("rev-d", E.Member_stopped);
    ]

let test_a_quorum_takes_the_members_that_can_start_soonest () =
  let two = route ~rosters:[ reviewers ] [ quorum_patch 2 ] (submitted "ev-1") in
  Alcotest.check names "two idle members take a quorum of two"
    [ "rev-a"; "rev-c" ] (woken_names two);
  let three =
    route ~rosters:[ reviewers ] [ quorum_patch 3 ] (submitted "ev-1")
  in
  Alcotest.check names "the busy member fills the third seat"
    [ "rev-a"; "rev-b"; "rev-c" ] (woken_names three);
  let four = route ~rosters:[ reviewers ] [ quorum_patch 4 ] (submitted "ev-1") in
  Alcotest.check names "a quorum of every member names each once"
    [ "rev-a"; "rev-b"; "rev-c"; "rev-d" ] (woken_names four)

let test_a_quorum_names_the_same_members_for_the_same_event () =
  let all_idle =
    roster "reviewers"
      [
        ("rev-a", E.Member_idle);
        ("rev-b", E.Member_idle);
        ("rev-c", E.Member_idle);
        ("rev-d", E.Member_idle);
        ("rev-e", E.Member_idle);
      ]
  in
  let pick event_id =
    woken_names (route ~rosters:[ all_idle ] [ quorum_patch 2 ] (submitted event_id))
  in
  Alcotest.check names "routing one event twice names the same two"
    (pick "ev-again") (pick "ev-again");
  Alcotest.(check int) "a quorum of two wakes two" 2 (List.length (pick "ev-again"))

let test_a_short_quorum_wakes_no_one () =
  let effects = route ~rosters:[ reviewers ] [ quorum_patch 5 ] (submitted "ev-1") in
  Alcotest.check names "no member is woken" [] (woken_names effects);
  Alcotest.(check (list (triple string int int)))
    "the cable says how many it needed and how many could take it"
    [ ("to-reviewers", 5, 4) ]
    (short_quorums effects);
  let without_actor =
    route ~rosters:[ reviewers ]
      [ quorum_patch ~exclude_actor:true 4 ]
      (submitted ~actor:"rev-a" "ev-2")
  in
  Alcotest.check names "leaving the actor out makes four members three" []
    (woken_names without_actor);
  Alcotest.(check (list (triple string int int)))
    "the actor is not counted" [ ("to-reviewers", 4, 3) ]
    (short_quorums without_actor)

(* A cable that names members reads the group as those members alone. *)
let member_patch ?(members = {|["build", "design"]|}) ?(exclude_actor = false) port =
  patch ~id:"team"
    (Printf.sprintf
       {|[patch]
name = "team"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "to-makers"
from = "domain:tasks.out.task_submitted"
to = "group:team.in.%s"
members = %s
wake = "now"
when = "any"
exclude_actor = %b
|}
       port members exclude_actor)

let team ?(build = E.Member_idle) ?(design = E.Member_idle) () =
  roster "team"
    [ ("build", build); ("design", design); ("lead", E.Member_idle); ("review", E.Member_idle) ]

let without_a_member effects =
  List.exists
    (function
      | E.Withheld_no_member { cable_id; _ } -> String.equal cable_id "to-makers"
      | E.Wake_keeper _ | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
      | E.Withheld_delivery_unread _ | E.Withheld_loop _ | E.Withheld_quorum_short _
      | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _ | E.Trigger_addon_refresh _
      | E.Trigger_addon_act _ | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ -> false)
    effects

let test_a_cable_chooses_among_the_members_it_names () =
  let events = List.init 64 (Printf.sprintf "ev-%d") in
  let one ?members ~rosters event =
    match woken_names (route ~rosters [ member_patch ?members "dispatch_one" ] (submitted event)) with
    | [ name ] -> name
    | names -> Alcotest.failf "one of the named takes it, not %d" (List.length names)
  in
  let idle = List.map (one ~rosters:[ team () ]) events in
  Alcotest.check names "events spread over the named, and over no one else"
    [ "build"; "design" ] (List.sort_uniq String.compare idle);
  Alcotest.check names "the same events name the same Keepers, however the names are written" idle
    (List.map (one ~members:{|["design", "build"]|} ~rosters:[ team () ]) events);
  let busy = E.Member_busy in
  Alcotest.check names "an idle member that is not named takes nothing from the busy ones" idle
    (List.map (one ~rosters:[ team ~build:busy ~design:busy () ]) events);
  Alcotest.check names "the idle one of the named comes first" [ "design" ]
    (List.sort_uniq String.compare (List.map (one ~rosters:[ team ~build:busy () ]) events))

let test_every_group_jack_reads_the_named_members () =
  let send ?members ?exclude_actor ?actor port =
    route ~rosters:[ team () ] [ member_patch ?members ?exclude_actor port ] (submitted ?actor "ev-1")
  in
  let reaches what expected effects = Alcotest.check names what expected (woken_names effects) in
  reaches "broadcast tells the named" [ "build"; "design" ] (send "broadcast");
  reaches "a quorum is filled from the named" [ "build"; "design" ] (send "quorum:2");
  reaches "the actor is left out of the named" [ "design" ]
    (send ~exclude_actor:true ~actor:"build" "broadcast");
  let short = send ~exclude_actor:true ~actor:"build" "quorum:2" in
  reaches "no one outside the names fills the seat" [] short;
  Alcotest.(check (list (triple string int int))) "one of the two named is left"
    [ ("to-makers", 2, 1) ] (short_quorums short);
  let owned owner =
    E.step_trigger ~patches:[ member_patch "route_owner" ] ~rosters:[ team ~build:E.Member_busy () ]
      ~owner_of_subject:(fun ~subject_key:_ -> Some owner)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens) (submitted "ev-1")
  in
  reaches "a named owner gets it while busy" [ "build" ] (owned "build");
  reaches "an owner that is not named does not" [ "design" ] (owned "lead");
  let gone = send ~members:{|["former"]|} "dispatch_one" in
  reaches "a name the group does not have reaches no one" [] gone;
  Alcotest.(check bool) "and the cable says so" true (without_a_member gone);
  reaches "the rest of the names still count" [ "design" ]
    (send ~members:{|["former", "design"]|} "dispatch_one")

(* A declaration that cannot be read holds an event back only when that Keeper
   could have taken it. *)
let test_an_unread_member_that_is_not_named_holds_nothing_back () =
  let send unread =
    E.step_trigger ~patches:[ member_patch "quorum:2" ]
      ~rosters:[ roster "team" [ ("build", E.Member_idle) ] ]
      ~group_scan:(fun _ -> Patchbay_loop_laws.Roles.Listed) ~unread_members:[ unread ]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens) (submitted "ev-1")
  in
  let waits effects =
    List.exists
      (function
        | E.Withheld_delivery_unread _ -> true
        | E.Wake_keeper _ | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
        | E.Withheld_no_member _ | E.Withheld_loop _ | E.Withheld_quorum_short _
        | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _ | E.Trigger_addon_refresh _
        | E.Trigger_addon_act _ | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ -> false)
      effects
  in
  Alcotest.(check bool) "a named Keeper may still fill the seat" true (waits (send "design"));
  Alcotest.(check bool) "another Keeper cannot" false (waits (send "lead"))

let test_which_member_lists_are_saved () =
  let saved ?(port = "group:team.in.dispatch_one") members =
    Patchbay_toml.parse_toml ~id:"team"
      (Printf.sprintf
         "[patch]\nname = \"team\"\ndescription = \"\"\n\n[[cables]]\nid = \"c\"\n\
          from = \"domain:tasks.out.task_submitted\"\nto = %S\nmembers = %s\n"
         port members)
  in
  (match saved {|["build", "design"]|} with
   | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)
   | Ok doc ->
       let again = patch ~id:"team" (Patchbay_toml.to_toml_string doc) in
       Alcotest.(check bool) "the names survive a save" true
         (match again.cables with
          | [ { S.to_members = S.These_members [ "build"; "design" ]; _ } ] -> true
          | _ -> false));
  List.iter
    (fun (what, port, members) ->
      Alcotest.(check bool) what true (Result.is_error (saved ?port members)))
    [ ("an empty list", None, "[]");
      ("a blank name", None, {|["build", " "]|});
      ("a name twice", None, {|["build", "build"]|});
      ("a list that is not of names", None, {|"build"|});
      ("names on a cable to one Keeper", Some "keeper:build.in.inbox", {|["build"]|});
      ("a quorum the names cannot fill", Some "group:team.in.quorum:3", {|["build", "design"]|}) ]

let hand_over_patch =
  patch ~id:"hand-over"
    {|[patch]
name = "hand over"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "to-one-reviewer"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false
|}

(* A source that keeps its row hands the same event over again. The members
   that took it the first time are busy by then: the row a member holds
   opens its turn. Their standing alone would name other members, and each
   would take the event as new. [took] names the members that have it. *)
let test_an_event_routed_again_names_the_members_that_took_it () =
  let all = [ "rev-a"; "rev-b"; "rev-c"; "rev-d" ] in
  let reviewers standing_of =
    roster "reviewers" (List.map (fun name -> (name, standing_of name)) all)
  in
  let again patch_doc =
    let first =
      woken_names
        (route
           ~rosters:[ reviewers (fun (_ : string) -> E.Member_idle) ]
           [ patch_doc ] (submitted "ev-kept"))
    in
    let took name = List.exists (String.equal name) first in
    let later =
      reviewers (fun name -> if took name then E.Member_busy else E.Member_idle)
    in
    ( first,
      woken_names
        (route ~prior_delivery:(fun k -> if took k then E.Receipt_found else E.Receipt_absent)
           ~rosters:[ later ] [ patch_doc ] (submitted "ev-kept")) )
  in
  let first, second = again hand_over_patch in
  Alcotest.(check int) "dispatch_one hands the event to one member" 1
    (List.length first);
  Alcotest.check names "routed again, it reaches that member and no other" first
    second;
  let first, second = again (quorum_patch 2) in
  Alcotest.(check int) "a quorum of two hands the event to two" 2
    (List.length first);
  Alcotest.check names "routed again, the same two are named and no third"
    first second

(* Every four-member receipt vector, for one through four seats.
   A complete set of holders needs no substitute. Otherwise an
   unread record precludes a new assignment on this cable. *)
let test_group_receipts () =
  let rec vectors = function
    | [] -> [[]]
    | (name, _) :: rest ->
      let tails = vectors rest in
      List.concat_map
        (fun evidence -> List.map (fun tail -> (name, evidence) :: tail) tails)
        [E.Receipt_found; E.Receipt_absent; E.Receipt_unread]
  in
  let check (required, doc) receipts =
    let prior_delivery name = List.assoc name receipts in
    let effects = route ~prior_delivery ~rosters:[reviewers] [doc] (submitted "ev") in
    let owners = List.filter_map (function
      | name, E.Receipt_found -> Some name
      | _, (E.Receipt_absent | E.Receipt_unread) -> None) receipts in
    let unread = List.exists (fun (_, fact) -> fact = E.Receipt_unread) receipts in
    if unread && List.length owners < required then
      match effects with
      | [E.Withheld_delivery_unread _] -> ()
      | _ -> Alcotest.fail "the event must stay available for another pass"
    else (
      let chosen = woken_names effects in
      Alcotest.(check int) "distinct members" required
        (List.length (List.sort_uniq String.compare chosen));
      Alcotest.(check int) "one wake per member" required (List.length chosen);
      let held = List.filter (fun name -> prior_delivery name = E.Receipt_found) chosen in
      Alcotest.check names "previous members come first" (List.take required owners) held)
  in
  let combinations = vectors reviewers.members in
  List.iter (fun request -> List.iter (check request) combinations)
    [1,hand_over_patch; 2,quorum_patch 2; 3,quorum_patch 3; 4,quorum_patch 4]

let test_owner_declaration_on_first_pass () =
  let owner = "rev-a" in
  let route ?(exists=true) ?(failed=false) ?(unread_aliases=[]) ~excluded ~unread_members members =
    let roster = roster "reviewers" (List.map (fun name -> name,E.Member_idle) members) in
    let cables = List.map (fun (cable : S.cable) ->
      {cable with exclude_actor=excluded;
        to_jack={cable.to_jack with port=FC.In_group_route_owner}})
      hand_over_patch.cables in
    E.step_trigger ~patches:[{hand_over_patch with cables}]
      ~rosters:(if exists then [roster] else []) ~group_scan:(fun _ ->
        if failed then Patchbay_loop_laws.Roles.Unlisted
        else if exists then Listed else Absent)
      ~unread_aliases ~owner_of_subject:(fun ~subject_key:_ -> Some owner)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens) ~unread_members (submitted ~actor:owner "ev-kept") in
  let absent ~failed =
    route ~exists:false ~failed ~unread_aliases:[owner] ~excluded:false ~unread_members:[] [] in
  (match absent ~failed:false, absent ~failed:true with
   | [E.Withheld_no_member _], [E.Withheld_delivery_unread {gap=E.Membership; _}] -> ()
   | _ -> Alcotest.fail "a disputed name cannot create a deleted group");
  (match route ~excluded:false ~unread_members:[owner] ["rev-b"] with
   | [E.Withheld_delivery_unread _] -> ()
   | _ -> Alcotest.fail "a temporary declaration error must not select a fallback");
  Alcotest.check names "the owner receives it after recovery" [owner]
    (woken_names (route ~excluded:false ~unread_members:[] [owner;"rev-b"]));
  Alcotest.check names "a declared departure allows a fallback" ["rev-b"]
    (woken_names (route ~excluded:false ~unread_members:[] ["rev-b"]));
  Alcotest.check names "the actor is excluded even when its declaration is missing" ["rev-b"]
    (woken_names (route ~excluded:true ~unread_members:[owner] ["rev-b"]))

let test_unread_declaration () =
  let route ?(restricted=false) ?(known=[]) ?(actor="author") ?(visible=["rev-a"; "rev-b"])
      fact doc =
    let group = roster "reviewers" (List.map (fun name -> name,E.Member_idle) visible) in
    let prior_delivery name =
      if String.equal name "unknown" then fact
      else if List.mem name known then E.Receipt_found else E.Receipt_absent in
    E.step_trigger ~patches:[doc] ~rosters:[group]
      ~owner_of_subject:(fun ~subject_key:_ -> None) ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
      ~unread_members:["unknown"] ~prior_delivery
      ~receiver:(owned_by (fun name -> restricted && String.equal name "unknown"))
      (submitted ~actor "ev-kept")
  in
  let retry = function
    | [E.Withheld_delivery_unread _] -> ()
    | _ -> Alcotest.fail "an omitted holder cannot be replaced" in
  List.iter (fun fact ->
    retry (route fact hand_over_patch);
    retry (route ~visible:[] fact hand_over_patch);
    retry (route ~known:["rev-a"] fact (quorum_patch 2));
    retry (route ~visible:["rev-a"] fact (quorum_patch 2));
    Alcotest.check names "both known seats stay occupied" ["rev-a";"rev-b"]
      (woken_names (route ~known:["rev-a";"rev-b"] fact (quorum_patch 2)));
    Alcotest.check names "the excluded actor cannot have a seat" ["rev-a";"rev-b"]
      (woken_names (route ~actor:"unknown" fact (quorum_patch ~exclude_actor:true 2)));
    Alcotest.check names "an ineligible declaration does not block" ["rev-a";"rev-b"]
      (woken_names (route ~restricted:true fact (quorum_patch 2))))
    [E.Receipt_found; E.Receipt_unread];
  Alcotest.check names "a proven absence does not block" ["rev-a";"rev-b"]
    (woken_names (route E.Receipt_absent (quorum_patch 2)))

(* One declared keeper can recover a seat only if it would be
   eligible. A read failure alone does not imply a possible quorum. *)
let test_incomplete_quorum () =
  let group names = roster "reviewers" (List.map (fun x -> x,E.Member_idle) names) in
  let route ?(hidden=[]) ?(restricted=[]) ?(uncertain=[]) ?(actor="author")
      ?(group_unread=false) visible n =
    E.step_trigger ~patches:[quorum_patch ~exclude_actor:true n]
      ~rosters:[group visible] ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
      ~receiver:(owned_by ~unread:(fun name -> List.mem name uncertain)
                   (fun name -> List.mem name restricted))
      ~group_scan:(fun _ ->
        if group_unread then Patchbay_loop_laws.Roles.Unlisted else Listed) ~unread_members:hidden
      (submitted ~actor "ev-possible") in
  let retry = function
    | [E.Withheld_delivery_unread { gap = E.Membership; _ }] -> ()
    | _ -> Alcotest.fail "a second reading could fill the request" in
  let short = function
    | [E.Withheld_quorum_short {available=1; _}] -> ()
    | _ -> Alcotest.fail "no missing seat could fill the request" in
  retry (route ~hidden:["b"] ["a"] 2);
  retry (route ~uncertain:["b"] ["a";"b"] 2);
  retry (route ~group_unread:true [] 2);
  retry (route ~actor:"a" ~hidden:["b";"c"] ["a"] 2);
  short (route ~hidden:["b"] ["a"] 3);
  short (route ~hidden:["b"] ~actor:"b" ["a"] 2);
  short (route ~hidden:["b"] ~restricted:["b"] ["a"] 2);
  short (route ~restricted:["b"] ["a";"b"] 2);
  Alcotest.check names "recovered quorum" ["a";"b"]
    (List.sort String.compare (woken_names (route ["a";"b"] 2)))

(* Route the same four identities through every combination of visible,
   unread and absent declarations. A retry is observable on the cable
   even when no wake was issued. *)
let test_roster_evidence () =
  let rec snapshots = function
    | [] -> [[]]
    | (name, standing) :: rest ->
        let tails = snapshots rest in
        let evidence = List.concat_map (fun receipt ->
          [`Present (standing, receipt); `Unread receipt])
          [E.Receipt_found; E.Receipt_absent; E.Receipt_unread] in
        List.concat_map (fun reading ->
          List.map (fun tail -> (name, reading) :: tail) tails) (`Absent :: evidence)
  in
  let check snapshot =
    let present = List.filter_map (function
      | k, `Present (s, _) -> Some (k,s) | _, (`Unread _ | `Absent) -> None) snapshot in
    let possible = List.filter_map (function
      | k, `Unread _ -> Some k | _, (`Present _ | `Absent) -> None) snapshot in
    let lookup k = match List.assoc k snapshot with
      | `Present (_, r) | `Unread r -> r
      | `Absent -> Alcotest.fail "a departed name had its queue read" in
    let visible = List.map fst present in
    let held = List.filter (fun k -> lookup k = E.Receipt_found) visible in
    let contested =
      List.exists (fun k -> lookup k = E.Receipt_unread) visible
      || List.exists (fun k -> lookup k <> E.Receipt_absent) possible in
    fun (required,patch) ->
      let effects = E.step_trigger ~patches:[patch] ~rosters:[roster "reviewers" present]
        ~owner_of_subject:(fun ~subject_key:_ -> None)
        ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
        ~unread_members:possible ~prior_delivery:lookup (submitted "ev-roster") in
      let retry = match effects with [E.Withheld_delivery_unread _] -> true | _ -> false in
      let chosen = woken_names effects in
      if List.length visible < required then (
        Alcotest.check names "no partial quorum" [] chosen;
        Alcotest.(check bool) "wait only for a possible quorum"
          (List.length visible + List.length possible >= required) retry)
      else if List.length held < required && contested then (
        Alcotest.(check bool) "a new seat would be ambiguous" true retry;
        Alcotest.check names "every seat waits" [] chosen)
      else (
        Alcotest.check names "keep all confirmed seats" (List.take required held)
          (List.filter (fun k -> lookup k = E.Receipt_found) chosen);
        Alcotest.(check int) "distinct recipients" required
          (List.length (List.sort_uniq String.compare chosen));
        List.iter (fun k ->
          Alcotest.(check bool) "a known recipient" true (List.mem k visible)) chosen)
  in
  let requests = [1,hand_over_patch; 2,quorum_patch 2; 3,quorum_patch 3; 4,quorum_patch 4] in
  List.iter (fun snapshot -> List.iter (check snapshot) requests) (snapshots reviewers.members)

let test_uncertain_producer () =
  let doc = patch ~id:"publisher"
    {|[patch]
name = "producer"
description = ""
enabled = true
operator_authority = false
[[cables]]
id = "approved"
from = "group:builders.out.verdict_approved"
to = "keeper:lead.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|} in
  let group = slug "builders" in
  let issue ?(missing="builder") ?(rosters=[]) ?(exclude=false)
      ?(restricted=false) ?(unknown=false) ?gate ?goal_links ?(filter=S.Filter_any) envelope =
    let cables = List.map (fun (cable : S.cable) ->
      {cable with filter; gate; exclude_actor=exclude}) doc.cables in
    E.step_trigger ~patches:[{doc with cables}] ~rosters ?goal_links
      ~owner_of_subject:(fun ~subject_key:_ -> None) ~eval_gate:(fun ~assuming:_ _ -> E.Gate_unread)
      ~receiver:(owned_by ~unread:(fun _ -> unknown) (fun _ -> restricted))
      ~source_unread:(fun gid k -> FC.equal_slug gid group && String.equal k missing)
      envelope in
  let approved = verdict ~producer:" builder " S.Verdict_approved "kept" in
  (match issue approved with
   | [E.Withheld_delivery_unread {gap=E.Sending_group; _}] -> ()
   | _ -> Alcotest.fail "the producer could be a member");
  let known = [roster "builders" ["builder",E.Member_idle]] in
  let self = { approved with actor=Some "lead" } in
  (match issue ~restricted:true ~unknown:true approved with
   | [E.Withheld_delivery_unread _] -> ()
   | _ -> Alcotest.fail "temporary owner uncertainty keeps the submission");
  (match issue ~rosters:known ~restricted:true approved with
   | [E.Withheld_from_keeper _] -> ()
   | _ -> Alcotest.fail "record the known restriction");
  List.iter (function [] -> () | _ -> Alcotest.fail "no possible delivery")
    [ issue ~missing:"verifier" approved
    ; issue ~restricted:true approved
    ; issue ~rosters:known ~restricted:true ~gate:(S.Gate_group_has_idle group) approved
    ; issue ~exclude:true self
    ; issue ~rosters:known ~exclude:true ~gate:(S.Gate_group_has_idle group) self
    ; issue ~rosters:known ~exclude:true ~goal_links:S.Goal_links_unread
        ~filter:(S.Filter_goal_id "goal-1") self
    ; issue ~filter:(S.Filter_verdict S.Verdict_rejected) approved
    ; issue (verdict ~producer:"builder" S.Verdict_rejected "other")
    ; issue (submitted ~actor:"builder" "submission") ];
  Alcotest.check names "a confirmed member rings its group" ["lead"]
    (woken_names (issue ~rosters:known approved))

let gated_cable_patch =
  patch ~id:"gated"
    {|[patch]
name = "gated"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "when-clear"
from = "domain:tasks.out.task_submitted"
to = "keeper:lead.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
gate = "approval_clear"
|}

let test_a_cable_condition_answers_three_ways () =
  let route_with reading =
    route ~eval_gate:(fun _ -> reading) ~rosters:[] [ gated_cable_patch ]
      (submitted "ev-1")
  in
  Alcotest.check deliveries "an open condition delivers"
    [ ("lead", "when-clear") ]
    (woken (route_with E.Gate_opens));
  let shut = route_with E.Gate_shuts in
  Alcotest.check deliveries "a shut condition delivers nothing" [] (woken shut);
  Alcotest.check names "and the cable says its condition was shut"
    [ "when-clear" ] (shut_gates shut);
  Alcotest.(check int) "and says nothing else" 1 (List.length shut);
  let unread = route_with E.Gate_unread in
  Alcotest.check deliveries "an unread condition delivers nothing" []
    (woken unread);
  Alcotest.check names "and the cable says its condition was not read"
    [ "when-clear" ] (unread_gates unread)

let filtered_gated_cable_patch =
  patch ~id:"filtered-gated-cable"
    {|[patch]
name = "filtered gated cable"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "approved-when-clear"
from = "domain:verifier.out.all"
to = "keeper:lead.in.inbox"
wake = "now"
when = "verdict:approved"
exclude_actor = false
gate = "approval_clear"
|}

let test_a_condition_is_asked_only_for_an_event_the_filter_reads () =
  let effects =
    route
      ~eval_gate:(fun (_ : S.gate_condition) ->
        Alcotest.fail "the filter stops the event, so the condition is not asked")
      ~rosters:[]
      [ filtered_gated_cable_patch ]
      (verdict ~producer:"author" S.Verdict_rejected "ev-fix")
  in
  Alcotest.(check int) "an event the filter stops leaves nothing" 0
    (List.length effects)

let gate_utility_patch =
  patch ~id:"gate-utility"
    {|[patch]
name = "gate utility"
description = ""
enabled = true
operator_authority = false

[[utilities]]
id = "clear"
kind = "gate"
gate = "approval_clear"

[[cables]]
id = "into-gate"
from = "domain:tasks.out.task_submitted"
to = "utility:clear.in.trigger"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "gate-to-lead"
from = "utility:clear.out.fire"
to = "keeper:lead.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|}

(* Which endpoints could still receive this event depends on the
   subject owner, not merely the number of other eligible members. *)
let test_owner_capacity () =
  let route ?(excluded=false) ?(unknown=false) ?(visible=true) ?(others=["rev-b"])
      ?(restricted=true) gate =
    let members = if visible then "rev-a" :: others else others in
    let group = roster "reviewers" (List.map (fun name -> name,E.Member_idle) members) in
    let cables = List.map (fun (cable : S.cable) ->
      {cable with exclude_actor=excluded; gate=Some S.Gate_approval_clear;
        to_jack={cable.to_jack with port=FC.In_group_route_owner}})
      hand_over_patch.cables in
    E.step_trigger ~patches:[{hand_over_patch with cables}] ~rosters:[group]
      ~owner_of_subject:(fun ~subject_key:_ -> Some " rev-a ")
      ~receiver:(owned_by ~unread:(fun name -> name="rev-a" && unknown)
                   (fun name -> name="rev-a" && restricted))
      ~unread_members:(if visible then [] else ["rev-a"])
      ~eval_gate:(fun ~assuming:_ _ -> gate) (submitted ~actor:" rev-a " "ev-owner") in
  (match route E.Gate_unread, route E.Gate_opens with
   | [], [E.Withheld_from_keeper {keeper_name="rev-a"; _}] -> ()
   | _ -> Alcotest.fail "no fallback for a known restricted owner");
  (match route ~unknown:true E.Gate_unread, route ~excluded:true E.Gate_unread with
   | [E.Withheld_gate_unread _], [E.Withheld_gate_unread _] -> ()
   | _ -> Alcotest.fail "temporary uncertainty or a fallback can still deliver");
  (match route ~visible:false ~others:[] E.Gate_opens, route ~visible:false E.Gate_opens with
   | [E.Withheld_no_member _], [E.Withheld_delivery_unread _] -> ()
   | _ -> Alcotest.fail "only an eligible fallback can take the seat");
  Alcotest.check names "exclude the actor before choosing a fallback" ["rev-b"]
    (woken_names (route ~excluded:true ~restricted:false E.Gate_opens));
  Alcotest.check names "recognize the owner with the same normalization" ["rev-a"]
    (woken_names (route ~restricted:false E.Gate_opens))

let test_disjoint_groups () =
  let doc = patch ~id:"review" {|[patch]
name = "review"
description = ""
enabled = true
operator_authority = false
[[cables]]
id = "recheck"
from = "group:builders.out.verdict_approved"
to = "group:reviewers.in.quorum:2"
wake = "carry"
when = "any"
exclude_actor = true
|} in
  let subject = verdict ~producer:" builder " S.Verdict_approved "ev-rerun" in
  let issue hidden =
    E.step_trigger ~patches:[doc]
      ~rosters:[roster "builders" []; roster "reviewers" ["rev-a", E.Member_idle]]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~prior_delivery:(fun _ -> Alcotest.fail "no receipt probe on an uncertain source")
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens) ~unread_members:hidden
      ~source_unread:(fun _ k -> k = "builder") subject in
  match issue ["builder"], issue ["builder";"rev-b"] with
  | [], [E.Withheld_delivery_unread {gap=E.Sending_group; _}] -> ()
  | _ -> Alcotest.fail "one missing declaration cannot join two groups"

(* Hearing the verdict here requires its producer to belong to the
   target group. A failed listing cannot create a fallback for its owner. *)
let test_unlisted_owner () =
  let doc = patch ~id:"unlisted-owner"
    {|[patch]
name = "owner"
enabled = true
operator_authority = false
[[cables]]
id = "self"
from = "group:builders.out.verdict_approved"
to = "group:builders.in.route_owner"
wake = "carry"
when = "any"
exclude_actor = true
|} in
  let route ~uncertain owner =
    E.step_trigger ~patches:[doc] ~rosters:[]
      ~group_scan:(fun _ -> Patchbay_loop_laws.Roles.Unlisted)
      ~source_unread:(fun _ name -> name = "builder-a")
      ~receiver:(owned_by ~unread:(fun name -> name = "builder-a" && uncertain)
                   (fun name -> name = "builder-a"))
      ~owner_of_subject:(fun ~subject_key:_ -> Some owner)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
      (verdict ~producer:"builder-a" S.Verdict_approved "ev-unlisted") in
  match route ~uncertain:false "builder-a", route ~uncertain:true "builder-a",
        route ~uncertain:false "someone-else" with
  | [], [E.Withheld_delivery_unread {gap=E.Sending_group; _}],
    [E.Withheld_delivery_unread {gap=E.Sending_group; _}] -> ()
  | _ -> Alcotest.fail "only the designated sender with known restrictions is impossible"

(* Compare the size check to all assignments of these unread files.
   Any one of them can be idle in its own group, including a member
   excluded from receiving. Confirmed members are busy in this fixture. *)
let test_joint_assignments () =
  let module C = Patchbay_capacity in
  let groups = List.map slug ["builders"; "reviewers"; "editors"] in
  let gid = slug "reviewers" in
  let unread = ["a"; "b"; "c"] in
  let choices values f = List.iter f values in
  let rec subsets = function
    | [] -> [[]]
    | k :: tail ->
        let rest = subsets tail in
        rest @ List.map (List.cons k) rest in
  let rec assignments = function
    | [] -> [[]]
    | k :: tail ->
        let rest = assignments tail in
        List.concat_map (fun g -> List.map (List.cons (k,g)) rest) groups in
  let all = assignments unread in
  let sources = None :: List.map (fun g -> Some (g,"a")) groups in
  let same = FC.equal_slug in
  choices sources @@ fun source ->
  let initial = C.start ~source ~scan:(fun _ -> Patchbay_loop_laws.Roles.Listed)
      ~read:(fun _ -> E.Gate_unread) ~unread in
  choices (subsets groups) @@ fun wants ->
  let path = List.fold_left (fun acc g -> C.require acc (S.Gate_group_has_idle g))
      initial wants in
  let feasible roster =
    (match source with None -> true | Some (g,k) -> same g (List.assoc k roster))
    && List.for_all (fun g -> List.exists (fun (_,v) -> same g v) roster) wants in
  let suitable = List.filter feasible all in
  Alcotest.(check bool) "direct receiver" (suitable <> []) (C.direct path);
  choices (subsets unread) @@ fun possible ->
  choices [0;1] @@ fun eligible ->
  choices [1;2;3;4] @@ fun required ->
  let admits roster =
    let recipients = List.filter (fun (k,v) ->
      same gid v && List.mem k possible) roster in
    eligible + List.length recipients >= required in
  let expected = List.exists admits suitable in
  let actual = C.group path ~scan:Patchbay_loop_laws.Roles.Listed
      ~gid ~required ~eligible ~possible in
  if actual <> expected then
    Alcotest.failf "source %s wants %s possible %s confirmed %d required %d expected %b"
      (match source with None -> "-" | Some (g,_) -> FC.slug_to_string g)
      (String.concat "," (List.map FC.slug_to_string wants))
      (String.concat "," possible) eligible required expected

(* A gate may force the very member whose known restriction forbids
   a fallback. The same person can still be idle in another group. *)
let test_idle_owner () =
  let route ?(others=[]) ?(idle=false) ?(uncertain=false)
      ?(excluding=false) ?(gate="reviewers") () =
    let cables = List.map (fun (c : S.cable) ->
      { c with exclude_actor=excluding;
        gate=Some (S.Gate_group_has_idle (slug gate));
        to_jack={c.to_jack with port=FC.In_group_route_owner} })
      hand_over_patch.cables in
    let state = if idle then E.Member_idle else E.Member_stopped in
    E.step_trigger ~patches:[{hand_over_patch with cables}]
      ~rosters:[roster "reviewers" ["rev-b",state]; roster "builders" []]
      ~owner_of_subject:(fun ~subject_key:_ -> Some "rev-a")
      ~receiver:(owned_by ~unread:(fun k -> uncertain && k="rev-a") (String.equal "rev-a"))
      ~unread_members:("rev-a" :: others)
      ~eval_gate:(fun ~assuming:_ _ -> if idle then E.Gate_opens else E.Gate_unread)
      (submitted ~actor:(if excluding then "rev-a" else "worker") "ev-owner-idle") in
  let pending = function
    | [E.Withheld_gate_unread _] | [E.Withheld_delivery_unread _] -> ()
    | _ -> Alcotest.fail "a different idle member or permission can still allow delivery" in
  (match route () with
   | [] -> ()
   | _ -> Alcotest.fail "the only idle witness would have to be the restricted owner");
  pending (route ~others:["rev-c"] ());
  pending (route ~uncertain:true ());
  pending (route ~idle:true ());
  pending (route ~excluding:true ());
  pending (route ~gate:"builders" ())

(* Enumerate real memberships AND idle/busy states. A hidden owner
   "a" is restricted. If it joins the target group its busy member
   cannot substitute for it. It can witness idleness elsewhere. *)
let test_gate_alternatives () =
  let module C = Patchbay_capacity in
  let target = slug "reviewers" and other = slug "builders" in
  let groups = [target; other; slug "elsewhere"] in
  let rec rosters = function
    | [] -> [[]]
    | k :: rest ->
        let tails = rosters rest in
        List.concat_map (fun g ->
          List.concat_map (fun idle ->
            List.map (List.cons (k,g,idle)) tails) [false;true]) groups in
  let rec holds roster = function
    | S.Gate_const b -> b
    | S.Gate_all terms -> List.for_all (holds roster) terms
    | S.Gate_not term -> not (holds roster term)
    | S.Gate_group_has_idle gid ->
        List.exists (fun (_,g,idle) -> FC.equal_slug g gid && idle) roster
    | S.Gate_approval_clear -> true
    | S.Gate_goal_phase_is _ -> Alcotest.fail "no Goal gate in fixture" in
  let idle g = S.Gate_group_has_idle g in
  let terms = [S.Gate_const true; S.Gate_const false; S.Gate_approval_clear;
    idle target; idle other; S.Gate_not (idle target); S.Gate_not (idle other)] in
  let pairs = List.concat_map (fun a -> List.concat_map (fun b ->
    let both = S.Gate_all [a;b] in [both; S.Gate_not both]) terms) terms in
  let read = function
    | S.Gate_approval_clear -> E.Gate_opens
    | S.Gate_group_has_idle _ -> E.Gate_unread
    | S.Gate_const _ | S.Gate_goal_phase_is _ | S.Gate_not _ | S.Gate_all _ ->
        Alcotest.fail "unexpected read" in
  let scan = Patchbay_loop_laws.Roles.Listed in
  let each values f = List.iter f values in
  each [[]; ["a"]; ["a";"b"]] @@ fun unread ->
  let cases = rosters unread in
  let start = C.start ~source:None ~scan:(fun _ -> scan) ~read ~unread in
  each pairs @@ fun first ->
  each terms @@ fun second ->
  let path = C.require (C.require start first) second in
  let matching = List.filter (fun xs -> holds xs first && holds xs second) cases in
  let check label expected actual =
    if actual <> expected then
      Alcotest.failf "%s, %s and %s on [%s], expected %b" label
        (Patchbay_toml.gate_to_string first) (Patchbay_toml.gate_to_string second)
        (String.concat "," unread) expected in
  check "direct" (matching <> []) (C.direct path);
  let member name xs =
    List.exists (fun (k,g,_) -> k = name && FC.equal_slug g target) xs in
  let possible = List.filter (fun k -> k <> "a") unread in
  let group ?accept required = C.group ?accept path ~scan ~gid:target
      ~eligible:1 ~required ~possible in
  check "owner" (List.exists (fun xs -> not (member "a" xs)) matching)
    (group ~accept:(fun forced -> forced <> Some "a") 1);
  check "quorum" (List.exists (member "b") matching) (group 2)

(* An unknown approval reading is a single fact for the entire pass.
   A Goal can have one phase or be absent from the recovered listing. *)
let test_gate_observations () =
  let module C = Patchbay_capacity in
  let start = C.start ~source:None ~scan:(fun _ -> Patchbay_loop_laws.Roles.Absent)
      ~read:(fun _ -> E.Gate_unread) ~unread:[] in
  let phase goal_id phase = S.Gate_goal_phase_is {goal_id; phase} in
  let a = phase "goal-1" S.Goal_executing in
  let b = phase "goal-1" S.Goal_completed in
  let c = phase "goal-2" S.Goal_completed in
  let values = [None; Some S.Goal_executing; Some S.Goal_completed] in
  let rec holds clear first second = function
    | S.Gate_const value -> value
    | S.Gate_approval_clear -> clear
    | S.Gate_goal_phase_is {goal_id; phase} ->
        let selected = if goal_id = "goal-1" then first else second in
        Option.fold ~none:false ~some:(S.equal_goal_phase phase) selected
    | S.Gate_all parts -> List.for_all (holds clear first second) parts
    | S.Gate_not part -> not (holds clear first second part)
    | S.Gate_group_has_idle _ -> Alcotest.fail "no group test in fixture" in
  let terms = List.concat_map (fun x -> [x; S.Gate_not x]) [S.Gate_approval_clear; a; b; c] in
  let check left right =
    let expected = List.exists (fun clear ->
        List.exists (fun first -> List.exists (fun second ->
          holds clear first second left && holds clear first second right) values) values)
        [true;false] in
    let actual = C.direct (C.require (C.require start left) right) in
    if actual <> expected then
      Alcotest.failf "%s and %s expected %b"
        (Patchbay_toml.gate_to_string left) (Patchbay_toml.gate_to_string right) expected in
  List.iter (fun x -> List.iter (fun y -> List.iter (fun z ->
    let both = S.Gate_all [x;y] in
    check both z;
    check (S.Gate_not both) z) terms) terms) terms

(* A known false observation in a nested formula cannot fork another
   assignment. A feasibility callback must never see it as true. *)
let test_joint_fixed_reading () =
  let module J = Patchbay_loop_laws.Joint in
  let name = "approval_clear" in
  let same = J.Atom name in
  let opposite t = J.Invert (J.Both (t,J.Fixed true)) in
  let accepts (d : string J.claims) =
    if List.mem name d.yes then
      Alcotest.fail "a fixed negative observation was proposed again as positive";
    List.mem name d.no in
  let gate = J.Both (J.Invert same, opposite (opposite same)) in
  Alcotest.(check bool) "no reading meets both requirements" false
    (J.permits String.equal accepts gate)

let test_group_goal_switch () =
  let module Producer = Patchbay_producer in
  let doc = patch ~id:"review" {|[patch]
name = "Review"
enabled = true
[[utilities]]
id = "split"
kind = "switch"
branches = ["review=group_goals:readers"]
[[cables]]
id = "input"
from = "domain:tasks.out.task_submitted"
to = "utility:split.in.trigger"
[[cables]]
id = "output"
from = "utility:split.out.branch:review"
to = "keeper:lead.in.inbox"
exclude_actor = true
|} in
  let readers = slug "readers" in
  let run ?(actor = "author") declaration goals =
    let event = Producer.Task_moved
      { event_id = "submitted"; task_id = "book"; move = Submitted None; goals;
        revision_digest = "rev"; actor = Some actor } in
    let group_goals group =
      if not (FC.equal_slug group readers) then Alcotest.fail "unexpected group";
      declaration in
    let on (type answer) (step : answer E.routing_step) =
      step ~patches:[doc] ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
        ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
        ~group_goals ~goal_links:(Producer.goal_links event) (Producer.envelope event) in
    let live = on E.step_trigger in
    let rehearsal = on (E.preview_step ~source:FC.Mod_tasks) in
    Alcotest.(check (list string)) "preview and delivery choose the same recipients"
      (woken_names live) (woken_names rehearsal.effects);
    live in
  let selected = S.Declared_goals ["book"] in
  let linked = Producer.Goals_linked ["other"; "book"] in
  Alcotest.(check (list string)) "a second Goal pointer is enough" ["lead"]
    (woken_names (run selected linked));
  Alcotest.(check (list string)) "a matching task id is not a Goal pointer" []
    (woken_names (run selected (Producer.Goals_linked ["other"])));
  Alcotest.(check (list string)) "actor exclusion stays in force" []
    (woken_names (run ~actor:"lead" selected linked));
  let held = List.exists (function E.Withheld_goal_links_unread _ -> true | _ -> false) in
  Alcotest.(check bool) "unknown task links can affect a nonempty selection" true
    (held (run selected Producer.Goals_unread));
  Alcotest.(check bool) "unknown links cannot match an empty list" false
    (held (run (S.Declared_goals []) Producer.Goals_unread));
  Alcotest.(check bool) "an unlinked Task needs no group reading" false
    (held (run S.Group_goals_unread (Producer.Goals_linked [])));
  Alcotest.(check bool) "an excluded recipient does not hold the event" false
    (held (run ~actor:"lead" S.Group_goals_unread linked))

let test_unknown_utility_inputs () =
  let route ~actor ~branch ~outer =
    let port = if branch then FC.Out_switch_branch "check" else FC.Out_utility_fire in
    let uid = slug "clear" in
    let utilities = if branch then [uid, `Switch ["check",S.Filter_goal_id "goal-1"]]
                    else gate_utility_patch.utilities in
    let cables = List.map (fun (c : S.cable) ->
      if String.equal c.id "gate-to-lead" then
        { c with exclude_actor=true; from_jack={c.from_jack with port} }
      else if outer then {c with gate=Some S.Gate_approval_clear} else c)
      gate_utility_patch.cables in
    let patch = {gate_utility_patch with cables; utilities} in
    E.step_trigger ~patches:[patch] ~rosters:[] ~goal_links:S.Goal_links_unread
      ~owner_of_subject:(fun ~subject_key:_ -> None) ~eval_gate:(fun ~assuming:_ _ -> E.Gate_unread)
      (submitted ~actor "ev-utility") in
  List.iter (fun (branch,outer) ->
    match route ~actor:"lead" ~branch ~outer, route ~actor:"other" ~branch ~outer with
    | [], [E.Withheld_gate_unread _] when not branch || outer -> ()
    | [], [E.Withheld_goal_links_unread _] when branch && not outer -> ()
    | _ -> Alcotest.fail "the undecided path must still have a possible destination")
    [false,false; true,false; false,true; true,true]

let test_excluded_utility_endpoint () =
  let issue ~actor =
    let cables = List.map (fun (cable : S.cable) ->
      if String.equal cable.id "gate-to-lead"
      then {cable with exclude_actor=true; gate=Some (S.Gate_group_has_idle (slug "g"))}
      else cable) gate_utility_patch.cables in
    route ~eval_gate:(function
        | S.Gate_approval_clear -> E.Gate_opens
        | _ -> if actor = "lead" then Alcotest.fail "excluded actor cannot need a gate"
               else E.Gate_unread)
      ~rosters:[] [{gate_utility_patch with cables}] (submitted ~actor "gate-actor") in
  match issue ~actor:"lead", issue ~actor:"another" with
  | [E.Passed_on _], [E.Passed_on _; E.Withheld_gate_unread _] -> ()
  | _ -> Alcotest.fail "only a possible delivery waits for a reading"

let test_a_gate_passes_the_event_on_when_its_condition_opens () =
  let route_with reading =
    route ~eval_gate:(fun _ -> reading) ~rosters:[] [ gate_utility_patch ]
      (submitted "ev-1")
  in
  let opened = route_with E.Gate_opens in
  Alcotest.check deliveries "the cable out of the Gate makes the delivery"
    [ ("lead", "gate-to-lead") ]
    (woken opened);
  Alcotest.check names "and the cable into the Gate says the event went on"
    [ "into-gate" ] (passed_on opened);
  let shut = route_with E.Gate_shuts in
  Alcotest.check deliveries "a shut Gate delivers nothing" [] (woken shut);
  Alcotest.check names "and the cable into it says the condition was shut"
    [ "into-gate" ] (shut_gates shut);
  Alcotest.(check int) "and says nothing else" 1 (List.length shut);
  let unread = route_with E.Gate_unread in
  Alcotest.check deliveries "an unread Gate delivers nothing" [] (woken unread);
  Alcotest.(check int) "and says once that it was not read" 1
    (List.length (unread_gates unread))

let switch_patch =
  patch ~id:"switch"
    {|[patch]
name = "switch"
description = ""
enabled = true
operator_authority = false

[[utilities]]
id = "by-verdict"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]

[[cables]]
id = "into-switch"
from = "domain:verifier.out.all"
to = "utility:by-verdict.in.trigger"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "ok-to-release"
from = "utility:by-verdict.out.branch:ok"
to = "keeper:release.in.inbox"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "fix-to-author"
from = "utility:by-verdict.out.branch:fix"
to = "keeper:author.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|}

let test_a_switch_sends_the_event_through_the_branch_that_reads_it () =
  let approved =
    route ~rosters:[] [ switch_patch ]
      (verdict ~producer:"author" S.Verdict_approved "ev-ok")
  in
  Alcotest.check deliveries "an approval leaves through the ok branch"
    [ ("release", "ok-to-release") ]
    (woken approved);
  Alcotest.check names "and the cable into the Switch says it went on once"
    [ "into-switch" ] (passed_on approved);
  let rejected =
    route ~rosters:[] [ switch_patch ]
      (verdict ~producer:"author" S.Verdict_rejected "ev-fix")
  in
  Alcotest.check deliveries "a rejection leaves through the fix branch"
    [ ("author", "fix-to-author") ]
    (woken rejected)

let tick_patch =
  patch ~id:"tick"
    {|[patch]
name = "tick"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "tick-to-lead"
from = "schedule:morning.out.tick"
to = "keeper:lead.in.inbox"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "tick-to-other"
from = "schedule:morning.out.tick"
to = "keeper:other.in.inbox"
wake = "now"
when = "any"
exclude_actor = false

|}

let test_a_schedule_tick_reaches_only_its_keeper () =
  let tick : S.trigger_envelope =
    {
      event_id = "tick-1";
      source = FC.Mod_schedule "morning";
      subject_key = "morning";
      fact = S.Schedule_tick { keeper_name = "lead"; message = "stand-up" };
      refs = [];
      actor = None;
    }
  in
  let effects = route ~rosters:[] [ tick_patch ] tick in
  Alcotest.check deliveries
    "only the cable into the tick's own Keeper delivers"
    [ ("lead", "tick-to-lead") ]
    (woken effects);
  Alcotest.(check int) "the other cable answers nothing" 1 (List.length effects)

let () =
  Alcotest.run "patchbay_stateless_routing"
    [
      ( "quorum",
        [
          Alcotest.test_case "a quorum takes the members that can start soonest"
            `Quick test_a_quorum_takes_the_members_that_can_start_soonest;
          Alcotest.test_case "a quorum names the same members for the same event"
            `Quick test_a_quorum_names_the_same_members_for_the_same_event;
          Alcotest.test_case "a short quorum wakes no one" `Quick
            test_a_short_quorum_wakes_no_one;
          Alcotest.test_case
            "an event routed again names the members that took it" `Quick
            test_an_event_routed_again_names_the_members_that_took_it;
          Alcotest.test_case "a cable chooses among the members it names" `Quick
            test_a_cable_chooses_among_the_members_it_names;
          Alcotest.test_case "every group jack reads the named members" `Quick
            test_every_group_jack_reads_the_named_members;
          Alcotest.test_case "an unread member that is not named holds nothing back" `Quick
            test_an_unread_member_that_is_not_named_holds_nothing_back;
          Alcotest.test_case "which member lists are saved" `Quick test_which_member_lists_are_saved;
          Alcotest.test_case "group receipt combinations" `Quick test_group_receipts;
          Alcotest.test_case "only eligible missing members can close the quorum" `Quick test_incomplete_quorum;
          Alcotest.test_case "replay with incomplete rosters" `Quick test_roster_evidence;
          Alcotest.test_case "a verdict follows the producer's group" `Quick test_uncertain_producer;
          Alcotest.test_case "the owner controls capacity" `Quick test_owner_capacity;
          Alcotest.test_case "one producer cannot join two groups" `Quick test_disjoint_groups;
          Alcotest.test_case "an unlisted group still respects a required owner" `Quick test_unlisted_owner;
          Alcotest.test_case "shared declarations across groups" `Quick test_joint_assignments;
          Alcotest.test_case "the gate can require a restricted owner" `Quick test_idle_owner;
          Alcotest.test_case "idle alternatives match concrete assignments" `Quick test_gate_alternatives;
          Alcotest.test_case "approval and phase readings agree across a path" `Quick test_gate_observations;
          Alcotest.test_case "a fixed observation does not branch again" `Quick test_joint_fixed_reading;
          Alcotest.test_case "group goals on a switch in preview and delivery" `Quick test_group_goal_switch;
          Alcotest.test_case "unread conditions on utility inputs" `Quick test_unknown_utility_inputs;
          Alcotest.test_case "actor exclusion after a utility" `Quick test_excluded_utility_endpoint;
          Alcotest.test_case "unread member declarations" `Quick test_unread_declaration;
          Alcotest.test_case "unread owner before fallback" `Quick test_owner_declaration_on_first_pass;
        ] );
      ( "conditions",
        [
          Alcotest.test_case "a cable condition answers three ways" `Quick
            test_a_cable_condition_answers_three_ways;
          Alcotest.test_case
            "a condition is asked only for an event the filter reads" `Quick
            test_a_condition_is_asked_only_for_an_event_the_filter_reads;
          Alcotest.test_case "a Gate passes the event on when its condition opens"
            `Quick test_a_gate_passes_the_event_on_when_its_condition_opens;
          Alcotest.test_case
            "a Switch sends the event through the branch that reads it" `Quick
            test_a_switch_sends_the_event_through_the_branch_that_reads_it;
        ] );
      ( "schedule",
        [
          Alcotest.test_case "a schedule tick reaches only its Keeper" `Quick
            test_a_schedule_tick_reaches_only_its_keeper;
        ] );
    ]
