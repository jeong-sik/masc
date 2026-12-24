module Runner = Keeper_fork_runner
module Fork = Keeper_fork
module Store = Keeper_fork_store

type wire =
  { keeper : string; event : string; installation : string; output : string
  ; channel : string option }

type snapshot =
  { invitation : Fork.invitation
  ; context : string
  ; review : bool
  }

type rejection = Before_effect of string | Unknown of string
type decision = Accept of string | Decline of string
open Result.Syntax
let check valid why = if valid then Ok () else Error why

let json text =
  match Yojson.Safe.from_string text with
  | value -> Ok value
  | exception Yojson.Json_error _ -> Error "invalid JSON in the panel decision or delivery"
;;

let fields = function
  | `Assoc pairs ->
    let names = List.map fst pairs in
    let+ () = check (List.length names = List.length (List.sort_uniq String.compare names))
        "duplicate panel field" in
    pairs
  | _ -> Error "expected a panel object"
;;

let field pairs key =
  List.assoc_opt key pairs |> Option.to_result ~none:("missing panel field " ^ key)
;;

let text pairs key =
  match List.assoc_opt key pairs with
  | Some (`String s) when String.is_valid_utf_8 s && String.trim s <> "" -> Ok s
  | _ -> Error ("invalid panel field " ^ key)
;;

let object_at pairs name = let* value = field pairs name in fields value

let inbox_unavailable data =
  let result =
    let* envelope = Option.to_result ~none:"absent" data in
    let* outer = fields envelope in
    let* inner = object_at outer "structuredContent" in
    text inner "code" in
  match result with
  | Ok ("controller_busy" | "unavailable") -> true
  | Ok _ | Error _ -> false
;;

