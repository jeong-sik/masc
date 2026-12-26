(* See [keeper_chat_discord_files.mli]. *)

module Calls = Keeper_chat_discord_calls
module Laws = Connector_laws
module Left_out = Keeper_chat_left_out
module Receipt = Keeper_chat_discord_receipt
module Rest = Discord_rest_client
module Rich = Keeper_chat_discord_media
module Upload = Connector_upload
module Visuals = Keeper_chat_discord_visuals

type t =
  { calls : Calls.t
  ; receipt : Receipt.t
  ; on_upload : Upload.t -> unit
  ; mutable left_out : Left_out.t
  ; mutable untold : Rest.error option
  ; mutable may_tell : (unit, Rest.error) result
      (* A later check cannot restore a notice for a withdrawn batch. *)
  }

let create ~calls ~receipt ~on_upload =
  { calls; receipt; on_upload; left_out = Left_out.empty; untold = None; may_tell = Ok () }
;;

type owed =
  | Rich_write of Rich.write
  | Table_text of string
    (* A table whose file Discord refused, as the text it was made from. *)

let coverage (file : Rich.file) = file.coverage

let holds_table = function
  | Visuals.Table_in_upload _ -> true
  | Visuals.Complete_text -> false
;;

let is_required ~media_only coverages = media_only || List.exists holds_table coverages

let report t group =
  Receipt.uploaded t.receipt group;
  t.on_upload group
;;

let note_untold t error = if Option.is_none t.untold then t.untold <- Some error

(* ------------------------------------------------------------------ *)
(* What is not sent *)

(* [in_flight]: its request had gone out when the turn was interrupted. *)
let not_sent t ~media_only ~in_flight item =
  let record_part () =
    Receipt.record t.receipt (if in_flight then Laws.Uncertain else Laws.No_evidence)
  in
  match item with
  | Table_text _ -> record_part ()
  | Rich_write (Rich.Embed _) -> if media_only then record_part ()
  | Rich_write (Rich.Unread _) ->
    report t (Upload.refused Upload.Discord ~required:media_only)
  | Rich_write (Rich.Refused (coverage, _)) ->
    report t
      (Upload.refused Upload.Discord ~required:(is_required ~media_only [ coverage ]))
  | Rich_write (Rich.Upload (first, rest)) ->
    let required = is_required ~media_only (List.map coverage (first :: rest)) in
    report t (Upload.interrupted Upload.Discord ~required ~files:(first, rest) ~in_flight)
;;

let withhold t ~media_only writes =
  List.iter
    (fun write -> not_sent t ~media_only ~in_flight:false (Rich_write write))
    writes
;;

(* ------------------------------------------------------------------ *)
(* What is sent *)

(* Discord refused the file of a table for certain. The text it was made
   from takes its place. A file that may have arrived has no substitute. *)
let tables_as_text coverages outcome =
  let withdrawn =
    match outcome with
    | Ok _ -> false
    | Error error -> Calls.withdrawn error
  in
  if not (Laws.restore_table withdrawn (Rest.post_status outcome))
  then []
  else
    List.filter_map
      (function
        | Visuals.Table_in_upload source -> Some (Table_text source)
        | Visuals.Complete_text -> None)
      coverages
;;

(* What the files of one request mean to the settlement, and the text
   that is still owed for them. *)
let settle_files t ~media_only coverages ~group outcome =
  let instead = tables_as_text coverages outcome in
  let missing =
    match instead with
    | [] -> coverages
    | _ :: _ -> List.filter (fun coverage -> not (holds_table coverage)) coverages
  in
  let required = is_required ~media_only missing in
  let group : Upload.t = group ~required in
  report t group;
  match outcome with
  | Ok _ -> Ok (), []
  | Error error ->
    Log.Keeper.warn "keeper_chat_discord: file delivery failed: %s"
      (Format.asprintf "%a" Rest.pp_error error);
    t.left_out <- Left_out.files t.left_out group.status ~count:(List.length missing);
    if required
    then Error error, instead
    else (
      if not (List.is_empty missing) then note_untold t error;
      Ok (), instead)
;;

let noting_withdrawal t outcome =
  Result.iter_error
    (fun error -> if Calls.withdrawn error then t.may_tell <- Error error)
    outcome;
  outcome
;;

let send_embed t flight ~media_only embed =
  let result = noting_withdrawal t (Calls.send_embed t.calls flight embed) in
  Result.iter_error
    (fun error ->
       Log.Keeper.warn "keeper_chat_discord: embed delivery failed: %s"
         (Format.asprintf "%a" Rest.pp_error error))
    result;
  if media_only then Receipt.observe t.receipt result else result
;;

let send_upload t flight ~media_only first rest =
  let upload (file : Rich.file) = file.upload in
  let files = upload first, List.map upload rest in
  let outcome = noting_withdrawal t (Calls.send_files t.calls flight ~files) in
  settle_files t ~media_only
    (List.map coverage (first :: rest))
    ~group:(fun ~required -> Upload.discord ~required ~files outcome)
    outcome
;;

(* The result of one item, and what has to follow it. *)
let send_item t flight ~media_only = function
  | Table_text content ->
    Receipt.observe t.receipt (Calls.send_text t.calls flight content), []
  | Rich_write (Rich.Embed embed) -> send_embed t flight ~media_only embed, []
  | Rich_write (Rich.Upload (first, rest)) -> send_upload t flight ~media_only first rest
  | Rich_write (Rich.Refused (coverage, error)) ->
    settle_files t ~media_only [ coverage ]
      ~group:(fun ~required -> Upload.refused Upload.Discord ~required)
      (Error error)
  | Rich_write (Rich.Unread error) ->
    report t (Upload.refused Upload.Discord ~required:media_only);
    t.left_out <- Left_out.unread t.left_out;
    if media_only
    then Error error, []
    else (
      note_untold t error;
      Ok (), [])
;;

let send t ~answer ~media_only writes =
  let rec go first_failure = function
    | [] -> first_failure
    | item :: rest ->
      let flight = Calls.flight () in
      (match send_item t flight ~media_only item with
       | outcome, instead ->
         go (Result.bind first_failure (fun () -> outcome)) (instead @ rest)
       | exception (Eio.Cancel.Cancelled _ as exn) ->
         let backtrace = Printexc.get_raw_backtrace () in
         Eio.Cancel.protect (fun () ->
           not_sent t ~media_only ~in_flight:(Calls.in_flight flight) item;
           List.iter (not_sent t ~media_only ~in_flight:false) rest;
           Receipt.finish t.receipt ~answer);
         Printexc.raise_with_backtrace exn backtrace)
  in
  go (Ok ()) (List.map (fun write -> Rich_write write) writes)
;;

(* ------------------------------------------------------------------ *)
(* Telling the channel *)

let settle t ~reviewed ~media_only delivery =
  Left_out.settle t.left_out ~reviewed ~files_only:media_only
    ~body_complete:(Receipt.text_complete t.receipt)
    ~untold_error:t.untold
    ~tell:(fun ~content ->
      Result.bind t.may_tell (fun () -> Calls.send_remark t.calls content))
    delivery
;;
