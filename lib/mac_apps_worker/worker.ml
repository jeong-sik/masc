open Mac_apps.Mac_port
open Result.Syntax
module S = Mcp_protocol.Mcp_types
module Shape = Argument_shape
module Context = Lane_addon_call_context

type limits = { picture : View.limits; longest_run : float; max_reply_bytes : int }

let only_on_macos = "This add-on works on macOS only."
let observe = "lane_observe"

let binding =
  let open Shape in
  let sources = need "sources" nothing_in_it in
  closed (let+ () = need "binding" (closed sources) and+ () = sources in ())

let tools =
  let tool ?output_schema ?only_looks name says input_schema : S.tool =
    { name; description = Some says; input_schema; output_schema; title = None; icon = None; execution = None;
      annotations = Option.map (fun only_looks : S.tool_annotations ->
          { title = None; read_only_hint = Some only_looks; destructive_hint = Some (not only_looks);
            idempotent_hint = None; open_world_hint = None }) only_looks } in
  tool observe "Whether macOS lets masc see and use apps." (Shape.schema binding) ~only_looks:true
    ~output_schema:Addon_worker.output_schema
  :: tool Context.tool_name "Use a tool for the principal that the host has admitted." Context.input_schema
  :: tool Context.effects_tool "What a call does to the last observation." Context.effects_input_schema ~only_looks:true
  :: tool Context.explain_tool "What a call stands for, for whoever approves it." Context.explain_input_schema
    ~only_looks:true
  :: List.map (fun { Tools.name; says; takes; only_looks } -> tool name says (Shape.schema takes) ~only_looks) Tools.all

