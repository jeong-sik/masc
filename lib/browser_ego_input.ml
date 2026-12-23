module Laws = Browser_input_laws
type scope = Laws.reach = Page_scope | Space_scope
type pending = Laws.pending = {generation:string;command_id:string;page_label:string;scope:scope}
type readiness = Laws.readiness = Command_settled | Release_uncertain of pending
type status = Ready of readiness | Uncertain of pending
type t = {space_id:int;mutable state:Laws.state;mutable running_command:string option}
let create ~space_id = {space_id;state=Laws.at_first;running_command=None}
let status t = match t.state with Laws.Available ready -> Ready ready | Pending (pending,_) -> Uncertain pending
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
    let generation=Uuidm.(to_string (v4_gen (Random.State.make_self_init ()) ())) in
    let pending={generation;command_id;page_label;scope} in
    t.state <- Laws.begin_holding t.state pending;
    Ok pending
let settle t ~generation how =
  match Laws.settle Browser_ego_release.binding_of t.space_id t.state generation how with
  | Laws.Now next -> t.state <- next; Ok ()
  | Another_input -> Error "the pending input generation changed; nothing was settled"
  | Not_its_evidence -> Error "native input-window proof does not match the pending command/Space/source"
let not_started t ~generation = settle t ~generation Browser_ego_release.No_hold
let readiness_wire t = if Laws.says_settled t.state then "command_settled" else "release_uncertain"
