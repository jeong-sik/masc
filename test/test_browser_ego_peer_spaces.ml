open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane
module Outcome = Browser_outcome_laws

let test_space_inspection_is_read_only_and_requires_evidence () =
  let row id created ownership = obj ["id",`Int id;"createdBy",str created;"ownership",str ownership] in
  let observe ?(by=Peer.By_name "masc") result = Peer.observe_space ~by ~run:(fun ~window_s:_ script ->
    check bool "lists without opening, claiming or finishing" true
      (contains script "await listTaskSpaces()" && not (contains script "taskSpace(") &&
       not (contains script ".claim(") && not (contains script ".finish("));
    check bool "names what to look for in its arguments" true
      ((sent_of ~window_s:0. script).args =
       (match by with Peer.By_name name -> obj ["name",str name] | By_id id -> obj ["id",`Int id]));
    result) in
  let unavailable = function
    | Peer.Listing_unavailable _ -> true
    | Peer.None_listed | Peer.Only_an_agents | Peer.User_owned_matches _ -> false in
  check bool "an agent space is not a user-owned conflict" true
    (observe (answered (`List [row 51 "agent" "agent"])) = Peer.Only_an_agents);
  check bool "all matching user-owned ids survive duplicate names" true
    (observe (answered (`List [row 51 "agent" "agent";row 36 "user" "user";row 37 "agent" "user"]))
     = Peer.User_owned_matches [36;37]);
  check bool "another malformed or inactive namesake cannot erase a confirmed user space" true
    (observe (answered (`List [row 36 "user" "user";obj ["id",`Int 37];row 38 "agent" "inactive"]))
     = Peer.User_owned_matches [36]);
  check bool "a malformed matching row alone makes the listing inconclusive" true
    (unavailable (observe (answered (`List [obj ["id",`Int 37]]))));
  check bool "an SDK failure is inconclusive" true (unavailable (observe (failed "listing unavailable")));
  check bool "a timeout is inconclusive" true (unavailable (observe (Error Peer.Timed_out)));
  check bool "a Space declared by its number follows the same evidence rules" true
    (observe ~by:(Peer.By_id 36) (answered (`List [row 36 "user" "user"])) = Peer.User_owned_matches [36]
     && observe ~by:(Peer.By_id 36) (answered (`List [row 36 "agent" "agent"])) = Peer.Only_an_agents
     && observe ~by:(Peer.By_id 36) (answered (`List [])) = Peer.None_listed);
  check bool "Space 0, the first one ego made, is a user-owned id like any other" true
    (observe ~by:(Peer.By_id 0) (answered (`List [row 0 "user" "user"])) = Peer.User_owned_matches [0])

let test_a_claim_reclaims_only_the_space_that_was_asked_for () =
  let claim result = Peer.claim_space ~space_id:7 ~run:(fun ~window_s:_ script ->
    check bool "claims through the SDK claim, never a takeover" true
      (contains script "await claimTaskSpace(args.spaceId)" && not (contains script "takeOverTaskSpace"));
    result) in
  let told result = match claim result with
    | Ok (_ : int * string) -> None
    | Error (told, (_ : string)) -> Some told in
  check bool "a claimed Space id and name come back" true
    (claim (answered (obj ["spaceId",`Int 7;"name",str "masc-keepers";"ownership",str "agent"]))
     = Ok (7,"masc-keepers"));
  (* ego gives the first Space of a new Profile no name. *)
  check bool "a Space without a name was claimed all the same" true
    (claim (answered (obj ["spaceId",`Int 7;"name",str "";"ownership",str "agent"])) = Ok (7,""));
  check bool "an answer about a foreign Space does not say what the claim did" true
    (told (answered (obj ["spaceId",`Int 8;"name",str "other";"ownership",str "agent"])) = Some Outcome.Not_known);
  check bool "nor does one about a Space still held by the operator" true
    (told (answered (obj ["spaceId",`Int 7;"name",str "masc-keepers";"ownership",str "user"])) = Some Outcome.Not_known);
  check bool "nor one that lacks a field" true
    (told (answered (obj ["spaceId",`Int 7;"ownership",str "agent"])) = Some Outcome.Not_known);
  check bool "ego can throw after the claim" true (told (failed "claim refused") = Some Outcome.Not_known);
  check bool "a run can be stopped after the claim" true (told (Error Peer.Timed_out) = Some Outcome.Not_known);
  check bool "a process that did not start claimed nothing" true
    (told (Error (Peer.Unstarted "no ego-browser")) = Some Outcome.Nothing_done)

let profiled name profile_id = Browser_configuration.Profiled_space {name; profile_id}

let rendered (step, space, profile) =
  step ^ " " ^ Yojson.Safe.to_string space
  ^ (match profile with Some profile -> " in " ^ Yojson.Safe.to_string profile | None -> "")

(* The inspection script itself, run by node with ego's listTaskSpaces
   standing in as the ego guide documents it. The filter by name or by number
   runs inside the script, so only node says which rows it keeps. *)
let test_the_inspection_script_filters_under_node () =
  let observe ~by ego =
    Peer.observe_space ~by ~run:(fun ~window_s:_ script ->
      let path = Filename.concat (capture_directory ()) "task-spaces.js" in
      Out_channel.with_open_bin path (fun out ->
        output_string out (ego ^ "\n(async () => {\n" ^ script ^ "\n})();\n"));
      let channel = Unix.open_process_args_in "node" [| "node"; path |] in
      let output = In_channel.input_all channel in
      (match Unix.close_process_in channel with
       | Unix.WEXITED 0 -> ()
       | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail ("node did not run the inspection script: " ^ output));
      Ok output) in
  let listing = String.concat "\n" [
    "globalThis.listTaskSpaces = async () => [";
    "  {id: 36, name: 'masc', ownership: 'user', createdBy: 'user', state: 'active'},";
    "  {id: 42, name: 'masc-keepers', ownership: 'agent', createdBy: 'agent'},";
    "  {id: 7, name: 'Masc', ownership: 'user', createdBy: 'user'},";
    "  null];" ] in
  check bool "by name: the operator's Space of exactly that name" true
    (observe ~by:(Peer.By_name "masc") listing = Peer.User_owned_matches [36]);
  check bool "by name: an agent Space is not a conflict, and case matters" true
    (observe ~by:(Peer.By_name "masc-keepers") listing = Peer.Only_an_agents
     && observe ~by:(Peer.By_name "MASC") listing = Peer.None_listed);
  check bool "by number: the operator's Space with that number, and only it" true
    (observe ~by:(Peer.By_id 7) listing = Peer.User_owned_matches [7]
     && observe ~by:(Peer.By_id 42) listing = Peer.Only_an_agents
     && observe ~by:(Peer.By_id 99) listing = Peer.None_listed);
  List.iter (fun (label, ego) -> check bool (label ^ " is an answer masc does not read") true
      (match observe ~by:(Peer.By_name "masc") ego with Peer.Listing_unavailable _ -> true | None_listed | Only_an_agents | User_owned_matches _ -> false))
    [ "an ego without listTaskSpaces", "";
      "a list that is not an array", "globalThis.listTaskSpaces = async () => ({});" ]

let test_the_space_opens_by_name_in_its_profile_and_is_held_by_number () =
  let spaces = ref [] in
  let run ~window_s script = let sent = sent_of ~window_s script in
    spaces := (sent.step, sent.space, sent.profile) :: !spaces;
    match sent.step with
    | "space.named" -> answered (`List [])
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "space.profile" -> answered (`List [str "p0"])
    | "tabs.list" -> answered (`List [])
    | "space.finish" -> answered (obj ["spaceId",`Int 51;"closedSpace",`Bool true;
        "keptManagedLabels",`List [];"closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0])
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(profiled "SDK Space" "p0") ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  check int "space number" 51 (Peer.space_id peer);
  check string "attachment matches the declared name" "SDK Space" (Peer.space peer).name;
  ignore (dispatch peer Live.Tabs_list (obj []));
  check (result unit string) "finish" (Ok ()) (Peer.finish peer);
  check (list string) "its name looked up, made in its Profile, its Profile read back, then held by number"
    [ "space.named \"SDK Space\""; "space.open \"SDK Space\" in \"p0\""; "space.profile 51"; "tabs.list 51"; "space.finish 51" ]
    (List.rev_map rendered !spaces);
  let refused ~admission ~run = Peer.open_space ~run_native:(fun _ -> Error (Peer.Unstarted "no native command in this fixture"))
    ~downloads:no_downloads ~now ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) ~admission ~run in
  let user = refused ~admission:(Browser_configuration.Agent_space 7)
    ~run:(fun ~window_s:_ _ -> answered (obj ["spaceId",`Int 7;"name",str "SDK Space";"ownership",str "user"])) in
  check bool "a space the operator owns is refused" true (Result.is_error user);
  let in_use = refused ~admission:(profiled "masc" "p0")
    ~run:(fun ~window_s script -> match (sent_of ~window_s script).step with
      | "space.named" -> answered (`List [])
      | _ -> failed "EGO_TASK_SPACE_NAME_IN_USE: masc") in
  check (result reject string) "ego's own refusal is kept" (Error "EGO_TASK_SPACE_NAME_IN_USE: masc") (Result.map ignore in_use);
  List.iter (fun fields ->
    let result = refused ~admission:(Browser_configuration.Agent_space 51)
      ~run:(fun ~window_s:_ script ->
        check string "malformed attachment never dispatches a page operation" "space.open" (sent_of ~window_s:0. script).step;
        answered (obj fields)) in
    check bool "malformed SDK attachment context is refused" true (Result.is_error result))
    [["spaceId",`Int 51;"ownership",str "agent"];
     ["spaceId",`Int 51;"name",str "SDK Space";"name",str "duplicate";"ownership",str "agent"];
     ["spaceId",`Int (-1);"name",str "SDK Space";"ownership",str "agent"];
     ["spaceId",`Int 51;"name",str " ";"ownership",str "agent"]]

let test_exact_numeric_space_resume () =
  let calls=ref [] and profile_reads=ref 0 in
  (* [named] is what ego lists under the declared name before it is opened:
     nothing, unless a case says the Space is already there. *)
  let open_reference ?(named=fun () -> answered (`List [])) ?(profile=fun () -> answered (`List [str "p0"])) admission reply =
    calls:=[]; profile_reads:=0;
    Peer.open_space ~run_native:(fun _ -> Error (Peer.Unstarted "no native action in attachment test"))
      ~downloads:no_downloads ~now ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) ~admission
      ~run:(fun ~window_s script ->
        let sent=sent_of ~window_s script in
        (match sent.step with
         | "space.named" -> named ()
         | "space.open" -> calls:=sent::!calls; reply ()
         | "space.profile" -> incr profile_reads; profile ()
         | other -> failf "an attachment sends no %s" other)) in
  let attachment ?(name="SDK Space") id ownership ()=answered (obj ["spaceId",`Int id;"name",str name;"ownership",str ownership]) in
  let agent id = Browser_configuration.Agent_space id in
  (match open_reference (agent 51) (attachment 51 "agentDelegatedToUser") with
   | Ok peer ->
       check int "resumes the exact ID while preserving handoff" 51 (Peer.space_id peer);
       check string "an exact ID keeps the SDK's observed name" "SDK Space" (Peer.space peer).name
   | Error detail -> fail detail);
  check bool "numeric ID stays numeric at the SDK boundary, with no Profile" true
    ((List.hd !calls).space=`Int 51 && (List.hd !calls).profile=None);
  check int "a Space resumed by number is not asked for its Profile" 0 !profile_reads;
  check bool "a mismatched SDK ID cannot replace the requested Space" true
    (Result.is_error (open_reference (agent 51) (attachment 52 "agent")));
  check int "no name fallback after identity mismatch" 1 (List.length !calls);
  check bool "a missing ID is not replaced" true
    (Result.is_error (open_reference (agent 51) (fun () -> failed "Space not found")));
  check int "no retry after native refusal" 1 (List.length !calls);
  check bool "a user-owned ID is not implicitly claimed" true
    (Result.is_error (open_reference (agent 51) (attachment 51 "user")));
  check int "no takeover or claim follows" 1 (List.length !calls);
  check bool "invalid ID is refused before SDK entry" true
    (Result.is_error (open_reference (agent (-1)) (attachment 51 "agent")));
  check int "invalid ID runs no script" 0 (List.length !calls);
  check bool "a declared blank Profile is refused before SDK entry" true
    (Result.is_error (open_reference (profiled "work" " ") (attachment ~name:"work" 74 "agent")));
  check int "a blank Profile runs no script" 0 (List.length !calls);
  (* An operator's Space whose claim ended with the agent owning it opens by number. *)
  (match open_reference (Browser_configuration.Claim_operator_space 36) (attachment ~name:"wkbl" 36 "agent") with
   | Ok peer -> check int "a claimed operator Space resumes by its number" 36 (Peer.space_id peer)
   | Error detail -> fail detail);
  check bool "a claimed operator Space is opened by number with no Profile" true
    ((List.hd !calls).space=`Int 36 && (List.hd !calls).profile=None && !profile_reads=0);
  check bool "a claimed operator Space still held by the operator is refused" true
    (Result.is_error (open_reference (Browser_configuration.Claim_operator_space 36) (attachment ~name:"wkbl" 36 "user")));
  (match open_reference (profiled "51" "p0") (attachment ~name:"51" 74 "agent") with Ok _ -> () | Error detail -> fail detail);
  check bool "numeric-looking names remain names and carry the declared Profile" true
    ((List.hd !calls).space=str "51" && (List.hd !calls).profile=Some (str "p0") && !profile_reads=1);
  List.iter (fun (requested,actual,id) ->
    check bool "a differently named native Space never becomes this Peer" true
      (Result.is_error (open_reference (profiled requested "p0") (attachment ~name:actual id "agent")));
    check int "name mismatch permits no replacement or retry" 1 (List.length !calls))
    ["51","SDK Space",51;"work","renamed work",74;"work","Work",74;" work ","work",74];
  let wrong detail = open_reference (profiled "work" "p0") (attachment ~name:"work" 74 "agent") ~profile:detail in
  (match wrong (fun () -> answered (`List [str "p1"])) with
   | Error detail -> check bool "a Space in another Profile is refused, naming both" true
       (contains detail "\"p1\"" && contains detail "declared Profile \"p0\"")
   | Ok _ -> fail "a Space in another Profile than declared was attached");
  List.iter (fun (label, answer) ->
    check bool (label ^ " cannot confirm the Profile") true (Result.is_error (wrong (fun () -> answer))))
    [ "an empty listing", answered (`List []);
      "a Space listed without a Profile", answered (`List [`Null]);
      "a Space listed twice", answered (`List [str "p0"; str "p0"]);
      "a listing that is not an array", answered `Null;
      "a failed listing", failed "listing unavailable" ];
  (* ego refuses a profileId for a Space that exists, so a Space of the
     declared name that ego lists is opened without one, by the number it is
     listed with: a name alone would make the Space again, in ego's default
     Profile, had it been closed since the listing was read. *)
  let listed ?(profile=str "p0") ?(owner=str "agent") id = obj ["id",id;"profileId",profile;"ownership",owner] in
  let there rows = fun () -> answered (`List rows) in
  (match open_reference ~named:(there [listed (`Int 74)]) (profiled "work" "p0") (attachment ~name:"work" 74 "agent") with
   | Ok peer -> check int "a Space that is already there, in the declared Profile, is attached" 74 (Peer.space_id peer)
   | Error detail -> fail detail);
  check bool "it is opened by its number with no Profile, and its Profile is still read back" true
    ((List.hd !calls).space=`Int 74 && (List.hd !calls).profile=None && !profile_reads=1);
  (match open_reference ~named:(there [listed (`Int 74) ~owner:(str "agentDelegatedToUser")])
           (profiled "work" "p0") (attachment ~name:"work" 74 "agentDelegatedToUser") with
   | Ok peer -> check int "a Space the agent handed to the operator is attached too" 74 (Peer.space_id peer)
   | Error detail -> fail detail);
  check bool "ego answering another number than the one listed is refused" true
    (Result.is_error (open_reference ~named:(there [listed (`Int 74)]) (profiled "work" "p0") (attachment ~name:"work" 75 "agent")));
  check bool "and so is another name under the listed number" true
    (Result.is_error (open_reference ~named:(there [listed (`Int 74)]) (profiled "work" "p0") (attachment ~name:"other" 74 "agent")));
  (match open_reference ~named:(there [listed (`Int 74) ~profile:(str "p1")]) (profiled "work" "p0") (attachment ~name:"work" 74 "agent") with
   | Error detail -> check bool "a Space that is there in another Profile is refused, naming both" true
       (contains detail "\"p1\"" && contains detail "declared Profile \"p0\"")
   | Ok _ -> fail "a Space that lives in another Profile than declared was attached");
  check int "and it is not opened" 0 (List.length !calls);
  (* Opening a Space the operator owns by its number ends the nodejs process. *)
  (match open_reference ~named:(there [listed (`Int 74) ~owner:(str "user")]) (profiled "work" "p0") (attachment ~name:"work" 74 "user") with
   | Error detail -> check bool "a Space of the name the operator owns is refused, saying how to declare it" true
       (contains detail "operator_space_id")
   | Ok _ -> fail "a Space the operator owns was attached");
  check int "and taskSpace is not called for it" 0 (List.length !calls);
  List.iter (fun (label, named) ->
    (match open_reference ~named (profiled "work" "p0") (attachment ~name:"work" 74 "agent") with
     | Error detail -> check bool (label ^ " names the Space") true (contains detail "\"work\"")
     | Ok _ -> failf "%s attached a Space" label);
    check int (label ^ ": taskSpace is not called") 0 (List.length !calls))
    [ "two Spaces of the name", there [listed (`Int 74); listed (`Int 75)];
      "a Space of the name listed without a Profile", there [listed (`Int 74) ~profile:`Null];
      "a Space of the name listed without a number", there [listed `Null];
      "a Space of the name listed with an owner masc does not know", there [listed (`Int 74) ~owner:(str "someone")];
      "a row that is not an object", there [`Null];
      "a listing that is not an array", (fun () -> answered `Null);
      "a failed listing", (fun () -> failed "listing unavailable") ]

