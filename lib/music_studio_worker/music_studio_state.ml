module Access = Music_studio_access
module Arrangements = Music_studio_arrangements
module Companion = Music_studio_companion
module Diagnostics = Music_studio_diagnostics
module Laws = Studio_arrangement_laws
module Pages = Music_studio_pages
module Reply = Music_studio_reply
module Shape = Music_studio_shape
module Tools = Music_studio_tools

let ( let* ) = Result.bind

(* A row stays the same as long as its fields do. *)
type shown = { fields : (string * Yojson.Safe.t) list; row : Yojson.Safe.t }

type t = {
  access : Access.t;
  arrangements : Arrangements.t;
  diagnostics : Diagnostics.t;
  companion : Companion.t;
  max_reply_bytes : int;
  now : unit -> float;
  mutable library : shown option;
  mutable unread : shown option;
}

let create ~songs ~max_reply_bytes ~now ~companion =
  { access = Access.create ~beside:songs;
    arrangements = Arrangements.create ~beside:songs ~a_keeper_can_read:(Reply.a_keeper_can_read ~max_reply_bytes)
        ~ask:(Companion.ask companion);
    diagnostics = Diagnostics.create ~songs; companion; max_reply_bytes; now; library = None; unread = None }

(* -- Who comes in. -- *)

let sharing_unknown = Reply.did_not Unavailable "Music Studio sharing information is unavailable"

let let_in who listed ~otherwise = match Laws.enters who listed with
  | Laws.Comes_in -> Ok ()
  | Laws.Stays_out -> Error (Reply.did_not Forbidden otherwise)
  | Laws.Nobody_can_tell -> Error sharing_unknown

let either = function Ok heard | Error heard -> heard

(* -- What is recorded of an arrangement. -- *)

let noted worker what heard =
  let ending = match heard with
    | Reply.Did _ -> Diagnostics.Succeeded
    | Did_not { code = Conflict; message = _ } -> Diagnostics.Conflicted
    | Did_not { code = Forbidden | Invalid | Missing | Unavailable | Named _; message = _ } -> Diagnostics.Rejected
    | Unsure _ | No_word _ -> Diagnostics.Unconfirmed in
  (* The answer does not depend on it. The store tells its own trouble. *)
  (match Diagnostics.record worker.diagnostics ~now:(worker.now ()) (Diagnostics.of_arrangement what ending) with
   | Ok () | Error (_ : string) -> ());
  heard

(* -- Keepers. -- *)

let in_a_song worker keeper project = function
  | Tools.Play question -> Companion.ask worker.companion question
  | Tools.Read_request (request, from) -> Arrangements.source worker.arrangements ~keeper { project; request } from
  | Tools.Hand_in (request, phrase) ->
    noted worker Diagnostics.Propose_arrangement
      (Arrangements.hand_in worker.arrangements ~keeper { project; request } phrase)

let for_a_keeper worker keeper = function
  | Tools.Songs_shared_with_me offset ->
    let songs = Access.songs_of worker.access ~keeper ~offset in
    either (
      let* () = let_in Laws.A_keeper (match songs with Ok _ -> Laws.Shared | Error _ -> Laws.Cannot_read) ~otherwise:"" in
      Ok (match songs with Ok page -> Reply.Did page | Error _ -> sharing_unknown))
  | Tools.In_a_song (project, asked) ->
    either (
      let* () = let_in Laws.A_keeper (Access.listed worker.access ~project ~keeper)
          ~otherwise:"This project is not shared with this Keeper" in
      Ok (in_a_song worker keeper project asked))

let invalid why = Laws.Only_reads, Reply.did_not Invalid why

let called worker arguments = match Lane_addon_call_context.of_json arguments with
  | Error why -> invalid why
  | Ok call ->
    (match List.find_opt (fun (export : Tools.export) -> String.equal export.name call.tool) Tools.exports with
     | None -> invalid "Unknown Music Studio export"
     | Some export ->
       (match Shape.read export.takes "arguments" call.arguments, call.principal with
        | Error why, _ -> invalid why
        | Ok asked, Keeper keeper -> export.does, for_a_keeper worker keeper asked
        | Ok _, (Authenticated_agent _ | Host_actor _ | Operator | Anonymous) ->
          export.does,
          either (Result.map (fun () -> sharing_unknown)
                    (let_in Laws.Somebody_else Laws.Not_shared
                       ~otherwise:"This tool requires a Keeper admitted by the host"))))

(* -- The musician. -- *)

let kept_or trouble = function
  | Ok result -> Reply.Did (Pages.Object result)
  | Error (_ : string) -> Reply.No_word { code = Unavailable; message = trouble }

