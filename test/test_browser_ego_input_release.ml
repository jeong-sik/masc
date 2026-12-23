[@@@warning "-9-40-41-42-26-27-32-33-34-35-37-39-60-66-67-69-70"]
(* Scratch: main's judgement and the extracted one over the same inputs. *)
module Browser_surface = Masc.Browser_surface
module W = struct
  type page = { space_id : int; native : Browser_surface.ego_page }
  type binding = {command_id:string;generation:string;step_index:int;source:page;current:page}
  type completion = {bound : binding; invocation : int}
  type unconfirmed = int
  let same_completion (a:completion) (b:completion) = a = b
  let binding (c:completion) = c.bound
  let matches (_:completion) () = true
end
module Old_release = struct
module Window = W
type unreleased = Receipt_with_dialog | Void_answer | Undeclared_answer | Never_returned
  | Native_window_unconfirmed of Window.unconfirmed | Conflicting_evidence
type resolution = Transient | Permanent
let resolution_to_wire = function Transient -> "transient" | Permanent -> "permanent"
type refusable_gesture = Click | Double_click | Drag_and_drop
type answer = Receipt_without_dialog | Native_window_tail of Window.completion
  | Refused_before_press of resolution | Unreleased of unreleased
type evidence = Receipt_step of int | Window_step of {index:int;completion:Window.completion}
type proof = Released_by_receipts of int list | Completed_by_evidence of evidence list
type settled = No_hold | Released of proof
type unconfirmed =
  | Step_not_released of { index : int; answer : unreleased }
  | Held_by_script_report
type t = Settled of settled | Unconfirmed of unconfirmed
let declared_members = ["popups"; "dialog"]
let popup_members = ["label"; "targetId"]
let popup_required_string_members = ["label"; "targetId"]
let receipt_contract =
  let strings values = `List (List.map (fun value -> `String value) values) in
  `Assoc ["declaredMembers",strings declared_members;"popupMembers",strings popup_members;
    "requiredPopupStringMembers",strings popup_required_string_members]
let distinct_members fields =
  let names = List.map fst fields in
  List.length (List.sort_uniq String.compare names) = List.length names
let nonempty_string_member key fields = match List.assoc_opt key fields with
  | Some (`String text) -> text <> ""
  | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) -> false
let popup_declared = function
  | `Assoc fields ->
    distinct_members fields
    && List.for_all (fun (member, _) -> List.mem member popup_members) fields
    && List.for_all (fun key -> nonempty_string_member key fields) popup_required_string_members
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
let popups_declared fields = match List.assoc_opt "popups" fields with
  | None -> true
  | Some (`List popups) -> List.for_all popup_declared popups
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) -> false
let answer_of_json = function
  | `Assoc fields ->
    if not (distinct_members fields
            && List.for_all (fun (member, _) -> List.mem member declared_members) fields
            && popups_declared fields)
    then Unreleased Undeclared_answer
    else (match List.assoc_opt "dialog" fields with
      | None -> Receipt_without_dialog
      | Some (`Assoc _) -> Unreleased Receipt_with_dialog
      | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) -> Unreleased Undeclared_answer)
  | `Null -> Unreleased Void_answer
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Unreleased Undeclared_answer
let of_unreleased answer = Unreleased answer
let resolution_error_name = "ElementResolutionError"
let resolution_of_wire = function
  | "transient" -> Some Transient
  | "permanent" -> Some Permanent
  | _ -> None
(* The gesture is matched so that only the three refusable gestures can ask. *)
let answer_of_refusal gesture value =
  match gesture with
  | Click | Double_click | Drag_and_drop ->
    match value with
    | `Assoc fields when distinct_members fields && List.length fields = 2 ->
      (match List.assoc_opt "name" fields, List.assoc_opt "kind" fields with
       | Some (`String name), Some (`String kind) when name = resolution_error_name ->
         (match resolution_of_wire kind with
          | Some resolution -> Refused_before_press resolution
          | None -> Unreleased Never_returned)
       | (None | Some _), (None | Some _) -> Unreleased Never_returned)
    | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Unreleased Never_returned