(* The three scripts of an open, run by node against an ego that behaves as
   ego 0.6.4.31 does: taskSpace refuses a profileId for a Space that exists
   and makes a missing one in the Profile it is given, else in the default
   Profile. Each script is its own process, as each is its own evaluation in
   ego, so the Spaces are kept in a file. *)
let test_a_declared_space_opens_under_node_whether_or_not_it_exists () =
  let directory = capture_directory () in
  let spaces = Filename.concat directory "spaces.json" in
  let listing rows = Out_channel.with_open_bin spaces (fun out ->
    output_string out (Yojson.Safe.to_string (`List rows))) in
  let listed () = Yojson.Safe.Util.to_list (Yojson.Safe.from_file spaces) in
  let row id name profile ownership = obj ["id",`Int id;"name",str name;"profileId",str profile;
    "ownership",str ownership;"createdBy",str ownership] in
  let ego = String.concat "\n" [
    "const fs = require('fs');";
    "const file = " ^ Yojson.Safe.to_string (str spaces) ^ ";";
    "const load = () => JSON.parse(fs.readFileSync(file, 'utf8'));";
    "globalThis.listTaskSpaces = async () => load();";
    "globalThis.taskSpace = async (reference, options) => {";
    "  const all = load();";
    "  const found = all.find(row => typeof reference === 'number' ? row.id === reference : row.name === reference);";
    "  const profile = options && options.profileId;";
    "  if (found && profile !== undefined)";
    "    throw new Error('taskSpace profileId only applies when creating a new task space; ' + JSON.stringify(reference) + ' already exists');";
    "  if (found) return {spaceId: found.id, name: found.name, ownership: found.ownership};";
    "  if (typeof reference === 'number') throw new Error('task space not found: ' + reference);";
    "  const made = {id: 29, name: reference, profileId: profile === undefined ? 'Profile 4' : profile, ownership: 'agent', createdBy: 'agent'};";
    "  fs.writeFileSync(file, JSON.stringify(all.concat([made])));";
    "  return {spaceId: made.id, name: made.name, ownership: made.ownership};";
    "};" ] in
  let scripts = ref 0 in
  (* [closed] stands for a Space that is closed in ego between the listing
     and the open: its row is gone before the next script runs. *)
  let closed = ref None in
  let run ~window_s script =
    incr scripts;
    (match (sent_of ~window_s script).step, !closed with
     | "space.open", Some id ->
         (* Read before the file is opened for writing, which empties it. *)
         let kept = List.filter (fun row -> Yojson.Safe.Util.member "id" row <> `Int id) (listed ()) in
         listing kept
     | _ -> ());
    let path = Filename.concat directory (Printf.sprintf "open-%d.js" !scripts) in
    Out_channel.with_open_bin path (fun out ->
      output_string out (ego ^ "\n(async () => {\n" ^ script ^ "\n})();\n"));
    let channel = Unix.open_process_args_in "node" [| "node"; path |] in
    let output = In_channel.input_all channel in
    (match Unix.close_process_in channel with
     | Unix.WEXITED 0 -> ()
     | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail ("node did not run the open script: " ^ output));
    Ok output in
  let open_declared name profile = Peer.open_space ~downloads:no_downloads ~run
    ~run_native:(fun _ -> Error (Peer.Unstarted "no native command in this fixture")) ~now
    ~admission:(profiled name profile) ~browser:Browser_lane.Ego_lite ~version:"0.6.4.31" ~capture_directory:directory in
  let operators = row 3 "operator work" "Profile 1" "user" and keepers = row 28 "masc-keepers" "Default" "agent" in
  listing [operators; keepers];
  (match open_declared "masc-keepers" "Default" with
   | Ok peer -> check int "a declared Space that is already there opens, by the number it has" 28 (Peer.space_id peer)
   | Error detail -> failf "a declared Space that already exists did not open: %s" detail);
  check int "and no Space was made" 2 (List.length (listed ()));
  (match open_declared "masc-keepers" "Profile 1" with
   | Error detail -> check bool "the same Space declared in another Profile is refused, naming both" true
       (contains detail "\"Default\"" && contains detail "declared Profile \"Profile 1\"")
   | Ok _ -> fail "a Space was attached under another Profile than the one it lives in");
  (match open_declared "new work" "Profile 1" with
   | Ok peer -> check int "a name ego does not list is made" 29 (Peer.space_id peer)
   | Error detail -> failf "a declared Space that did not exist was not made: %s" detail);
  check bool "in the declared Profile, not ego's default one" true
    (List.exists (fun made -> Yojson.Safe.Util.member "id" made = `Int 29
       && Yojson.Safe.Util.member "profileId" made = str "Profile 1") (listed ()));
  (match open_declared "operator work" "Profile 1" with
   | Error detail -> check bool "a Space of the name the operator owns is refused" true (contains detail "operator_space_id")
   | Ok _ -> fail "a Space the operator owns was attached");
  (* Opened by its name alone, the closed Space would be made again here, in
     ego's default Profile, and would hold the name from then on. *)
  listing [operators; keepers];
  closed := Some 28;
  check bool "a Space closed between the listing and the open is not opened" true
    (Result.is_error (open_declared "masc-keepers" "Default"));
  check (list string) "and no Space of its name is made in its place" ["operator work"]
    (List.map (fun space -> Yojson.Safe.Util.(member "name" space |> to_string)) (listed ()));
  closed := None;
  (match open_declared "masc-keepers" "Default" with
   | Ok peer -> check int "the next start finds the name free and makes the Space" 29 (Peer.space_id peer)
   | Error detail -> failf "the Space was not made on the next start: %s" detail);
  check bool "in the declared Profile" true
    (List.exists (fun made -> Yojson.Safe.Util.member "name" made = str "masc-keepers"
       && Yojson.Safe.Util.member "profileId" made = str "Default") (listed ()))

(* A tab that left the listing loses its number, and the bookkeeping does not
   grow with every listing. The number of a label is looked up once more, as it
   is on a connection that has listed nothing yet; one this connection counted
   can be no one else's. *)
let test_a_tab_that_left_the_listing_loses_its_number () =
  let listing = ref tabs and ran = ref [] in
  let peer = opened (fun sent ->
    ran := sent.step :: !ran;
    match sent.step with "tabs.list" -> answered !listing | other -> failf "%s ran a script" other) in
  let mail = tab_number peer "T9" in
  listing := `List [List.hd (Yojson.Safe.Util.to_list tabs)];
  (match dispatch peer Live.Tabs_list (obj []) with
   | Ok rows -> check int "one tab" 1 (List.length (Yojson.Safe.Util.to_list rows))
   | Error _ -> fail "the second listing failed");
  ran := [];
  List.iter (fun (name, id, asked) ->
    ran := [];
    check string name "browser tab is no longer present"
      (before_effect "a tab that left" (dispatch peer Live.Page_read (obj ["tabId",`Int id])));
    check (list string) (name ^ ": what ran") asked !ran)
    ["the tab without a label", mail, []; "the Page of label p2", 2, ["tabs.list"]];
  ran := [];
  ignore (before_effect "an unknown browser action" (dispatch peer Live.Page_act
    (obj ["action",str "open_window";"url",str "https://example.test/window"])));
  check (list string) "no script ran" [] !ran