let matches pairs expected =
  let ok (k,v) = List.assoc_opt k pairs = Some (`String v) in
  check (List.for_all ok expected) "radio delivery does not match this invitation"
;;

(* Same public binding contract as addons/radio/models.py. A shared
   cue can carry the same payload kind but grants no guest invitation. *)
let guest_output ~keeper ~output =
  let first = function 'a'..'z' | 'A'..'Z' | '0'..'9' -> true | _ -> false in
  let separator c = c = '-' || c = '_' || c = '.' in
  let direct_or_folded prefix =
    let direct = prefix ^ "-" ^ keeper in
    if String.length direct <= 63 && String.equal direct (String.lowercase_ascii direct)
       && not (String.contains direct '.') then String.equal direct output
    else
      let rec length i = if separator keeper.[i-1] then length (i-1) else i in
      let suffix = Fork.digest (`List [`String "radio-binding-v1";`String prefix;`String keeper])
          |> fun s -> String.sub s 0 10 in
      let head = String.sub keeper 0 (min (length (String.length keeper)) (63 - String.length prefix - 12))
          |> String.map (function '.' -> '-' | c -> Char.lowercase_ascii c) in
      String.equal output (prefix ^ "-" ^ head ^ "-" ^ suffix)
  in
  let rec valid_dots i =
    i >= String.length keeper ||
    ((keeper.[i-1] <> '.' || keeper.[i] <> '.') && valid_dots (i+1)) in
  String.length keeper > 0 && String.length keeper <= 63 && first keeper.[0]
  && String.for_all (fun c -> first c || separator c) keeper
  && valid_dots 1
  && (direct_or_folded "panel" || direct_or_folded "return")
;;

let wire ~keeper ~installation ~output ~event ~body =
  let parse () =
    let* () = check (guest_output ~keeper ~output) "not a guest output" in
    let* body = json body in
    let* delivery = fields body in
    let* _ = text delivery "delivery_id" in
    let* payload = object_at delivery "payload" in
    let* () = matches payload ["kind", "radio_panel_ask"] in
    let+ channel = if List.mem_assoc "channel" payload
      then Result.map Option.some (text payload "channel") else Ok None in
    {keeper; installation; output; event; channel}
  in
  Result.to_option (parse ())
;;

let inbox w = `Assoc ["webhook_event_id", `String w.event]

let identity w (p : Fork.invitation) =
  ["installation",w.installation; "output",w.output; "guest",w.keeper;
   "webhook_event_id",w.event; "ask_id",p.ask; "channel",p.channel_id; "thread_id",p.thread]
;;

let address w delivery =
  let* channel_id = text delivery "channel" in
  let* ask = text delivery "ask_id" in
  let* thread = text delivery "thread_id" in
  let* () = check (Option.fold ~none:true ~some:(String.equal channel_id) w.channel)
      "the original radio channel changed" in
  let* () = matches delivery
      ["installation",w.installation; "output",w.output; "guest",w.keeper; "webhook_event_id",w.event] in
  Ok (channel_id, ask, thread)
;;

let snapshot w content =
  let* delivery = fields content in
  let* channel_id, ask, thread = address w delivery in
  let* () = matches delivery ["state", "open"] in
  let* revision = text delivery "question_revision" in
  let* question = object_at delivery "question" in
  let* () = check (not (List.mem_assoc "reply_script" delivery || List.mem_assoc "reply_script" question))
      "there is already a script for this invitation" in
  let* () = matches question
      ["ask_id",ask; "guest",w.keeper; "channel",channel_id; "thread_id",thread] in
  let* _ = text question "host_text" in
  let* _ = text question "question" in
  let* review = match List.assoc_opt "reply_review_required" question with
    | Some (`Bool b) -> Ok b
    | _ -> Error "missing review requirement" in
  let invitation : Fork.invitation =
    {installation=w.installation; output=w.output; event=w.event; ask; channel_id; thread; revision} in
  Ok {invitation; context=Yojson.Safe.to_string (`Assoc question); review}
;;

(* The model cannot choose an address, relax editorial review, grant any
   further sharing, or introduce a call to a second participant. *)
let decision text_body =
  let* value = json text_body in
  let* args = fields value in
  let exact required = Json_decode_fields.object_members ~context:"panel decision" ~required args in
  match List.assoc_opt "decision" args with
  | Some (`String "accept") ->
    let* () = exact ["decision"; "consent"; "text"] in
    let* () = check (List.assoc "consent" args = `Bool true) "panel decision lacks consent" in
    let+ line = text args "text" in Accept line
  | Some (`String "decline") ->
    let* () = exact ["decision"; "reason"] in
    let+ reason = text args "reason" in Decline reason
  | _ -> Error "panel decision must be accept or decline"
;;

let arguments {invitation=p; review; _} choice =
  let response = match choice with
    | Decline reason -> ["decision",`String "decline"; "reason",`String reason]
    | Accept line -> ["decision",`String "accept"; "consent",`Bool true; "text",`String line]
                     @ (if review then ["submit_for_review",`Bool true] else []) in
  `Assoc (["webhook_event_id",`String p.event; "ask_id",`String p.ask;
          "question_revision",`String p.revision] @ response)
;;

let evidence (p : Fork.invitation) state more =
  Yojson.Safe.to_string (`Assoc
      (["state",`String state; "ask_id",`String p.ask; "webhook_event_id",`String p.event] @ more))
;;

