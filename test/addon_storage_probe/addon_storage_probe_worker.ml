(* An operator's act queues one inspection or copy. The worker asks the host
   to read the file from a granted folder; for a copy it then asks the host
   to add those bytes to the destination. The next observation reports the
   last result. It is the shape addons/shared-folders/server.py had. *)

let ( let* ) = Result.bind
let text = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]

type request =
  | Read of { request_id : string; storage : string; name : string }
  | Add of { request_id : string; storage : string; name : string; content_base64 : string }

let request_id = function Read r -> r.request_id | Add r -> r.request_id
let kind = function Read _ -> "storage_read" | Add _ -> "storage_add"

let request_json = function
  | Read r ->
    `Assoc [ "kind", `String "storage_read"; "request_id", `String r.request_id;
             "storage", `String r.storage; "name", `String r.name ]
  | Add r ->
    `Assoc [ "kind", `String "storage_add"; "request_id", `String r.request_id;
             "storage", `String r.storage; "name", `String r.name;
             "content_base64", `String r.content_base64 ]

type target = { storage : string; name : string }

type t = {
  mutable pending : request option;
  mutable target : target option;
  mutable subject : string;
  mutable latest : Yojson.Safe.t option;
  (* The host can run the next act before it observes; a finished transfer
     stays until an observation has returned it. *)
  mutable unobserved : bool;
}

let output t = (match t.latest with Some row -> [ row ] | None -> []), []

let record t ~stage ~status fields =
  let* id = Addon_worker.stable_id [ t.subject; stage; status ] in
  t.latest <- Some (`Assoc [
    "id", `String id; "lane_id", `String "storage/transfers"; "kind", `String "event";
    "title", `String (stage ^ " · " ^ status); "observed_at", `Float (Unix.gettimeofday ());
    "subject_id", `String t.subject; "actor", `Null; "clock", `Null;
    "fields", `Assoc (("request_id", `String t.subject) :: ("stage", `String stage)
                      :: ("status", `String status) :: fields);
    "evidence", `List []; "related_ids", `List [] ]);
  Ok ()

let string_field fields key = match List.assoc_opt key fields with
  | Some (`String value) -> Some value
  | Some _ | None -> None

let folder value =
  match value with
  | Some name when name <> "." && name <> ".." && name <> ""
                   && String.for_all (function 'a' .. 'z' | '0' .. '9' | '.' | '_' | '-' -> true | _ -> false) name ->
    Ok name
  | Some _ | None -> Error "Choose a registered folder name."

let leaf value =
  match value with
  | Some name when String.trim name <> "" && name <> "." && name <> ".."
                   && String.for_all (fun c -> c <> '/' && c <> '\\' && Char.code c >= 0x20 && Char.code c <> 0x7f) name ->
    Ok name
  | Some _ | None -> Error "Use one file name in the registered folder."

let act t _context ~request_id action : (Addon_worker.answer, string) result =
  let rows, coverage = output t in
  let refuse reason =
    Ok { Addon_worker.status = Lane_action_wire.Package_failed_before_effect;
         result = `Assoc [ "reason", `String reason ]; rows; coverage } in
  if Option.is_some t.pending || t.unobserved then refuse "Wait for the outstanding transfer."
  else
    let queued =
      let* stage, target = match string_field action "kind" with
        | Some "inspect" -> Ok ("inspect", None)
        | Some "copy" ->
          let* storage = folder (string_field action "destination") in
          let* name = leaf (string_field action "new_name") in
          Ok ("copy", Some { storage; name })
        | Some _ | None -> Error "Expected inspect or copy." in
      let* storage = folder (string_field action "source") in
      let* name = leaf (string_field action "name") in
      Ok (stage, target, Read { request_id; storage; name }) in
    match queued with
    | Error reason -> refuse reason
    | Ok (stage, target, read) ->
      t.pending <- Some read; t.target <- target; t.subject <- request_id;
      let* () = record t ~stage ~status:"queued" [] in
      let rows, coverage = output t in
      Ok { Addon_worker.status = Lane_action_wire.Package_confirmed; result = `Assoc [ "queued", `Bool true ];
           rows; coverage }

(* The bytes the host read, when they are what it says they are. *)
let read_bytes result =
  match string_field result "content_base64", List.assoc_opt "bytes" result,
        string_field result "sha256" with
  | Some encoded, Some (`Int size), Some sha256 ->
    (match Base64.decode encoded with
     | Ok raw when String.length raw = size && Digestif.SHA256.(to_hex (digest_string raw)) = sha256 ->
       Some encoded
     | Ok _ | Error _ -> None)
  | (Some _ | None), _, _ -> None

let deliver t ~request_id:delivered result =
  match t.pending with
  | Some pending when String.equal (request_id pending) delivered ->
    let stage = kind pending in
    let* status = Option.to_result ~none:"result.status must be a string" (string_field result "status") in
    t.pending <- None;
    let target = t.target in
    t.target <- None;
    let copied = match status, pending, target with
      | "ok", Read _, Some target ->
        (match read_bytes result with
         | Some content_base64 -> Ok (Some (target, content_base64))
         | None -> Error "invalid_content")
      | "ok", Read _, None -> (match read_bytes result with Some _ -> Ok None | None -> Error "invalid_content")
      | _, (Read _ | Add _), _ -> Ok None in
    (match copied with
     | Ok (Some (target, content_base64)) ->
       let* add_id = Addon_worker.stable_id [ t.subject; "add" ] in
       t.pending <- Some (Add { request_id = add_id; storage = target.storage; name = target.name; content_base64 });
       let* () = record t ~stage:"storage_add" ~status:"queued" [] in
       Ok true
     | Ok None | Error _ ->
       let status = match copied with Error reason -> reason | Ok _ -> status in
       let fields = if status = "ok" then
           List.filter (fun (key, _) -> key = "bytes" || key = "sha256") result else [] in
       let* () = record t ~stage ~status fields in
       t.unobserved <- true;
       Ok true)
  | Some _ | None -> Ok false

let operation kind title extra =
  `Assoc [ "title", `String title; "type", `String "object"; "additionalProperties", `Bool false;
           "properties", `Assoc ([ "kind", `Assoc [ "type", `String "string"; "const", `String kind ];
                                   "source", text; "name", text ] @ List.map (fun key -> key, text) extra);
           "required", `List (List.map (fun key -> `String key) ([ "kind"; "source"; "name" ] @ extra)) ]

let () =
  let t = { pending = None; target = None; subject = ""; latest = None; unobserved = false } in
  let observe _context ~binding:_ _sources =
    t.unobserved <- false;
    let rows, coverage = output t in
    Ok (`Assoc [ "rows", `List rows; "coverage", `List coverage ]) in
  let server =
    Addon_worker.acting_server ~name:"addon-storage-probe" ~version:"0.1.0"
      ~description:"Last transfer status and digest, without file contents."
      ~host_requests:{ listing = (fun () -> Option.to_list (Option.map request_json t.pending));
                       deliver = deliver t }
      observe
      { tool = "lane_act";
        description = "Queue one inspection or copy. The next observation reports the result.";
        input_schema = `Assoc [ "type", `String "object"; "oneOf", `List [
          operation "inspect" "Read a file and show its digest" [];
          operation "copy" "Copy a file to a new name" [ "destination"; "new_name" ] ] ];
        act = act t } in
  Eio_main.run (fun env ->
    Addon_worker.run server ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