(* What ego threw reaches the Keeper cut, where a character starts. *)
let test_an_ego_error_is_cut () =
  let long = "JavaScript evaluation failed: Error: Target closed; expression: " ^ String.concat "" (List.init 2000 (fun _ -> "é")) in
  let peer = opened (fun _ -> refused long) in
  let message = before_effect "a long error" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "starts with what failed" true (String.starts_with ~prefix:"JavaScript evaluation failed" message);
  check bool "cut" true (String.length message < 500);
  check bool "on a character boundary" true (String.is_valid_utf_8 message)

let test_tabs_are_numbered_by_label () =
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | other -> failf "unexpected step %s" other) in
  let listed () = match dispatch peer Live.Tabs_list (obj []) with
    | Ok rows -> rows | Error _ -> fail "tabs were not listed" in
  let first = listed () in
  let rows=Yojson.Safe.Util.to_list first in
  check (pair int int) "a Page has the number of its label" (1, 2) (tab_number peer "T1", tab_number peer "T2");
  check bool "a tab without a label has a number no label can have" true
    (List.for_all (fun label -> tab_number peer "T9" <> label) [1;2;3;4]);
  let elsewhere = opened (fun sent -> match sent.step with
    | "page.read" -> page_answer ~label:(text (field "label" sent.args)) (obj ["url",str "https://app.slack.com/";"title",str "Slack";"text",str "hello"])
    | "tabs.list" -> answered (`List (List.rev (Yojson.Safe.Util.to_list tabs)))
    | other -> failf "unexpected step %s" other) in
  (match dispatch elsewhere Live.Page_read (obj ["tabId",`Int 1]) with
   | Ok page -> check string "another connection finds the same Page by it, before it listed any" "Slack" (text (field "title" page))
   | Error _ -> fail "the number of a label was not found");
  check bool "native Page labels and origins reach the tab inventory" true
    (List.map (fun row -> field "egoPage" row) rows = List.map (fun (label,target,origin) ->
      obj ["label",label;"targetId",str target;"openedBy",str origin])
      [str "p1","T1","agent";`Null,"T9","unknown";str "p2","T2","agent"]);
  check string "the same pages keep their numbers" (Yojson.Safe.to_string first) (Yojson.Safe.to_string (listed ()));
  let unreadable = opened (fun _ -> answered (`List [obj ["label",`Null;"title",str "x";"url",str "y";"active",`Bool true]])) in
  ignore (before_effect "a tab without a label or target" (dispatch unreadable Live.Tabs_list (obj [])))

(* A Space is told from another of the same number and name by the count its
   number belongs to. *)
let test_a_connection_has_the_number_of_its_space () =
  let space : Lane.ego_space = {id=51;name="keeper"} in
  let id ?(browser=Lane.Ego_lite) ?(numbering="first") space =
    Lane.client_id_to_string (Peer.connection_id ~browser ~numbering space) in
  check string "the same Space of the same count" (id space) (id {space with id=51});
  List.iter (fun (name, other) -> check bool name true (other <> id space))
    ["the same number and name after the browser counted anew", id ~numbering:"second" space;
     "the other browser", id ~browser:Lane.Masc_browser space;
     "another Space", id {space with id=52};
     "the same number under another name", id {space with name="other"}];
  let numbering browser value = Peer.numbering ~browser ~run:(fun ~window_s script ->
    check string "only what the count is, is asked" "space.numbering" (sent_of ~window_s script).step;
    answered value) in
  let of_process pid = numbering Lane.Ego_lite (`Int pid) in
  check bool "ego lite counts from its start on, so its process is what names the count" true
    (Result.is_ok (of_process (Unix.getpid ())) && of_process (Unix.getpid ()) = of_process (Unix.getpid ()));
  check (result string string) "masc's browser names it itself" (Ok "a-count") (numbering Lane.Masc_browser (str "a-count"));
  List.iter (fun (name, answer) -> check bool name true (Result.is_error answer))
    ["an SDK process whose parent is gone", of_process 1;
     "a parent that is no process", of_process 0;
     "no answer from masc's browser", numbering Lane.Masc_browser `Null;
     "an empty one", numbering Lane.Masc_browser (str "")]

(* The inventory script asks ego for each tab's window; a tab ego does not
   place in a window comes back without windowId. The tab surface that reads
   project their tab list through keeps the window. *)
let test_tabs_carry_the_window_ego_names () =
  let module Surface=Masc.Browser_surface in
  let with_window window = function
    | `Assoc fields -> `Assoc (fields @ ["windowId",window])
    | _ -> fail "a tab row is an object" in
  let slack = tab_row ~label:(str "p1") ~target:"T1" ~title:"Slack" ~url:"https://app.slack.com/" ~active:true () in
  let blank = tab_row ~label:(str "p2") ~target:"T2" ~title:"" ~url:"about:blank" ~active:false () in
  let listing = ref (`List [with_window (`Int 7) slack; blank]) in
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered !listing
    | other -> failf "unexpected step %s" other) in
  (match dispatch peer Live.Tabs_list (obj []) with
   | Ok rows ->
     check (list (option int)) "the window ego named, and none for the tab it did not place" [Some 7; None]
       (List.map (fun row -> Yojson.Safe.Util.(row |> member "windowId" |> to_int_option)) (Yojson.Safe.Util.to_list rows));
     let surface tab_id = match Surface.inventory_tab ~tab_id rows with
       | Ok tab -> tab.Surface.window_id
       | Error detail -> failf "the tab surface refused tab %d: %s" tab_id detail in
     check (list (option int)) "the tab surface keeps it" [Some 7; None]
       (List.map (fun row -> surface Yojson.Safe.Util.(row |> member "id" |> to_int)) (Yojson.Safe.Util.to_list rows))
   | Error _ -> fail "tabs were not listed");
  List.iter (fun (label, window) ->
    listing := `List [with_window window slack];
    ignore (before_effect label (dispatch peer Live.Tabs_list (obj []))))
    ["a negative window",`Int (-1); "a window named by text",str "7"; "a null window",`Null]

let test_page_provenance_survives_document_projection () =
  let module Surface=Masc.Browser_surface in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs | other -> failf "unexpected step %s" other) in
  let rows=match dispatch peer Live.Tabs_list (obj []) with Ok rows -> rows | Error _ -> fail "no tabs" in
  let space=Peer.space peer in
  let client_id=Result.get_ok (Lane.client_id_of_string "10000000-0000-4000-8000-000000000021") in
  let selected : Masc.Browser_selection.selected = {route=Lane.Live_route (Some client_id);reason=Explicit_browser} in
  let info : Lane.client_info = {client_id;browser=Ego_lite;version="fixture";engine_version="fixture";
    transport=Ego_task_space;space=Some space} in
  let binding=Masc.Browser_binding.of_client selected info in
  let plan=Result.get_ok (Surface.prepare_read ~tab_id:(Some 1) rows) in
  let page=obj ["url",str "https://app.slack.com/";"title",str "Slack";"text",str "observed";
    "chars",`Int 8;"truncated",`Bool false] in
  let result=match Surface.project_read plan ~binding ~started:0L ~page:(Some page) with
    | Ok value -> value | Error detail -> fail detail in
  check bool "read projection retains every observed Page context" true
    (List.map (field "egoPage") (Yojson.Safe.Util.to_list (field "tabs" result))
      =List.map (field "egoPage") (Yojson.Safe.Util.to_list rows));
  check bool "document read retains its Space binding" true
    (field "browserSpace" result=Lane.ego_space_to_json space);
  List.iter (fun context ->
    check bool "malformed Page context is refused" true (Result.is_error (Surface.ego_page_of_json context)))
    [obj ["label",str "p1";"targetId",str "T1";"openedBy",str "user"];
     obj ["label",str "p1";"targetId",str "T1";"openedBy",str "agent";"openedBy",str "unknown"];
     obj ["label",str "p1";"targetId",str "T1"]];
  ignore (before_effect "unmanaged tab stays protected" (dispatch peer Live.Page_read (obj ["tabId",`Int (tab_number peer "T9")])))

