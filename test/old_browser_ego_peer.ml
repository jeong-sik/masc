[@@@warning "-a"]
open Masc
module Live = Browser_live_peer
module Raw_type = Browser_ego_raw_type
module Page_events = Browser_ego_page_events
open Result.Syntax
let field name = function `Assoc fields -> List.assoc_opt name fields | _ -> None
let obj fields = `Assoc fields
let str value = `String value

type run_failure = Exited of { code : int; output : string } | Signaled of int | Timed_out | Output_exceeded
  | Unobserved of string | Unstarted of string
type runner = window_s:float -> string -> (string, run_failure) result
type space_target = By_name of string | By_id of int
type ownership_observation = No_user_owned_match | User_owned_matches of int list | Listing_unavailable of string

(* The server waits Browser_lane.reply_timeout_sec for a command's answer,
   counted from when it was issued. A runner gets that less this margin for
   the delivery, so a stopped run's failure usually still arrives in time;
   one that does not is dropped by the connection. *)
let delivery_margin_s = 2.
let window_s verb = Browser_lane.reply_timeout_sec verb -. delivery_margin_s
(* Every read the server sends waits the same; opening and ending the space
   answer no command and get a read's window too. *)
let read_window_s = window_s Browser_lane.Tabs_list
(* page.goto and page.reload wait for the page's load within ego's own bound
   unless the call names one, and the server sets no deadline on these steps
   (Browser_lane.ego_reply_policy). They name the command's reply window. *)
let navigation_timeout_ms verb = Float.to_int (Browser_lane.reply_timeout_sec verb *. 1000.)

(* A page script answers at most this many UTF-16 units; a longer answer is
   refused in the page, which answers with its length instead. ego 0.6.0.16
   carried a 3,000,003 unit answer line whole (2026-10-22). *)
let answer_limit_units = 2 * 1024 * 1024
(* The answer line carries the page's JSON text as one JSON string, at most
   three bytes a UTF-16 unit. The rest is the frame and ego's own lines, such
   as its update notice. *)
let output_frame_bytes = 65_536
let output_limit_bytes = 3 * answer_limit_units + output_frame_bytes

(* At most this much of what ego wrote reaches a Keeper, cut where a UTF-8
   character starts. ego's own error for a page step repeats the whole
   expression, page script included. *)
let excerpt_bytes = 400
let starts_character text index = index >= String.length text || Char.code text.[index] land 0xC0 <> 0x80
(* The end of a run's output: where it says why it stopped. *)
let tail output =
  let output = String.trim output in
  let length = String.length output in
  if length <= excerpt_bytes then output
  else
    let rec start index = if starts_character output index then index else start (index + 1) in
    let from = start (length - excerpt_bytes) in
    "..." ^ String.sub output from (length - from)
(* The start of an error ego threw: what failed comes first. *)
let head message =
  if String.length message <= excerpt_bytes then message
  else
    let rec stop index =
      if index <= 0 then 0
      else if starts_character message index then index
      else stop (index - 1)
    in
    String.sub message 0 (stop excerpt_bytes) ^ "..."

let run_failure_message = function
  | Exited {code; output} -> Printf.sprintf "ego-browser nodejs exited with code %d: %s" code (tail output)
  | Signaled signal -> "ego-browser nodejs was ended by " ^ string_of_int signal
  | Timed_out -> "ego-browser nodejs did not finish in time and was stopped"
  | Output_exceeded -> Printf.sprintf "ego-browser nodejs wrote more than %d bytes and was stopped" output_limit_bytes
  | Unobserved detail -> "ego-browser nodejs ran and its output or its end could not be read: " ^ detail
  | Unstarted detail -> "ego-browser nodejs did not start: " ^ detail

let result_marker = "masc-ego-result "

(* A page the space manages has a label, p1, p2 and on, that names it for
   the life of the space. A tab the operator opened there has no label until
   it is adopted, only Chromium's target id. ego says not to keep a target id
   from one run to the next, so a managed page is known by its label alone. *)
type page = Managed of string | Unmanaged of string

module Input = Browser_ego_input

type downloads = { root : string; publish : string -> (Yojson.Safe.t, string) result }

type finish_state = Active | Finish_uncertain | Finished of {
  keep : Browser_lane.Action.keep_pages; receipt : Yojson.Safe.t; settlement : (unit, string) result }

type t = { run : runner; run_native : string -> (string, run_failure) result; now : unit -> float; space : Browser_lane.ego_space; version : string; capture_directory : string;
  downloads : downloads; published : (string, Yojson.Safe.t) Hashtbl.t; uploads : Browser_lane.Upload_lease.owner;
  input : Input.t; mutable finish_state : finish_state; mutable space_observation : Browser_ego_space_observation.t option;
  mutable space_presence : Browser_ego_space_observation.presence;
  mutable pages : (page * int) list; mutable next_tab : int; mutable captures : int }

let space_id t = t.space.id
let space t = t.space
let space_observation t = t.space_observation
let space_presence t = t.space_presence
let input_status t = Input.status t.input

let remember t page = match List.assoc_opt page t.pages with
  | Some id -> id
  | None -> t.next_tab <- t.next_tab + 1; t.pages <- (page, t.next_tab) :: t.pages; t.next_tab

(* A run that ended without an answer, an answer that is not the frame's, a
   refusal the script made before it acted ([before: true]), an error
   thrown at a point the script does not know, caught by the frame, and the
   bound Space that did not open ([spaceOpen: "failed"]): taskSpace itself
   threw, so the body never ran. *)
type step_failure = Unanswered of run_failure | Unreadable of string | Refused of string | Failed of string
  | Space_unopened of string
let step_failure_message = function
  | Unanswered failure -> run_failure_message failure
  | Unreadable detail | Refused detail | Failed detail | Space_unopened detail -> detail

(* ego's owner of a task space, as a TaskSpace handle and listTaskSpaces
   name it. The agent holds a space it opened until it hands the space to
   the operator, or the operator takes it over in ego, or ego hands it over
   by itself when a site raises a browser permission prompt (measurements
   U3); ego then stops every call on the space with
   EGO_TASK_SPACE_USER_IN_CONTROL until the agent takes it back. A space the
   operator made ("user") is theirs. *)
type space_owner = Agent_owner | Handed_to_operator | Operator_owner
let all_of_space_owner = [Agent_owner; Handed_to_operator; Operator_owner]
let space_owner_to_wire = function
  | Agent_owner -> "agent"
  | Handed_to_operator -> "agentDelegatedToUser"
  | Operator_owner -> "user"
let space_owner_of_wire raw =
  List.find_opt (fun owner -> String.equal (space_owner_to_wire owner) raw) all_of_space_owner
let agent_ownership = space_owner_to_wire Agent_owner

(* Who must hold the space for a script's body to run. Every step needs the
   agent to hold it, taking the space back needs the operator to, and
   opening the connection reads the owner itself. The frame checks before
   the body runs, so a step on a space the operator holds is refused before
   any effect. *)
type holder = Agent_holds | Operator_holds | Either_holds
(* What a step is told when ego has the space in the user's control. ego
   hands a space over without a person too (measurements U3), so the answer
   names what the caller can do alone. Neither ego nor this connection tells
   a hand_off another Keeper made for a person from ego's own hand-over, so
   the way back says whose hand-over it is for. It is named only for a
   space handed over while its task runs: takeOverTaskSpace on a space whose
   task ended ends the nodejs process ([claim_space] below), and take_over
   with a clientId is that call. The whole answer stays within
   [excerpt_bytes], which cuts every error a script answers. *)
let user_controls_refused = "ego reports this task space in the user's control, so nothing was done. To go on now, open a task space of your own with open_space."
let handed_over_way_back = " take_over with this connection's clientId takes it back. Who handed it over is not in this answer: call it when the hand-over was yours, your hand_off once the person is done or a permission prompt on your own step."
let agent_holds_refused = "the agent already holds this ego task space; there is nothing to take over"
let held_by holder body = match holder with
  | Either_holds -> [body]
  | Agent_holds ->
    let js text = Yojson.Safe.to_string (str text) in
    ["  if (task.ownership !== " ^ js agent_ownership ^ ") emit({ok: false, before: true, error: "
       ^ js user_controls_refused ^ " + (task.ownership === " ^ js (space_owner_to_wire Handed_to_operator)
       ^ " ? " ^ js handed_over_way_back ^ " : \"\") + " ^ js " ego ownership: " ^ " + task.ownership});";
     "  else {"; body; "  }"]
  | Operator_holds ->
    ["  if (task.ownership === " ^ Yojson.Safe.to_string (str agent_ownership) ^ ") emit({ok: false, before: true, error: "
       ^ Yojson.Safe.to_string (str agent_holds_refused) ^ "});";
     "  else {"; body; "  }"]

(* Every script has the same frame. [args] is written into it as JSON: ego's
   Node does not see the caller's environment. It writes exactly one answer
   line whatever happens inside. The first line names the step, for a test
   runner that stands in for ego. *)
let frame ~step ~args lines = String.concat "\n" ([
  "// masc-ego: " ^ step;
  "const emit = answer => console.log(" ^ Yojson.Safe.to_string (str result_marker) ^ " + JSON.stringify(answer));";
  "const args = JSON.parse(" ^ Yojson.Safe.to_string (str (Yojson.Safe.to_string args)) ^ ");";
  "try {" ]
  @ lines @ [
  "} catch (error) {";
  "  emit({ok: false, error: String(error && error.message || error)});";
  "}" ])
(* taskSpace is opened apart from the body. When it throws, the answer says
   so and the body does not run: where the script failed, not ego's words,
   tells the peer that nothing was done (ego gives this error no code). *)
let script ?profile_id ~step ~space ~holder ~args body =
  (* ego takes profileId only for a Space it makes and refuses it for one
     that exists, so [open_space] gives it only for a name ego does not list. *)
  let options = match profile_id with
    | None -> ""
    | Some profile -> ", {profileId: " ^ Yojson.Safe.to_string (str profile) ^ "}" in
  frame ~step ~args ([
    "  let task, opened = false;";
    "  try {";
    "    task = await taskSpace(" ^ Yojson.Safe.to_string space ^ options ^ ");";
    "    opened = true;";
    "  } catch (error) {";
    "    emit({ok: false, spaceOpen: \"failed\", error: String(error && error.message || error)});";
    "  }";
    "  if (opened) {" ] @ held_by holder body @ [ "  }" ])

let answer output =
  let marked = List.filter_map (fun line ->
    if String.starts_with ~prefix:result_marker line
    then Some (String.sub line (String.length result_marker) (String.length line - String.length result_marker))
    else None) (String.split_on_char '\n' output) in
  match marked with
  | [] -> Error (Unreadable ("ego-browser nodejs ended without an answer: " ^ tail output))
  | _ :: _ :: _ -> Error (Unreadable "ego-browser nodejs answered more than once")
  | [line] ->
    match Yojson.Safe.from_string line with
    | exception Yojson.Json_error _ -> Error (Unreadable "ego-browser nodejs answered unreadable JSON")
    | json -> match field "ok" json, field "value" json, field "error" json, field "before" json, field "spaceOpen" json with
      | Some (`Bool true), Some value, None, None, None -> Ok value
      | Some (`Bool false), None, Some (`String error), Some (`Bool true), None -> Error (Refused (head error))
      | Some (`Bool false), None, Some (`String error), None, None -> Error (Failed (head error))
      | Some (`Bool false), None, Some (`String error), None, Some (`String "failed") -> Error (Space_unopened (head error))
      | _ -> Error (Unreadable "ego-browser nodejs answered outside its answer frame")