let answer_of_window ~expected completion =
  if Window.matches completion expected then Ok (Native_window_tail completion)
  else Error "native input completion belongs to another invocation"
let window_bindings = function
  | Released_by_receipts _ -> []
  | Completed_by_evidence evidence -> List.filter_map (function
      | Receipt_step _ -> None | Window_step {completion;_} -> Some (Window.binding completion)) evidence
let one_answer_per_step answers =
  let keep_the_stricter kept later = match kept with
    | Unreleased _ -> kept
    | Receipt_without_dialog -> (match later with
        | Receipt_without_dialog | Unreleased _ -> later
        | Native_window_tail _ | Refused_before_press _ -> Unreleased Conflicting_evidence)
    | Native_window_tail original -> (match later with
        | Unreleased _ -> later
        | Receipt_without_dialog | Refused_before_press _ -> Unreleased Conflicting_evidence
        | Native_window_tail next -> if Window.same_completion original next then kept
          else Unreleased Conflicting_evidence)
    | Refused_before_press _ -> (match later with
        | Unreleased _ -> later
        | Refused_before_press _ -> kept
        | Receipt_without_dialog | Native_window_tail _ -> Unreleased Conflicting_evidence) in
  List.fold_left (fun folded (index, answer) ->
    if List.mem_assoc index folded
    then List.map (fun (step, kept) -> if step = index then (step, keep_the_stricter kept answer) else (step, kept)) folded
    else folded @ [index, answer]) [] answers
let judge answers =
  let rec go first_window proven = function
    | [] ->
      (match List.rev proven with
       | [] -> Settled No_hold
       | _ :: _ as evidence ->
         let proof = match first_window with
           | None -> Released_by_receipts (List.filter_map (function
               | Receipt_step index -> Some index | Window_step _ -> None) evidence)
           | Some _ -> Completed_by_evidence evidence in
         Settled (Released proof))
    | (index, Receipt_without_dialog) :: rest -> go first_window (Receipt_step index :: proven) rest
    | (_, Refused_before_press _) :: rest -> go first_window proven rest
    | (index, Native_window_tail completion) :: rest ->
      let binding = Window.binding completion in
      let compatible = match first_window with
        | None -> true
        | Some (first:Window.binding) -> first.command_id=binding.command_id
          && first.generation=binding.generation && first.source=binding.source in
      if binding.step_index<>index || not compatible then
        Unconfirmed (Step_not_released {index;answer=Conflicting_evidence})
      else go (Some binding) (Window_step {index;completion}::proven) rest
    | (index, Unreleased answer) :: _ -> Unconfirmed (Step_not_released {index; answer}) in
  match one_answer_per_step answers with
  | [] -> Settled No_hold
  | _ :: _ as steps -> go None [] steps
let unreleased_description = function
  | Receipt_with_dialog -> "a dialog that cut it short"
  | Void_answer -> "void"
  | Undeclared_answer -> "a value the SDK does not declare"
  | Never_returned -> "nothing"
  | Native_window_unconfirmed _ -> "an unconfirmed native input window"
  | Conflicting_evidence -> "contradictory input-completion evidence"
let describe = function
  | Step_not_released {index; answer} -> Printf.sprintf "step %d answered %s" index (unreleased_description answer)
  | Held_by_script_report -> "the script reports a held input"

end
let generations = ref 0
let fresh_generation () = incr generations; Printf.sprintf "generation-%d" !generations
module Old_input = struct
type scope = Page_scope | Space_scope
type pending = {generation:string;command_id:string;page_label:string;scope:scope}
type readiness = Command_settled | Release_uncertain of pending
type status = Ready of readiness | Uncertain of pending
type state = Available of readiness | Pending of {pending:pending;previous:readiness}
type t = {space_id:int;mutable state:state;mutable running_command:string option}
open Result.Syntax
let create ~space_id = {space_id;state=Available Command_settled;running_command=None}
let status t = match t.state with Available ready -> Ready ready | Pending {pending;_} -> Uncertain pending
let within_command t ~command_id work =
  match t.running_command with
  | Some _ -> Error "another command is running on this Ego connection"
  | None ->
    t.running_command <- Some command_id;
    Fun.protect ~finally:(fun () -> t.running_command <- None) (fun () -> Ok (work ()))