let test_native_activation_keeps_space_authority () =
  let owner=ref "agent" and runner_failure=ref false and native_calls=ref 0 and output=ref "" in
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | other -> failf "activation must use native execution, got %s" other in
  let run_native script =
    incr native_calls;
    check string "one native activation" "page.activate" (sent_of ~window_s:0. script).step;
    if !runner_failure then Error (Peer.Unobserved "activation receipt lost") else
    let shim=Printf.sprintf {js|
const calls=[];let active=false;
process.on('exit',()=>console.log('native-calls '+JSON.stringify(calls)));
const taskSpace=async()=>({spaceId:51,ownership:%s,
 tabs:async()=>[{label:'p1',targetId:'T1',openedBy:'agent',url:'https://app.slack.com/',title:'Slack',active}],
 cdp:async(method,params)=>{
  calls.push(method);
  if(params.targetId!=='T1')throw Error('foreign target');
  if(method==='Browser.getWindowForTarget')return {windowId:7,bounds:{windowState:'normal'}};
  if(method==='Target.activateTarget'){active=true;return {};}
  throw Error('unexpected native command');
 }});
|js} (Yojson.Safe.to_string (str !owner)) in
    output:=in_node (shim^script);Ok !output in
  let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore(dispatch peer Live.Tabs_list (obj []));
  let activate ()=dispatch peer Live.Page_interact (interact_args Lane.Activate_tab) in
  (match activate () with
   | Ok value -> check bool "native activation names the original tab" true
       (field "tabId" value=`Int 1 && field "active" value=`Bool true && field "spaceId" value=`Int 51)
   | Error _ -> fail "native activation failed");
  owner:="agentDelegatedToUser";
  check string "a delegated Space refuses before activation" "before effect" (failure_kind (activate ()));
  check bool "delegated owner performs no native target/window calls" true
    (List.mem "native-calls []" (String.split_on_char '\n' !output));
  owner:="agent";runner_failure:=true;
  check string "lost activation stays uncertain" "unknown" (failure_kind (activate ()));
  check int "one native execution per caller command" 3 !native_calls

(* The snapshot script runs in node against a stand-in for ego whose one agent
   page answers [text]; it prints the options each snapshot call got. [loading]
   is what the page answers before the snapshot and after it. *)
let snapshot_stand_in ~loading:(before,after) text = Printf.sprintf {js|
const seen = [], loading = [%b, %b];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const page = {
  snapshot: async options => { seen.push(options === undefined ? "no options" : options); return %s; },
  evaluate: async () => loading.shift(),
  url: async () => "https://app.slack.com/",
  title: async () => "Slack",
  info: async () => ({url: "https://app.slack.com/", title: "Slack", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", url: "https://app.slack.com/", title: "Slack", active: true}],
  page: () => page,
});
|js} before after (Yojson.Safe.to_string (`String text))