(* Do not call taskSpace here: opening by name can create a space or refuse a
   user-owned name, and opening a user-owned Space by its number ends the whole
   nodejs process (measured 2026-12-07, ego 0.6.4.31). This listing is only
   evidence for leaving that space alone. *)
let observe_space ~run ~by =
  let args = match by with By_name name -> obj ["name", str name] | By_id id -> obj ["id", `Int id] in
  let script = frame ~step:"space.inspect" ~args [
    "  const spaces = await listTaskSpaces();";
    "  if (!Array.isArray(spaces)) throw new Error('task space listing is not an array');";
    "  const wanted = row => args.id === undefined ? row.name === args.name : row.id === args.id;";
    "  const matches = spaces.filter(row => row && wanted(row)).map(row => ({id: row.id, createdBy: row.createdBy, ownership: row.ownership}));";
    "  emit({ok: true, value: matches});" ] in
  let inspected = match run ~window_s:read_window_s script with
    | Error failure -> Error (run_failure_message failure)
    | Ok output -> Result.map_error step_failure_message (answer output) in
  let rec matches ids unreadable = function
    | [] ->
      (match List.rev ids, unreadable with
       | _ :: _ as ids, _ -> User_owned_matches ids
       | [], true -> Listing_unavailable "ego listed a matching task space without a recognized id and owner"
       | [], false -> No_user_owned_match)
    | row :: rest ->
      (match field "id" row, field "createdBy" row, field "ownership" row with
       | Some (`Int id), _, Some (`String "user") when Result.is_ok (Browser_configuration.validate_space_id id) ->
           matches (id :: ids) unreadable rest
       | Some (`Int id), Some (`String ("agent" | "user")),
         Some (`String ("agent" | "user" | "agentDelegatedToUser")) when Result.is_ok (Browser_configuration.validate_space_id id) ->
           matches ids unreadable rest
       | _ -> matches ids true rest) in
  match inspected with
  | Error detail -> Listing_unavailable detail
  | Ok (`List rows) -> matches [] false rows
  | Ok _ -> Listing_unavailable "ego did not list task spaces as an array"

(* What ego lists of a Space before it is opened: its number, the Profile it
   lives in and who owns it. *)
type listed_space = { listed_id : int; listed_profile : string; listed_owner : space_owner }

(* Every Space ego lists under [name], read before the name is opened. A row
   whose number, Profile or owner cannot be read cannot be compared with the
   declaration, so it is an error and nothing is opened. *)
let named_spaces ~run ~name =
  let script = frame ~step:"space.named" ~args:(obj ["name", str name]) [
    "  const spaces = await listTaskSpaces();";
    "  if (!Array.isArray(spaces)) throw new Error('task space listing is not an array');";
    "  const known = value => value === undefined ? null : value;";
    "  emit({ok: true, value: spaces.filter(row => row && row.name === args.name).map(row => ({id: known(row.id), profileId: known(row.profileId), ownership: known(row.ownership)}))});" ] in
  match run ~window_s:read_window_s script with
  | Error failure -> Error (run_failure_message failure)
  | Ok output ->
    let* listed = Result.map_error step_failure_message (answer output) in
    (match listed with
     | `List rows ->
       List.fold_right (fun row spaces ->
         let* spaces = spaces in
         let owner = match field "ownership" row with
           | Some (`String raw) -> space_owner_of_wire raw
           | Some _ | None -> None in
         match field "id" row, field "profileId" row, owner with
         | Some (`Int listed_id), Some (`String listed_profile), Some listed_owner
           when Result.is_ok (Browser_configuration.validate_space_id listed_id) ->
             Ok ({ listed_id; listed_profile; listed_owner } :: spaces)
         | _ -> Error (Printf.sprintf
             "ego listed task space %S without a number, a Profile and an owner that can be read" name)) rows (Ok [])
     | _ -> Error "ego did not list task spaces as an array")

(* The Profile ego lists for the Space of a number, read once it is open. A
   Space listed without a Profile cannot be compared with the declared one,
   so it is an error. *)
let opened_profiles ~run ~space_id =
  let script = frame ~step:"space.profile" ~args:(obj ["spaceId", `Int space_id]) [
    "  const spaces = await listTaskSpaces();";
    "  if (!Array.isArray(spaces)) throw new Error('task space listing is not an array');";
    "  emit({ok: true, value: spaces.filter(row => row && row.id === args.spaceId).map(row => row.profileId === undefined ? null : row.profileId)});" ] in
  match run ~window_s:read_window_s script with
  | Error failure -> Error (run_failure_message failure)
  | Ok output ->
    let* listed = Result.map_error step_failure_message (answer output) in
    (match listed with
     | `List rows ->
       List.fold_right (fun row profiles ->
         let* profiles = profiles in
         match row with
         | `String profile_id -> Ok (profile_id :: profiles)
         | _ -> Error (Printf.sprintf "ego listed task space %d without its Profile" space_id)) rows (Ok [])
     | _ -> Error "ego did not list task spaces as an array")