let begin_holding t ~scope ~page_label =
  match t.running_command with
  | None -> Error "input requires its original command scope"
  | Some command_id ->
    let previous=match t.state with
      | Available ready -> ready
      | Pending {pending;_} -> Release_uncertain pending in
    let generation=fresh_generation () in
    let pending={generation;command_id;page_label;scope} in
    t.state <- Pending {pending;previous};
    Ok pending
let command_settled t ~generation proof = match t.state with
  | Pending {pending;_} when pending.generation=generation ->
    let* () =
      if List.for_all (fun (binding:W.binding) ->
          binding.command_id=pending.command_id && binding.generation=pending.generation
          && binding.source.space_id=t.space_id
          && binding.source.native.label=Some pending.page_label
          && (match pending.scope with Page_scope -> binding.current=binding.source | Space_scope -> true))
          (Old_release.window_bindings proof)
      then Ok () else Error "native input-window proof does not match the pending command/Space/source" in
    t.state <- Available Command_settled; Ok ()
  | Available _ | Pending _ -> Error "the pending input generation changed; settlement was not applied"
let not_started t ~generation = match t.state with
  | Pending {pending;previous} when pending.generation=generation -> t.state <- Available previous; Ok ()
  | Available _ | Pending _ -> Error "the pending input generation changed; rollback was not applied"
let readiness_wire t = match t.state with
  | Available Command_settled -> "command_settled"
  | Available (Release_uncertain _) | Pending _ -> "release_uncertain"

end
let old_final input_released answers entered =
  let judged = Old_release.judge (answers @ Option.to_list entered) in
    match input_released,judged with
      | true,Old_release.Settled _ -> Ok judged
      | true,Old_release.Unconfirmed reason -> Error reason
      | false,Old_release.Unconfirmed _ -> Ok judged
      | false,Old_release.Settled _ ->
        (* The script marks a holding step held before calling it. A step the SDK refused
           before its press never clears that mark, so the mark says nothing the judge lacks. *)
        (match entered with
         | Some (_,Old_release.Refused_before_press _) -> Ok judged
         | Some (_,(Old_release.Receipt_without_dialog | Old_release.Native_window_tail _ | Old_release.Unreleased _)) | None ->
           Ok (Old_release.Unconfirmed Old_release.Held_by_script_report))

module L = Browser_input_laws
module O = Old_release
module I = Old_input
module R = Masc.Browser_ego_release

let page_of (page:W.page) = {L.space=page.space_id;label=page.native.label;target=page.native.target_id;
  opened=(match page.native.opened_by with
    | Browser_surface.Agent_created -> L.By_agent | Unknown_origin -> Origin_unknown)}
let binding_of c = let b = W.binding c in
  {L.of_command=b.command_id;of_generation=b.generation;at_step=b.step_index;
   source=page_of b.source;current=page_of b.current}

(* ---- old words into new ones ---- *)
let unreleased = function
  | O.Receipt_with_dialog -> L.Receipt_with_dialog | Void_answer -> Void_answer
  | Undeclared_answer -> Undeclared_answer | Never_returned -> Never_returned
  | Native_window_unconfirmed why -> Native_window_unconfirmed why | Conflicting_evidence -> Conflicting_evidence
let resolution = function O.Transient -> L.Transient | Permanent -> Permanent
let answer = function
  | O.Receipt_without_dialog -> L.Receipt_without_dialog | Native_window_tail c -> Native_window_tail c
  | Refused_before_press r -> Refused_before_press (resolution r) | Unreleased why -> Unreleased (unreleased why)
let answers l = List.map (fun (i, a) -> i, answer a) l
let evidence = function
  | O.Receipt_step i -> L.Receipt_step i
  | Window_step {index;completion} ->
    if index <> (W.binding completion).step_index then failwith "a window outside its step"; Window_step completion