let share worker project keeper shared =
  let found = if not shared then Ok ()
    else match Companion.ask worker.companion [ "kind", `String "inspect"; "project_id", `String project ] with
      | Reply.Did _ -> Ok ()
      | (Did_not _ | Unsure _ | No_word _) as heard -> Error (Reply.only_asked heard) in
  either (
    let* () = found in
    let result = [ "project_id", Pages.Value (`String project); "keeper", Pages.Value (`String keeper);
                   "enabled", Pages.Value (`Bool shared) ] in
    Ok (kept_or "Could not confirm the change. Read project_keepers before retrying."
          (Result.map (fun () -> result) (Access.set worker.access ~project ~keeper shared))))

let for_the_musician worker = function
  | Tools.Studio question -> Companion.ask worker.companion question
  | Tools.New_request asked ->
    noted worker Diagnostics.Request_arrangement (either (
        let* () = let_in Laws.A_keeper (Access.listed worker.access ~project:asked.project_id ~keeper:asked.keeper)
            ~otherwise:"Share this saved project with the selected Keeper first" in
        Ok (Arrangements.request worker.arrangements asked)))
  | Tools.Look_at_request key -> Arrangements.get worker.arrangements key
  | Tools.Save_phrase key -> noted worker Diagnostics.Apply_arrangement (Arrangements.save worker.arrangements key)
  | Tools.Let_go key -> noted worker Diagnostics.Discard_arrangement (Arrangements.let_go worker.arrangements key)
  | Tools.Requests_of (project, offset) -> Arrangements.list worker.arrangements ~project ~offset
  | Tools.Note_diagnostic entry ->
    kept_or "Could not confirm Music Studio diagnostic"
      (Result.map (fun () -> [ "recorded", Pages.Value (`Bool true) ])
         (Diagnostics.record worker.diagnostics ~now:(worker.now ()) entry))
  | Tools.Diagnostics ->
    kept_or "Music Studio diagnostic history is unavailable"
      (Result.map (fun rows -> [ "rows", Pages.Value (`List rows) ]) (Diagnostics.rows worker.diagnostics))
  | Tools.Keepers_of (project, offset) ->
    (match Access.keepers_of worker.access ~project ~offset with
     | Ok page -> Reply.Did page
     | Error _ -> sharing_unknown)
  | Tools.Share { project; keeper; shared } -> share worker project keeper shared

(* -- What the Lane shows. -- *)

let unavailable = [ "status", `String "unavailable" ]

let steady worker before ~lane ~subject ~title fields = match before with
  | Some shown when Yojson.Safe.equal (`Assoc shown.fields) (`Assoc fields) -> shown
  | Some _ | None ->
    let id = Digestif.SHA256.(to_hex (digest_string (Yojson.Safe.to_string (`Assoc fields)))) in
    { fields; row = Diagnostics.row ~id ~kind:"value" ~lane ~subject ~title ~at:(worker.now ()) fields }

let count worker = match Companion.ask worker.companion [ "kind", `String "count" ] with
  | Reply.Did result -> Option.map (fun total -> [ "total", total ]) (Pages.field "total" result)
  | Did_not _ | Unsure _ | No_word _ -> None

let observation worker =
  let diagnostics = match Diagnostics.rows worker.diagnostics with
    | Ok rows -> worker.unread <- None; rows
    | Error (_ : string) ->
      let shown = steady worker worker.unread ~lane:"music/diagnostics" ~subject:"diagnostic_store"
          ~title:"Studio diagnostic history unavailable" unavailable in
      worker.unread <- Some shown;
      [ shown.row ] in
  let* fields = match count worker, diagnostics with
    | Some fields, _ -> Ok fields
    | None, _ :: _ when Option.is_none worker.unread -> Ok unavailable
    | None, _ -> Error "Music Studio library count is unavailable" in
  let library = steady worker worker.library ~lane:"music/library" ~subject:"library" ~title:"Studio projects" fields in
  worker.library <- Some library;
  Ok (`Assoc [ "rows", `List (library.row :: diagnostics); "coverage", `List [] ])

let answer ?id worker name arguments =
  let arguments = Option.value arguments ~default:(`Assoc []) in
  let tell port (does, heard) = Reply.tell ?id ~max_reply_bytes:worker.max_reply_bytes port does heard in
  if String.equal name Lane_addon_call_context.tool_name then tell Reply.To_a_keeper (called worker arguments)
  else if String.equal name Tools.operator then
    tell Reply.To_the_operator (match Shape.read Tools.action "arguments" arguments with
        | Ok (does, asked) -> does, for_the_musician worker asked
        | Error why -> invalid why)
  else if String.equal name Tools.observe then
    (match Result.bind (Shape.read Tools.observation "arguments" arguments) (fun () -> observation worker) with
     | Ok output -> Reply.observed output
     | Error why -> Reply.refused why)
  else Reply.refused ("the host calls " ^ name ^ " through " ^ Lane_addon_call_context.tool_name)