(* SDK contract: only claimTaskSpace reclaims a Space whose task ended while
   the operator held it; takeOverTaskSpace on that Space ends the whole
   nodejs process instead of throwing (measured 2026-11-02, ego 0.6.2.5).
   The caller asks only after the operator said to continue in the Space. *)
let claim_space ~run ~space_id =
  let script = frame ~step:"space.claim" ~args:(obj ["spaceId",`Int space_id]) [
    "  const back = await claimTaskSpace(args.spaceId);";
    "  emit({ok: true, value: {spaceId: back.spaceId, name: back.name, ownership: back.ownership}});" ] in
  match run ~window_s:read_window_s script with
  | Error failure -> Error (run_failure_message failure)
  | Ok output ->
    let open Result.Syntax in
    let* claimed = Result.map_error step_failure_message (answer output) in
    match claimed with
    | `Assoc fields when List.sort String.compare (List.map fst fields)=["name";"ownership";"spaceId"] ->
      (match List.assoc_opt "spaceId" fields, List.assoc_opt "name" fields, List.assoc_opt "ownership" fields with
       | Some (`Int id), Some (`String name), Some (`String "agent")
         when id=space_id && String.trim name<>"" -> Ok (id,name)
       | Some (`Int id), Some name, Some ownership ->
         Error (Printf.sprintf "ego returned Space %d with name %s held by %s, not by an agent"
           id (Yojson.Safe.to_string name) (Yojson.Safe.to_string ownership))
       | _ -> Error "ego answered a claimed Space without its identity")
    | _ -> Error "ego answered a claimed Space outside the answer frame"

let asked ?profile_id run ~window_s ~step ~space ~holder ~args body = match run ~window_s (script ?profile_id ~step ~space ~holder ~args body) with
  | Error failure -> Error (Unanswered failure)
  | Ok output -> answer output
(* Every step carries the folder an agent page's downloads are saved in, so
   the step that arms a page's download wait saves there whichever ego
   process runs it. *)
let with_download_root t = function
  | `Assoc fields -> `Assoc (("downloads", str t.downloads.root) :: fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as args -> args
let run_native_script t source =
  match t.run_native source with
  | Error failure -> Error (Unanswered failure)
  | Ok output -> answer output

(* ego's task spaces, read for the bound Space alone. Only a list that
   answered can establish absence; a failed read leaves presence unknown. *)
let space_status_script ~space_id = frame ~step:"space.status" ~args:(obj ["spaceId",`Int space_id]) [
  "  const spaces = await listTaskSpaces();";
  "  emit({ok: true, value: Array.isArray(spaces)";
  "    ? spaces.map(space => space !== null && typeof space === \"object\"";
  "        ? {spaceId: space.id, name: space.name, ownership: space.ownership} : space)";
  "    : spaces});" ]
let presence_of t listed = match listed with
  | Ok value -> Browser_ego_space_observation.inventory ~expected_id:t.space.id ~observed_at:(t.now ()) value
  | Error failure ->
    {Browser_ego_space_observation.space_id=t.space.id;observed_at=t.now ();
     state=Unknown (Transport_unavailable (step_failure_message failure))},None
let space_missing_refused = "the original bound Space is missing from the native inventory; no replacement was opened; this connection ends, and take_over with lane=live and no clientId asks its worker to open the configured Space again, which works only when the worker names the Space rather than its number"
let unknown_presence_message = function
  | Browser_ego_space_observation.Transport_unavailable detail | Invalid_inventory detail -> "Space presence is unknown: " ^ detail
  | Ambiguous_inventory -> "Space presence is unknown: the native inventory lists the original ID more than once"

(* A bound Space that did not open is looked up in ego's list once, within a
   read's window. A list that settles it becomes the connection's presence,
   as space_status keeps it, so a Space ego no longer lists leaves automatic
   selection. A list that does not settle it leaves the earlier presence and
   says why in the answer. The body did not run either way. *)
let settle_open t = function
  | Error (Space_unopened detail) ->
    let listed=match t.run ~window_s:read_window_s (space_status_script ~space_id:t.space.id) with
      | Error failure -> Error (Unanswered failure)
      | Ok output -> answer output in
    let presence,observation=presence_of t listed in
    let keep ()=t.space_presence <- presence; t.space_observation <- observation in
    (match presence.state with
     | Browser_ego_space_observation.Missing -> keep (); Error (Space_unopened space_missing_refused)
     | Present -> keep (); Error (Space_unopened detail)
     | Unknown reason -> Error (Space_unopened (detail ^ "; " ^ unknown_presence_message reason)))
  | (Ok _ | Error (Unanswered _ | Unreadable _ | Refused _ | Failed _)) as answered -> answered
let run_step t ~window_s ~step ~args body =
  asked t.run ~window_s ~step ~space:(`Int t.space.id) ~holder:Agent_holds ~args:(with_download_root t args) body
  |> settle_open t
let run_native_step t ~step ~args body =
  run_native_script t (script ~step ~space:(`Int t.space.id) ~holder:Agent_holds ~args:(with_download_root t args) body)
  |> settle_open t
(* A read has no effect, so however it failed, nothing happened. *)
let ask t ~step ~args body =
  run_step t ~window_s:read_window_s ~step ~args body |> Result.map_error step_failure_message

let open_space ~run ~run_native ~now ~admission ~version ~capture_directory ~downloads =
  let* () = Browser_configuration.validate_admission admission in
  let other_profile ~name ~actual ~declared = Printf.sprintf
    "ego task space %S is in Profile %S, not the declared Profile %S; no replacement or fallback is permitted"
    name actual declared in
  (* ego refuses a profileId for a Space that exists ("taskSpace profileId
     only applies when creating a new task space", ego 0.6.4.31, 2026-12-07):
     given every time, it failed every start of a worker whose Space was
     already there. So ego's listing decides. Only a name ego does not list
     is made, in the declared Profile. A Space of the name that is listed is
     opened by the number it is listed with, once its Profile is the
     declared one: by its name alone, a Space closed since the listing was
     read would be made again in whichever Profile is ego's default, and
     that Space would then hold the name. A Space of the name the operator
     owns is refused here: opening one by its number ends the nodejs process.
     That is also how ego lists a Space an agent made and finished with
     Pages kept: its name stays and its owner is the operator (E7).
     When the listing cannot be read nothing is opened. [listed_id] is the
     number ego must answer. *)
  let* reference,profile_id,listed_id=match admission with
    | Browser_configuration.Profiled_space {name; profile_id} ->
        let* listed = named_spaces ~run ~name |> Result.map_error (fun detail -> Printf.sprintf
          "ego task space %S was not opened: ego's task space listing could not be read (%s), and without it the Space could be made in another Profile"
          name detail) in
        (match listed with
         | [] -> Ok (str name, Some profile_id, None)
         | [space] ->
           (match space.listed_owner with
            | Operator_owner -> Error (Printf.sprintf
                "ego task space %S belongs to the operator, so it is not opened by its name; an installation declares it with operator_space_id so the Keeper can claim it, and a Space a Keeper opens takes another name" name)
            | Agent_owner | Handed_to_operator ->
              if String.equal space.listed_profile profile_id then Ok (`Int space.listed_id, None, Some space.listed_id)
              else Error (other_profile ~name ~actual:space.listed_profile ~declared:profile_id))
         | _ :: _ :: _ -> Error (Printf.sprintf
             "ego lists more than one task space named %S, so the one to open is not known; nothing was opened" name))
    | Agent_space id | Claim_operator_space id -> Ok (`Int id, None, Some id) in
  let* opened = asked ?profile_id run ~window_s:read_window_s ~step:"space.open" ~space:reference ~holder:Either_holds ~args:`Null
      "  emit({ok: true, value: {spaceId: task.spaceId, name: task.name, ownership: task.ownership}});"
    |> Result.map_error step_failure_message in
  (* A space the agent handed to the operator is still the agent's: a
     connection opened while they hold it refuses every step until take_over,
     so a restart during a hand-off does not strand the space. *)
  let* fields=match opened with
    | `Assoc fields when List.sort String.compare (List.map fst fields)=["name";"ownership";"spaceId"] -> Ok fields
    | _ -> Error "ego answered invalid or duplicate Space attachment fields" in
  let* id=Option.to_result ~none:"ego answered a Space without its ID" (List.assoc_opt "spaceId" fields) in
  let* name=Option.to_result ~none:"ego answered a Space without its name" (List.assoc_opt "name" fields) in
  let* bound_space=Browser_lane.ego_space_of_json (obj ["id",id;"name",name]) in
  let* ()=match listed_id with
    | Some id when id<>bound_space.id ->
        Error "ego answered a different Space ID; no replacement or fallback is permitted"
    | Some _ | None -> Ok () in
  let* ()=match admission with
    | Browser_configuration.Profiled_space {name; _} when not (String.equal name bound_space.name) ->
        Error "ego answered a different Space name; no replacement or fallback is permitted"
    | Agent_space _ | Claim_operator_space _ | Profiled_space _ -> Ok () in
  let* () = match admission with
    (* Read back after the open as well: a Space ego just made is in the
       Profile it was asked for only if ego says so. *)
    | Profiled_space {name; profile_id} ->
        let* listed = opened_profiles ~run ~space_id:bound_space.id in
        (match listed with
         | [actual] when String.equal actual profile_id -> Ok ()
         | [actual] -> Error (other_profile ~name ~actual ~declared:profile_id)
         | [] -> Error "ego did not list the opened task space"
         | _ :: _ :: _ -> Error "ego listed the opened task space more than once")
    | Agent_space _ | Claim_operator_space _ -> Ok () in
  let* observation=Browser_ego_space_observation.of_sdk ~expected_id:bound_space.id ~observed_at:(now ()) opened in
  match List.assoc_opt "ownership" fields with
  | Some (`String ownership) ->
    (match space_owner_of_wire ownership with
     | Some (Agent_owner | Handed_to_operator) ->
       let input=Input.create ~space_id:bound_space.id in
       Ok {run; run_native; now; space=bound_space; version; capture_directory; downloads; published = Hashtbl.create 16;
         uploads = Browser_lane.Upload_lease.create_owner ();
         input; finish_state=Active; space_observation=Some observation;
         space_presence={space_id=bound_space.id;observed_at=observation.observed_at;state=Present}; pages=[]; next_tab=0; captures=0}
     | Some Operator_owner | None ->
       Error (Printf.sprintf "ego task space %s belongs to %s, not to an agent" (Yojson.Safe.to_string reference) ownership))
  | _ -> Error "ego answered the task space without its owner"