let settled = function
  | O.No_hold -> L.No_hold | Released (Released_by_receipts l) -> Released (Released_by_receipts l)
  | Released (Completed_by_evidence l) -> Released (Completed_by_evidence (List.map evidence l))
let unconfirmed = function
  | O.Step_not_released {index;answer} -> L.Step_not_released {index;answer=unreleased answer}
  | Held_by_script_report -> Held_by_script_report
let verdict = function O.Settled s -> L.Settled (settled s) | Unconfirmed why -> Unconfirmed (unconfirmed why)
let report = function Ok judged -> L.Agreed (verdict judged) | Error why -> L.Contradicted (unconfirmed why)
let scope = function I.Page_scope -> L.Page_scope | Space_scope -> Space_scope
let pending (p:I.pending) = {L.generation=p.generation;command_id=p.command_id;page_label=p.page_label;scope=scope p.scope}
let readiness = function I.Command_settled -> L.Command_settled | Release_uncertain p -> Release_uncertain (pending p)
let state = function
  | I.Available r -> L.Available (readiness r) | Pending {pending=p;previous} -> Pending (pending p, readiness previous)

let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let finish names =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare
  |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) names;
  Hashtbl.reset seen
let same what old_ new_ = count "COMPARED"; if old_ <> new_ then Alcotest.failf "different answer: %s" what

let page space label target opened = {W.space_id=space;native={Browser_surface.label;target_id=target;opened_by=opened}}
let home = page 7 (Some "p1") "t1" Browser_surface.Agent_created
let popup = page 7 (Some "p2") "t2" Browser_surface.Unknown_origin
let window ?(command="c1") ?(generation="g1") ?(source=home) ?(current=home) ?(invocation=1) step =
  {W.bound={command_id=command;generation;step_index=step;source;current};invocation}

(* Every answer one step can give, and windows that differ in one fact each. *)
let some_answers step =
  [ O.Receipt_without_dialog; Refused_before_press Transient; Refused_before_press Permanent;
    Unreleased Receipt_with_dialog; Unreleased Void_answer; Unreleased Undeclared_answer;
    Unreleased Never_returned; Unreleased (Native_window_unconfirmed 3); Unreleased Conflicting_evidence;
    Native_window_tail (window step); Native_window_tail (window ~invocation:2 step);
    Native_window_tail (window (step + 1)); Native_window_tail (window ~command:"c2" step);
    Native_window_tail (window ~generation:"g2" step); Native_window_tail (window ~source:popup step);
    Native_window_tail (window ~current:popup step) ]
let steps = List.concat_map (fun i -> List.map (fun a -> i, a) (some_answers i)) [0; 1; 2]

let judge_name = function
  | O.Settled No_hold -> "nothing was held" | Settled (Released (Released_by_receipts _)) -> "released by receipts"
  | Settled (Released (Completed_by_evidence _)) -> "completed by windows"
  | Unconfirmed (Step_not_released {answer=Conflicting_evidence;_}) -> "conflicting evidence"
  | Unconfirmed (Step_not_released _) -> "a step in doubt" | Unconfirmed Held_by_script_report -> "held by report"
let ask_judge l =
  let old_ = O.judge l in
  count ("judge: " ^ judge_name old_);
  same "judge" (verdict old_) (L.judge W.same_completion binding_of (answers l))
let judged_alike () =
  ask_judge [];
  List.iter (fun a -> ask_judge [a];
    List.iter (fun b -> ask_judge [a; b];
      List.iter (fun c -> ask_judge [a; b; c]) steps) steps) steps;
  let luck = Random.State.make [| 20261223 |] in
  let all = Array.of_list steps in
  for _ = 1 to 200_000 do
    ask_judge (List.init (4 + Random.State.int luck 4) (fun _ -> all.(Random.State.int luck (Array.length all))))
  done;
  finish ["judge: nothing was held"; "judge: released by receipts"; "judge: completed by windows";
    "judge: conflicting evidence"; "judge: a step in doubt"]