let confirmation w {invitation=p; review; _} choice payload =
  let* reply = fields payload in
  let* acknowledged = object_at reply "panel_delivery" in
  let* () = matches acknowledged (("question_revision",p.revision) :: identity w p) in
  let* () = matches reply ["channel",p.channel_id] in
  let thread = ["ask_id",p.ask; "thread_id",p.thread] in
  match choice with
  | Decline _ ->
    let+ () = matches reply (("state","declined") :: thread) in evidence p "declined" []
  | Accept _ when review ->
    let* () = matches reply ["state","in_review"; "panel_ask_id",p.ask; "author",w.keeper] in
    let* script = text reply "script_id" in
    (match List.assoc_opt "revision" reply with
     | Some (`Int n) when n > 0 ->
       Ok (evidence p "in_review" ["script_id",`String script; "revision",`Int n])
     | _ -> Error "invalid script revision")
  | Accept _ ->
    let* () = matches reply (("state","answered") :: thread) in
    let* segment = object_at reply "segment" in
    let* () = matches segment ["speaker",w.keeper; "thread_id",p.thread; "channel",p.channel_id; "kind","voice"] in
    let* () = check (List.assoc_opt "is_panel" segment = Some (`Bool true)) "unconfirmed panel segment" in
    let+ id = text segment "id" in
    (* The worker may still have to play the recording. *)
    evidence p "recorded" ["segment_id",`String id]
;;

let issue w snapshot choice send intent =
  match send intent (arguments snapshot choice) with
  | Error (Before_effect why) -> Runner.Not_applied why
  | Error (Unknown why) -> Runner.Unconfirmed why
  | Ok reply ->
    match confirmation w snapshot choice reply with
    | Ok receipt -> Runner.Confirmed receipt
    | Error why -> Runner.Unconfirmed why
;;

let original w (row : Store.row) =
  match row.input.source with
  | Panel p when String.equal row.input.keeper w.keeper && String.equal p.event w.event
                 && String.equal p.output w.output && String.equal p.installation w.installation ->
    Ok p
  | Dialogue _ | Thought _ | Panel_delivery _ | Panel _ -> Error "wrong invitation owner"
;;

let checked w sealed payload =
  let live = snapshot w payload in
  let question = Result.to_option (Result.map (fun s -> s.invitation) live) in
  match Keeper_fork_laws.question_guard ( = ) sealed question with
  | None -> live
  | Some Stale -> Error "question changed before the model ran"
  | Some (Revoked | Unreadable | Authorized) -> Error "cannot confirm an open panel invitation"
;;

let revalidate w row payload =
  let* sealed = original w row in
  Result.map ignore (checked w sealed payload)
;;

let prepare w row ~read ~compute ~send =
  let reject result = Result.map_error (fun why -> Runner.Rejected why) result in
  let plan () =
    let* sealed = reject (original w row) in
    let* current = reject (read ()) in
    let* now = reject (checked w sealed current) in
    let* draft = compute () in
    let+ choice = reject (decision draft.Fork.text) in
    Runner.Authorized_effect (draft, issue w now choice send)
  in
  match plan () with Ok result -> result | Error why -> Runner.Failed why
;;

let closure_evidence w row payload =
  let closed () =
    let* p = original w row in
    let* delivery = fields payload in
    let* () = matches delivery (identity w p) in
    let* channel, _, _ = address w delivery in
    let* () = check (String.equal channel p.channel_id) "wrong radio channel" in
    let* state = text delivery "state" in
    match state with
    | "open" when not (List.mem_assoc "question_revision" delivery
                       || List.mem_assoc "question" delivery) ->
      (* The desk owns the only script for this ask. The guest must now
         revise that exact script. The old invitation can no longer be
         used for either a fresh acceptance or a decline. This does not
         say who submitted the script. *)
      let* script = object_at delivery "reply_script" in
      let* () = Json_decode_fields.object_members ~context:"panel reply script"
          ~required:["script_id"; "state"; "revision"] script in
      let* id = text script "script_id" in
      let* status = text script "state" in
      let* () = check (String.equal status "in_review" || String.equal status "changes_requested")
          "unconfirmed script status" in
      (match List.assoc_opt "revision" script with
       | Some (`Int n) when n > 0 ->
         Ok (evidence p status ["script_id",`String id; "revision",`Int n])
       | _ -> Error "invalid review revision")
    | "answered" ->
      let+ segment = text delivery "reply_segment_id" in
      evidence p state ["segment_id",`String segment]
    | "declined" | "withdrawn" | "expired" -> Ok (evidence p state [])
    | _ -> Error "invitation still open or unavailable"
  in
  Result.to_option (closed ())
;;

type disposition = In_review | Recorded | Declined

let disposition (p:Fork.invitation) receipt =
  let checked =
    let* value = json receipt in
    let* pairs = fields value in
    let* () = matches pairs ["ask_id",p.ask; "webhook_event_id",p.event] in
    let* state = text pairs "state" in
    let exact more = Json_decode_fields.object_members ~context:"panel receipt"
        ~required:(["state"; "ask_id"; "webhook_event_id"] @ more) pairs in
    match state with
    | "declined" -> let+ () = exact [] in Declined
    | "recorded" ->
      let* () = exact ["segment_id"] in
      let+ _ = text pairs "segment_id" in Recorded
    | "in_review" ->
      let* () = exact ["script_id"; "revision"] in
      let* _ = text pairs "script_id" in
      (match List.assoc_opt "revision" pairs with
       | Some (`Int n) when n > 0 -> Ok In_review
       | _ -> Error "missing revision")
    | _ -> Error "unrecognized disposition"
  in
  Result.to_option checked
;;