module Make (Mac : S) = struct
  module Looks_of = Looks.Make (Mac)
  module Run_of = Run.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Eye_of = Eye.Make (Mac)
  module Session_of = Session.Make (Mac)
  module Active_of = Active.Make (Mac)
  module Explained_of = Explained.Make (Mac)

  type t = {
    on_macos : bool;
    limits : limits;
    shared : Looks.shared;
    eye : Eye_of.t;
    turns : Session_of.turns;
    desks : (string, Desk_of.t) Hashtbl.t;
    lock : Mutex.t;
  }

  let create limits clock =
    { on_macos = Mac.start (); limits;
      shared = { limits = limits.picture; clock; pages = Pages.create (); ending = Ending.create ();
                 active = Active.create () };
      eye = Eye_of.create ();
      turns = Session_of.turns (); desks = Hashtbl.create 8; lock = Mutex.create () }

  let until_told worker = Active.until_told worker.shared.active
  let look_after worker = Session_of.look_after worker.shared worker.turns
  let until_a_run worker = Session_of.until_a_run worker.turns
  let look_at_their_hands worker = Session_of.look_at_their_hands worker.shared worker.turns

  let stop worker =
    let give_the_keyboards_back = Session_of.keyboards_to_give_back worker.shared worker.turns in
    Ending.now worker.shared.ending;
    Active_of.leave_all worker.shared.active;
    (* This asks their apps, and masc waits no longer than for one that is busy. *)
    give_the_keyboards_back ()

  let desk worker keeper =
    Mutex.protect worker.lock (fun () -> match Hashtbl.find_opt worker.desks keeper with
        | Some desk -> desk
        | None ->
          let desk = Desk_of.create () in
          Hashtbl.replace worker.desks keeper desk;
          desk)

  let wrong why = Answer.Wrong why
  let may allowed = if allowed then Ok () else Error (Answer.Unable (String.concat "\n" (Looks_of.permissions ())))

  let look worker desk at part =
    let* () = may (Mac.may_control () || Mac.may_record ()) in
    Result.map_error wrong (
      let* window, named = match at with
        | Tools.Number number ->
          Result.map (fun window -> window, ("window", `Int number)) (Looks_of.the_window ~number)
        | Of_app app -> Result.map (fun window -> window, ("app", `String app)) (Looks_of.window_of_app app) in
      let+ parts = match part with
        | Tools.All -> Ok (Looks_of.window worker.shared worker.eye desk window)
        | Region region -> Looks_of.region worker.shared worker.eye desk window region
        | Menu path -> Looks_of.menu window path
        | Element { number; from } ->
          let read_on next =
            Printf.sprintf "%s %s" Tools.look_name
              (Yojson.Safe.to_string (`Assoc [ named; "element", `Int number; "from", `Int next ])) in
          Looks_of.element worker.shared worker.eye desk window number ~from ~read_on in
      Answer.only parts)

  (* Where a run begins, unless it opens its window itself. *)
  let first_window = function
    | None -> Ok None
    | Some number -> Result.map Option.some (Looks_of.the_window ~number)

  let run worker desk ~window ~front steps =
    let* () = may (Mac.may_control ()) in
    Result.map_error wrong (
      let* window = first_window window in
      Run_of.start worker.shared worker.eye desk worker.turns ~front ~longest:worker.limits.longest_run window steps)

  (* The desk of the Keeper, its arguments as it sent them, and what it wants with them. *)
  let read worker arguments =
    let* call = Result.map_error wrong (Context.of_json arguments) in
    let* tool =
      Option.to_result (List.find_opt (fun (tool : Tools.t) -> String.equal tool.name call.tool) Tools.all)
        ~none:(wrong ("there is no tool " ^ call.tool)) in
    let* keeper = match call.principal with
      | Keeper keeper -> Ok keeper
      | Authenticated_agent _ | Host_actor _ | Operator | Anonymous -> Error (wrong "only a Keeper can use this tool") in
    let* asked = Result.map_error wrong (Shape.read tool.takes "arguments" call.arguments) in
    if worker.on_macos then Ok (desk worker keeper, call.arguments, asked) else Error (Answer.Unable only_on_macos)

  let called worker arguments =
    let* desk, _, asked = read worker arguments in
    let windows = Mac.windows ~on_screen_only:false in
    Desk_of.keep desk windows;
    Pages.keep worker.shared.pages windows;
    Eye_of.keep worker.eye windows;
    match asked with
    | Tools.Windows app -> Ok (Answer.only (Looks_of.overview worker.shared ~app))
    | Look { at; part } -> look worker desk at part
    | Run { window; front; steps } -> run worker desk ~window ~front steps

  (* The host waits for this answer before it takes another call, so no app is asked here. *)
  let explained worker arguments =
    let* desk, arguments, asked = read worker arguments in
    match asked with
    | Tools.Windows _ | Look _ -> Ok { Context.in_words = arguments; window = None }
    | Run { window; front = _; steps } ->
      let* () = may (Mac.may_control ()) in
      Result.map_error wrong (
        let* window = first_window window in
        Explained_of.run desk window steps arguments)

  (* -- For the dashboard. -- *)

  let state worker =
    let allowed it = if it then "허용됨" else "허용 안 됨" in
    if not worker.on_macos then [ "control", "맥이 아님"; "record", "맥이 아님"; "holder", "없음" ]
    else
      [ "control", allowed (Mac.may_control ()); "record", allowed (Mac.may_record ());
        "holder", Option.value (Mac.holder ()) ~default:"알 수 없음" ]

  let observation worker : Yojson.Safe.t =
    let id = "permissions" in
    let row = `Assoc [
        "id", `String id; "kind", `String "value"; "lane_id", `String "mac/permissions"; "title", `String "macOS 권한";
        "subject_id", `String id; "observed_at", `Float (Unix.gettimeofday ()); "clock", `Null; "actor", `Null;
        "fields", `Assoc (List.map (fun (name, value) -> name, `String value) (state worker));
        "evidence", `List []; "related_ids", `List [] ] in
    `Assoc [ "rows", `List [ row ]; "coverage", `List [] ]

  let observed : (Yojson.Safe.t, string) result -> S.tool_result = function
    | Ok output -> { content = []; is_error = Some false; structured_content = Some output; _meta = None }
    | Error why -> Lane_worker_reply.text ~is_error:true why

  let answer ?id worker name arguments =
    let arguments = Option.value arguments ~default:(`Assoc []) in
    if String.equal name Context.tool_name then
      Answer.result ?id ~max_reply_bytes:worker.limits.max_reply_bytes (called worker arguments)
    else if String.equal name Context.explain_tool then
      (match explained worker arguments with
       | Ok explained -> observed (Ok (Context.explained_to_json explained))
       | Error refusal -> Answer.result ?id ~max_reply_bytes:worker.limits.max_reply_bytes (Error refusal))
    else if String.equal name Context.effects_tool then
      (* The observation tells of permissions, and no tool changes one. *)
      observed (Ok (Context.effects_to_json (List.map (fun (tool : Tools.t) -> tool.name, Context.Reads_only) Tools.all)))
    else if String.equal name observe then
      observed (Result.map (fun () -> observation worker) (Shape.read binding "arguments" arguments))
    else observed (Error (Printf.sprintf "the host calls %s through %s" name Context.tool_name))
end