let heard_alike () =
  let ask says l entered =
    let old_ = old_final says l entered in
    count (match old_ with Error _ -> "report: contradicted" | Ok judged -> "report: " ^ judge_name judged);
    same "report" (report old_)
      (L.heard W.same_completion binding_of says (answers l) (Option.map (fun (i, a) -> i, answer a) entered)) in
  let entered = None :: List.map Option.some steps in
  List.iter (fun says -> List.iter (fun last ->
    ask says [] last;
    List.iter (fun a -> ask says [a] last; List.iter (fun b -> ask says [a; b] last) steps) steps) entered)
    [true; false];
  finish ["report: contradicted"; "report: held by report"; "report: released by receipts";
    "report: completed by windows"; "report: nothing was held"; "report: a step in doubt"]

(* ---- the SDK's JSON, through the real module ---- *)
let shape_old a = match answer a with
  | L.Receipt_without_dialog -> "clean" | Native_window_tail _ -> "window"
  | Refused_before_press Transient -> "refused transient" | Refused_before_press Permanent -> "refused permanent"
  | Unreleased Receipt_with_dialog -> "dialog" | Unreleased Void_answer -> "void"
  | Unreleased Undeclared_answer -> "undeclared" | Unreleased Never_returned -> "never"
  | Unreleased (Native_window_unconfirmed _) -> "window in doubt" | Unreleased Conflicting_evidence -> "conflict"
let shape_new (a:R.answer) = match a with
  | R.Receipt_without_dialog -> "clean" | Native_window_tail _ -> "window"
  | Refused_before_press Transient -> "refused transient" | Refused_before_press Permanent -> "refused permanent"
  | Unreleased Receipt_with_dialog -> "dialog" | Unreleased Void_answer -> "void"
  | Unreleased Undeclared_answer -> "undeclared" | Unreleased Never_returned -> "never"
  | Unreleased (Native_window_unconfirmed _) -> "window in doubt" | Unreleased Conflicting_evidence -> "conflict"
let read_alike () =
  let leaves : Yojson.Safe.t list = [`Null; `Bool true; `Int 1; `Intlit "9"; `Float 0.5; `String ""; `String "x"; `List [];
    `String "ElementResolutionError"; `String "transient"; `String "permanent"] in
  let popup l t = `Assoc ["label", l; "targetId", t] in
  let values = leaves @ [`Assoc []; `Assoc ["type", `String "alert"]; `List [popup (`String "p2") (`String "t")];
    `List [popup `Null (`String "t")]; `List [popup (`String "") (`String "t")]; `List [`Assoc ["label", `String "p"]];
    `List [`Assoc ["label", `String "p"; "targetId", `String "t"; "extra", `Null]]; `List [`Null];
    `List [`Assoc ["label", `String "p"; "label", `String "p"; "targetId", `String "t"]]] in
  let keys = ["popups"; "dialog"; "name"; "kind"; "message"] in
  let fields = List.concat_map (fun k -> List.map (fun v -> k, v) values) keys in
  let ask json =
    let old_ = shape_old (O.answer_of_json json) in
    count ("receipt: " ^ old_); same "receipt" old_ (shape_new (R.answer_of_json json));
    List.iter (fun (o, n) ->
      let old_ = shape_old (O.answer_of_refusal o json) in
      count ("thrown: " ^ old_); same "thrown" old_ (shape_new (R.answer_of_error (Some n) json)))
      [O.Click, R.Click; Double_click, R.Double_click; Drag_and_drop, R.Drag_and_drop];
    same "thrown by another step" "never" (shape_new (R.answer_of_error None json)) in
  List.iter ask values;
  List.iter (fun a -> ask (`Assoc [a]); List.iter (fun b -> ask (`Assoc [a; b])) fields) fields;
  List.iter (fun extra -> ask (`Assoc ["name", `String "ElementResolutionError"; "kind", `String "permanent"; extra])) fields;
  finish ["receipt: clean"; "receipt: dialog"; "receipt: void"; "receipt: undeclared";
    "thrown: refused transient"; "thrown: refused permanent"; "thrown: never"]

(* ---- a connection over many commands ---- *)
let connections_alike () =
  let luck = Random.State.make [| 4711 |] in
  let pick l = List.nth l (Random.State.int luck (List.length l)) in
  for _ = 1 to 20_000 do
    let old_ = I.create ~space_id:7 in
    let new_ = ref L.at_first in
    let issued = ref [] in
    let look what =
      same (what ^ ": state") (state old_.state) !new_;
      same (what ^ ": words") (I.readiness_wire old_) (if L.says_settled !new_ then "command_settled" else "release_uncertain") in
    for step = 1 to 1 + Random.State.int luck 12 do
      if !issued = [] || Random.State.int luck 3 = 0 then begin
        let command_id = pick ["c1"; "c2"] in
        let begun = I.within_command old_ ~command_id (fun () ->
          I.begin_holding old_ ~scope:(pick [I.Page_scope; Space_scope]) ~page_label:(pick ["p1"; "p1"; "p2"])) in
        (match begun with
         | Ok (Ok p) -> issued := p :: !issued; new_ := L.begin_holding !new_ (pending p); count "a command begins"
         | Ok (Error e) | Error e -> Alcotest.fail e);
        look "begin"
      end else begin
        let p : I.pending = if Random.State.int luck 4 = 0 then pick !issued else List.hd !issued in
        let own = if Random.State.int luck 5 = 0 then pick !issued else p in
        let source = pick [home; home; home; popup; page 8 (Some "p1") "t1" Browser_surface.Agent_created;
          page 7 None "t1" Browser_surface.Agent_created] in
        let current = pick [source; source; popup; page 7 (Some "p1") "t9" Browser_surface.Agent_created;
          page 7 (Some "p1") "t1" Browser_surface.Unknown_origin] in
        let command = if Random.State.int luck 8 = 0 then "c3" else own.command_id in
        let tail i = O.Native_window_tail (window ~command ~generation:own.generation ~source ~current i) in
        let l = pick [ [0, O.Receipt_without_dialog]; [0, tail 0]; [0, O.Receipt_without_dialog; 1, tail 1];
          [0, tail 0; 1, tail 1]; [0, O.Refused_before_press Transient]; [];
          [0, O.Unreleased Never_returned]; [0, tail 0; 1, O.Unreleased Receipt_with_dialog] ] in
        match O.judge l, L.judge W.same_completion binding_of (answers l) with
        | O.Settled how, L.Settled new_how ->
          let was = old_.state in
          let old_answer = (match how with
            | O.No_hold -> I.not_started old_ ~generation:p.generation
            | Released proof -> I.command_settled old_ ~generation:p.generation proof) in
          let new_answer = L.settle binding_of 7 !new_ p.generation new_how in
          let name = (match new_answer with L.Now next -> new_ := next; "settled" | Another_input -> "another input"
            | Not_its_evidence -> "not its evidence") in
          count ("settle: " ^ name ^ (match how with O.No_hold -> ", nothing held"
            | Released (Released_by_receipts _) -> ", receipts" | Released (Completed_by_evidence _) -> ", windows"));
          same "settle: accepted" (Result.is_ok old_answer) (name = "settled");
          same "settle: which refusal" (match old_answer with
            | Ok () -> "settled"
            | Error "native input-window proof does not match the pending command/Space/source" -> "not its evidence"
            | Error _ -> "another input") name;
          look "settle"
        | O.Unconfirmed why, L.Unconfirmed new_why ->
          count "left in doubt"; same "doubt" (unconfirmed why) new_why; look "doubt"
        | _ -> Alcotest.fail "the two judge differently"
      end
    done
  done;
  finish ["settle: settled, windows"; "settle: settled, receipts"; "settle: settled, nothing held";
    "settle: not its evidence, windows"; "settle: another input, windows"; "settle: another input, nothing held"; "left in doubt"]

let () = Alcotest.run "browser input, old and new" ["compared", [
  Alcotest.test_case "what the answers come to" `Quick judged_alike;
  Alcotest.test_case "what a script's report comes to" `Quick heard_alike;
  Alcotest.test_case "how the SDK's JSON is read" `Quick read_alike;
  Alcotest.test_case "a connection over many commands" `Quick connections_alike ]]
