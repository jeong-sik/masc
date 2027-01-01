module Database = Radio_store.Database
module Fields = Radio_store.Fields
module Laws = Kept_request_laws
module Reply = Lane_worker_reply
module Verdict = Radio_store.Script_verdict

open Result.Syntax

type tool = List_requests | Take_result
type preparation = Ready | Preparing | Retrying_write of string

let tool = function
  | "lane_host_requests" -> Some List_requests
  | "lane_host_result" -> Some Take_result
  | _ -> None

(* The host reads the structured answer only. Its text does not repeat it. *)
let page ~preparing requests =
  let fields = if preparing then ["preparing", `Bool true] else [] in
  Reply.text ~structured:(`Assoc (("requests", `List requests) :: fields)) ~is_error:false "Questions to the patch"
let accepted known = Reply.text ~structured:(`Assoc [ "accepted", `Bool known ]) ~is_error:false "Answer of the patch"

let empty_page = Reply.bytes (page ~preparing:false [])
let preparing_page = Reply.bytes (page ~preparing:true [])
let size request = String.length (Yojson.Safe.to_string request)
let fits ~max_reply_bytes size = empty_page + size <= max_reply_bytes
let carries ~max_reply_bytes request = fits ~max_reply_bytes (size request)

type waiting = { id : string; request : Yojson.Safe.t; size : int }

let waiting db ~may_send =
  let* asked = Verdict.open_ db in
  let visible (ready, checked) (item : Verdict.asked) =
    match may_send item, item.request with
    | Ok true, Some request -> { id = item.request_id; request; size = size request } :: ready, checked
    | Ok false, _ -> ready, checked
    | Error why, _ -> ready, Error why
    | Ok true, None -> ready, Error (Printf.sprintf "The question %S is open, but its words are gone" item.request_id) in
  let ready, checked = List.fold_left visible ([], Ok ()) asked in
  Ok (List.sort (fun one other -> String.compare one.id other.id) ready, checked)

let settle db ~now results =
  Database.transaction db (fun writer ->
    let at = now () in
    Masc_result_list.map (fun (request_id, result) -> Verdict.settle writer ~request_id result ~at) results)

(* As the host itself says it of a request that it cannot take. *)
let refused_for_its_size = `Assoc [ "status", `String "input_refused"; "kind", `String "request_body_refused" ]

let list_requests db ~prepare ~may_send ~now ~max_reply_bytes fields =
  let* () = Fields.only [ "after" ] fields in
  let* after = match List.assoc_opt "after" fields with
    | None -> Ok None
    | Some value -> Result.map Option.some (Fields.as_text "after" value) in
  let prepared = match after with None -> prepare () | Some _ -> Ok Ready in
  let* waiting, checked = waiting db ~may_send in
  let listed, too_large = List.partition (fun one -> fits ~max_reply_bytes one.size) waiting in
  let* () = match too_large with
    | [] -> Ok ()
    | _ :: _ -> Result.map ignore (settle db ~now (List.map (fun one -> one.id, refused_for_its_size) too_large)) in
  let+ preparing = match prepared, listed with
    | Ok Preparing, _ | Ok (Retrying_write _), _ :: _ -> Ok true
    | Ok Ready, [] -> Result.map (fun () -> false) checked
    | (Error why | Ok (Retrying_write why)), [] -> Error why
    | (Ok Ready | Error _), _ :: _ -> Ok false in
  (* The extra field only consumes room on this page. Never settle a
     question as oversized if it fits once the reader has finished. *)
  let overhead = if preparing then preparing_page else empty_page in
  let ids =
    Laws.page (fun one other -> String.compare one other < 0) max_reply_bytes overhead after
      (List.map (fun one -> one.id, one.size) listed) in
  page ~preparing (List.filter_map (fun one -> if List.mem one.id ids then Some one.request else None) listed)

let take_result db ~now fields =
  let* () = Fields.only [ "request_id"; "result" ] fields in
  let* id = Fields.need Fields.as_text "request_id" fields in
  let* result = Fields.need (fun _ value -> Ok value) "result" fields in
  let+ settled = settle db ~now [ id, result ] in
  accepted (List.exists Option.is_some settled)

let answer ?(prepare = fun () -> Ok Ready) ~may_send db ~now ~max_reply_bytes tool arguments =
  let answered () = match tool with
    | List_requests -> Fields.as_object (list_requests db ~prepare ~may_send ~now ~max_reply_bytes) "lane_host_requests" arguments
    | Take_result -> Fields.as_object (take_result db ~now) "lane_host_result" arguments in
  match answered () with
  | Ok reply -> reply
  | Error why -> Reply.text ~is_error:true why
  | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
  | exception exn -> Reply.text ~is_error:true (Printexc.to_string exn)