let test_a_snapshot_reads_egos_own_tree () =
  let text = ref "" and loading = ref (false,false) and asked = ref [] and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "page.snapshot" ->
      asked := sent :: !asked;
      output := in_node (snapshot_stand_in ~loading:!loading !text ^ script);
      Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let snapshot ?(tab_id=1) ?(max_chars=1000) scope =
    dispatch peer Live.Page_snapshot
      (Yojson.Safe.Util.member "args" (Lane.verb_json (Lane.Page_snapshot {tab_id;max_chars;scope}))) in
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.to_string (Yojson.Safe.from_string (after ~prefix:"seen " line))
    | None -> fail "the stand-in did not say what it saw" in
  let expected ~scope ~snapshot ~truncated ~chars = Yojson.Safe.to_string (obj (
    ["inputReadiness",str "command_settled";"tabId",`Int 1;"url",str "https://app.slack.com/";"title",str "Slack"] @ scope
    @ ["snapshot",str snapshot;"truncated",`Bool truncated;"chars",`Int chars])) in
  let answer label = function
    | Ok answer -> Yojson.Safe.to_string answer
    | other -> failf "%s was %s" label (failure_kind other) in
  text := "root\n  button \"Send\" [ref=12]";
  check string "the viewport is ego's own tree, whole"
    (expected ~scope:["scope",str "viewport"] ~snapshot:!text ~truncated:false ~chars:(String.length !text))
    (answer "viewport" (snapshot Lane.Snapshot_viewport));
  check string "a viewport snapshot passes no options" {|["no options"]|} (seen ());
  check bool "it runs within the read window" true ((List.hd !asked).window_s
    < Lane.reply_timeout_sec (Lane.Page_snapshot {tab_id=1;max_chars=1000;scope=Lane.Snapshot_viewport}));
  check string "the subtree answer names its root"
    (expected ~scope:["scope",str "subtree";"root",str "@12"] ~snapshot:!text ~truncated:false ~chars:(String.length !text))
    (answer "subtree" (snapshot (Lane.Snapshot_subtree 12)));
  check string "and ego is asked for that subtree" {|[{"scope":"subtree","root":"@12"}]|} (seen ());
  ignore (answer "full page" (snapshot Lane.Snapshot_full_page));
  check string "a full page snapshot asks for the whole page" {|[{"scope":"full_page"}]|} (seen ());
  (* "ab", one emoji (two UTF-16 units), "cd": six units. *)
  text := "ab\xF0\x9F\x98\x80cd";
  check string "a cut never splits a surrogate pair"
    (expected ~scope:["scope",str "viewport"] ~snapshot:"ab" ~truncated:true ~chars:6)
    (answer "cut" (snapshot ~max_chars:3 Lane.Snapshot_viewport));
  check string "a cut after the pair keeps it"
    (expected ~scope:["scope",str "viewport"] ~snapshot:"ab\xF0\x9F\x98\x80" ~truncated:true ~chars:6)
    (answer "cut" (snapshot ~max_chars:4 Lane.Snapshot_viewport));
  text := "root";
  List.iter (fun state ->
    loading := state;
    match snapshot Lane.Snapshot_viewport with
    | Ok receipt -> check bool "a page that was arriving on either side of the read is told" true
        (field "documentLoading" receipt = `Bool true)
    | other -> failf "a snapshot of an arriving page was %s" (failure_kind other)) [true,true;true,false;false,true];
  loading := (false,false);
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  let refused label result = match result with
    | Error (Live.Before_effect detail) -> detail
    | other -> failf "%s was %s" label (failure_kind other) in
  check bool "an operator tab is refused" true
    (contains (refused "operator tab" (snapshot ~tab_id:mail Lane.Snapshot_viewport)) "is unmanaged");
  ignore (refused "no tab" (dispatch peer Live.Page_snapshot (obj ["maxChars",`Int 10;"scope",str "viewport"])));
  check bool "a root that is not a ref is refused" true
    (contains (refused "root" (dispatch peer Live.Page_snapshot
       (obj ["tabId",`Int 1;"maxChars",`Int 10;"scope",str "subtree";"root",str "12"]))) "ref");
  check int "and none of them ran a script" runs (List.length !asked)

let test_native_space_control_wait () =
  let ownership=ref "agent" and native_failure=ref false and calls=ref 0 and inputs=ref 0 and output=ref "" in
  let run ~window_s script =
    let sent=sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "space.wait_for_control" ->
      check (float 0.) "wait uses the native runner rather than a host clock" 0. sent.window_s;
      incr calls;
      let shim=Printf.sprintf {js|
const seen=[];
process.on('exit',()=>console.log('seen '+JSON.stringify(seen)));
const forbidden=name=>{seen.push(name);throw new Error('unexpected '+name);};
const takeOverTaskSpace=async()=>forbidden('takeOver');
const claimTaskSpace=async()=>forbidden('claim');
const taskSpace=async id=>({spaceId:id,name:'SDK Space',ownership:%s,
  page:()=>forbidden('page'),tabs:async()=>forbidden('tabs'),
  waitForControl:async options=>{seen.push(options);%s}});
|js} (Yojson.Safe.to_string (str !ownership))
        (if !native_failure then "throw new Error('SDK control wait timed out');" else "") in
      output:=in_node (shim ^ script);Ok !output
    | "page.target_input" -> incr inputs;answered (obj ["urlBefore",str observed_url;
        "receipt",obj [];"error",str "native drag interrupted";"tab",obj ["url",str observed_url;"title",str "Slack"]])
    | other -> failf "unexpected control wait step %s" other in
  let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  let wait options=dispatch peer Live.Page_act (obj ["action",str "wait_for_control";"controlOptions",options]) in
  let seen ()=match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.from_string (after ~prefix:"seen " line)
    | None -> fail "native stand-in emitted no calls" in
  let options=obj ["interval",`Float 0.5;"timeout",`Int 120000] in
  (match wait options with
   | Ok value -> check bool "wait observation names the same Space" true
       (value=obj ["inputReadiness",str "command_settled";"action",str "wait_for_control";"spaceId",`Int 51;"spaceName",str "SDK Space"])
   | Error _ -> fail "native control wait failed");
  check bool "the caller's timeout beyond a generic reply window reaches the SDK unchanged" true
    (seen ()=`List [obj ["interval",`Float 0.5;"timeout",`Int 120000]]);
  check int "one original SDK wait was dispatched" 1 !calls;
  native_failure:=true;
  ignore (before_effect "SDK wait timeout sends no input" (wait (obj [])));
  check bool "omitted options remain omitted even when the SDK times out" true
    (seen ()=`List [obj []]);
  native_failure:=false;
  (match wait (obj ["interval",`Float 0.5]) with
   | Ok _ -> ()
   | Error _ -> fail "an interval without a timeout keeps the SDK deadline default");
  check bool "an omitted timeout is not replaced with a host deadline" true
    (seen ()=`List [obj ["interval",`Float 0.5]]);
  native_failure:=false;ownership:="agentDelegatedToUser";
  ignore (before_effect "a user-held Space cannot be reclaimed by waiting" (wait (obj [])));
  check bool "user-held Space runs no native wait or page call" true (seen ()=`List []);
  ownership:="agent";
  ignore (dispatch peer Live.Tabs_list (obj []));
  let drag=Lane.Drag_to {source="@12";destination="#target"} in
  check string "drag first leaves input unconfirmed" "unknown"
    (failure_kind (dispatch peer Live.Page_interact (interact_args drag)));
  let pending=Peer.input_status peer in
  (match wait (obj []) with
   | Ok value -> check string "control observation reports release as uncertain" "release_uncertain"
       (text (field "inputReadiness" value))
   | Error _ -> fail "control observation was refused after uncertain input");
  check bool "control availability preserves the exact pending input" true (Peer.input_status peer=pending);
  let before= !inputs in
  check string "a later input runs while release is uncertain" "unknown"
    (failure_kind (dispatch peer Live.Page_interact (interact_args (Lane.Click "#send"))));
  check int "the later input was dispatched once" (before + 1) !inputs

let test_native_page_management () =
  let ownership=ref "agent" and label=ref `Null and sdk_failure=ref false and native_calls=ref 0 and output=ref "" in
  let run ~window_s script =
    let sent=sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~origin:"unknown" ~label:!label ~target:"T9" ~title:"Mail" ~url:"https://mail.example/" ~active:true ()])
    | "space.adopt_tab"|"space.release_tab" ->
      check (float 0.) "SDK management uses the native runner" 0. sent.window_s;
      incr native_calls;
      let shim=Printf.sprintf {js|
const seen=[];
process.on('exit',()=>console.log('seen '+JSON.stringify(seen)));
const handle={targetId:'T9',openedBy:'unknown'};
const taskSpace=async id=>({spaceId:id,name:'SDK Space',ownership:%s,
  tabs:async()=>{seen.push('tabs');const label=%s;return [{...(label===null?{}:{label}),targetId:'T9',openedBy:'unknown',url:'https://mail.example/',page:handle}];},
  adopt:async page=>{if(page!==handle)throw Error('not the SDK handle');seen.push('adopt');%s return {label:'p4',targetId:'T9',openedBy:'unknown'};},
  release:async label=>{seen.push('release');%s return handle;}});
|js} (Yojson.Safe.to_string (str !ownership)) (Yojson.Safe.to_string !label)
        (if !sdk_failure then "throw Error('SDK result lost');" else "")
        (if !sdk_failure then "throw Error('SDK result lost');" else "") in
      output:=in_node (shim ^ script);Ok !output
    | "page.read" -> page_answer ~label:"p4" (obj ["url",str "https://mail.example/";"title",str "Mail"])
    | "page.target_input" -> answered (obj ["urlBefore",str "https://mail.example/";
        "receipt",obj [];"error",str "native drag interrupted";"tab",obj ["url",str "https://mail.example/";"title",str "Mail"]])
    | other -> failf "unexpected Page management step %s" other in
  let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  let act control=dispatch peer Live.Page_act (act_args (Lane.Action.Control control)) in
  let adopt ?(expected_url="https://mail.example/") tab_id = Lane.Action.Adopt_tab {tab_id;expected_url} in
  let adopted=4 in
  let release=Lane.Action.Release_tab adopted in
  let seen ()=match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.from_string (after ~prefix:"seen " line)
    | None -> fail "native stand-in emitted no calls" in
  let mail=tab_number peer "T9" in
  ownership:="agentDelegatedToUser";
  ignore (before_effect "a user-held Space is not adopted" (act (adopt mail)));
  check bool "no tabs or SDK lifecycle call under user control" true (seen ()=`List []);
  ownership:="agent";
  ignore (before_effect "a tab that is at another URL is not adopted" (act (adopt ~expected_url:"https://other.example/" mail)));
  check bool "it was looked at and not adopted" true (seen ()=`List [str "tabs"]);
  (match act (adopt mail) with
   | Ok receipt -> check bool "adoption retains target and origin, and answers the number of the new label" true
       (field "tabId" receipt=`Int adopted && field "spaceId" receipt=`Int 51
        && field "egoPage" receipt=obj ["label",str "p4";"targetId",str "T9";"openedBy",str "unknown"])
   | Error _ -> fail "adoption failed");
  check bool "one SDK adoption after observing tabs" true (seen ()=`List [str "tabs";str "adopt"]);
  label:=str "p4";
  (match dispatch peer Live.Page_read (obj ["tabId",`Int adopted]) with Ok _ -> () | Error _ -> fail "adopted Page was not readable");
  let before= !native_calls in
  ignore (before_effect "an adopted tab cannot be re-adopted" (act (adopt adopted)));
  ignore (before_effect "and the number it had before is no tab's" (act (adopt mail)));
  check int "repeat did not reach SDK" before !native_calls;
  ownership:="agentDelegatedToUser";
  ignore (before_effect "a user-held Space is not released" (act release));
  check bool "user-held release has no SDK calls" true (seen ()=`List []);
  ownership:="agent";sdk_failure:=true;
  check string "a lost release reply is uncertain" "unknown" (failure_kind (act release));
  sdk_failure:=false;
  ignore (dispatch peer Live.Tabs_list (obj []));
  let released=match act release with
   | Ok receipt -> check bool "release retains unknown origin and the same target" true
       (field "egoPage" receipt=obj ["label",`Null;"targetId",str "T9";"openedBy",str "unknown"]);
     Yojson.Safe.Util.to_int (field "tabId" receipt)
   | Error _ -> fail "release failed" in
  label:=`Null;
  check int "the receipt has the number the tab is listed with" released (tab_number peer "T9");
  List.iter (fun tab_id ->
    ignore (before_effect "a released tab is no longer readable" (dispatch peer Live.Page_read (obj ["tabId",`Int tab_id])));
    ignore (before_effect "a released tab cannot be released again" (act (Lane.Action.Release_tab tab_id)))) [released;adopted];
  sdk_failure:=true;
  check string "a lost adoption reply is uncertain" "unknown" (failure_kind (act (adopt released)));
  sdk_failure:=false;
  (* Retain the original uncertainty; management cannot act as input recovery. *)
  label:=str "p5";
  ignore (dispatch peer Live.Tabs_list (obj []));
  let drag=Lane.Drag_to {source="@12";destination="#target"} in
  check string "an interrupted input remains uncertain" "unknown"
    (failure_kind (dispatch peer Live.Page_interact (interact_args ~tab_id:5 drag)));
  let pending=Peer.input_status peer in
  check bool "the interrupted input leaves release uncertain" true
    (match pending with Masc.Browser_ego_input.Uncertain _ -> true | Ready _ -> false);
  let before= !native_calls in
  (match act (Lane.Action.Release_tab 5) with
   | Ok receipt -> check string "management reports release as still uncertain" "release_uncertain"
       (text (field "inputReadiness" receipt))
   | Error _ as other -> failf "management after uncertain input was %s" (failure_kind other));
  check int "management runs while release is uncertain" (before + 1) !native_calls;
  check bool "management does not clear uncertain input" true (Peer.input_status peer=pending)

let test_adopted_managed_page_uses_native_actions_without_changing_origin () =
  let owner=ref "agent" and label=ref `Null and url=ref "https://fixture.test/mail"
  and closed=ref false and lost=ref false and calls=ref [] and scripts=ref 0 and used_labels=ref [] in
  let run ~window_s:_ script =
    incr scripts;
    let shim=Printf.sprintf {js|
let label=%s,url=%s,closed=%s,ownership=%s,lost=%s,active=false;
const usedLabels=new Set(%s);
const seen=[];
process.on('exit',()=>console.log('adopted-state '+JSON.stringify({label,url,closed,seen,usedLabels:[...usedLabels]})));
const handle={targetId:'T9',openedBy:'unknown'};
const page={
 url:async()=>url,title:async()=> 'Mail',info:async()=>({url,title:'Mail',dialog:null}),
 waitForEvent:()=>new Promise(()=>{}),evaluate:async()=>false,snapshot:async()=> 'root',
 goto:async next=>{seen.push('goto');url=next;return {};},
 fill:async(selector,text)=>{if(selector!=='#editor'||text!=='changed')throw Error('native fill arguments changed');seen.push('fill');return {};},
 click:async selector=>{if(selector!=='#submit')throw Error('native click selector changed');seen.push('click');if(lost)throw Error('native click result lost');return {};},
 close:async()=>{seen.push('close');closed=true;}
};
const taskSpace=async reference=>{
 if(reference!==51&&reference!=='SDK Space')throw Error('wrong original Space');
 return {spaceId:51,name:'SDK Space',ownership,
  tabs:async()=>{seen.push('tabs');return closed?[]:[{...(label===null?{}:{label}),targetId:'T9',openedBy:'unknown',url,title:'Mail',active,page:handle}];},
  page:requested=>{if(label===null||requested!==label||closed)throw Error('not a managed Page');seen.push('page');return page;},
  adopt:async original=>{if(original!==handle||label!==null)throw Error('wrong adopt handle');seen.push('adopt');
   label='p'+(usedLabels.size+1);usedLabels.add(label);return {...handle,label};},
  release:async requested=>{if(requested!==label)throw Error('wrong release label');seen.push('release');label=null;return {...handle,label};},
  cdp:async(method,args)=>{
   if(args.targetId!=='T9')throw Error('foreign activation target');
   if(method==='Browser.getWindowForTarget')return {windowId:7,bounds:{windowState:'normal'}};
   if(method==='Target.activateTarget'){seen.push('activate');active=true;return {};}
   throw Error('unexpected CDP command');
  }};
};
|js} (Yojson.Safe.to_string !label) (Yojson.Safe.to_string (str !url))
      (string_of_bool !closed) (Yojson.Safe.to_string (str !owner)) (string_of_bool !lost)
      (Yojson.Safe.to_string (`List (List.map str !used_labels))) in
    let output=in_node (shim^script) in
    let state=match List.find_opt (String.starts_with ~prefix:"adopted-state ") (String.split_on_char '\n' output) with
      | Some line->Yojson.Safe.from_string (after ~prefix:"adopted-state " line)
      | None->fail "native Page fixture emitted no state" in
    label:=field "label" state;url:=text (field "url" state);
    closed:=Yojson.Safe.Util.to_bool (field "closed" state);
    used_labels:=List.map text (Yojson.Safe.Util.to_list (field "usedLabels" state));
    calls:=List.map text (Yojson.Safe.Util.to_list (field "seen" state));
    Ok output in
  let open_peer ()=match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok peer->peer | Error detail->fail detail in
  let served label=function Ok value->value|other->failf "%s was %s" label (failure_kind other) in
  let peer=open_peer () in
  let tab=ref (tab_number peer "T9") in
  let own_number receipt=tab:=Yojson.Safe.Util.to_int (field "tabId" receipt) in
  let control peer action=dispatch peer Live.Page_act (act_args (Lane.Action.Control action)) in
  let interact peer action=dispatch peer Live.Page_interact
    (field "args" (Lane.verb_json (Lane.Page_interact {tab_id= !tab;expected_url=Some !url;action}))) in
  let workflow peer=dispatch peer Live.Page_native_workflow (obj ["tabId",`Int !tab;"expectedUrl",str !url;"maxChars",`Int 100;
    "steps",`List [obj ["method",str "click";"selector",str "#submit"]]]) in
  let close peer=dispatch peer Live.Page_act
    (act_args (Lane.Action.On_tab {tab_id= !tab;interaction=Lane.Action.Close_tab})) in
  let effects peer=[(fun ()->dispatch peer Live.Page_goto (obj ["tabId",`Int !tab;"url",str "https://fixture.test/moved"]));
    (fun ()->interact peer (Lane.Fill {selector="#editor";text="changed"}));
    (fun ()->workflow peer);(fun ()->interact peer Lane.Activate_tab);(fun ()->close peer)] in
  let before= !scripts in
  List.iter (fun action->ignore (before_effect "unmanaged Page effect" (action ()))) (effects peer);
  check int "unmanaged Page effects run no SDK wrapper" before !scripts;
  let adopted=served "explicit native adoption" (control peer (Lane.Action.Adopt_tab {tab_id= !tab;expected_url= !url})) in
  check bool "adoption retains original target and unknown origin" true
    (field "egoPage" adopted=obj ["label",str "p1";"targetId",str "T9";"openedBy",str "unknown"]);
  own_number adopted;
  check bool "explicit adoption used the SDK handle" true (List.mem "adopt" !calls);
  List.iter (fun (name,action)->
    ignore (served name (action ()));
    check bool ("managed unknown origin reaches native "^name) true (List.mem name !calls))
    ["goto",(fun ()->dispatch peer Live.Page_goto (obj ["tabId",`Int !tab;"url",str "https://fixture.test/moved"]));
     "fill",(fun ()->interact peer (Lane.Fill {selector="#editor";text="changed"}));
     "click",(fun ()->workflow peer);"activate",(fun ()->interact peer Lane.Activate_tab)];
  owner:="agentDelegatedToUser";
  List.iter (fun action->ignore (before_effect "delegated Space blocks managed Page effects" (action ()));
    check (list string) "delegated control runs no SDK Page or CDP effects" [] !calls) (effects peer);
  owner:="agent";
  let released=served "native release after Page actions" (control peer (Lane.Action.Release_tab !tab)) in
  check bool "release never changes origin" true
    (field "egoPage" released=obj ["label",`Null;"targetId",str "T9";"openedBy",str "unknown"]);
  own_number released;
  let before= !scripts in
  List.iter (fun action->ignore (before_effect "released Page effect" (action ()))) (effects peer);
  check int "released Page effects run no SDK wrapper" before !scripts;
  own_number (served "re-adopt the same target, which gets a fresh label"
    (control peer (Lane.Action.Adopt_tab {tab_id= !tab;expected_url= !url})));
  check int "the number of the label it had is not given again" 2 !tab;
  ignore (before_effect "unknown-origin managed Page is protected from close" (close peer));
  check bool "protected close never calls the native Page method" false (List.mem "close" !calls);
  check bool "protected close leaves the Page managed and open" true (!label=str "p2" && not !closed);
  let remaining=served "observe protected original Page" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "protected close retains the original tab and unknown origin" true
    (List.exists (fun row->field "id" row=`Int !tab && field "egoPage" row=
      obj ["label",str "p2";"targetId",str "T9";"openedBy",str "unknown"])
      (Yojson.Safe.Util.to_list remaining));
  let uncertain=peer in
  lost:=true;
  check string "lost adopted-Page input stays uncertain" "unknown" (failure_kind (workflow uncertain));
  let pending=Peer.input_status uncertain in
  check bool "lost input records an unsettled generation" true
    (match pending with Masc.Browser_ego_input.Uncertain _->true|Ready _->false);
  let before= !scripts in
  List.iter (fun (name,action)->
    let value=served name (action ()) in
    check string (name ^ " reports release as still uncertain") "release_uncertain" (text (field "inputReadiness" value)))
    ["a fill while release is uncertain",(fun ()->interact uncertain (Lane.Fill {selector="#editor";text="changed"}));
     "a release while release is uncertain",(fun ()->control uncertain (Lane.Action.Release_tab !tab))];
  check int "later native commands run while release is uncertain" (before + 2) !scripts;
  check bool "adopted origin never changes pending input" true (Peer.input_status uncertain=pending)

let test_the_space_goes_to_the_operator_and_back () =
  let ownership = ref "agent" and user_page = ref {|({spaceId:51,label:"p2",targetId:"T2",openedBy:"agent"})|} and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str !ownership])
    | _ -> output := in_node (control_stand_in ~ownership:!ownership ~user_page:!user_page ^ script); Ok !output in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> after ~prefix:"seen " line
    | None -> fail "the stand-in did not say what it saw" in
  let act control = dispatch peer Live.Page_act (Lane.Action.to_json (Lane.Action.Control control)) in
  let answer label = function
    | Ok answer -> Yojson.Safe.to_string answer
    | other -> failf "%s was %s" label (failure_kind other) in
  check string "the hand-off identifies the same space for the operator"
    {|{"inputReadiness":"command_settled","action":"hand_off","spaceId":51,"spaceName":"MASC login"}|}
    (answer "hand-off" (act Lane.Action.Hand_off));
  check string "by ego's own handOff" {|["handOff"]|} (seen ());
  ownership := "agentDelegatedToUser";
  let handed_over = before_effect "a listing" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "while ego has it in the user's control, a step is refused before any effect" true
    (contains handed_over "ego reports this task space in the user's control");
  check bool "the refusal names the way on that needs no one else" true
    (contains handed_over "open a task space of your own with open_space");
  check bool "a space handed over while its task runs is taken back on its connection" true
    (contains handed_over "take_over with this connection's clientId");
  check bool "by the Keeper whose hand-over it was, since the answer cannot say whose it is" true
    (contains handed_over "Who handed it over is not in this answer: call it when the hand-over was yours");
  check bool "and the answer is short enough to reach the Keeper whole, ego's owner included" true
    (contains handed_over "ego ownership: agentDelegatedToUser");
  check string "and nothing in the space is called" "[]" (seen ());
  check bool "a second hand-off is refused the same way, with ego's owner" true
    (contains (before_effect "a second hand-off" (act Lane.Action.Hand_off)) "ego ownership: agentDelegatedToUser");
  ownership := "user";
  let ended = before_effect "a listing after the task ended" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "a space whose task ended in the user's hands is refused with ego's owner" true
    (contains ended "open a task space of your own with open_space. ego ownership: user");
  check bool "and is not sent to take_over, which ends the nodejs process there" false
    (contains ended "take_over");
  check string "and nothing in that space is called either" "[]" (seen ());
  ownership := "agentDelegatedToUser";
  let taken=Yojson.Safe.from_string (answer "take-over" (act Lane.Action.Take_over)) in
  check int "taking it back names the native boundary Page" 2 (Yojson.Safe.Util.to_int (field "activeTabId" taken));
  check int "takeover retains original Space" 51 (Yojson.Safe.Util.to_int (field "spaceId" taken));
  check string "takeover preserves Space name" "MASC login" (text (field "spaceName" taken));
  check bool "managed boundary provenance survives the Peer" true
    (field "egoPage" taken=obj ["label",str "p2";"targetId",str "T2";"openedBy",str "agent"]);
  check string "by ego's takeOverTaskSpace on this space and exact inventory" {|["takeOver 51","tabs"]|} (seen ());
  user_page := "({spaceId:51,label:null,targetId:'TU',openedBy:'unknown'})";
  let unmanaged=Yojson.Safe.from_string (answer "take-over onto an operator tab" (act Lane.Action.Take_over)) in
  check bool "an unmanaged boundary is remembered without adoption" true
    (contains (before_effect "a read of it" (dispatch peer Live.Page_read (obj ["tabId",field "activeTabId" unmanaged]))) "is unmanaged");
  check bool "unmanaged target and origin survive the Peer" true
    (field "egoPage" unmanaged=obj ["label",`Null;"targetId",str "TU";"openedBy",str "unknown"]);
  user_page := "undefined";
  let absent=Yojson.Safe.from_string (answer "take-over without a native boundary Page" (act Lane.Action.Take_over)) in
  check bool "an absent boundary never selects current active tab" true
    (field "activeTabId" absent=`Null && field "egoPage" absent=`Null);
  check string "absent boundary does not enumerate tabs" {|["takeOver 51"]|} (seen ());
  List.iter (fun invalid->user_page:=invalid;
    check string "an invalid native Page is uncertain after takeover" "unknown" (failure_kind (act Lane.Action.Take_over))) ["null";"({})"];
  ownership := "agent";
  check bool "with the agent holding the space, a take-over is refused before any effect" true
    (contains (before_effect "a needless take-over" (act Lane.Action.Take_over)) "already holds");
  check string "and ego is not asked to take it" "[]" (seen ());
  let open_owned_by owner = Peer.open_space ~run_native:(fun _ -> Error (Peer.Unstarted "no native command in this fixture")) ~downloads:no_downloads ~run:(fun ~window_s:_ _ -> answered (obj ["spaceId",`Int 52;"name",str "SDK Space";"ownership",str owner]))
      ~now ~admission:(Browser_configuration.Agent_space 52) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) in
  check bool "a space handed to the operator still opens, so take_over can bring it back" true
    (Result.is_ok (open_owned_by "agentDelegatedToUser"));
  check bool "a space the operator made does not" true (Result.is_error (open_owned_by "user"))

let test_popup_workflow_identity_and_scope () =
  let module Input=Masc.Browser_ego_input in
  let answer label = function Ok value -> value | other -> failf "%s: %s" label (failure_kind other) in
  let source_url="https://fixture.test/opener" and child_url="https://fixture.test/child" in
  let identity label target=obj ["spaceId",`Int 51;"label",str label;"targetId",str target;"openedBy",str "agent"] in
  let source=identity "p1" "T1" and child=identity "p2" "T2" in
  let pages=obj ["source",source;"current",child;"transitions",`List [obj [
    "index",`Int 0;"source",source;"popup",child;"selected",`Bool true]]] in
  let popup=obj ["method",str "clickAndWaitForPopup";"selector",str "a[target=_blank]"] in
  let args ~tab_id ~expected_url steps=obj ["tabId",`Int tab_id;"expectedUrl",str expected_url;
    "steps",`List steps;"maxChars",`Int 1000] in
  let progress={|{"index":0,"method":"clickAndWaitForPopup","receipt":{}}|} |> Yojson.Safe.from_string in
  let successful url completed extra=obj (extra @ ["completed",`List completed;"effectStarted",`Bool (completed<>[]);
    "completedEffect",`Bool (completed<>[]);"inputReleased",`Bool true;"failure",`Null;
    "urlBefore",str url;"url",str (if completed=[] then url else child_url);"title",str "Owned fixture";
    "snapshot",str "root";"chars",`Int 4;"truncated",`Bool false]) in
  let observed=ref [] in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Owned source" ~url:source_url ~active:true ()])
    | "page.native_workflow" ->
      observed:=text (field "label" sent.args)::!observed;
      if field "steps" sent.args=`List [] then answered (successful (text (field "expectedUrl" sent.args)) [] [])
      else answered (successful source_url [progress] ["pages",pages])
    | other -> failf "unexpected popup fixture step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let first=answer "popup workflow" (dispatch peer Live.Page_native_workflow (args ~tab_id:1 ~expected_url:source_url [popup])) in
  let child_tab=Yojson.Safe.Util.to_int (field "tabId" first) in
  check int "source ID stays separately bound" 1 (Yojson.Safe.Util.to_int (field "sourceTabId" first));
  check bool "child receives a distinct stable MASC ID" true (child_tab<>1);
  ignore (answer "later exact child workflow" (dispatch peer Live.Page_native_workflow (args ~tab_id:child_tab ~expected_url:child_url [])));
  ignore (answer "later original source workflow" (dispatch peer Live.Page_native_workflow (args ~tab_id:1 ~expected_url:source_url [])));
  check (list string) "popup identity never overwrites source routing" ["p1";"p2";"p1"] (List.rev !observed);
  let issued=ref 0 in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Owned source" ~url:source_url ~active:true ()])
    | "page.native_workflow" -> incr issued; answered (obj ["pages",pages;"completed",`List [progress];
      "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool false;
      "failure",obj ["index",`Int 1;"method",str "keyboard.press";"message",str "native receipt lost"]])
    | other -> failf "unexpected popup input fixture step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let typed=obj ["method",str "keyboard.press";"key",str "Enter"] in
  (match dispatch peer Live.Page_native_workflow (args ~tab_id:1 ~expected_url:source_url [popup;typed]) with
   | Error (Live.Partial_failure {tab_id;receipt;_}) ->
     check bool "uncertain child retains its exact partial Page identity" true
       (tab_id<>1 && field "tabId" receipt=`Int tab_id && field "sourceTabId" receipt=`Int 1)
   | other -> failf "expected typed popup partial failure, got %s" (failure_kind other));
  (match Peer.input_status peer with
   | Input.Uncertain pending -> check bool "lost multi-Page input is scoped to the original Space without guessing a Page" true
       (pending.scope=Input.Space_scope && pending.page_label="p1")
   | Ready _ -> fail "popup child input was incorrectly released");
  ignore (dispatch peer Live.Page_native_workflow (args ~tab_id:1 ~expected_url:source_url [popup]));
  check int "a new popup input runs once and the unknown child input is not replayed" 2 !issued

let test_popup_workflow_source_binding () =
  let source_url="https://fixture.test/opener" and child_url="https://fixture.test/child" in
  let identity ?(origin="agent") label target=obj ["spaceId",`Int 51;"label",str label;
    "targetId",str target;"openedBy",str origin] in
  let source=identity "p1" "T1" and child=identity "p2" "T2" in
  let popup=obj ["method",str "clickAndWaitForPopup";"selector",str "a[target=_blank]"] in
  let args=obj ["tabId",`Int 1;"expectedUrl",str source_url;"steps",`List [popup];"maxChars",`Int 1000] in
  List.iter (fun changed ->
    let issued=ref 0 and inventories=ref 0 in
    let peer=opened (fun sent -> match sent.step with
      | "tabs.list" -> incr inventories;
        answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Owned source" ~url:source_url ~active:true ()])
      | "page.native_workflow" ->
        incr issued;
        check bool "host fixes complete source identity before dispatch" true (field "expectedSourcePage" sent.args=source);
        check bool "host supplies the receipt parser's own field contract" true
          (field "inputReceiptContract" sent.args=Masc.Browser_ego_release.receipt_contract);
        let pages=obj ["source",changed;"current",child;"transitions",`List [obj ["index",`Int 0;
          "source",changed;"popup",child;"selected",`Bool true]]] in
        answered (obj ["pages",pages;"completed",`List [obj ["index",`Int 0;"method",str "clickAndWaitForPopup";"receipt",obj []]];
          "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool true;"failure",`Null;
          "urlBefore",str source_url;"url",str child_url;"title",str "Child";"snapshot",str "root";"chars",`Int 4;"truncated",`Bool false])
      | other -> failf "unexpected source-binding step %s" other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    (match dispatch peer Live.Page_native_workflow args with
     | Error (Live.Outcome_unknown _) -> ()
     | other -> failf "changed source target/origin was accepted: %s" (failure_kind other));
    check int "popup source was freshly observed before execution" 2 !inventories;
    (match Peer.input_status peer with
     | Masc.Browser_ego_input.Uncertain _ -> ()
     | Ready _ -> fail "changed source identity incorrectly settled input");
    (match dispatch peer Live.Page_native_workflow args with
     | Error (Live.Outcome_unknown _) -> ()
     | other -> failf "a new input on a changed source was %s" (failure_kind other));
    check int "a new input runs once and the changed-source operation is not replayed" 2 !issued)
    [identity "p1" "replacement";identity ~origin:"unknown" "p1" "T1"];
  let issued=ref 0 and inventories=ref 0 in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" ->
      incr inventories;
      let row=tab_row ~label:(str "p1") ~target:"T1" ~title:"Owned source" ~url:source_url ~active:true () in
      answered (`List (if !inventories=1 then [row] else [row;row]))
    | "page.native_workflow" -> incr issued; fail "ambiguous native source must refuse before execution"
    | other -> failf "unexpected source-inventory step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  ignore (before_effect "ambiguous source inventory refuses before input" (dispatch peer Live.Page_native_workflow args));
  check int "no workflow was dispatched on an ambiguous native source" 0 !issued;
  match Peer.input_status peer with
  | Masc.Browser_ego_input.Ready _ -> ()
  | Uncertain _ -> fail "source preflight failure manufactured an input hold"

let test_native_space_status () =
  let ownership=ref "agentDelegatedToUser" and invalid=ref false and unanswered=ref false and duplicate=ref false in
  let calls=ref 0 and output=ref "" in
  let run ~window_s script =
    let sent=sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "space.status" ->
      incr calls;
      check bool "metadata keeps the original numeric Space" true (sent.space=`Int 51);
      check (float 0.) "ego's list has a read's window" Peer.read_window_s sent.window_s;
      if !unanswered then Error Peer.Timed_out else
      let shim=Printf.sprintf {js|
const seen=[];
process.on('exit',()=>console.log('seen '+JSON.stringify(seen)));
const forbidden=name=>{seen.push(name);throw new Error('unexpected '+name);};
const takeOverTaskSpace=async()=>forbidden('takeOver');
const claimTaskSpace=async()=>forbidden('claim');
const taskSpace=async()=>forbidden('taskSpace');
const listTaskSpaces=async()=>{seen.push('listTaskSpaces');const row={id:%d,name:'Renamed native Space',ownership:%s};return %s ? [row,row] : [row];};
|js} (if !invalid then 52 else 51) (Yojson.Safe.to_string (str !ownership)) (string_of_bool !duplicate) in
      output:=in_node (shim ^ script);Ok !output
    | "space.hand_off" -> answered (obj ["spaceId",`Int 51;"spaceName",str "SDK Space"])
    | other -> failf "unexpected Space status fixture step %s" other in
  let peer=match Peer.open_space ~run ~run_native:(run ~window_s:0.) ~now
    ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture"
    ~capture_directory:(capture_directory ()) ~downloads:no_downloads with
    | Ok peer -> peer | Error detail -> fail detail in
  check bool "attachment metadata is retained" true (Option.is_some (Peer.space_observation peer));
  let status ()=dispatch peer Live.Page_act (obj ["action",str "space_status"]) in
  let value=match status () with Ok value -> value | Error _ -> fail "delegated metadata query failed" in
  check string "native owner is returned verbatim" !ownership (text (field "ownership" value));
  check string "native name can refresh without rebinding" "Renamed native Space" (text (field "spaceName" value));
  check int "original numeric binding is returned" 51 (Yojson.Safe.Util.to_int (field "spaceId" value));
  check (float 0.) "metadata receipt is dated" (now ()) (Yojson.Safe.Util.to_float (field "observedAt" value));
  check string "connection attachment identity remains separate" "SDK Space" (Peer.space peer).name;
  check bool "query uses only task metadata" true
    (contains !output "seen [\"listTaskSpaces\"]");
  ownership:="future-native-owner";
  let value=match status () with Ok value -> value | Error _ -> fail "opaque metadata value refused" in
  check string "unfamiliar native ownership is data, not a default decision" !ownership (text (field "ownership" value));
  let presence ()=(Peer.space_presence peer).state in
  (* A list that could not be read is the answer's to tell. The Space stays as
     the last list that could be read had it. *)
  List.iter (fun (name,unreadable) ->
    unreadable:=true;
    ignore (before_effect (name ^ " sends no Page effect") (status ()));
    check bool (name ^ " invalidates the earlier cached observation") true (Option.is_none (Peer.space_observation peer));
    check bool (name ^ " leaves the Space present") true (presence ()=Masc.Browser_ego_space_observation.Present);
    unreadable:=false)
    ["a list ego did not answer",unanswered;"a list that names the Space twice",duplicate];
  invalid:=true;
  ignore (before_effect "foreign Space metadata is refused" (status ()));
  check bool "native absence is retained as missing for the original binding" true
    (presence ()=Masc.Browser_ego_space_observation.Missing);
  invalid:=false;
  ignore (status ());
  check bool "explicit refresh recovers the same binding without allocating" true
    (presence ()=Masc.Browser_ego_space_observation.Present);
  ignore (dispatch peer Live.Page_act (obj ["action",str "hand_off"]));
  check bool "control changes invalidate cached owner metadata" true (Option.is_none (Peer.space_observation peer))

(* list_spaces asks ego for its Profiles and task spaces and for nothing
   else: no TaskSpace handle, claim or take-over. The production script runs
   under node with a stand-in SDK whose rows carry more than is passed on. *)
let test_list_spaces_reads_profiles_and_spaces () =
  let profile_rows=ref "[{id:'Default',name:'Work',isDefault:true,avatar:'kept by ego'},{id:'Profile 2',name:'Personal',isDefault:false}]"
  and space_rows=ref (String.concat "," [
    "[{id:51,name:'SDK Space',ownership:'agent',createdBy:'agent',profileId:'Default',profileName:'Work',pinned:false,recentTabTitles:['a private title']}";
    "{id:7,name:'',ownership:'user',profileId:'Profile 2',profileName:'Personal'}";
    "{id:9,name:'No profile',ownership:'agent'}";
    "{id:12}]"])
  and unavailable=ref false and output=ref "" in
  let run ~window_s script =
    let sent=sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "space.hand_off" -> answered (obj ["spaceId",`Int 51;"spaceName",str "SDK Space"])
    | "space.list" ->
      check (float 0.) "the listing uses the SDK clock" 0. sent.window_s;
      if !unavailable then Error (Peer.Unobserved "listing connection lost") else
      let shim=Printf.sprintf {js|
const seen=[];
process.on('exit',()=>console.log('seen '+JSON.stringify(seen)));
const forbidden=name=>{seen.push(name);throw new Error('unexpected '+name);};
const takeOverTaskSpace=async()=>forbidden('takeOver');
const claimTaskSpace=async()=>forbidden('claim');
const taskSpace=async()=>forbidden('taskSpace');
const profiles=async()=>{seen.push('profiles');return %s;};
const listTaskSpaces=async()=>{seen.push('listTaskSpaces');return %s;};
|js} !profile_rows !space_rows in
      output:=in_node (shim ^ script);Ok !output
    | other -> failf "unexpected listing fixture step %s" other in
  let peer=match Peer.open_space ~run ~run_native:(run ~window_s:0.) ~now
    ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture"
    ~capture_directory:(capture_directory ()) ~downloads:no_downloads with
    | Ok peer -> peer | Error detail -> fail detail in
  let listing ()=dispatch peer Live.Page_act (obj ["action",str "list_spaces"]) in
  let value=match listing () with Ok value -> value | Error _ -> fail "the listing failed" in
  check string "the receipt names its action" "list_spaces" (text (field "action" value));
  check int "spaceId is the Space this connection is bound to" 51 (Yojson.Safe.Util.to_int (field "spaceId" value));
  check string "every Profile is listed with its id, name and default mark, and nothing else"
    (Yojson.Safe.to_string (`List [
      obj ["id",str "Default";"name",str "Work";"isDefault",`Bool true];
      obj ["id",str "Profile 2";"name",str "Personal";"isDefault",`Bool false]]))
    (Yojson.Safe.to_string (field "profiles" value));
  check string "every task space is listed with its Profile; tab titles are not passed on, an unnamed space keeps its empty name, and what ego does not say about a space is null"
    (Yojson.Safe.to_string (`List [
      obj ["id",`Int 51;"name",str "SDK Space";"ownership",str "agent";"profileId",str "Default";"profileName",str "Work"];
      obj ["id",`Int 7;"name",str "";"ownership",str "user";"profileId",str "Profile 2";"profileName",str "Personal"];
      obj ["id",`Int 9;"name",str "No profile";"ownership",str "agent";"profileId",`Null;"profileName",`Null];
      obj ["id",`Int 12;"name",`Null;"ownership",`Null;"profileId",`Null;"profileName",`Null]]))
    (Yojson.Safe.to_string (field "spaces" value));
  check bool "only the two listings are asked of ego" true
    (contains !output "seen [\"profiles\",\"listTaskSpaces\"]");
  check string "the bound Space is not rebound by a listing" "SDK Space" (Peer.space peer).name;
  let kept = !space_rows in
  space_rows:="[{id:1,name:'listed',ownership:'agent'},{name:'no id',ownership:'agent'}]";
  check bool "a task space row without its id refuses the whole listing and is named by its place" true
    (contains (before_effect "a task space row without its id" (listing ())) "task space listing, row 2");
  space_rows:="[{id:5,name:'odd Profile',ownership:'agent',profileId:3}]";
  ignore (before_effect "a Profile id that is not text refuses the listing" (listing ()));
  space_rows:="{}";
  ignore (before_effect "a task space listing that is not an array is refused" (listing ()));
  space_rows:=kept;
  profile_rows:="[{name:'no id',isDefault:true}]";
  ignore (before_effect "a Profile row without its id refuses the whole listing" (listing ()));
  profile_rows:="[{id:'Default',isDefault:'yes'}]";
  ignore (before_effect "a default mark that is not a boolean refuses the listing" (listing ()));
  profile_rows:="[{id:'Default'}]";
  (match listing () with
   | Ok value -> check string "what ego does not say about a Profile is null"
       (Yojson.Safe.to_string (`List [obj ["id",str "Default";"name",`Null;"isDefault",`Null]]))
       (Yojson.Safe.to_string (field "profiles" value))
   | Error _ -> fail "a Profile known only by its id was refused");
  profile_rows:="[]";
  (match listing () with
   | Ok value -> check string "a browser that lists no Profile answers an empty list" "[]" (Yojson.Safe.to_string (field "profiles" value))
   | Error _ -> fail "an empty Profile listing was refused");
  let presence ()=(Peer.space_presence peer).state in
  space_rows:="{}";
  ignore (before_effect "a task space listing that is not an array is refused again" (listing ()));
  unavailable:=true;
  ignore (before_effect "a listing ego did not answer has no effect" (listing ()));
  check bool "a listing that was refused or not answered says nothing about the bound Space" true
    (presence ()=Masc.Browser_ego_space_observation.Present && Peer.fate peer=Outcome.Goes_on);
  unavailable:=false;
  space_rows:=kept;
  ignore (dispatch peer Live.Page_act (obj ["action",str "hand_off"]));
  check bool "the listing is still read while the operator holds the Space" true (Result.is_ok (listing ()));
  space_rows:="[{id:7,name:'Another Space',ownership:'agent'}]";
  check bool "a listing without the bound Space is answered whole" true (Result.is_ok (listing ()));
  check bool "and this connection knows that its Space is gone" true
    (presence ()=Masc.Browser_ego_space_observation.Missing && Peer.fate peer=Outcome.Its_space_is_gone)

(* ego lite 0.6.2.5 throws from taskSpace itself for a number it does not
   list (probed 2026-11-04), with no error code. The production script runs
   under node with that taskSpace; the body never runs, and one read of
   ego's list says whether the Space is gone. *)
let test_a_space_that_did_not_open_is_looked_up_once () =
  let opens=ref true and listing=ref (`Ids [51]) and lookups=ref [] and output=ref "" in
  let missing_task_space = "const taskSpace=async id=>{throw new Error('task space not found: '+id);};\n" in
  let run ~window_s script =
    let sent=sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | ("tabs.list" | "page.open") when !opens -> if sent.step="tabs.list" then answered tabs
      else answered (obj ["label",str "p4";"error",`Null;"tab",obj ["url",str "https://slack.com/";"title",str "Slack";"active",`Bool true];"downloads",`List []])
    | "tabs.list" | "page.open" -> output:=in_node (missing_task_space ^ script); Ok !output
    | "space.status" ->
      lookups:=sent.window_s :: !lookups;
      check bool "the lookup reads the original numeric Space" true (sent.space=`Int 51);
      (match !listing with
       | `Unanswered -> Error (Peer.Unobserved "ego went away")
       | `Ids ids -> answered (`List (List.map (fun id ->
           obj ["spaceId",`Int id;"name",str "SDK Space";"ownership",str "agent"]) ids)))
    | other -> failf "unexpected step %s" other in
  let peer=match Peer.open_space ~run ~run_native:(run ~window_s:0.) ~now
    ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture"
    ~capture_directory:(capture_directory ()) ~downloads:no_downloads with
    | Ok peer -> peer | Error detail -> fail detail in
  let presence ()=(Peer.space_presence peer).state in
  let answers ()=List.length (List.filter (String.starts_with ~prefix:Peer.result_marker)
    (String.split_on_char '\n' !output)) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  check int "a Space that opened is not looked up" 0 (List.length !lookups);
  opens:=false;
  let detail=before_effect "a Space ego still lists" (dispatch peer Live.Tabs_list (obj [])) in
  check string "a listed Space gives ego's own error back" "task space not found: 51" detail;
  check int "the script answers once" 1 (answers ());
  check bool "it says the Space did not open" true (contains !output {|"spaceOpen":"failed"|});
  check int "one lookup" 1 (List.length !lookups);
  check bool "the lookup has a read's window" true (List.hd !lookups > 0.);
  check bool "a listed Space stays present" true (presence ()=Masc.Browser_ego_space_observation.Present);
  listing:=`Unanswered;
  let detail=before_effect "an unanswered lookup" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "an unanswered lookup keeps ego's error" true (String.starts_with ~prefix:"task space not found: 51" detail);
  check bool "and says presence is unknown, and why" true
    (contains detail "; Space presence is unknown: " && contains detail "ego went away");
  check bool "an unanswered lookup leaves the earlier presence" true (presence ()=Masc.Browser_ego_space_observation.Present);
  listing:=`Ids [52];
  let detail=before_effect "a Space ego no longer lists" (dispatch peer Live.Tabs_list (obj [])) in
  check string "a missing Space is named as missing, and nothing replaces it"
    "the original bound Space is missing from the native inventory; no replacement was opened; this connection ends. open_space with the Space's name opens it again; for a Space the operator declared, take_over with lane=live and no clientId asks its worker to, which works only when the worker names the Space rather than its number" detail;
  check bool "the connection's presence is missing" true (presence ()=Masc.Browser_ego_space_observation.Missing);
  let detail=before_effect "an effect step on a missing Space"
    (dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Anywhere}))) in
  check string "an effect step on it did nothing" "the original bound Space is missing from the native inventory; no replacement was opened; this connection ends. open_space with the Space's name opens it again; for a Space the operator declared, take_over with lane=live and no clientId asks its worker to, which works only when the worker names the Space rather than its number" detail;
  check int "each failed open is looked up once" 4 (List.length !lookups)

(* Who the list of ego says has the bound Space. *)
let owned_by owner = `List [obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str owner]]

(* A connection goes on until the end of its task went through, or may have. *)
let test_a_connection_ends_with_its_task () =
  let ended name ?(listed=owned_by "agent") reply keep expected =
    let peer=opened (fun sent -> match sent.step with
      | "space.finish" -> reply
      | "space.status" -> answered listed
      | other -> failf "unexpected step %s" other) in
    check bool (name ^ ": the task goes on before its end") true (Peer.fate peer=Outcome.Goes_on);
    ignore (dispatch peer Live.Page_act (Lane.Action.to_json (Control (Finish_space keep))));
    check bool name true (Peer.fate peer=expected);
    peer in
  let receipt ~closed kept=answered (obj ["spaceId",`Int 51;"closedSpace",`Bool closed;
    "keptManagedLabels",`List (List.map str kept);"closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0]) in
  let left=Error (Peer.Exited {code=0;output=""}) in
  let over=[ended "a closed Space is gone" (receipt ~closed:true []) (Keep_labels []) Outcome.Its_space_is_gone;
    ended "Pages that were kept leave the Space with the operator" (receipt ~closed:false ["p2"])
      (Keep_labels ["p2"]) Outcome.Its_space_is_the_operators;
    ended "an end that nobody answered is not known" (Error (Peer.Unobserved "lost")) (Keep_labels [])
      Outcome.Its_end_is_not_known;
    ended "nor is one whose process left while the Space is still an agent's" left (Keep_labels [])
      Outcome.Its_end_is_not_known] in
  List.iter (fun peer ->
    let fate=Peer.fate peer in
    ignore (dispatch peer Live.Page_act (obj ["action",str "space_status"]));
    check bool "a list that still names the Space as an agent's brings no task back" true (Peer.fate peer=fate)) over;
  ignore (ended "a list without the Space settles an end that was not answered" ~listed:(`List []) left
    (Keep_labels []) Outcome.Its_space_is_gone);
  ignore (ended "and so does one that gives it to the operator" ~listed:(owned_by "user") left
    (Keep_labels []) Outcome.Its_space_is_the_operators);
  List.iter (fun reply -> ignore (ended "an end that was not sent ends nothing" reply (Keep_labels []) Outcome.Goes_on))
    [refused "the operator holds the Space";Error (Peer.Unstarted "no ego-browser")]

(* ego ends the process of a step without a word when the task of the Space is
   over, and it leaves when ego itself went away. The step is answered as
   before, and one read of ego's list says what became of the Space. *)
let test_a_process_that_left_is_followed_by_one_look () =
  let after name listed expected =
    let steps=ref [] in
    let peer=opened (fun sent ->
      steps:=sent.step :: !steps;
      match sent.step with
      | "tabs.list" -> answered tabs
      | "page.open" -> Error (Peer.Exited {code=0;output=""})
      | "space.status" -> listed
      | other -> failf "unexpected step %s" other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    check (list string) (name ^ ": a step that answered is not followed by a look") ["tabs.list"] !steps;
    (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Anywhere})) with
     | Error (Live.Outcome_unknown _) -> ()
     | Ok _ | Error (Live.Before_effect _ | Live.Partial_failure _ | Live.Observed_failure _) ->
       fail (name ^ ": what the step did must stay unknown"));
    check int (name ^ ": one look") 1 (List.length (List.filter (String.equal "space.status") !steps));
    check bool name true (Peer.fate peer=expected) in
  after "the operator ended the task" (answered (owned_by "user")) Outcome.Its_space_is_the_operators;
  after "ego no longer lists the Space" (answered (`List [])) Outcome.Its_space_is_gone;
  after "a site asks the operator for a permission" (answered (owned_by "agentDelegatedToUser")) Outcome.Goes_on;
  after "the Space is still an agent's" (answered (owned_by "agent")) Outcome.Goes_on;
  after "an owner this peer does not know" (answered (owned_by "future-native-owner")) Outcome.Goes_on;
  after "ego does not answer" (Error (Peer.Unobserved "ego went away")) Outcome.Goes_on

let suites =
  [ ( "spaces and pages"
    , [ test_case "popup workflow preserves Page routing and Space input uncertainty" `Quick test_popup_workflow_identity_and_scope
      ; test_case "popup workflow binds the full pre-effect source and fails closed on changed identity" `Quick test_popup_workflow_source_binding
      ; test_case "Space status reads native metadata without Page or control effects" `Quick test_native_space_status
      ; test_case "list_spaces reads every Profile and task space and asks ego for nothing else" `Quick test_list_spaces_reads_profiles_and_spaces
      ; test_case "a bound Space that did not open is looked up once, and nothing ran" `Quick test_a_space_that_did_not_open_is_looked_up_once
      ; test_case "adopted managed Pages retain origin while using native actions" `Quick test_adopted_managed_page_uses_native_actions_without_changing_origin
      ; test_case "a connection ends with its task" `Quick test_a_connection_ends_with_its_task
      ; test_case "a process that left is followed by one look at the Space" `Quick test_a_process_that_left_is_followed_by_one_look
      ; test_case "the space opens by name in its Profile and is held by number" `Quick test_the_space_opens_by_name_in_its_profile_and_is_held_by_number
      ; test_case "the inspection script filters under node" `Quick test_the_inspection_script_filters_under_node
      ; test_case "numeric Space references never create replacements" `Quick test_exact_numeric_space_resume
      ; test_case "a declared Space opens under node whether or not it exists" `Quick test_a_declared_space_opens_under_node_whether_or_not_it_exists
      ; test_case "Page provenance survives document projection" `Quick test_page_provenance_survives_document_projection
      ; test_case "space inspection preserves user ownership and uncertain listings" `Quick test_space_inspection_is_read_only_and_requires_evidence
      ; test_case "a claim reclaims only the Space that was asked for" `Quick test_a_claim_reclaims_only_the_space_that_was_asked_for
      ; test_case "tabs are numbered by page label" `Quick test_tabs_are_numbered_by_label
      ; test_case "a connection has the number of its Space" `Quick test_a_connection_has_the_number_of_its_space
      ; test_case "tabs carry the window ego names" `Quick test_tabs_carry_the_window_ego_names
      ; test_case "a tab that left the listing loses its number" `Quick test_a_tab_that_left_the_listing_loses_its_number
      ; test_case "an ego error is cut" `Quick test_an_ego_error_is_cut
      ; test_case "native activation retains original Space authority" `Quick test_native_activation_keeps_space_authority
      ; test_case "a snapshot reads ego's own tree" `Quick test_a_snapshot_reads_egos_own_tree
      ; test_case "native control wait preserves ownership and uncertain input" `Quick test_native_space_control_wait
      ; test_case "native Page management preserves identity and operator control" `Quick test_native_page_management
      ; test_case "the space goes to the operator and back" `Quick test_the_space_goes_to_the_operator_and_back
      ] )
  ]
