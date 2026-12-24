module Laws = Kept_request_laws
module Reply = Candle_appraiser_worker_reply
module Request = Candle_appraiser_worker_request
module Store = Candle_appraiser_worker_store
module Tools = Candle_appraiser_worker_tools
module Ids = Map.Make (String)

(* [Lost]: why the worker cannot tell what was asked. It lasts until the worker
   is started again. *)
type known = Known of Store.held Ids.t | Lost of string
type t = { store : Store.t; max_reply_bytes : int; now : unit -> float; mutable known : known }

let ( let* ) = Result.bind

(* -- One request. -- *)

(* The judgment of a request that no page can carry. The host's own words for
   it, so the server reads it as it reads any other. *)
let too_large = `Assoc [ "status", `String "input_refused"; "kind", `String "request_body_refused" ]

let told id judgment = Lane_worker_reply.bytes (Reply.finished id judgment)

let why_not worker = function
  | Laws.Only_the_operator_asks -> "only the server may ask for an appraisal"
  | Laws.Another_input -> "this request_id already belongs to another input"
  | Laws.Nobody_asked -> "nobody asked for this appraisal"
  | Laws.Another_judgment -> "this request already has another judgment"
  | Laws.Too_large_to_tell -> Printf.sprintf "the judgment does not fit a reply of %d bytes" worker.max_reply_bytes
  | Laws.Cannot_tell ->
    "the worker cannot tell what was asked until it is started again: "
    ^ (match worker.known with Lost problem -> problem | Known _ -> "it does not know its records")

let call worker id asked =
  let seen = match worker.known with
    | Known kept -> Laws.Sees (Ids.find_opt id kept)
    | Lost _ -> Laws.Unsure in
  let refuse why = Error (why_not worker why) in
  match Laws.first_step (fun (request : Request.t) -> request.mark) String.equal Yojson.Safe.equal seen asked with
  | Laws.Say what -> Ok what
  | Laws.Refuse why -> refuse why
  | Laws.Write what ->
    let how, problem = match Store.write worker.store id what with
      | Ok () -> Laws.Safely_on_disk, ""
      | Error problem -> Laws.In_doubt, problem in
    let said, sees = Laws.after_write how what in
    worker.known <- (match worker.known, sees with
      | Known kept, Laws.Sees now -> Known (Ids.update id (Fun.const now) kept)
      | Known _, Laws.Unsure -> Lost problem
      | Lost before, (Laws.Sees _ | Laws.Unsure) -> Lost before);
    (match said with
     | Laws.Says what -> Ok what
     | Laws.Refuses why -> refuse why)

let alone (request : Request.t) = Lane_worker_reply.bytes (Reply.listing [ request.listed ])

let ask worker who sent =
  let* request = Request.read sent in
  let* held = call worker request.id
      (Laws.Judge_this (who, request, alone request, worker.max_reply_bytes, too_large, told request.id too_large)) in
  Ok (Reply.status request.id held)

(* This version may hold less in one reply than the one that took a request. *)
let look_over worker kept =
  List.iter (fun (id, held) -> match held with
      | Laws.Judged _ -> ()
      | Laws.Waiting request ->
        (match call worker id
                 (Laws.Does_it_still_fit (alone request, worker.max_reply_bytes, too_large, told id too_large)) with
         | Ok (_ : Store.held option) -> ()
         | Error why -> prerr_endline (Printf.sprintf "appraisal %S: %s" id why))) kept

let create ?fsync ~state ~max_reply_bytes ~now () =
  let store = Store.create ?fsync state in
  match Store.load store with
  | Error problem -> { store; max_reply_bytes; now; known = Lost problem }
  | Ok kept ->
    let worker = { store; max_reply_bytes; now; known = Known (Ids.of_list kept) } in
    look_over worker kept;
    worker

(* -- The calls. -- *)

let member given key = Option.value (List.assoc_opt key given) ~default:`Null
let kind value = match value with
  | `Assoc given -> List.assoc_opt "kind" given
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let appraise worker who arguments = match kind arguments with
  | Some (`String "submit") ->
    let* given = Request.fields "submit" [ "kind"; "request" ] arguments in
    ask worker who (member given "request")
  | Some (`String "read") ->
    let* given = Request.fields "read" [ "kind"; "request_id" ] arguments in
    let* id = Request.text given "request_id" in
    let* held = call worker id Laws.What_came_of_it in
    Ok (Reply.status id held)
  | Some _ | None -> Error "kind must be submit or read"

let exported worker arguments =
  let* called = Lane_addon_call_context.of_json arguments in
  let who = match called.principal with
    | Operator -> Laws.The_operator
    | Keeper _ | Authenticated_agent _ | Host_actor _ | Anonymous -> Laws.Somebody_else in
  if String.equal called.tool Tools.appraise then appraise worker who called.arguments
  else Error ("this worker exports " ^ Tools.appraise ^ " alone")

let delivered worker arguments =
  let* given = Request.fields "lane_host_result arguments" [ "request_id"; "result" ] arguments in
  let* id = Request.text given "request_id" in
  let* judgment = match Yojson.Safe.sort (member given "result") with
    | `Assoc result as judgment -> Result.map (fun (_ : string) -> judgment) (Request.text result "status")
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "result must be an object" in
  let* (_ : string) = Request.kept_text (`Assoc [ "result", judgment ]) in
  let* (_ : Store.held option) =
    call worker id (Laws.Here_is_the_judgment (judgment, told id judgment, worker.max_reply_bytes)) in
  Ok Reply.accepted

let kept worker = match worker.known with
  | Known kept -> Ok kept
  | Lost _ -> Error (why_not worker Laws.Cannot_tell)

let listing ?id worker arguments =
  let* given = Request.fields "lane_host_requests arguments" ~optional:[ "after" ] [] arguments in
  let* after = match List.assoc_opt "after" given with
    | None -> Ok None
    | Some _ -> Result.map Option.some (Request.text given "after") in
  let* kept = kept worker in
  let sizes = List.filter_map (function
      | id, Laws.Waiting (request : Request.t) -> Some (id, request.bytes)
      | _, Laws.Judged _ -> None) (Ids.bindings kept) in
  let empty = Lane_worker_reply.bytes ?id (Reply.listing []) in
  let page = Laws.page (fun one other -> String.compare one other < 0) worker.max_reply_bytes empty after sizes in
  Ok (Reply.listing (List.filter_map (fun id -> match Ids.find_opt id kept with
      | Some (Laws.Waiting (request : Request.t)) -> Some request.listed
      | Some (Laws.Judged _) | None -> None) page))

let observation worker arguments =
  let* _ = Request.fields "lane_observe arguments" [ "binding"; "sources" ] arguments in
  let* kept = kept worker in
  let waiting = Ids.fold (fun _ held count -> match held with
      | Laws.Waiting _ -> count + 1
      | Laws.Judged _ -> count) kept 0 in
  Ok (Reply.observation (`Assoc [
      "rows", `List [ `Assoc [
          "id", `String "appraisals"; "lane_id", `String "candle/appraisals"; "kind", `String "value";
          "title", `String "Candle appraisal requests"; "observed_at", `Float (worker.now ());
          "subject_id", `String Tools.appraise; "clock", `Null; "actor", `Null;
          "fields", `Assoc [ "pending", `Int waiting; "finished", `Int (Ids.cardinal kept - waiting) ];
          "evidence", `List []; "related_ids", `List [] ] ];
      "coverage", `List [] ]))

let answer ?id worker name arguments =
  let arguments = Option.value arguments ~default:(`Assoc []) in
  let answered =
    if String.equal name Tools.observe then observation worker arguments
    else if String.equal name Lane_addon_call_context.tool_name then exported worker arguments
    else if String.equal name Tools.host_requests then listing ?id worker arguments
    else if String.equal name Tools.host_result then delivered worker arguments
    else Error ("the host calls " ^ name ^ " through " ^ Lane_addon_call_context.tool_name) in
  match answered with
  | Ok reply -> reply
  | Error why -> Reply.refused why
